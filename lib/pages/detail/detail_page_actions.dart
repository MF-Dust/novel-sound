part of '../detail_page.dart';

extension _DetailPageActions on _DetailPageState {
  Future<void> _toggleShelf() async {
    if (!ShelfStore.instance.isReady) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('本地书架暂不可用，请重试')));
      return;
    }
    final detail = _bookDetail;
    // Persist the resolved metadata, without replacing the identity carried
    // by the entry.
    final item = detail == null
        ? widget.item
        : widget.item.copyWith(
            title: detail.title.isNotEmpty ? detail.title : null,
            author: detail.author.name.isNotEmpty ? detail.author.name : null,
            cover: detail.cover.isNotEmpty ? detail.cover : null,
            intro: detail.abstract.isNotEmpty ? detail.abstract : null,
            categories: detail.tags.isNotEmpty
                ? detail.tags
                : detail.category.isNotEmpty
                ? [detail.category]
                : null,
            creationStatus: detail.creationStatus >= 0
                ? detail.creationStatus
                : null,
            wordNumber: detail.wordNumber > 0 ? detail.wordNumber : null,
          );
    final added = await ShelfStore.instance.toggle(item);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已加入书架' : '已移出书架'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Widget _ambientWash(HomePalette palette, {required double height}) {
    if (palette.eink || palette.oled) return const SizedBox.shrink();
    final hue = _ambientHue;
    final washColor = hue == null
        ? palette.ink
        : HSLColor.fromAHSL(
            1,
            hue,
            palette.dark ? 0.38 : 0.42,
            palette.dark ? 0.54 : 0.46,
          ).toColor();
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                washColor.withValues(alpha: hue == null ? 0.08 : 0.10),
                washColor.withValues(alpha: hue == null ? 0.03 : 0.045),
                palette.canvas.withValues(alpha: 0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
  }

  /// Resolves the optional review payload.
  ///
  /// A caller that already injects its own directory loader is offline by
  /// construction (tests, previews), so the page must not reach for the network
  /// behind its back.
  Future<DetailExtras> _loadExtras(String bookId) async {
    if (widget.directoryLoader != null) {
      return const DetailExtras();
    }
    return DetailExtras(
      comments: await ApiClient.instance.bookComments(bookId),
    );
  }

  /// Reply fetching is opt-in for the same reason as [_loadExtras]: a caller
  /// that injected its own loaders is offline, so the review list must not
  /// reach for the network when a row is tapped.
  ReviewReplyLoader? _replyLoader(String bookId) {
    if (widget.directoryLoader != null) {
      return null;
    }
    if (bookId.isEmpty) return null;
    return (commentId) =>
        ApiClient.instance.commentReplies(bookId, commentId, groupId: bookId);
  }

  /// Offset-based review paging, under the same offline rule as
  /// [_replyLoader]: injected-loader callers drive their own data, and the
  /// 「全部书评」 affordance stays hidden for them.
  Future<BookCommentPage> Function(int offset)? _commentsLoader() {
    if (widget.directoryLoader != null) {
      return null;
    }
    if (_contentId.isEmpty) return null;
    return (offset) =>
        ApiClient.instance.bookComments(_contentId, offset: offset);
  }

  Widget _phoneCard(BuildContext context, {required Widget child}) {
    final palette = AppleBooksPalette.of(context);
    final cardColor = palette.eink
        ? Colors.white
        : (palette.dark ? palette.surface : palette.secondarySurface);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : (palette.dark
              ? BorderSide(color: palette.separator, width: 0.5)
              : BorderSide.none);
    return Material(
      color: cardColor,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.cardRadius,
        side: borderSide,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }

  Future<void> _openAuthor(String authorId, String name) async {
    await _push(AuthorPage(authorId: authorId, fallbackName: name));
  }

  /// 发表书评：需要官方登录态，成功后重载书评首屏。
  ///
  /// 注入自有 loader 的调用方（测试、预览）是离线构造的，不给写入口；未登录
  /// 时也不静默失败，而是把用户送到番茄账号页的官方登录窗口——手机号与人机
  /// 验证由用户本人在 WebView 里完成，客户端不代收凭据。
  Future<bool> _submitReview() async {
    if (widget.directoryLoader != null || _contentId.isEmpty) return false;
    final account = FanqieAccountService.instance;
    if (!account.available) {
      _reviewToast('当前平台不支持番茄账号登录');
      return false;
    }
    if (!account.loggedIn) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('发表书评需先登录番茄账号'),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '去登录',
            onPressed: () => unawaited(_push(const FanqieAccountPage())),
          ),
        ),
      );
      return false;
    }
    final draft = await showDetailReviewComposer(context);
    if (draft == null || !mounted) return false;
    final ok = await account.addBookComment(
      _contentId,
      text: draft.text,
      score: draft.score,
    );
    if (!mounted) return false;
    _reviewToast(ok ? '书评已发表' : '发表失败，请确认已登录番茄账号');
    if (ok) await _retryReviews();
    return ok;
  }

  Future<void> _writeReview() => _submitReview();

  void _reviewToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  void _openAllReviews() {
    showDetailReviewsSheet(
      context,
      bookId: _contentId,
      title: _bookDetail?.title ?? widget.item.title,
      initialComments: _comments,
      replyLoader: _replyLoader(_contentId),
      loader: _commentsLoader(),
      likeHandler: widget.directoryLoader != null
          ? null
          : (id, {required liked}) =>
                FanqieAccountService.instance.likeComment(id, liked: liked),
      replyHandlerFor: widget.directoryLoader != null
          ? null
          : (commentId) =>
                (text) => FanqieAccountService.instance.addBookReply(
                  _contentId,
                  commentId,
                  text: text,
                ),
      onWriteReview: widget.directoryLoader != null ? null : _submitReview,
    );
  }

  /// Starts — or, while a batch runs, stops — the whole-book download.
  ///
  /// The range sheet stays with the reader, where picking a batch size still
  /// makes sense; here one tap means the whole book: every remaining chapter in
  /// one batch, pinned so the cache's LRU budget cannot truncate it.
  ///
  /// Note: 详情页「下载」直接下全本、下载的章节不受缓存预算清理 — 见
  /// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
  void _toggleDownload() {
    if (_allChapters.isEmpty) return;
    final running = _download;
    if (running != null && running.value.running) {
      running.cancel();
      return;
    }
    final cache = widget.chapterCache ?? ChapterCacheStore.instance;
    unawaited(
      _startWholeBookDownload(cache).catchError((Object _) {
        if (mounted) _snack('缓存未能开始，请重试');
      }),
    );
  }

  /// Starts the whole-book batch from the first chapter that is not cached yet.
  ///
  /// Check the entire directory, including unread or evicted chapters before
  /// the reading position. [ChapterDownload] reuses cached bodies in the rest
  /// of the batch, so resuming a download does not re-fetch them.
  Future<void> _startWholeBookDownload(ChapterCache cache) async {
    final cached = await cache.cachedChapterIds(_contentId);
    if (!mounted) return;
    var startIndex = -1;
    for (var i = 0; i < _allChapters.length; i++) {
      if (!cached.contains(_allChapters[i].itemId)) {
        startIndex = i;
        break;
      }
    }
    if (startIndex < 0) {
      _snack('已全部缓存');
      return;
    }
    final count = _allChapters.length - startIndex;
    _attachDownload(
      WholeBookDownload.start(
        cache: cache,
        book: CachedBook(
          id: _contentId,
          title: widget.item.title,
          cover: widget.item.cover,
          chapters: _allChapters,
        ),
        // Same illustrated source as the reader, never the legacy plain-text
        // route; see [loadChapterForDownload].
        loader: widget.chapterLoader ?? loadChapterForDownload,
        startIndex: startIndex,
        count: count,
      ),
    );
  }

  /// 底栏「下载」：整本下载与离线缓存收进同一个弹层，手机上不再多摆按钮。
  Future<void> _showDownloadSheet() async {
    final palette = HomePalette.of(context);
    final progress = _downloadProgress;
    final cached = _cachedBook != null;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: homeSheetColor(palette),
      shape: homeSheetShape(palette),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          key: const Key('detail_download_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DetailSheetOption(
                key: const Key('detail_download_all'),
                icon: LucideIcons.download,
                title: '整本下载',
                subtitle: progress != null
                    ? '下载中 ${progress.completed}/${progress.total}'
                    : (_allChapters.isEmpty
                          ? '目录加载中'
                          : '缓存全部 ${_allChapters.length}$_chapterUnit'),
                enabled: _allChapters.isNotEmpty,
                onTap: () {
                  Navigator.pop(sheetContext);
                  _toggleDownload();
                },
              ),
              DetailSheetOption(
                key: const Key('detail_download_cached'),
                icon: LucideIcons.book_open,
                title: '离线缓存',
                subtitle: cached ? '用本地整本缓存直接阅读' : '暂无本地缓存',
                enabled: cached,
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_readCached());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The running batch as the read bar renders it; null while idle.
  ({int completed, int total})? get _downloadProgress {
    final download = _download;
    if (download == null || !download.value.running) return null;
    final state = download.value;
    return (completed: state.completed, total: state.total);
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<Map<String, dynamic>?> _readSavedRecord() async {
    final store = widget.readerStore ?? LibraryStore.instance;
    try {
      final saved = switch (widget.item.kind) {
        'audio' => await AudioHistory(store).load(_contentId),
        _ => await ReaderHistory(store).load(_contentId),
      };
      if (saved?['kind'] != null && saved?['kind'] != widget.item.kind) {
        return null;
      }
      // Legacy text-reading records sometimes encode the chapter ID as a number.
      return saved != null
          ? {
              ...saved,
              if (saved['chapterId'] != null)
                'chapterId': saved['chapterId'].toString(),
            }
          : saved;
    } catch (_) {
      // History is optional. Its absence must not block opening a book.
      return null;
    }
  }

  int? _savedIndex(Map<String, dynamic>? saved) => _isAudio
      ? resumeAudioChapterIndex(saved, _allChapters)
      : resumeEpisodeIndex(saved, _allChapters);

  /// Upstream expands the volume that holds the saved chapter. An unread book
  /// opens its first volume instead, so the catalogue always has visible rows
  /// (the previous fqapp preview did the same with its first three chapters).
  void _expandResumeVolume() {
    final volume = detailArchiveVolumeFor(_volumes, _resumeIndex);
    if (volume != null && volume.title.isNotEmpty) {
      _expandedVolumes.add(volume.key);
      return;
    }
    if (_expandedVolumes.isNotEmpty) return;
    for (final candidate in _volumes) {
      if (candidate.title.isNotEmpty) {
        _expandedVolumes.add(candidate.key);
        return;
      }
    }
  }

  /// `已缓存`, `已缓存 12 / 146`, or `未缓存`; null for non-book media.
  String? _cacheLabel(Iterable<int> indexes) {
    if (!_isBook) return null;
    final list = indexes.toList(growable: false);
    if (list.isEmpty) return null;
    final count = list
        .where(
          (index) => _cachedChapterIds.contains(_allChapters[index].itemId),
        )
        .length;
    if (count == 0) return '未缓存';
    return count == list.length ? '已缓存' : '已缓存 $count / ${list.length}';
  }

  /// 「点击书籍直接进入阅读」：详情页加载出目录后，直接按上次进度进
  /// 阅读器。目录为空（加载失败/无章节）时不触发，用户留在详情页看错误
  /// 与重试；`_autoOpened` 保证同一详情页实例只自动进一次。
  Future<void> _maybeAutoOpenReader() async {
    if (!widget.autoOpenReader ||
        _autoOpened ||
        !_isBook ||
        _allChapters.isEmpty) {
      return;
    }
    _autoOpened = true;
    await _openLastPosition(replace: true);
  }

  Future<void> _push(Widget page, {bool replace = false}) async {
    if (replace) {
      // 直接进入阅读：顶掉详情页，阅读器返回时回到点书的页面，而不是详情页。
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(builder: (_) => page),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => page),
      );
    }
    if (mounted) unawaited(_refreshResume());
  }

  /// 本地整本缓存：目录请求失败时用它兜底，让已下载的书仍能离线阅读。
  Future<CachedBook?> _cachedCatalogue() async {
    try {
      return await (widget.chapterCache ?? ChapterCacheStore.instance)
          .cachedBook(_contentId);
    } catch (_) {
      return null;
    }
  }
}
