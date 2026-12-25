part of '../reader_page.dart';

/// Chapter text loading, caching and text replacement.
extension _ReaderPageChapterLoading on _ReaderPageState {
  TextReplacementStore get _replacementStore =>
      widget.replacementStore ?? TextReplacementStore.instance;

  void _applyChapterReplacement(TextReplacementResult result) {
    _replacement = result;
    // An empty body shows the recovery actions instead of mounting a pager.
    // No animation callback will arrive to release the outgoing page.
    if (_chapterTurnRequest != null && result.bodyIsEmpty(_chapter.title)) {
      _chapterTurnRequest = null;
    }
  }

  _PreparedChapterEntry? _findValidPreparedEntry({
    required String chapterId,
    required String version,
    required String text,
    required int snapshotRevision,
    ReaderLayoutSpec? spec,
    bool? bubblesVisible,
    ChapterIdeas? ideas,
    Map<int, ReaderHighlightStyle>? underlines,
    TextReplacementResult? replacement,
  }) {
    final entry = _preparedLayoutCache[chapterId];
    if (entry == null) return null;
    if (entry.version != version || entry.text != text) return null;
    if (entry.replacement?.snapshotRevision != snapshotRevision) return null;
    if (replacement != null &&
        entry.replacementSignature != _replacementSignature(replacement)) {
      return null;
    }
    if (spec != null && entry.spec != spec) return null;
    if (bubblesVisible != null && entry.bubblesVisible != bubblesVisible) {
      return null;
    }
    if (ideas != null && !_sameChapterIdeas(entry.ideas, ideas)) return null;
    if (underlines != null && !mapEquals(entry.underlines, underlines)) {
      return null;
    }
    // Reuse should keep a chapter hot when neighboring prefetches arrive.
    if (_preparedLayoutCache.keys.last != chapterId) {
      _rememberPreparedLayout(chapterId, entry);
    }
    return entry;
  }

  void _rememberPreparedLayout(String chapterId, _PreparedChapterEntry entry) {
    _preparedLayoutCache.remove(chapterId);
    _preparedLayoutCache[chapterId] = entry;
    while (_preparedLayoutCache.length > 4) {
      _preparedLayoutCache.remove(_preparedLayoutCache.keys.first);
    }
  }

  Future<
    ({
      ChapterContent content,
      TextReplacementResult replacement,
      Map<int, List<(int, int)>>? dialogueRanges,
    })
  >
  _prepareChapterData({
    required Chapter chapter,
    required String text,
    bool Function()? isCancelled,
  }) async {
    // Both callers load the store before checking the layout revision.
    final snapshot = _replacementStore.snapshot;
    final wantDialogue = _preferences.dialogueHighlight;

    final cached = _findValidPreparedEntry(
      chapterId: chapter.itemId,
      version: chapter.version,
      text: text,
      snapshotRevision: snapshot.revision,
    );
    if (cached != null && cached.replacement != null) {
      return (
        content: cached.content,
        replacement: cached.replacement!,
        dialogueRanges: cached.dialogueRanges,
      );
    }

    final preParsedEntry = _parsedContentCache[chapter.itemId];
    final preParsed = preParsedEntry != null && preParsedEntry.text == text
        ? preParsedEntry.content
        : null;
    final hasActiveRules =
        snapshot.enabled && snapshot.rules.any((rule) => rule.enabled);

    // Avoid redundant Rust JSON decode / roundtrip when parsed content is already
    // available in memory and no custom replacement needs Rust.
    final bundle = preParsed != null && !hasActiveRules && !wantDialogue
        ? null
        : await RustReaderBridge.prepareChapter(
            cacheText: text,
            chapterTitle: chapter.title,
            customSnapshot: snapshot,
            computeDialogueRanges: wantDialogue,
          );
    if (isCancelled?.call() == true) {
      throw const ReaderLayoutCancelledException();
    }
    final content =
        bundle?.source ?? preParsed ?? ChapterContent.fromCacheText(text);
    _rememberParsedContent(chapter.itemId, text, content);

    if (content.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
    }

    final replacement =
        bundle?.replacement ??
        TextReplacementResult(
          source: content,
          content: content,
          snapshotRevision: snapshot.revision,
        );
    return (
      content: content,
      replacement: replacement,
      dialogueRanges: bundle?.dialogueRanges,
    );
  }

