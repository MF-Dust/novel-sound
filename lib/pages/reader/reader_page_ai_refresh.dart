part of '../reader_page.dart';

extension _ReaderPageAiRefresh on _ReaderPageState {
  void _maybeAutoRequestAi(
    ChapterContent content,
    String title,
    AiChapterView view,
  ) {
    if (view.composition.formal != null) return;
    if (!view.aiEnabled || !view.consent) return;
    if (view.mode != AiDisplayMode.aiOptimized) return;
    final key =
        '${widget.bookId}|${_chapter.itemId}|${view.snapshot.canonicalHash}';
    if (_aiAutoRequestedKey == key) return;
    _aiAutoRequestedKey = key;
    unawaited(_requestAi(content, title, showBudgetPrompt: false));
  }

  Future<AiTaskResult?> _requestAi(
    ChapterContent content,
    String title, {
    bool forceRefresh = false,
    bool showBudgetPrompt = true,
    bool notifyErrors = true,
  }) async {
    final controller = AiReadingController.instance;
    final result = await controller.requestChapter(
      bookId: widget.bookId,
      chapterId: _chapter.itemId,
      chapterTitle: title,
      content: content,
      chapterVersion: _chapter.version,
      forceRefresh: forceRefresh,
    );
    if (!mounted) return null;
    if (result?.needsBudgetConfirmation == true) {
      if (!showBudgetPrompt) {
        _showMessage('预算已达上限，打开 AI 校对面板可确认本次请求');
        return result;
      }
      final confirmed = await showAiBudgetDialog(
        context,
        result?.budgetMessage ?? '本次请求将超出预算',
      );
      if (!mounted || !confirmed) return null;
      return controller.requestChapter(
        bookId: widget.bookId,
        chapterId: _chapter.itemId,
        chapterTitle: title,
        content: content,
        chapterVersion: _chapter.version,
        forceRefresh: forceRefresh,
        confirmedOverBudget: true,
      );
    }
    if (notifyErrors && result != null && !result.ok && result.error != null) {
      _showMessage(result.error!);
    }
    return result;
  }

  void _openAiEditDetails(AiEditSpan span) {
    final snapshot = _currentAiView?.snapshot;
    if (snapshot == null) return;
    unawaited(
      showAiEditDetailSheet(
        context,
        bookId: widget.bookId,
        chapterId: _chapter.itemId,
        snapshot: snapshot,
        span: span,
        preset: _effectivePreset,
        onChanged: () {
          _aiRevision = -1;
          unawaited(_onAiChanged());
        },
      ),
    );
  }

