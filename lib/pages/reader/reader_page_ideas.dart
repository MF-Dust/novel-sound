part of '../reader_page.dart';

/// 每本书上次成功拿到段评回复的命名空间组合下标，后续点击展开直接命中，
/// 避免每次都发试探请求。
final Map<String, int> _replyComboByBook = {};

/// 同一阅读页内按段落缓存段评首屏，重新打开面板时直接复用，翻页仍走网络。
final Expando<Map<String, BookCommentPage>> _readerParagraphPages =
    Expando<Map<String, BookCommentPage>>('readerParagraphPages');

/// Paragraph ideas (段评) loading and the ideas sheet.
extension _ReaderPageIdeas on _ReaderPageState {
  /// Upstream per-book comment switch (`comment/user_config/get`).
  ///
  /// The official client hides the 段评 entry when `show` is false; core
  /// exposes the same call as `/api/v1/comments/config`. Cached once per book
  /// so chapter turns do not re-ask; failures fall back to visible.
  Future<bool> _commentsAllowedByServer() async {
    final bookId = widget.bookId;
    if (_commentConfigBookId == bookId) return _commentConfigShow;
    final config = await ApiClient.instance.commentUserConfig(bookId);
    if (!mounted) return config.show;
    _commentConfigBookId = bookId;
    _commentConfigShow = config.show;
    return config.show;
  }

  /// Loads the chapter's paragraph ideas. Decoration only: a failure leaves the
  /// reader fully usable with the段评 action hidden.
  Future<void> _loadIdeas(Chapter chapter, int generation) async {
    if (widget.localOnly) return;
    if (widget.chapterCache != null) {
      // An injected cache means the caller drives its own data; do not reach
      // for the network behind its back.
      return;
    }
    if (!await _commentsAllowedByServer()) return;
    if (!mounted || generation != _loadGeneration) return;
    try {
      final ideas = await _defaultIdeas(chapter.itemId);
      if (!mounted || generation != _loadGeneration) return;
      if (chapter.itemId != widget.chapters[_index].itemId) return;
      final cacheKey = '${widget.bookId}\u0000${chapter.itemId}';
      final previous = _ideasCache[cacheKey];
      final unchanged =
          previous?.version == chapter.version &&
          _sameChapterIdeas(previous!.ideas, ideas);
      if (unchanged) return;
      _ideasCache[cacheKey] = (version: chapter.version, ideas: ideas);
      while (_ideasCache.length > 12) {
        _ideasCache.remove(_ideasCache.keys.first);
      }
      if (_chapterTurnRequest != null) {
        // A boundary animation is mid-flight. Re-measuring the layout now
        // would swallow it; the result is applied when the turn completes.
        _pendingTurnIdeas = ideas;
        return;
      }
      _setState(() {
        _ideas = ideas;
        ++_ideasRevision;
      });
      // Note: Old image-aware caches can still lack paragraph ids. Refresh
      // only when ideas need them; never fabricate ids from display order.
      // .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
      if (!_chapterContent.paragraphIdsChecked &&
          ideas.paragraphs.any((paragraph) => paragraph.showsBubble)) {
        unawaited(_refreshCachedChapter(chapter));
      }
    } catch (_) {
      // Keep the section hidden rather than surfacing a failure. Catches Error
      // as well as Exception: ideas are decoration, not a page-level failure.
    }
  }

  /// The in-text paragraph-comment bubble, built during layout so it can be
  /// measured as a placeholder at the end of the paragraph.
  ///
  /// Note: 气泡的门槛与几何规格取自官方客户端 — 见
  /// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
  Widget _buildParagraphBubble(
    int paraIndex,
    int count,
    ParagraphBubbleVariant variant, {
    Chapter? sourceChapter,
    ChapterIdeas? sourceIdeas,
  }) => ReaderParagraphBubble(
    count: count,
    metrics: ReaderBubbleMetrics.forFontSize(
      MediaQuery.textScalerOf(context).scale(_preferences.fontSize),
      variant: variant,
    ),
    preset: _effectivePreset,
    onTap: () => unawaited(
      _showIdeas(
        focusParaIndex: paraIndex,
        sourceChapter: sourceChapter,
        sourceIdeas: sourceIdeas,
      ),
    ),
  );