  Future<_PreparedChapterEntry> _prepareChapterWithLayout({
    required Chapter chapter,
    required String text,
    required ReaderLayoutSpec spec,
    required ChapterIdeas ideas,
    required Map<int, ReaderHighlightStyle> underlines,
    required bool bubblesVisible,
    required bool Function() isCancelled,
  }) async {
    await _replacementStore.load();
    if (isCancelled()) throw const ReaderLayoutCancelledException();
    final snapshotRevision = _replacementStore.snapshot.revision;
    final cached = _findValidPreparedEntry(
      chapterId: chapter.itemId,
      version: chapter.version,
      text: text,
      snapshotRevision: snapshotRevision,
      spec: spec,
      bubblesVisible: bubblesVisible,
      ideas: ideas,
      underlines: underlines,
    );
    if (cached != null && cached.layout != null && cached.replacement != null) {
      return cached;
    }

    final prepared = await _prepareChapterData(
      chapter: chapter,
      text: text,
      isCancelled: isCancelled,
    );
    if (isCancelled()) throw const ReaderLayoutCancelledException();
    final layout = await ReaderChapterLayout.buildAsync(
      title: chapter.title,
      content: prepared.content,
      replacement: prepared.replacement,
      spec: spec,
      paragraphBubbles: bubblesVisible ? ideas.bubbleCounts : const {},
      paragraphBubbleVariants: bubblesVisible ? ideas.bubbleVariants : const {},
      underlinedParagraphs: underlines,
      bubbleBuilder: bubblesVisible
          ? (paraIndex, count, variant) => _buildParagraphBubble(
              paraIndex,
              count,
              variant,
              sourceChapter: chapter,
              sourceIdeas: ideas,
            )
          : null,
      precomputedDialogueRanges: prepared.dialogueRanges,
      isCancelled: isCancelled,
    );
    final entry = _PreparedChapterEntry(
      chapterId: chapter.itemId,
      version: chapter.version,
      text: text,
      content: prepared.content,
      replacement: prepared.replacement,
      replacementSignature: _replacementSignature(prepared.replacement),
      layout: layout,
      ideas: ideas,
      underlines: underlines,
      spec: spec,
      bubblesVisible: bubblesVisible,
      dialogueRanges: prepared.dialogueRanges,
    );
    _rememberPreparedLayout(chapter.itemId, entry);
    return entry;
  }

  Future<TextReplacementResult> _replaceContent(
    ChapterContent content,
    String title,
  ) async {
    _replacementCancellation?.cancel();
    final cancellation = _replacementCancellation =
        TextReplacementCancellation();
    await _replacementStore.load();
    final engine = widget.replacementEngine ?? TextReplacementEngine.instance;
    return engine.transform(
      source: content,
      chapterTitle: title,
      snapshot: _replacementStore.snapshot,
      cancellation: cancellation,
    );
  }

  Chapter get _chapter => widget.chapters[_index];

  ChapterCache get _diskCache =>
      widget.chapterCache ?? ChapterCacheStore.instance;
  CachedBook get _cachedBook => CachedBook(
    id: widget.bookId,
    title: widget.title,
    cover: widget.cover,
    chapters: widget.chapters,
  );