  Future<void> _showAiPanel() async {
    final view = _currentAiView;
    if (view == null) {
      _showMessage('本章还在加载，稍后再打开 AI 校对');
      return;
    }
    await showAiReaderSheet(
      context,
      controller: AiReadingController.instance,
      view: view,
      preset: _effectivePreset,
      bookId: widget.bookId,
      bookTitle: widget.title,
      chapterId: _chapter.itemId,
      chapterTitle: _chapter.title,
      temporaryOriginal: _aiTemporaryOriginal,
      onPreviewBlocked: (blocked) {
        Navigator.pop(context);
        _setState(() {
          _aiPreviewSourceStart = blocked.span.sourceStart;
          _aiPreviewSourceEnd = blocked.span.sourceEnd;
          _aiRevision = -1;
        });
        unawaited(_onAiChanged());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(days: 1),
            content: const Text('正在临时预览被拦截的 AI 修改'),
            action: SnackBarAction(
              label: '退出预览',
              onPressed: () {
                _aiPreviewSourceStart = null;
                _aiPreviewSourceEnd = null;
                _aiRevision = -1;
                unawaited(_onAiChanged());
              },
            ),
          ),
        );
      },
      onRefresh: (forceRefresh) => _requestAi(
        _chapterContent,
        _chapter.title,
        forceRefresh: forceRefresh,
        notifyErrors: false,
      ),
      onModeChanged: (mode) async {
        _aiTemporaryOriginal = false;
        await AiReadingController.instance.setBookDisplayMode(
          widget.bookId,
          mode,
        );
        _aiRevision = -1;
        await _onAiChanged();
      },
      onTemporaryOriginalChanged: (value) async {
        _aiTemporaryOriginal = value;
        _aiRevision = -1;
        await _onAiChanged();
      },
      onOpenEdit: _openAiEditDetails,
    );
  }

  Future<void> _onAiChanged() async {
    if (_aiChangeRunning) {
      _aiChangeQueued = true;
      return;
    }
    _aiChangeRunning = true;
    try {
      do {
        _aiChangeQueued = false;
        await _runAiChangedOnce();
      } while (_aiChangeQueued && mounted);
    } finally {
      _aiChangeRunning = false;
    }
  }

  void _scheduleAiRetry(Duration delay) {
    _aiDeferTimer?.cancel();
    _aiDeferTimer = Timer(delay, () {
      if (mounted) unawaited(_onAiChanged());
    });
  }

  int _aiAnchorOffset() {
    final fromLayout = _chapterLayout?.sourceOffsetForDisplay(
      _textOffset,
      bias: TextBoundaryBias.start,
    );
    if (fromLayout != null) return fromLayout;
    final saved = _savedPosition?['textOffset'];
    if (saved is int) return saved;
    return _textOffset;
  }

  Future<void> _runAiChangedOnce() async {
    if (!mounted || _loading || _error != null) return;
    final controller = AiReadingController.instance;
    final liveStatus = controller.statusFor(widget.bookId, _chapter.itemId);
    final view = _currentAiView;
    final needsStatusRefresh =
        (liveStatus.running && view?.status != '校对中') ||
        (liveStatus.error != null && view?.lastError != liveStatus.error);
    final known = controller.knownDisplayRevision(
      widget.bookId,
      _chapter.itemId,
      view?.snapshot.canonicalHash,
    );
    if (!needsStatusRefresh && known != null && known == _aiRevision) {
      // No composition change for this chapter. A prefetch status for another
      // chapter still gets the joined-window refresh below.
      _scheduleJoinedAiRefresh();
      return;
    }
    final previousRevision = _aiRevision;
    if (_selection != null || _narrationRange != null) {
      _aiRefreshTimer?.cancel();
      _aiRefreshTimer = Timer(const Duration(milliseconds: 500), () {
        if (mounted) unawaited(_onAiChanged());
      });
      return;
    }
    // Do not replace the page under a PageView animation. The turn callback
    // commits the new page first; only then is it safe to read its anchor.
    if (_paged && (_pagedKey.currentState?.isTurning ?? false)) {
      _scheduleAiRetry(const Duration(milliseconds: 260));
      return;
    }
    // System TTS keeps an audio queue built from the old display text. Applying
    // a new layout mid-sentence would make the wash point at shifted text.
    // Hold the visual update until playback stops or pauses.
    final listening = ListeningSession.instance;
    if (listening.matchesBook(widget.bookId) &&
        listening.matchesChapter(_chapter.itemId)) {
      if (listening.playing) {
        _aiDeferredForListening = true;
        _scheduleAiRetry(const Duration(milliseconds: 600));
        return;
      }
      // Paused TTS still owns an audio queue built from the old text. Stop it
      // before replacing the page; resuming would otherwise read stale text.
      await AudioPlaybackScope.stopSystemTtsForBook(context, widget.bookId);
      if (!mounted) return;
    }
    final beforeAnchor = _aiAnchorOffset();
    final result = await _replaceContent(_chapterContent, _chapter.title);
    if (!mounted || _loading || _error != null) return;
    // A chapter switch may have landed while composing.
    if (result.source != _chapterContent) return;
    // Composition exposes a content-derived display revision. Prefetch status,
    // stream progress, or another chapter's bookkeeping must not clear the
    // reader layout: only a different final display does.
    if (_aiRevision == previousRevision && previousRevision != -1) {
      _aiDeferredForListening = false;
      _scheduleJoinedAiRefresh();
      return;
    }
    // The user may have turned a page while composing. Anchor on the page
    // currently on screen, not the page that was current when composition
    // started. When the previous pass already tore down the layout, fall back
    // to the saved source offset so a queued AI revision cannot reset to 0.
    final anchor = _chapterLayout == null
        ? (_savedPosition?['textOffset'] as int?) ?? beforeAnchor
        : _aiAnchorOffset();
    _preparedLayoutCache.remove(_chapter.itemId);
    _chapterDialogueRanges = null;
    _setState(() {
      _replacement = result;
      _chapterLayout = null;
      _layoutDisplayRevision = _aiRevision;
      _savedPosition = <String, dynamic>{
        'chapterId': _chapter.itemId,
        'positionVersion': 2,
        'textOffset': anchor.clamp(0, result.source.legacyText.length),
      };
      _needsRestore = true;
      _textOffset = anchor;
      _progressReady = false;
      // The old narration range points into the pre-AI text. Keep the wash
      // off until the next listening tick remaps it.
      _setNarrationRange(null);
    });
    if (result.error != null) {
      _showMessage('本章替换失败，已显示原文：${result.error}');
    }
    _aiDeferredForListening = false;
    _scheduleJoinedAiRefresh();
  }
}
