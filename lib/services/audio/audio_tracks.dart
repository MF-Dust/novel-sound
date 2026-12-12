part of '../../pages/audio_page.dart';

extension _AudioTracks on _AudioPlaybackController {
  void _discardNextAudio() {
    final next = _nextAudio;
    _nextAudio = null;
    if (next != null) unawaited(next.dispose());
  }

  void _setAutoAdvance(bool enabled) {
    _update(() => _autoAdvance = enabled);
    if (enabled) {
      _syncListenClock();
    } else {
      _discardNextAudio();
    }
    _publishMoreState();
    unawaited(_persistProgress());
  }

  void _prefetchNextAudioChapter() {
    if ((isIOSPlatform && !_appActive) ||
        request.sourceLoader != null ||
        !_autoAdvance ||
        _position.value < const Duration(seconds: 1) ||
        _sleepAtChapterEnd ||
        _index + 1 >= _chapters.length ||
        _nextAudio != null) {
      return;
    }
    final itemId = _chapters[_index + 1].itemId;
    final toneId = _automaticTone ? '0' : _requestedToneId;
    final next = _NextAudioChapter(itemId, toneId);
    _nextAudio = next;
    next.ready = _prepareNextAudio(next);
  }

  Future<AudioSource?> _prepareNextAudio(_NextAudioChapter next) async {
    try {
      final source = await _loadSourceWithRetry(next.itemId, next.toneId);
      if (next.cancelled) return null;
      _AudioPlaybackController._validateAudioSource(source, next.itemId);
      // iOS 在后台新建 media_kit Player 会卡在音频输出初始化；预取可能在
      // 前台发起、等待音源时退到后台，所以建播放器前还要再确认一次。
      if (isIOSPlatform && !_appActive) {
        if (identical(_nextAudio, next)) {
          _nextAudio = null;
          await next.dispose();
        }
        return null;
      }
      final player = next.player =
          request.playerFactory?.call() ?? NativePlayer(audioOnly: true);
      await player.create(source.url, source.keyHex);
      if (player.lastError != null || next.cancelled) {
        await next.dispose();
        return null;
      }
      return source;
    } catch (_) {
      await next.dispose();
      return null;
    }
  }

  /// Resolves the listening-page decorations. See [AudioExtras].
  Future<AudioExtras> _loadExtras(ValueChanged<AudioToneSet>? onTones) {
    final loader = request.extrasLoader;
    if (loader != null) return loader(_bookId);
    if (request.sourceLoader != null ||
        request.voicesLoader != null ||
        request.playerFactory != null) {
      return Future.value(const AudioExtras());
    }
    return _defaultAudioExtras(_bookId, onTones: onTones);
  }

  /// Resolves 边听边读 subtitles. A book without generated speech text answers
  /// with an empty track; transient API failures still propagate to the retry
  /// owner here.
  Future<SubtitleTrack> _loadSubtitles(
    String itemId,
    String toneId, {
    Future<void>? cancel,
  }) {
    final loader = request.subtitleLoader;
    if (loader != null) return loader(itemId, toneId);
    if (request.sourceLoader != null || request.playerFactory != null) {
      return Future.value(SubtitleTrack.empty);
    }
    return ApiClient.instance.chapterTimeline(
      itemId,
      toneId: toneId,
      cancel: cancel,
      timeout: _AudioPlaybackController._trackRequestTimeout,
    );
  }

  /// Resolves the 听书 → 正文 mapping that drives listen-along highlighting.
  ///
  /// Same shape as [_loadSubtitles]: empty means the book has no generated
  /// timeline for this tone, while transient failures propagate.
  Future<AudioTimeTrack> _loadTimePoints(
    String itemId,
    String toneId, {
    Future<void>? cancel,
  }) {
    final loader = request.timePointLoader;
    if (loader != null) return loader(itemId, toneId);
    if (request.sourceLoader != null || request.playerFactory != null) {
      return Future.value(AudioTimeTrack.empty);
    }
    return ApiClient.instance.chapterTimePoints(
      _bookId,
      itemId,
      toneId: toneId,
      // 真人时间点先取 2；明确不支持或缺原著映射由 ApiClient 回落到 3，
      // 瞬态失败交给本控制器有限重试。
      reqType: _mode == 'narrator' ? 2 : 3,
      cancel: cancel,
      timeout: _AudioPlaybackController._trackRequestTimeout,
    );
  }

  bool _current(int generation, [NativePlayer? player]) =>
      !_closed &&
      generation == _generation &&
      (player == null || identical(player, _player));

  void _cancelTrackRequests() {
    final cancellation = _trackCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
  }

  bool _isTransientTrackFailure(Object error) =>
      error is TimeoutException ||
      error is FormatException ||
      isTransientNetworkFailure(error);

  Future<void> _waitForTrackRetry(Future<void> cancel, int failedAttempt) =>
      Future.any<void>([
        Future<void>.delayed(
          _AudioPlaybackController._trackRetryDelay * (failedAttempt + 1),
        ),
        cancel,
      ]);

  bool get _ready =>
      !_closed && !_loading && _error == null && (_player?.isCreated ?? false);
}