  Future<void> _load({
    bool startAtEnd = false,
    ReaderChapterTurn? chapterTurn,
  }) async {
    if (widget.chapters.isEmpty) return;
    _locationHighlightTimer?.cancel();
    _locationHighlight = null;
    _progressPreviewActive = false;
    _pendingChapterPreview = null;
    _chapterPreviewFraction = null;
    final generation = ++_loadGeneration;
    _replacementCancellation?.cancel();
    ++_replacementGeneration;
    final chapter = _chapter;
    _saveTimer?.cancel();
    _chapterDialogueRanges = null;
    _setState(() {
      _loading = true;
      _progressReady = false;
      _error = null;
      _content = '';
      _replacement = null;
      _chapterContent = ChapterContent(blocks: const []);
      _chapterLayout = null;
      _layoutMode = null;
      _textOffset = 0;
      _pageIndex = 0;
      _needsRestore = true;
      _requestedStartAtEnd = startAtEnd;
      _sessionActive = false;
      _chapterTurnRequest = chapterTurn;
      _pendingTurnIdeas = null;
      _pendingTurnUnderlines = null;
    });
    _prunePrebuildForCurrentChapter();
    if (_scrollController.hasClients) _scrollController.jumpTo(0);

    try {
      final loaded = await _chapterText(chapter);
      await _preferencesFuture;
      if (!mounted || generation != _loadGeneration) return;
      Map<String, dynamic>? saved;
      try {
        saved = await _history.load(widget.bookId);
        if (saved?['kind'] != null && saved?['kind'] != 'book') saved = null;
      } catch (_) {
        // History storage must not prevent an available chapter from opening.
      }
      if (!mounted || generation != _loadGeneration) return;
      // Cache updates may arrive while preferences/history are being read.
      final text = _chapterCache[chapter.itemId] ?? loaded.text;
      _replacementCancellation?.cancel();
      final cancellation = _replacementCancellation =
          TextReplacementCancellation();
      late ChapterContent content;
      late TextReplacementResult replacement;
      await _replacementStore.load();
      if (cancellation.cancelled || !mounted || generation != _loadGeneration) {
        return;
      }
      while (true) {
        final expectedRevision = _replacementStore.snapshot.revision;
        final prepared = await _prepareChapterData(
          chapter: chapter,
          text: text,
        );
        if (cancellation.cancelled ||
            !mounted ||
            generation != _loadGeneration) {
          return;
        }
        if (expectedRevision != _replacementStore.snapshot.revision &&
            _replacementStore.snapshot.revision !=
                prepared.replacement.snapshotRevision) {
          continue;
        }
        content = prepared.content;
        replacement = prepared.replacement;
        _chapterDialogueRanges = prepared.dialogueRanges;
        break;
      }
      if (!mounted || generation != _loadGeneration) return;
      if (_chapterCache[chapter.itemId] != null &&
          _chapterCache[chapter.itemId] != text) {
        await _load(startAtEnd: startAtEnd, chapterTurn: chapterTurn);
        return;
      }
      final (ideas, underlines) = _cachedDecorations(chapter);
      _setState(() {
        _applyChapterReplacement(replacement);
        _content = text;
        _chapterContent = content;
        _savedPosition = saved;
        _loading = false;
        _keepChapterEndAnchor = startAtEnd;
        // Reuse the last known decorations when the same chapter version is
        // opened again. This keeps the first layout identical to the final one;
        // refetching below may still update them if the data changed.
        _ideas = ideas;
        _underlines = underlines?.ids ?? const {};
        _rangeUnderlines = underlines?.ranges ?? const [];
        if (ideas.isNotEmpty) ++_ideasRevision;
        if (underlines != null) ++_underlineRevision;
        _selection = null;
        _selectionBarOpen = false;
      });
      if (replacement.error != null) {
        _showMessage('本章替换失败，已显示原文：${replacement.error}');
      }
      unawaited(_loadIdeas(chapter, generation));
      unawaited(_loadUnderlines());
      if (!loaded.fetched && content.needsRefresh()) {
        unawaited(_refreshCachedChapter(chapter));
      }
    } catch (e, stack) {
      if (!mounted || generation != _loadGeneration) return;
      AppLog.w('reader', '加载章节失败', error: e, stack: stack);
      _setState(() {
        _error = userFacingError(e);
        _loading = false;
        _chapterTurnRequest = null;
      });
    }
  }

  Future<_LoadedChapter> _chapterText(
    Chapter chapter, {
    bool readDiskCache = true,
  }) async {
    final id = chapter.itemId;
    final cached = _chapterCache.remove(id);
    if (cached != null) {
      _chapterCache[id] = cached;
      return (text: cached, fetched: false);
    }
    final pending = _chapterRequests[id];
    if (pending != null) return pending;

    final request = _loadChapterText(chapter, readDiskCache: readDiskCache);
    _chapterRequests[id] = request;
    try {
      return await request;
    } finally {
      if (identical(_chapterRequests[id], request)) {
        _chapterRequests.remove(id);
      }
    }
  }

  bool get _usesChapterDiskCache =>
      !widget.localOnly && !ImportedBookStore.isLocalBookId(widget.bookId);

  Future<String?> _readChapterDiskCache(Chapter chapter) async {
    if (!_usesChapterDiskCache) return null;
    try {
      final cached = await _diskCache.read(
        bookId: widget.bookId,
        chapterId: chapter.itemId,
      );
      if (cached != null && cached.trim().isNotEmpty) {
        final parsed = RustReaderBridge.isReady
            ? await RustReaderBridge.parseChapterCache(cached)
            : null;
        final content = parsed ?? ChapterContent.fromCacheText(cached);
        if (!content.withoutLeadingTitle(chapter.title).isEmpty) {
          _rememberParsedContent(chapter.itemId, cached, content);
          return cached;
        }
      }
    } catch (_) {
      // A storage failure must not prevent online reading.
    }
    return null;
  }

  Future<String> _fetchChapter(Chapter chapter) async {
    final content = await _fetchChapterContent(chapter);
    final text = content.toCacheText();
    _rememberParsedContent(chapter.itemId, text, content);
    return text;
  }