  Future<void> _showIdeas({
    int? focusParaIndex,
    Chapter? sourceChapter,
    ChapterIdeas? sourceIdeas,
  }) async {
    final ideaSnapshot = sourceIdeas ?? _ideas;
    if (ideaSnapshot.isEmpty) return;
    _setControlsVisible(false);
    final chapter = sourceChapter ?? widget.chapters[_index];
    final ideaVersion = chapter.version.isEmpty
        ? ideaSnapshot.itemVersion
        : chapter.version;
    final paragraphPages = _readerParagraphPages[this] ??=
        <String, BookCommentPage>{};
    var bypassCacheOnce = false;
    // Keep immersive on while the sheet is open (#57): the sheet pushes a
    // route, which would otherwise release the system bars. The flag is
    // read by [_syncSystemBars] when the route change lands.
    _ideasSheetOpen = true;
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: false,
        backgroundColor: _effectivePreset.hasDarkBackground
            ? _effectivePreset.panelColor
            : Colors.white,
        // E-ink (#57): a dimmed scrim forces a full-screen gray wash and
        // ghosts on e-ink. Transparent keeps the page readable behind the
        // sheet; tapping outside still dismisses it.
        barrierColor: Colors.black.withValues(alpha: 0.4),
        constraints: AppleBooksLayout.isMacOS(context)
            ? const BoxConstraints(
                maxWidth: AppleBooksLayout.compactSheetMaxWidth,
              )
            : null,
        shape: AppleBooksShape.topSuperellipse(
          AppleBooksLayout.isMacOS(context)
              ? AppleBooksShape.macosSheetRadius
              : AppleBooksShape.sheetRadius,
        ),
        clipBehavior: Clip.antiAlias,
        builder: (context) => FractionallySizedBox(
          // Match the supplied official screenshot, keeping the paragraph visible
          // above the comments. Note: 2026-09-11-reader-paragraph-bubble.md.
          heightFactor: 0.69,
          child: ReaderIdeasSheet(
            ideas: ideaSnapshot,
            preset: _effectivePreset,
            // Each bubble opens only that paragraph's comments.
            initialParaIndex: focusParaIndex,
            loadComments: (paragraph, cursor) async {
              final firstPage = cursor == null || cursor.isEmpty;
              final key =
                  '${widget.bookId}\u0000${chapter.itemId}\u0000$ideaVersion'
                  '\u0000${paragraph.paraIndex}';
              if (firstPage && !bypassCacheOnce) {
                final cached = paragraphPages[key];
                if (cached != null) return cached;
              }
              if (firstPage) bypassCacheOnce = false;
              final page = await _defaultComments(
                chapter,
                paragraph,
                ideaSnapshot.itemVersion,
                cursor,
              );
              // 空页不缓存：上游抖动不能伪装成「这段没有评论」。
              if (firstPage && page.comments.isNotEmpty) {
                paragraphPages[key] = page;
                while (paragraphPages.length > 48) {
                  paragraphPages.remove(paragraphPages.keys.first);
                }
              }
              return page;
            },
            // 回复按需展开（issue #95）。与段评正文同一套「注入即离线」
            // 约定：调用方自己提供数据时不接网络，也就不给可点的回复入口。
            replyLoader: _ideasReplyLoader(
              chapter,
              paraIndex: focusParaIndex,
              ideaVersion: ideaSnapshot.itemVersion,
            ),
            // 登录态互动：未注入缓存（在线）时才接；离线调用方保持只读。
            likeHandler: widget.chapterCache != null
                ? null
                : (id, {required liked}) => FanqieAccountService.instance
                      .likeComment(id, liked: liked),
            paragraphReplyHandler: widget.chapterCache != null
                ? null
                : (text, commentId) =>
                      FanqieAccountService.instance.addParagraphReply(
                        bookId: widget.bookId,
                        itemId: chapter.itemId,
                        itemVersion: chapter.version.isNotEmpty
                            ? chapter.version
                            : ideaSnapshot.itemVersion,
                        paraIndex: focusParaIndex ?? 0,
                        commentId: commentId,
                        text: text,
                      ),
            publishHandler: widget.chapterCache != null
                ? null
                : (text) async {
                    final ok = await FanqieAccountService.instance
                        .addParagraphComment(
                          bookId: widget.bookId,
                          itemId: chapter.itemId,
                          itemVersion: ideaVersion,
                          paraIndex: focusParaIndex ?? 0,
                          text: text,
                        );
                    if (ok) bypassCacheOnce = true;
                    return ok;
                  },
          ),
        ),
      );
    } finally {
      // The sheet is gone. Release the immersive hold here only if this
      // route is already current again; otherwise didChangeDependencies
      // releases it once the route regains current status (#57). The
      // sheet route stays present until its close animation ends, so an
      // unconditional release here would sync "not immersive" before
      // that notification lands and flash the status bar for a frame.
      // Guard mounted: if the reader was disposed while the sheet was
      // open, dispose already closed the device session and no stale
      // call may follow it.
      if (mounted && _routeCurrent) {
        _ideasSheetOpen = false;
        _syncSystemBars();
      }
    }
  }

  /// Default idea fetch and comment resolution.
  Future<ChapterIdeas> _defaultIdeas(String itemId) =>
      ApiClient.instance.chapterIdeas(itemId);

  /// Loads one paragraph's comments.
  ///
  /// Note: the upstream wants `server_channel=38` here, not the 43 the official
  /// presenter assigns, and it needs the chapter version — see
  /// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
  Future<BookCommentPage> _defaultComments(
    Chapter chapter,
    ParagraphIdeas paragraph,
    String ideaVersion,
    String? cursor,
  ) {
    return ApiClient.instance.paragraphComments(
      widget.bookId,
      chapter.itemId,
      itemVersion: chapter.version.isNotEmpty ? chapter.version : ideaVersion,
      paraIndex: paragraph.paraIndex,
      cursor: cursor,
    );
  }

  /// Loads one comment's replies for the paragraph sheet.
  ///
  /// Null when the caller injected a chapter cache (offline caller), which
  /// keeps the reply counter a plain read-only number for them.
  Future<CommentReplyPage> Function(String commentId)? _ideasReplyLoader(
    Chapter chapter, {
    int? paraIndex,
    String ideaVersion = '',
  }) {
    if (widget.chapterCache != null) {
      return null;
    }
    if (widget.bookId.isEmpty) return null;
    final book = widget.bookId;
    final itemId = chapter.itemId;
    final version = chapter.version.isNotEmpty ? chapter.version : ideaVersion;
    return (commentId) async {
      // 上游按 `(comment_source, comment_type, group_type[, server_channel])`
      // 四元组切分评论数据空间：段评列表 (2, 1, 15, 38)、书评列表 (1, 2, 1, 7)，
      // 回复接口沿用同一套标识。段评回复是 (503, 1, 1, 38) + itemId 组；
      // 个别书籍落在书评命名空间 (501, 2, 1) + bookId 组，作为回退。
      final attempts = <Future<CommentReplyPage> Function(Duration timeout)>[
        if (itemId.isNotEmpty)
          (timeout) => ApiClient.instance.commentReplies(
            book,
            commentId,
            groupId: itemId,
            commentSource: 503,
            commentType: 1,
            groupType: 1,
            serverChannel: 38,
            itemId: itemId,
            paraIndex: paraIndex,
            itemVersion: version,
            timeout: timeout,
          ),
        (timeout) => ApiClient.instance.commentReplies(
          book,
          commentId,
          groupId: book,
          commentSource: 501,
          commentType: 2,
          groupType: 1,
          timeout: timeout,
        ),
      ];
      final preferred = _replyComboByBook[book];
      final order = <int>[
        if (preferred != null && preferred < attempts.length) preferred,
        for (var i = 0; i < attempts.length; i++)
          if (i != preferred) i,
      ];
      CommentReplyPage? best;
      Object? lastError;
      StackTrace? lastStack;
      var anySucceeded = false;
      // 串行探测共享一个总超时预算：避免多条路线各等一轮超时。
      final totalTimeout = ApiClient.instance.requestTimeout;
      final deadline = DateTime.now().add(totalTimeout);
      for (final i in order) {
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          lastError ??= TimeoutException('回复查询超时', totalTimeout);
          lastStack ??= StackTrace.current;
          break;
        }
        try {
          final page = await attempts[i](remaining);
          anySucceeded = true;
          if (page.replies.isNotEmpty) {
            _replyComboByBook[book] = i;
            return page;
          }
          if (best == null || page.replies.length > best.replies.length) {
            best = page;
          }
        } catch (error, stack) {
          lastError = error;
          lastStack = stack;
        }
      }
      if (!anySucceeded && lastError != null) {
        Error.throwWithStackTrace(lastError, lastStack!);
      }
      return best ?? CommentReplyPage.empty;
    };
  }
}

/// Full data comparison, not just bubble counts. The same number of comments
/// can move to a different paragraph (or change ids/content) while the bubble
/// decoration stays identical; that still has to refresh the sheet data.
bool _sameChapterIdeas(ChapterIdeas a, ChapterIdeas b) {
  if (identical(a, b)) return true;
  if (a.itemVersion != b.itemVersion ||
      a.paragraphs.length != b.paragraphs.length) {
    return false;
  }
  for (var i = 0; i < a.paragraphs.length; i++) {
    final left = a.paragraphs[i];
    final right = b.paragraphs[i];
    if (left.paraIndex != right.paraIndex ||
        left.count != right.count ||
        left.userCount != right.userCount ||
        left.isAuthor != right.isAuthor ||
        !listEquals(left.commentIds, right.commentIds) ||
        !mapEquals(left.channelCounts, right.channelCounts)) {
      return false;
    }
  }
  return true;
}
