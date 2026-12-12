part of '../reader_page.dart';

extension _ReaderJoinedContent on _ReaderPageState {
  bool get _joined =>
      !_paged &&
      _preferences.scrollChapterMode == ReaderScrollChapterMode.joined;

  /// Rebuilds the id → index map the joined window uses to remap cached
  /// chapters across a catalog replacement. Bumping the revision is what makes
  /// the window discard in-flight loader/decorate callbacks from the old one.
  void _refreshCatalogIndex() {
    final indexById = <String, int>{};
    for (var i = 0; i < widget.chapters.length; i++) {
      indexById.putIfAbsent(widget.chapters[i].itemId, () => i);
    }
    _catalogIndexById = indexById;
    ++_catalogRevision;
  }

  double _joinedScrollRemainder(ReaderLayoutSpec spec) {
    final previous = _chapterLayout;
    final position = _joinedKey.currentState?.position;
    if (!_joined || previous?.spec != spec || position?.index != _index) {
      return 0;
    }
    return position!.scroll - previous!.scrollForTextOffset(_textOffset);
  }

  void _scheduleJoinedAiRefresh() {
    if (!_joined) return;
    _joinedAiRefreshTimer?.cancel();
    _joinedAiRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final state = _joinedKey.currentState;
      if (state != null) unawaited(state.refreshChapters());
    });
  }

  void _jumpScroll(double offset) {
    if (_joined && _joinedKey.currentState != null) {
      _joinedKey.currentState!.jumpToChapterOffset(_index, offset);
    } else if (_scrollController.hasClients) {
      _scrollController.jumpTo(
        offset.clamp(0, _scrollController.position.maxScrollExtent),
      );
    }
  }

  Future<JoinedReaderChapter> _loadJoinedChapter(
    int index,
    ReaderLayoutSpec spec,
  ) async {
    final chapter = widget.chapters[index];
    final loaded = await _chapterText(chapter);
    final (ideas, marks) = _cachedDecorations(chapter);
    return _joinedLayout(
      chapter,
      spec,
      loaded.text,
      ideas,
      marks?.ids ?? const {},
      marks?.ranges ?? const [],
    );
  }

  Future<JoinedReaderChapter?> _decorateJoined(
    int index,
    JoinedReaderChapter base,
  ) async {
    // The window may have been remapped by a catalog refresh while the load or
    // these decorations were in flight. Resolve the identity, not the index.
    final state = _joinedKey.currentState;
    int? liveIndex() {
      if (index >= 0 &&
          index < widget.chapters.length &&
          widget.chapters[index].itemId == base.chapterId) {
        return index;
      }
      final found = widget.chapters.indexWhere(
        (c) => c.itemId == base.chapterId,
      );
      return found < 0 ? null : found;
    }

    final chapterIndex = liveIndex();
    if (chapterIndex == null) return null;
    final chapter = widget.chapters[chapterIndex];

    bool valid() {
      final i = liveIndex();
      return mounted &&
          _joined &&
          state != null &&
          state.mounted &&
          i != null &&
          identical(widget.chapters[i], chapter) &&
          identical(state.chapterAt(i)?.layout, base.layout);
    }

    final (loadedIdeas, loadedMarks) = await (
      _joinedIdeas(chapter),
      _joinedMarks(chapter),
    ).wait;
    final ideas = loadedIdeas ?? base.ideas;
    final marks =
        loadedMarks ?? (ids: base.underlines, ranges: base.rangeUnderlines);
    if (!valid() ||
        (_sameChapterIdeas(base.ideas, ideas) &&
            setEquals(base.underlines, marks.ids) &&
            _sameRangeUnderlines(base.rangeUnderlines, marks.ranges))) {
      return null;
    }

    final fresh = chapter.itemId == _chapter.itemId
        ? null
        : await _joinedLayout(
            chapter,
            base.layout.spec,
            base.text,
            ideas,
            marks.ids,
            marks.ranges,
          );
    if (!valid()) return null;
    // A neighbor can become the host's current chapter during either await.
    if (chapter.itemId == _chapter.itemId) {
      if (!identical(_chapterLayout, base.layout) ||
          !identical(_underlines, base.underlines) ||
          !identical(_rangeUnderlines, base.rangeUnderlines)) {
        return null;
      }
      _setState(() {
        _ideas = ideas;
        _underlines = marks.ids;
        _rangeUnderlines = marks.ranges;
        ++_ideasRevision;
        ++_underlineRevision;
      });
      return null;
    }
    return fresh;
  }

  Future<JoinedReaderChapter> _joinedLayout(
    Chapter chapter,
    ReaderLayoutSpec spec,
    String text,
    ChapterIdeas ideas,
    Set<int> ids,
    List<ReaderRangeUnderline> ranges,
  ) async {
    if (!mounted) throw StateError('Reader disposed');
    final _PreparedChapterEntry entry;
    try {
      entry = await _prepareChapterWithLayout(
        chapter: chapter,
        text: text,
        spec: spec,
        ideas: ideas,
        underlines: ids,
        bubblesVisible: _preferences.showParagraphBubbles,
        isCurrentChapter: chapter.itemId == _chapter.itemId,
        isCancelled: () => !mounted,
      );
    } on ReaderLayoutCancelledException {
      throw StateError('Reader disposed');
    }
    return JoinedReaderChapter(
      chapter.itemId,
      text,
      entry.content,
      entry.replacement,
      entry.layout!,
      ideas: ideas,
      underlines: ids,
      rangeUnderlines: ranges,
      displayRevision: entry.displayRevision,
      aiView: entry.aiView,
    );
  }

  Future<ChapterIdeas?> _joinedIdeas(Chapter chapter) async {
    if (widget.localOnly || widget.chapterCache != null) {
      return null;
    }
    try {
      return await _defaultIdeas(chapter.itemId);
    } catch (_) {
      return null;
    }
  }

  Future<({Set<int> ids, List<ReaderRangeUnderline> ranges})?> _joinedMarks(
    Chapter chapter,
  ) async {
    if (widget.underlineStore == null && !ReaderUnderlineStore.hiveReady) {
      return null;
    }
    final store = widget.underlineStore ?? ReaderUnderlineStore.instance;
    try {
      final saved = await store.load(widget.bookId, chapter.itemId);
      final ranges = await store.loadRanges(widget.bookId, chapter.itemId);
      return (ids: {for (final mark in saved.values) mark.id}, ranges: ranges);
    } catch (_) {
      return null;
    }
  }

  void _onJoinedPosition(JoinedReaderPosition position) {
    if (!mounted || !_joined || !_progressReady || _changingChapter) return;
    final changed = position.index != _index;
    if (position.index != _index) {
      _settleReadTime();
      _pauseListenFollow();
      _closeSelectionBar(clearSelection: true);
      _clearLocationHighlight();
      _replacementCancellation?.cancel();
      AiReadingController.instance.cancelPrefetch();
      _lastPrefetchBucket = -1;
      _chapterDialogueRanges = null;
      final chapter = position.chapter;
      _setState(() {
        _index = position.index;
        ++_loadGeneration;
        _content = chapter.text;
        _chapterContent = chapter.content;
        _replacement = chapter.replacement;
        _aiView = chapter.aiView;
        _aiRevision = chapter.displayRevision;
        _layoutDisplayRevision = chapter.displayRevision;
        _aiPreviewSourceStart = null;
        _aiPreviewSourceEnd = null;
        _keepChapterEndAnchor = false;
        _chapterLayout = chapter.layout;
        _ideas = chapter.ideas;
        _underlines = chapter.underlines;
        _rangeUnderlines = chapter.rangeUnderlines;
        _layoutIdeasRevision = ++_ideasRevision;
        _layoutUnderlineRevision = ++_underlineRevision;
        _setNarrationRange(null);
      });
      _saveTimer?.cancel();
    }
    _lastPosition = position.scroll;
    _lastMaxScroll = position.chapter.layout.maxScroll;
    if (_settingsPreviewSourceOffset == null) {
      _textOffset = position.chapter.layout.textOffsetAtScroll(position.scroll);
    }
    _syncProgressNotifiers();
    if (changed) unawaited(_persistProgress());
  }

  Widget _buildJoinedContent(
    ReaderChapterLayout layout,
    ReaderSelectionScope scope,
  ) {
    final adjacentScopes = <ReaderChapterLayout, ReaderSelectionScope>{};
    return ReaderJoinedScroll(
      key: _joinedKey,
      controller: _scrollController,
      index: _index,
      chapter: JoinedReaderChapter(
        _chapter.itemId,
        _content,
        _chapterContent,
        _replacement,
        layout,
        ideas: _ideas,
        underlines: _underlines,
        rangeUnderlines: _rangeUnderlines,
        displayRevision: _aiRevision,
        aiView: _currentAiView,
      ),
      chapterCount: widget.chapters.length,
      catalogRevision: _catalogRevision,
      chapterIndexById: _catalogIndexById,
      showParagraphBubbles: _preferences.showParagraphBubbles,
      loader: _loadJoinedChapter,
      decorate: _decorateJoined,
      onChapterComments: (index, chapter) => unawaited(
        _showIdeas(
          focusParaIndex: chapter.ideas.paragraphs.last.paraIndex,
          sourceChapter: widget.chapters[index],
          sourceIdeas: chapter.ideas,
        ),
      ),
      onPosition: _onJoinedPosition,
      onDragStart: () {
        _closeSelectionBar(clearSelection: true);
        _hideControlsOnDrag();
      },
      blockBuilder: (index, chapterLayout, block) {
        final active = index == _index;
        return ReaderBlockContent(
          block: block,
          spec: chapterLayout.spec,
          imageProviderFactory: widget.imageProviderFactory,
          // Adjacent chapters need dialogue marks too, but must not register
          // their paragraph indices in the active chapter's selection map.
          selectionScope: active
              ? scope
              : _preferences.dialogueHighlight
              ? adjacentScopes.putIfAbsent(
                  chapterLayout,
                  () => _marksScopeFor(
                    _effectivePreset,
                    chapterLayout,
                    active: false,
                  ),
                )
              : null,
          selection: active ? _paintedSelection : null,
          rangeUnderlines: active ? _underlinesForBlock(block.index) : const [],
          underlinesPreFiltered: true,
          narrationRange: active ? _narrationRange : null,
          onParagraphLongPress: (block, global) {
            if (!active) {
              final state = _joinedKey.currentState;
              final chapter = state?.chapterAt(index);
              if (state == null || chapter == null) return;
              _onJoinedPosition(
                JoinedReaderPosition(
                  index,
                  chapter,
                  (_scrollController.offset - state.chapterStart(index)).clamp(
                    0,
                    double.infinity,
                  ),
                  state.chapterStart(index),
                ),
              );
              if (_index != index) return;
            }
            unawaited(_onParagraphLongPress(block, global));
          },
          onParagraphLongPressMoveUpdate: active
              ? _onParagraphLongPressMoveUpdate
              : null,
          onParagraphLongPressEnd: active ? _onParagraphLongPressEnd : null,
        );
      },
    );
  }
}