  Future<ChapterContent> _fetchChapterContent(Chapter chapter) async {
    final loader = widget.chapterLoader;
    final ChapterContent content;
    if (loader == null) {
      if (ImportedBookStore.isLocalBookId(widget.bookId)) {
        throw const ApiException('此来源的章节未缓存，请从书籍详情重新打开');
      }
      final request = _chapterRequestHandles.start(chapter.itemId);
      try {
        content = await ApiClient.instance.withCancellation(
          request,
          () => ApiClient.instance.chapterContent(chapter.itemId),
        );
      } finally {
        _chapterRequestHandles.finish(chapter.itemId, request);
      }
    } else {
      final text = await loader(chapter);
      content = ChapterContent.isStructuredCache(text)
          ? ChapterContent.fromCacheText(text)
          : ChapterContent.fromPlainText(text, illustrationsChecked: true);
    }
    if (content.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const ApiException('本章暂无可显示正文，可切换下一章或从目录选择其他章节');
    }
    return content;
  }

  Future<void> _refreshCachedChapter(Chapter chapter) async {
    if (widget.localOnly || ImportedBookStore.isLocalBookId(widget.bookId)) {
      return;
    }
    final pending = _chapterRefreshes[chapter.itemId];
    if (pending != null) return pending;
    final request = _upgradeChapter(chapter);
    _chapterRefreshes[chapter.itemId] = request;
    try {
      await request;
    } finally {
      if (identical(_chapterRefreshes[chapter.itemId], request)) {
        _chapterRefreshes.remove(chapter.itemId);
      }
    }
  }

  Future<void> _upgradeChapter(Chapter chapter) async {
    final generation = _loadGeneration;
    final epoch = _cacheEpoch;
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    try {
      final content = await _fetchChapterContent(chapter);
      if (!mounted ||
          revision != (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        return;
      }
      // This request only refreshes an existing cache, even if its memory
      // entry was evicted while fetching. Partial content cannot improve it.
      if (!content.illustrationsChecked) return;
      if (generation != _loadGeneration || epoch != _cacheEpoch) {
        return;
      }
      final text = content.toCacheText();
      final update = _onChapterContentAvailable(chapter, text, content);
      // The callback publishes its raw cache revision synchronously before
      // awaiting conversion. A newer batch may supersede it during that await.
      final publishedRevision = _chapterCacheRevisions[chapter.itemId] ?? 0;
      await update;
      if (mounted &&
          publishedRevision == (_chapterCacheRevisions[chapter.itemId] ?? 0)) {
        _queueCatalog(
          chapter: chapter,
          text: text,
          generation: generation,
          epoch: epoch,
        );
      }
    } catch (_) {
      // Legacy text remains immediately readable, including while offline.
    }
  }

  void _rememberParsedContent(String id, String text, ChapterContent content) {
    _parsedContentCache.remove(id);
    _parsedContentCache[id] = (text: text, content: content);
    while (_parsedContentCache.length > 6) {
      _parsedContentCache.remove(
        _parsedContentCache.keys.firstWhere(
          (k) => k != _chapter.itemId,
          orElse: () => _parsedContentCache.keys.first,
        ),
      );
    }
  }

  void _rememberChapter(String id, String text) {
    _chapterCache.remove(id);
    _chapterCache[id] = text;
    while (_chapterCache.length > 5) {
      final evicted = _chapterCache.keys.firstWhere(
        (id) => id != _chapter.itemId,
      );
      _chapterCache.remove(evicted);
      _parsedContentCache.remove(evicted);
    }
  }

  // Note: 批量补图与预取共享缓存版本，迟到旧结果不能覆盖新图文；见
  // .agents/notes/implemented/bug-fix/2026-09-10-reader-illustrations.md
  Future<void> _onChapterContentAvailable(
    Chapter chapter,
    String text,
    ChapterContent content,
  ) async {
    // A cache hit must not invalidate an in-flight signature refresh.
    if (!mounted || _chapterCache[chapter.itemId] == text) return;
    final cached = _chapterCache[chapter.itemId];
    if (!content.illustrationsChecked && cached != null) {
      final previous = ChapterContent.fromCacheText(cached);
      if (!identical(content, content.preferCompleteCache(previous))) return;
    }
    _preparedLayoutCache.remove(chapter.itemId);
    _chapterCacheRevisions.update(
      chapter.itemId,
      (value) => value + 1,
      ifAbsent: () => 1,
    );
    _rememberChapter(chapter.itemId, text);
    // The same chapter may have been left and reopened while this one
    // deduplicated refresh was pending. Its identity still makes it current.
    if (_loading || chapter.itemId != _chapter.itemId || text == _content) {
      return;
    }
    final generation = ++_replacementGeneration;
    final loadGeneration = _loadGeneration;
    final replacement = await _replaceContent(content, chapter.title);
    if (!mounted ||
        generation != _replacementGeneration ||
        loadGeneration != _loadGeneration ||
        chapter.itemId != _chapter.itemId ||
        _chapterCache[chapter.itemId] != text) {
      return;
    }
    final hasImages = _chapterContent.hasImages;
    final restoring = _needsRestore;
    final offset = hasImages
        ? _chapterLayout?.sourceOffsetForDisplay(_textOffset) ?? _textOffset
        : _chapterLayout?.legacyOffsetForText(_textOffset) ?? _textOffset;
    _chapterDialogueRanges = null;
    _setState(() {
      if (restoring) {
        // A fast refresh may finish before the old cache's first layout.
        // Preserve the history/start-at-end request until it is restored.
        if (!hasImages && _savedPosition?['positionVersion'] == 2) {
          _savedPosition = {...?_savedPosition, 'positionVersion': 1};
        }
      } else {
        _savedPosition = {
          'chapterId': chapter.itemId,
          'positionVersion': hasImages ? 2 : 1,
          'textOffset': offset,
        };
        _requestedStartAtEnd = false;
      }
      _content = text;
      _chapterContent = content;
      _applyChapterReplacement(replacement);
      _selection = null;
      _chapterLayout = null;
      _layoutMode = null;
      _needsRestore = true;
      _progressReady = false;
    });
  }

  int get _cacheEpoch => _automaticWrites.epoch(widget.bookId);

  void _queueCatalog({
    Chapter? chapter,
    String? text,
    int? generation,
    int? epoch,
  }) {
    final load = generation ?? _loadGeneration;
    final token = epoch ?? _cacheEpoch;
    final chapters = widget.chapters;
    final revision = _chapterCacheRevisions[chapter?.itemId];
    bool valid() =>
        mounted &&
        load == _loadGeneration &&
        token == _cacheEpoch &&
        identical(widget.chapters, chapters) &&
        (chapter == null ||
            (_chapterCacheRevisions[chapter.itemId] == revision &&
                _chapterCache[chapter.itemId] == text));

    _automaticWrites.schedule(widget.bookId, token, () async {
      if (!valid()) return;
      if (_savedCatalogEpoch != token) {
        await _diskCache.saveBook(_cachedBook);
        if (!valid()) return;
        _savedCatalogEpoch = token;
      }
      if (chapter != null) {
        await _diskCache.write(
          bookId: widget.bookId,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: text!,
        );
      }
    });
  }

  Future<_LoadedChapter> _loadChapterText(
    Chapter chapter, {
    bool readDiskCache = true,
  }) async {
    final generation = _loadGeneration;
    final epoch = _cacheEpoch;
    final revision = _chapterCacheRevisions[chapter.itemId] ?? 0;
    bool superseded() =>
        revision != (_chapterCacheRevisions[chapter.itemId] ?? 0);
    String? text = readDiskCache ? await _readChapterDiskCache(chapter) : null;
    if (superseded()) return _latestChapterText(chapter);
    final fetched = text == null;
    if (fetched) {
      try {
        text = await _fetchChapter(chapter);
      } catch (_) {
        if (superseded()) return _latestChapterText(chapter);
        rethrow;
      }
      if (superseded()) return _latestChapterText(chapter);
    }
    if (mounted) {
      _rememberChapter(chapter.itemId, text);
      if (_usesChapterDiskCache && (fetched || _savedCatalogEpoch != epoch)) {
        _queueCatalog(
          chapter: fetched ? chapter : null,
          text: text,
          generation: generation,
          epoch: epoch,
        );
      }
    }
    return (text: text, fetched: fetched);
  }

  Future<_LoadedChapter> _latestChapterText(Chapter chapter) async {
    final cached = _chapterCache[chapter.itemId];
    return cached == null
        ? _loadChapterText(chapter)
        : (text: cached, fetched: false);
  }

  (
    ChapterIdeas,
    ({
      String version,
      Map<int, ReaderHighlightStyle> ids,
      List<ReaderRangeUnderline> ranges,
    })?,
  )
  _cachedDecorations(Chapter chapter) {
    final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
    final cachedIdeas = _ideasCache[cacheKey];
    final cachedUnderlines = _underlineCache[cacheKey];
    final ideas = cachedIdeas?.version == chapter.version
        ? cachedIdeas!.ideas
        : ChapterIdeas.empty;
    final underlines = cachedUnderlines?.version == chapter.version
        ? cachedUnderlines
        : null;
    return (ideas, underlines);
  }

  Future<void> _prefetchAround(int index) async {
    if (!mounted || !_routeCurrent || _joined) return;
    if (index < 0 || index >= widget.chapters.length) return;
    final generation = ++_chapterPrefetchGeneration;
    // The next chapter goes first: it is the direction most readers take, and
    // both neighbours still get warmed so going back hits the cache too.
    final nearby = <Chapter>[
      if (index + 1 < widget.chapters.length) widget.chapters[index + 1],
      if (index > 0) widget.chapters[index - 1],
    ];
    for (final chapter in nearby) {
      if (!mounted ||
          !_routeCurrent ||
          generation != _chapterPrefetchGeneration) {
        break;
      }
      // Text, paragraph ideas and saved marks all feed the pre-built layout,
      // so fetch them together and let the builder measure the bubbles once.
      await Future.wait<void>([
        _quietly(_chapterText(chapter).then((_) {})),
        _prefetchChapterIdeas(chapter, generation),
        _prefetchChapterUnderlines(chapter, generation),
      ]);
    }
    if (!mounted ||
        !_routeCurrent ||
        generation != _chapterPrefetchGeneration) {
      return;
    }
    unawaited(_scheduleLayoutPrebuildAround(index, generation));
  }

  Future<void> _quietly(Future<void> future) async {
    try {
      await future;
    } catch (_) {
      // Intentionally ignored.
    }
  }

  /// Fetches paragraph ideas for a neighbour chapter so the sliced pre-build
  /// measures paragraph bubbles in the same pass. Mirrors [_loadIdeas]'s
  /// availability guards; failures stay silent because ideas are decoration.
  Future<void> _prefetchChapterIdeas(Chapter chapter, int generation) async {
    if (_joined || widget.localOnly || widget.chapterCache != null) return;
    try {
      if (!await _commentsAllowedByServer()) return;
      final ideas = await _defaultIdeas(
        chapter.itemId,
      ).timeout(const Duration(seconds: 2));
      if (!mounted || generation != _chapterPrefetchGeneration) return;
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final previous = _ideasCache[cacheKey];
      if (previous?.version == chapter.version &&
          _sameChapterIdeas(previous!.ideas, ideas)) {
        return;
      }
      _ideasCache[cacheKey] = (version: chapter.version, ideas: ideas);
      while (_ideasCache.length > 12) {
        _ideasCache.remove(_ideasCache.keys.first);
      }
    } catch (_) {
      // Decoration only; the on-screen load reports its own result.
    }
  }

  /// Fetches saved underline marks for a neighbour chapter so the pre-build
  /// includes them. Without this the first visit applies them after the
  /// boundary animation, which re-measures the whole chapter.
  Future<void> _prefetchChapterUnderlines(
    Chapter chapter,
    int generation,
  ) async {
    if (_joined) return;
    if (widget.underlineStore == null && !ReaderUnderlineStore.hiveReady) {
      return;
    }
    final store = widget.underlineStore ?? ReaderUnderlineStore.instance;
    try {
      final saved = await store.load(widget.bookId, chapter.itemId);
      final ranges = await store.loadRanges(widget.bookId, chapter.itemId);
      if (!mounted || generation != _chapterPrefetchGeneration) return;
      final ids = {for (final entry in saved.values) entry.id: entry.style};
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final previous = _underlineCache[cacheKey];
      final unchanged =
          previous?.version == chapter.version &&
          mapEquals(previous!.ids, ids) &&
          _sameRangeUnderlines(previous.ranges, ranges);
      if (unchanged) return;
      _underlineCache[cacheKey] = (
        version: chapter.version,
        ids: ids,
        ranges: ranges,
      );
      while (_underlineCache.length > 12) {
        _underlineCache.remove(_underlineCache.keys.first);
      }
    } catch (_) {
      // Marks are decoration; the on-screen load retries when opened.
    }
  }

  bool _isPrebuildNeighbour(String chapterId) {
    if (_joined) return false;
    for (final delta in const [-1, 1]) {
      final i = _index + delta;
      if (i >= 0 &&
          i < widget.chapters.length &&
          widget.chapters[i].itemId == chapterId) {
        return true;
      }
    }
    return false;
  }

  /// Drops sliced pre-build work that no longer belongs to a neighbour of the
  /// chapter now on screen. Work for chapters on either side survives a
  /// chapter switch instead of being discarded and started over.
  void _prunePrebuildForCurrentChapter() {
    if (_joined) {
      _preparedLayoutJob?.builder.dispose();
      _preparedLayoutJob = null;
      _layoutPrebuildQueue.clear();
      return;
    }
    final job = _preparedLayoutJob;
    if (job != null && !_isPrebuildNeighbour(job.chapterId)) {
      job.builder.dispose();
      _preparedLayoutJob = null;
    }
    _layoutPrebuildQueue.removeWhere(
      (chapter) => !_isPrebuildNeighbour(chapter.itemId),
    );
  }

  Future<void> _scheduleLayoutPrebuildAround(int index, int generation) async {
    if (_joined ||
        !mounted ||
        !_routeCurrent ||
        generation != _chapterPrefetchGeneration) {
      return;
    }
    var spec = _chapterLayout?.spec;
    if (spec == null) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          !_routeCurrent ||
          generation != _chapterPrefetchGeneration) {
        return;
      }
      spec = _chapterLayout?.spec;
    }
    if (spec == null) return;
    final bubblesVisible = _preferences.showParagraphBubbles;
    for (final candidate in <int>[index + 1, index - 1]) {
      if (candidate < 0 || candidate >= widget.chapters.length) continue;
      final chapter = widget.chapters[candidate];
      if (!_isPrebuildNeighbour(chapter.itemId)) continue;
      final job = _preparedLayoutJob;
      if (job != null &&
          job.chapterId == chapter.itemId &&
          job.version == chapter.version &&
          job.spec == spec &&
          job.bubblesVisible == bubblesVisible) {
        continue;
      }
      if (_layoutPrebuildQueue.any(
        (queued) => queued.itemId == chapter.itemId,
      )) {
        continue;
      }
      final text = _chapterCache[chapter.itemId];
      if (text != null) {
        final (ideas, marks) = _cachedDecorations(chapter);
        final cached = _findValidPreparedEntry(
          chapterId: chapter.itemId,
          version: chapter.version,
          text: text,
          snapshotRevision: _replacementStore.snapshot.revision,
          spec: spec,
          bubblesVisible: bubblesVisible,
          ideas: ideas,
          underlines: marks?.ids ?? const {},
        );
        if (cached != null &&
            cached.layout != null &&
            cached.replacement != null) {
          continue;
        }
      }
      _layoutPrebuildQueue.add(chapter);
    }
    _schedulePreparedLayoutPump();
  }

  Future<void> _startLayoutPrebuild(Chapter chapter) async {
    if (!mounted || _joined) return;
    final spec = _chapterLayout?.spec;
    if (spec == null) return;
    final bubblesVisible = _preferences.showParagraphBubbles;
    String text;
    try {
      final loaded = await _chapterText(chapter);
      if (!mounted) return;
      text = _chapterCache[chapter.itemId] ?? loaded.text;
    } catch (_) {
      return;
    }
    if (!mounted ||
        _joined ||
        _chapterLayout?.spec != spec ||
        _preferences.showParagraphBubbles != bubblesVisible ||
        !_isPrebuildNeighbour(chapter.itemId)) {
      return;
    }
    final (ideas, marks) = _cachedDecorations(chapter);
    final underlines = marks?.ids ?? const <int, ReaderHighlightStyle>{};
    try {
      await _replacementStore.load();
    } catch (_) {
      return;
    }
    if (!mounted ||
        _joined ||
        _chapterLayout?.spec != spec ||
        !_isPrebuildNeighbour(chapter.itemId)) {
      return;
    }
    final snapshotRevision = _replacementStore.snapshot.revision;
    final cached = _findValidPreparedEntry(
      chapterId: chapter.itemId,
      version: chapter.version,
      text: text,
      snapshotRevision: snapshotRevision,
      spec: spec,
      bubblesVisible: bubblesVisible,
      ideas: ideas,
      underlines: underlines,
    );
    if (cached != null && cached.layout != null && cached.replacement != null) {
      return;
    }
    final ({
      ChapterContent content,
      TextReplacementResult replacement,
      Map<int, List<(int, int)>>? dialogueRanges,
    })
    prepared;
    try {
      prepared = await _prepareChapterData(
        chapter: chapter,
        text: text,
        isCancelled: () =>
            !mounted ||
            _joined ||
            _chapterLayout?.spec != spec ||
            !_isPrebuildNeighbour(chapter.itemId),
      );
    } catch (_) {
      return;
    }
    if (!mounted ||
        _joined ||
        _chapterLayout?.spec != spec ||
        _preferences.showParagraphBubbles != bubblesVisible ||
        _replacementStore.snapshot.revision != snapshotRevision ||
        !_isPrebuildNeighbour(chapter.itemId) ||
        _preparedLayoutJob != null) {
      return;
    }
    final (layoutIdeas, layoutMarks) = _cachedDecorations(chapter);
    final layoutUnderlines =
        layoutMarks?.ids ?? const <int, ReaderHighlightStyle>{};
    final builder = ReaderChapterLayoutBuilder(
      title: chapter.title,
      content: prepared.content,
      spec: spec,
      replacement: prepared.replacement,
      paragraphBubbles: bubblesVisible ? layoutIdeas.bubbleCounts : const {},
      paragraphBubbleVariants: bubblesVisible
          ? layoutIdeas.bubbleVariants
          : const {},
      underlinedParagraphs: layoutUnderlines,
      bubbleBuilder: bubblesVisible
          ? (paraIndex, count, variant) => _buildParagraphBubble(
              paraIndex,
              count,
              variant,
              sourceChapter: chapter,
              sourceIdeas: layoutIdeas,
            )
          : null,
      precomputedDialogueRanges: prepared.dialogueRanges,
    );
    _preparedLayoutJob = _PreparedLayoutJob(
      chapterId: chapter.itemId,
      version: chapter.version,
      spec: spec,
      bubblesVisible: bubblesVisible,
      text: text,
      content: prepared.content,
      replacement: prepared.replacement,
      replacementSignature: _replacementSignature(prepared.replacement),
      ideas: layoutIdeas,
      underlines: layoutUnderlines,
      dialogueRanges: prepared.dialogueRanges,
      builder: builder,
    );
  }

  void _schedulePreparedLayoutPump({bool requestFrame = true}) {
    if (!mounted) return;
    if (_preparedLayoutJob == null && _layoutPrebuildQueue.isEmpty) return;
    if (_prebuildPumpScheduled) {
      if (requestFrame) WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    _prebuildPumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prebuildPumpScheduled = false;
      _pumpPreparedLayout();
    });
    // A post-frame callback only runs when a frame is produced; an idle reader
    // page would otherwise never advance the sliced pre-build.
    if (requestFrame) WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _pumpPreparedLayout() {
    if (!mounted || _joined) {
      _preparedLayoutJob?.builder.dispose();
      _preparedLayoutJob = null;
      _layoutPrebuildQueue.clear();
      return;
    }
    if (_preparedLayoutJob == null && _layoutPrebuildQueue.isEmpty) return;
    final blocking =
        _loading ||
        !_progressReady ||
        _changingChapter ||
        _chapterTurnRequest != null ||
        !_routeCurrent;
    if (blocking) {
      // Loading, a boundary animation or another route is already driving
      // frames; wait without requesting extra ones.
      _schedulePreparedLayoutPump(requestFrame: false);
      return;
    }
    final job = _preparedLayoutJob;
    if (job == null) {
      if (_layoutPrebuildQueue.isEmpty) return;
      if (!_prebuildStarting) {
        _prebuildStarting = true;
        final chapter = _layoutPrebuildQueue.removeAt(0);
        unawaited(
          _startLayoutPrebuild(chapter).whenComplete(() {
            _prebuildStarting = false;
            _schedulePreparedLayoutPump();
          }),
        );
      }
      return;
    }
    if (job.spec != _chapterLayout?.spec ||
        job.bubblesVisible != _preferences.showParagraphBubbles ||
        !_isPrebuildNeighbour(job.chapterId)) {
      job.builder.dispose();
      _preparedLayoutJob = null;
      _schedulePreparedLayoutPump();
      return;
    }
    // A page-turn animation still owns most of the frame budget, but the
    // pre-build may keep advancing in small steps instead of stopping.
    final turning = _pagedKey.currentState?.isTurning ?? false;
    final watch = Stopwatch()..start();
    final budgetMs = turning ? 2 : 5;
    final maxElements = turning ? 2 : 6;
    while (!job.builder.isDone && watch.elapsedMilliseconds < budgetMs) {
      job.builder.step(maxElements: maxElements);
    }
    if (job.builder.isDone) {
      _preparedLayoutJob = null;
      final layout = job.builder.result!;
      job.builder.dispose();
      _rememberPreparedLayout(
        job.chapterId,
        _PreparedChapterEntry(
          chapterId: job.chapterId,
          version: job.version,
          text: job.text,
          content: job.content,
          replacement: job.replacement,
          replacementSignature: job.replacementSignature,
          layout: layout,
          ideas: job.ideas,
          underlines: job.underlines,
          spec: job.spec,
          bubblesVisible: job.bubblesVisible,
          dialogueRanges: job.dialogueRanges,
        ),
      );
      _schedulePreparedLayoutPump();
      return;
    }
    _schedulePreparedLayoutPump();
  }
}
