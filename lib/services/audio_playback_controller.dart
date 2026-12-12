part of '../pages/audio_page.dart';

// Note: 会话持有播放器，页面只订阅；见
// .agents/notes/implemented/architecture/2026-10-15-persistent-audio-session.md.
class _AudioPlaybackController extends ChangeNotifier
    with WidgetsBindingObserver {
  _AudioPlaybackController(this.request);
  final AudioPage request;
  bool _closed = false;
  Future<void>? _closing;
  VoidCallback? onStop;

  void _update(VoidCallback action) {
    if (_closed) return;
    action();
    notifyListeners();
  }

  /// 听书语速范围。滑条按 0.1 一档。
  ///
  /// 上限之所以能到 3.0：变速走的是 native/audio_tempo 里移植的 YAE atempo，
  /// 其接受范围是 0.5–100（`sp_atempo.c` 的 YAE_ATEMPO_MIN/MAX），不是 ffmpeg
  /// 原版那种单级 0.5–2。
  static const minRate = 0.5;
  static const maxRate = 3.0;

  /// 偏好里存的、路由里传的倍速是否可用。
  ///
  /// 以前是拿一张固定档位表 `contains` 比对；滑条改成 0.1 步进后，1.1 / 1.6
  /// 这种值不在表里，会被判为非法而回落到 1.0 —— 所以改成范围判断。
  static bool isSupportedRate(double rate) =>
      rate.isFinite && rate >= minRate && rate <= maxRate;

  static const _defaultVoice = AudioVoice(id: '0', label: '默认音色');

  late String _bookId;
  late String _title;
  late String _cover;
  late List<Chapter> _chapters;
  late int _index;
  late final AudioHistory _history;
  int _settingsGeneration = 0;
  Future<void> _settingsReady = Future<void>.value();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _listenTime = Stopwatch();
  Future<void> _releases = Future<void>.value();
  NativePlayer? _player;
  int? _activeIndex;
  bool _hasPlayed = false;
  int _generation = 0;
  int _seekGeneration = 0;
  Completer<void>? _trackCancellation;
  static const _trackRetryAttempts = 3;
  static const _trackRetryDelay = Duration(milliseconds: 200);
  static const _trackRequestTimeout = Duration(seconds: 8);
  static const _trackRecoveryDelay = Duration(seconds: 30);
  Timer? _trackRecoveryTimer;
  Completer<void>? _trackRecoveryCancellation;
  bool _subtitlesRecoveryPending = false;
  bool _timeTrackRecoveryPending = false;
  Timer? _saveTimer;
  // 小米公平运行内存 KILL 广播的刷盘注销函数，见 reader_page.dart。
  VoidCallback? _unregisterFairMemoryFlush;
  bool _appActive = true;
  int? _visibilityResumeGeneration;
  Future<void> _visibilityPause = Future<void>.value();
  bool _loading = true;
  bool _wantPlay = true;
  bool _completed = false;
  bool _autoAdvance = true;
  String? _error;
  String _toneId = '0';
  String _requestedToneId = '0';
  String _excerpt = '';
  int _excerptGeneration = 0;
  double _rate = 1;
  // Position ticks (~5Hz) rebuild progress/read-along listeners, not the page.
  final ValueNotifier<Duration> _position = ValueNotifier(Duration.zero);
  final ValueNotifier<double?> _seekPreview = ValueNotifier(null);
  Duration _duration = Duration.zero;
  List<AudioVoice> _voices = const [_defaultVoice];
  AudioVoice? _restoredLocalVoice;
  AudioExtras _extras = const AudioExtras();
  // A selected version's family is known before its decorations arrive.
  bool? _versionHasFixedTone;
  SubtitleTrack _subtitles = SubtitleTrack.empty;

  /// 当前字幕轨是否由本地估算生成（服务端没有文稿时的兜底）。
  bool _subtitlesEstimated = false;

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。驱动阅读页的朗读高亮。
  ///
  /// 没有映射时是空的，此时高亮退回字幕插值那套；两者都没有就不高亮——
  /// 猜一个位置比不高亮更糟。
  AudioTimeTrack _timeTrack = AudioTimeTrack.empty;

  /// 本章的时间点请求是否已经有终态（成功、明确空轨或有限重试耗尽）。
  ///
  /// 页面要区分「还在拉取」和「拉完了但没有时间轴」：前者不该闪烁地露出
  /// 入口，后者该把入口永久藏掉。空轨本身分不出这两种状态，所以单独记。
  bool _timeTrackReady = false;

  // Modal routes rebuild independently of the player page. See
  // .agents/notes/implemented/bug-fix/2026-09-16-cross-review-boundaries.md.
  final _readAlong = ValueNotifier<_ReadAlongSnapshot>((
    chapterTitle: '',
    track: SubtitleTrack.empty,
    position: Duration.zero,
    duration: Duration.zero,
    timeTrackReady: false,
    textItemId: '',
    novelItemId: '',
    novelChapterTitle: '',
  ));
  final _moreState = ValueNotifier<_MoreSnapshot>((
    loading: true,
    autoAdvance: true,
    sleepMinutes: null,
    sleepAtChapterEnd: false,
  ));
  Timer? _sleepTimer;
  Duration? _sleepRemaining;

  /// 睡眠定时选的是「听完本章」而不是分钟档（官方 `cip`）。
  bool _sleepAtChapterEnd = false;

  /// 跳过片头/片尾（按书，打开章节时读入）。
  AudioSkipPoints _skipPoints = AudioSkipPoints.none;

  /// 片尾跳过的重入闸：一次播放只允许触发一次完成。
  bool _skipOutroFired = false;

  /// 本章是否因为 NO_THIS_TONE 换过音色（决定错误文案是否带「已为你换用」）。
  bool _toneSwitchedForChapter = false;
  bool _inShelf = false;
  bool _switchingVersion = false;
  _NextAudioChapter? _nextAudio;
  bool _automaticTone = true;
  int? _lateToneLookupGeneration;
  Timer? _sleepTimerTick;

  final String _mediaOwner = NativePlayer.allocateRemoteOwner();

  void start() {
    WidgetsBinding.instance.addObserver(this);
    if (isLinuxDesktop) {
      DesktopSystemSession.instance.addListener(_systemSessionChanged);
    }
    // 小米公平运行内存：KILL 广播到达时刷一次听书进度，避免被杀丢进度。
    _unregisterFairMemoryFlush = FairMemoryService.instance
        .registerFlushHandler(_persistProgress);
    NativePlayer.setRemoteCommandHandler(
      owner: _mediaOwner,
      onSetting: (property, value) async {
        final player = _player;
        final generation = _generation;
        if (player == null) throw StateError('No player');
        if (property == 'Volume') {
          await player.setVolume(value);
        } else {
          await player.setRate(value);
        }
        if (!_current(generation, player)) throw StateError('Stale player');
        if (property == 'Rate') _update(() => _rate = value);
        return value;
      },
      onSeek: (ms) => unawaited(_seekTo(Duration(milliseconds: ms))),
      onAction: _handleRemoteAction,
      onBecomingNoisy: _handleBecomingNoisy,
    );
    unawaited(AudioPreferences.instance.load());
    AudioPreferences.instance.backgroundPlayback.addListener(
      _preferencesChanged,
    );
    AudioPreferences.instance.defaultVoice.addListener(_defaultVoiceChanged);
    _history = AudioHistory(request.historyStore ?? LibraryStore.instance);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appActive = lifecycle == null || desktopInactiveStillVisible(lifecycle);
    _bookId = request.bookId;
    _title = request.title;
    _cover = request.cover;
    _chapters = request.chapters;
    _index = _chapters.isEmpty
        ? 0
        : request.startIndex.clamp(0, _chapters.length - 1);
    _settingsReady = _prepareSettings();
    // 跳过片头/片尾按书存：这里预热一次，绝不放进开章关键路径——
    // 读盘一旦挂住，_loading 会一直为真，转圈动画会让页面永远不收敛。
    unawaited(AudioPreferences.instance.ensureSkipPoints(_bookId));
    if (_chapters.isEmpty) {
      _loading = false;
    } else {
      unawaited(
        _openChapter(
          _index,
          restoreHistory: true,
          autoplay: request.autoplay,
          position: request.startPosition,
          paragraph: request.startParagraph,
          fraction: request.startFraction,
        ),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed) return;
    _appActive = desktopInactiveStillVisible(state);
    if (isLinuxDesktop && state == AppLifecycleState.detached) {
      _visibilityResumeGeneration = null;
      unawaited(close());
      return;
    }
    if (isLinuxDesktop &&
        !DesktopSystemSession.instance.suspended &&
        (_appActive || AudioPreferences.instance.backgroundPlayback.value)) {
      unawaited(_resumeAfterVisibility());
    }
    if (!_appActive) {
      // 切换到后台或锁屏时立即持久化当前进度，防止后续被系统杀后台导致进度丢失。
      unawaited(_persistProgress());
      // 若后台听书开关关闭，切后台自动暂停播放并移除前台通知。
      if (!AudioPreferences.instance.backgroundPlayback.value ||
          (isLinuxDesktop && DesktopSystemSession.instance.suspended)) {
        if (_wantPlay) {
          final resume = isLinuxDesktop;
          _visibilityPause = _pauseForOtherMedia();
          if (resume) _visibilityResumeGeneration = _generation;
          unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
        }
      }
    }
    _syncListenClock();
    if (!_closed) _update(() {});
  }

  /// 换到 [target] 章；后台时不能走 `_openChapter`。
  ///
  /// `_openChapter` 会先 `await` 旧播放器释放再新建 mpv，而 iOS 在后台不允许
  /// 新建播放器（音频输出初始化直接挂住），音频一停进程就被挂起，换章永远走
  /// 不完、锁屏卡片也被系统收回。后台改为复用当前播放器 [NativePlayer.reopen]。
  Future<void> _chapterSwitches = Future<void>.value();

  static void _validateAudioSource(AudioSource source, String itemId) {
    final uri = Uri.tryParse(source.url);
    if (source.itemId != itemId ||
        uri == null ||
        (uri.scheme != 'file' &&
            (!const ['https', 'http'].contains(uri.scheme) ||
                uri.host.isEmpty))) {
      throw const FormatException('Invalid audio source');
    }
  }

  /// Loads the 边听边读 track for a chapter and publishes it if the chapter is
  /// still the active one.
  Future<void> _refreshSubtitles(
    int generation,
    String itemId,
    String toneId,
    Future<void> cancel,
  ) async {
    var track = SubtitleTrack.empty;
    var recoverableFailure = false;
    for (var attempt = 0; attempt < _trackRetryAttempts; attempt++) {
      if (!_current(generation)) return;
      try {
        track = await _loadSubtitles(itemId, toneId, cancel: cancel);
        break;
      } catch (error) {
        if (!_current(generation)) return;
        if (!_isTransientTrackFailure(error)) break;
        if (attempt + 1 == _trackRetryAttempts) {
          recoverableFailure = true;
          break;
        }
        await _waitForTrackRetry(cancel, attempt);
      }
    }
    if (!_current(generation)) return;
    var estimated = false;
    if (track.isEmpty) {
      // The server track may be genuinely unavailable or exhausted its retry
      // budget. Keep the existing local synthesis fallback either way.
      try {
        final synthesisRequest = BackendRequest();
        unawaited(cancel.then((_) => synthesisRequest.cancel()));
        final synth = await ApiClient.instance.withCancellation(
          synthesisRequest,
          () => _synthesizeSubtitles(this, itemId, generation: generation),
        );
        if (synth != null && synth.isNotEmpty) {
          track = synth;
          estimated = true;
        }
      } catch (_) {
        // Synthesis is optional decoration and must not escape this detached
        // request after the server track has reached its terminal state.
      }
    }
    if (!_current(generation)) return;
    _subtitlesRecoveryPending = recoverableFailure;
    _subtitles = track;
    _subtitlesEstimated = estimated;
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    _scheduleTrackRecovery(this);
  }

  /// Loads the 听书 → 正文 mapping for a chapter and publishes it if the
  /// chapter is still the active one.
  Future<void> _refreshTimePoints(
    int generation,
    String itemId,
    String toneId,
    Future<void> cancel,
  ) async {
    var track = AudioTimeTrack.empty;
    var recoverableFailure = false;
    for (var attempt = 0; attempt < _trackRetryAttempts; attempt++) {
      if (!_current(generation)) return;
      try {
        track = await _loadTimePoints(itemId, toneId, cancel: cancel);
        break;
      } catch (error) {
        if (!_current(generation)) return;
        if (!_isTransientTrackFailure(error)) break;
        if (attempt + 1 == _trackRetryAttempts) {
          recoverableFailure = true;
          break;
        }
        await _waitForTrackRetry(cancel, attempt);
      }
    }
    if (!_current(generation)) return;
    // Publish track, readiness and the novel chapter alias as one snapshot only
    // after success or the finite retry budget is exhausted.
    _timeTrackRecoveryPending = recoverableFailure;
    _timeTrack = track;
    _timeTrackReady = true;
    _publishReadAlong();
    _publishListeningSession(playing: _player?.playing ?? false);
    _scheduleTrackRecovery(this);
  }

  void _publishReadAlong() {
    if (_closed || _index < 0 || _index >= _chapters.length) return;
    final preview = _seekPreview.value;
    final position = preview == null
        ? _position.value
        : Duration(milliseconds: preview.round());
    final novelChapter = _novelChapterAt(position);
    _readAlong.value = (
      chapterTitle: _chapters[_index].title,
      track: _subtitles,
      duration: _duration,
      position: position,
      // 章节时间轴：订阅者据此把音频位置映射到原著正文。没有时间轴时
      // `timeTrackReady` 仍会变成 true，好让页面区分「还没拉到」和「没有」。
      timeTrackReady: _timeTrackReady,
      textItemId: _timeTrack.textItemId,
      novelItemId: novelChapter.novelItemId,
      novelChapterTitle: novelChapter.novelChapterTitle,
    );
  }

  void _publishMoreState() {
    if (_closed) return;
    _moreState.value = (
      loading: _loading,
      autoAdvance: _autoAdvance,
      sleepMinutes: _sleepRemaining?.inMinutes,
      sleepAtChapterEnd: _sleepAtChapterEnd,
    );
  }

  static Duration _savedDuration(Object? value) {
    if (value is! num || !value.isFinite || value <= 0) return Duration.zero;
    final milliseconds = value * 1000;
    if (!milliseconds.isFinite || milliseconds >= 0x7fffffffffffffff) {
      return Duration.zero;
    }
    return Duration(milliseconds: milliseconds.round());
  }

  /// Publishes the current narration state so an open reader can follow the
  /// playback (听书跟随翻页).
  void _publishListeningSession({bool playing = true}) {
    if (_index < 0 || _index >= _chapters.length) return;
    final chapter = _chapters[_index];
    final position = _boundedPosition(
      _player?.position ?? _position.value,
      _duration,
    );
    final novelChapter = _novelChapterAt(position);
    final cueIndex = _subtitles.indexAt(position);
    ListeningSession.instance.update(
      bookId: _bookId,
      chapterId: chapter.itemId,
      chapterTitle: chapter.title,
      position: position,
      duration: _duration,
      playing: playing && !_completed,
      // 当前音色：阅读页「从本页播放」要沿用它重新起播。
      toneId: _toneId,
      // 音频朗读没有 TTS 那种字符范围回调，只能把字幕里当前这句报上去，
      // 由阅读页自己到正文里找位置（见 reader_page 的 _locateCue）。
      cue: cueIndex < 0 ? null : _subtitles.cues[cueIndex].text,
      // 这句读到什么时候结束：下一句的起点。阅读页据此决定翻不翻页。
      cueEndsAtMs: cueIndex < 0 ? null : _subtitles.endMsAt(cueIndex),
      // 整条字幕轨换个引用就行，阅读页据此建索引；同一个对象不会触发通知。
      subtitles: _subtitles,
      // 官方通道：当前毫秒正在读的「第几段第几个字」。有它时高亮不用猜。
      audioParaRange: _paraRangeAt(position),
      // 真人讲书的阅读页别名：音频书/章节 id → 原著书/章节 id。阅读页据此
      // 继续匹配会话；没有时间轴映射时章节别名为空，阅读页退回不匹配。
      novelBookId: _linkedNovelBookId,
      novelChapterId: novelChapter.novelItemId.isEmpty
          ? null
          : novelChapter.novelItemId,
    );
  }

  /// The novel chapter covered at [position]. Timeline points can span several
  /// novel chapters, so use the current point's alias and fall back to the
  /// track-level alias only when that point does not carry one.
  ({String novelItemId, String novelChapterTitle}) _novelChapterAt(
    Duration position,
  ) {
    final point = _timeTrack.pointAt(position);
    final pointItemId = point?.novelItemId.trim() ?? '';
    final pointItemTitle = point?.itemTitle.trim() ?? '';
    return (
      novelItemId: pointItemId.isEmpty ? _timeTrack.novelItemId : pointItemId,
      novelChapterTitle: pointItemTitle.isEmpty
          ? _timeTrack.novelChapterTitle
          : pointItemTitle,
    );
  }

  /// The text range the backend says is spoken at [position], or null.
  ///
  /// Title points are dropped: the reader's title block is not a paragraph the
  /// backend numbers, so a title range would land on the wrong text.
  ({
    int startPara,
    int startOff,
    int endPara,
    int endOff,
    int? elemIndex,
    int? elemOff,
  })?
  _paraRangeAt(Duration position) {
    final point = _timeTrack.pointAt(position);
    if (point == null || !point.isBody) return null;
    // positionV2 narrows the start to one inline `<blk>`; it is optional, and
    // the reader falls back to the paragraph offset when the chapter did not
    // record element boundaries.
    final hasElement = point.hasElementCoordinate;
    return (
      startPara: point.startPara,
      startOff: point.startParaOff,
      endPara: point.endPara,
      endOff: point.endParaOff,
      elemIndex: hasElement ? point.startElementIndex : null,
      elemOff: hasElement ? point.startElementOffset : null,
    );
  }

  static Duration _boundedPosition(Duration position, Duration duration) {
    if (position < Duration.zero) return Duration.zero;
    return duration > Duration.zero && position > duration
        ? duration
        : position;
  }

  /// 段落锚点查不到时间轴时，按正文读进度折算起播位置。
  ///
  /// [fraction] 是阅读页给的比例（该段在本章正文里的字符位置 / 全章字数）。
  /// 折算假设音频平均语速，误差随章节长度增长；它的价值不在精度，而在
  /// **不落到章首** —— 精确时间轴拿不到时，「差几十秒」远好于「整章重播」。
  /// 时长未知（源没报 duration）或比例无效时返回 null，交给原有回落链。
  static Duration? _estimatedFromFraction(double? fraction, Duration duration) {
    if (fraction == null || !fraction.isFinite) return null;
    if (duration <= Duration.zero) return null;
    final clamped = fraction <= 0 ? 0.0 : (fraction >= 1 ? 1.0 : fraction);
    if (clamped <= 0) return null;
    return _boundedPosition(
      Duration(milliseconds: (duration.inMilliseconds * clamped).round()),
      duration,
    );
  }

  void _subscribe(NativePlayer player, int generation) {
    _subscriptions.addAll([
      player.positionStream.listen((position) {
        if (!_current(generation, player)) return;
        // Notifier-only: the 5Hz tick rebuilds the progress row, not the page.
        _position.value = _boundedPosition(position, _duration);
        if (player.playing && !player.buffering && _wantPlay && !_loading) {
          _prefetchNextAudioChapter();
        }
        _publishReadAlong();
        // 片尾跳过：进入尾部区间就按「本章播完」处理，复用同一条完成路径，
        // 用 _skipOutroFired 挡住重复触发。
        if (!_completed &&
            !_skipOutroFired &&
            _skipPoints.atOutro(_position.value, _duration)) {
          _skipOutroFired = true;
          _handleChapterCompleted(this, player, generation);
        }
        // Publish the REAL playing state: a paused seek also fires this
        // stream, and publishing playing=true would yank the reader back to
        // the narrated page while paused.
        _publishListeningSession(playing: player.playing);
      }),
      player.durationStream.listen((duration) {
        if (!_current(generation, player) || duration <= Duration.zero) return;
        _update(() {
          _duration = duration;
          _position.value = _boundedPosition(_position.value, duration);
        });
        _publishReadAlong();
        // 总时长是系统媒体卡片两侧时间的来源，一拿到就得同步一次。
        _syncForeground();
      }),
      player.playingStream.listen((playing) {
        if (!_current(generation, player)) return;
        // Creation acknowledges prepare(), and API duration can be known
        // before the CDN is readable. Keep the last successful chapter until
        // this candidate actually starts foreground playback.
        if (playing && !_hasPlayed && _activeIndex == _index && _wantPlay) {
          _hasPlayed = true;
          AppLog.d(
            'audio',
            'event=started generation=$generation '
                'position_ms=${player.position.inMilliseconds} '
                'duration_ms=${_duration.inMilliseconds} rate=$_rate',
          );
          unawaited(_persistProgress());
        }
        _syncListenClock();
        _syncForeground();
        _publishListeningSession(playing: playing && _wantPlay);
        _update(() {});
      }),
      player.bufferingStream.listen((_) {
        if (!_current(generation, player)) return;
        _syncListenClock();
        _update(() {});
      }),
      player.completedStream.listen((completed) {
        if (!_current(generation, player) ||
            _activeIndex != _index ||
            !completed) {
          return;
        }
        _handleChapterCompleted(this, player, generation);
      }),
      player.errorStream.listen((error) => _fail(error, generation)),
    ]);
  }

  void _syncListenClock() {
    final player = _player;
    if (_wantPlay &&
        !_completed &&
        !_loading &&
        _error == null &&
        player != null &&
        player.playing &&
        !player.buffering) {
      _listenTime.start();
      unawaited(_applyLateAutomaticTone(player));
      _prefetchNextAudioChapter();
      _scheduleTrackRecovery(this);
    } else {
      _listenTime.stop();
      _cancelTrackRecovery(this);
    }
  }

  Future<void> _persistProgress() {
    final player = _player;
    final index = _activeIndex;
    if (player == null || index == null || !_hasPlayed) {
      return Future<void>.value();
    }
    final duration = player.duration > Duration.zero
        ? player.duration
        : _duration;
    final position = _boundedPosition(player.position, duration);
    final seconds =
        _listenTime.elapsedMicroseconds / Duration.microsecondsPerSecond;
    _listenTime.reset();
    return _history.save({
      'id': _bookId,
      'bookId': _bookId,
      'kind': 'audio',
      'title': _title,
      'cover': _cover,
      'chapterId': _chapters[index].itemId,
      'episodeId': _chapters[index].itemId,
      'episode': index,
      // Lets the cold-start capsule show whole-book progress.
      'chapterCount': _chapters.length,
      'position': position.inMilliseconds / 1000,
      'duration': duration.inMilliseconds / 1000,
      'maxScroll': duration.inMilliseconds / 1000,
      'progress': duration > Duration.zero
          ? position.inMilliseconds / duration.inMilliseconds
          : 0.0,
      'toneId': _toneId,
      if (!_automaticTone) 'requestedToneId': _requestedToneId,
      'automaticTone': _automaticTone,
      'rate': _rate,
      'autoAdvance': _autoAdvance,
      'inShelf': _inShelf,
      'completed': _completed,
      'time': DateTime.now().millisecondsSinceEpoch,
    }, listenedSeconds: seconds);
  }

  Future<void> _releasePlayer() {
    final player = _player;
    _player = null;
    _activeIndex = null;
    _hasPlayed = false;
    final cancellations = [
      for (final sub in _subscriptions) sub.cancel().catchError((Object _) {}),
    ];
    _subscriptions.clear();
    _releases = _releases.then((_) async {
      await Future.wait(cancellations);
      if (player == null) return;
      try {
        if (player.isCreated) await player.pause();
      } catch (_) {
        // Release still has to run if the platform cannot acknowledge pause.
      }
      try {
        await player.dispose();
      } catch (_) {
        // The Flutter engine may already be shutting down.
      }
    });
    return _releases;
  }

  void _fail(Object error, int generation) {
    if (!_current(generation)) return;
    AppLog.w(
      'audio',
      'event=failed generation=$generation loading=$_loading '
          'position_ms=${_position.value.inMilliseconds} '
          'duration_ms=${_duration.inMilliseconds} type=${error.runtimeType}'
          '${error is ApiException ? ' http=${error.statusCode} upstream=${error.upstreamCode}' : ''}'
          '${error is NativePlaybackException ? ' native=${error.errorCode} http=${error.httpStatusCode}' : ''}'
          '${error is BackendRequestAborted ? ' timed_out=${error.timedOut}' : ''}',
    );
    _discardNextAudio();
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    ListeningSession.instance.clear();
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    ++_generation;
    _saveTimer?.cancel();
    _listenTime.stop();
    unawaited(_persistProgress());
    unawaited(_releasePlayer());
    _update(() {
      _loading = false;
      _wantPlay = false;
      // Signed URLs and backend response bodies must not appear in the UI.
      // 官方对「音色下架 / 章节审核中」有专门文案（ug / uj），能识别就用它，
      // 识别不到才回落到通用提示。
      _error =
          audioPlayErrorMessage(error, switchedTone: _toneSwitchedForChapter) ??
          // 官方 `f4` = 「播放出错，请稍后重试」。
          '播放出错，请稍后重试';
    });
    _publishMoreState();
  }

  Future<void> _play(NativePlayer player, int generation) async {
    if (!_current(generation, player) || !_wantPlay) return;
    if (isLinuxDesktop || isIOSPlatform) {
      NativePlayer.claimRemoteOwner(_mediaOwner);
    }
    if (isLinuxDesktop && DesktopSystemSession.instance.suspended) return;
    if (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) {
      await _pauseForOtherMedia();
      return;
    }
    await player.play();
    if (!_current(generation, player)) return;
    if (!player.playWhenReady) {
      await _pauseForOtherMedia();
      return;
    }
    if (!_wantPlay) await player.pause();
    if (!_current(generation, player)) return;
    _syncListenClock();
    _syncForeground();
    _update(() {});
  }

  Future<void> _pause(
    NativePlayer player,
    int generation, {
    bool forInterruption = false,
  }) async {
    _cancelTrackRecovery(this);
    _publishListeningSession(playing: false);
    try {
      await (forInterruption ? player.pauseForInterruption() : player.pause());
      if (_current(generation, player)) {
        await _persistProgress();
        _syncForeground();
      }
    } catch (error) {
      _fail(error, generation);
    }
  }

  Future<void> _togglePlayback() async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    final player = _player;
    if (!_ready || player == null) return;
    final generation = _generation;
    if (_wantPlay) {
      _update(() => _wantPlay = false);
      _listenTime.stop();
      await _pause(player, generation);
      _syncForeground();
      return;
    }
    // A replay seek must remain cancellable by backgrounding or pausing.
    _update(() => _wantPlay = true);
    try {
      if (_completed) {
        await player.seek(Duration.zero);
        if (!_current(generation, player)) return;
        _update(() {
          _position.value = Duration.zero;
          _completed = false;
        });
        _publishReadAlong();
      }
      await _play(player, generation);
      if (_current(generation, player)) {
        await _persistProgress();
        _syncForeground();
      }
    } catch (error) {
      _fail(error, generation);
    }
  }

  void _previewSeek(double position) {
    _seekPreview.value = position;
  }

  Future<void> _seekTo(Duration position) async {
    final player = _player;
    if (!_ready || player == null) return;
    final generation = _generation;
    final seekGeneration = ++_seekGeneration;
    final target = _boundedPosition(position, _duration);
    _seekPreview.value = target.inMilliseconds.toDouble();
    _publishReadAlong();
    try {
      await player.seek(target);
      if (!_current(generation, player) || seekGeneration != _seekGeneration) {
        return;
      }
      _update(() {
        _completed = false;
      });
      _seekPreview.value = null;
      _position.value = target;
      _publishReadAlong();
      await _persistProgress();
      _syncForeground(seeked: true);
    } catch (error) {
      _fail(error, generation);
    }
  }

  Future<void> _setRate(double rate) async {
    final player = _player;
    if (!_ready || player == null) return;
    final generation = _generation;
    // Carry the selected speed into a chapter opened before this reply.
    _update(() => _rate = rate);
    try {
      await player.setRate(rate);
      if (!_current(generation, player)) return;
      await _persistProgress();
      _syncForeground();
    } catch (error) {
      _fail(error, generation);
    }
  }

  /// Whether a voice can be selected for playback at all.
  ///
  /// A fixed recording needs an exact associated novel before its TTS voices
  /// can be offered. `0` is synthetic; narrator and offline IDs use other paths.
  bool _selectableTone(String toneId) {
    if (_ttsBookId == null) return false;
    final id = toneId.trim();
    if (id.isEmpty || id == '0') return false;
    if (_narratorTones.any((tone) => tone.id == id)) return false;
    if (_extras.tones.offlineTones.any((tone) => tone.id == id)) return false;
    return true;
  }

  /// TTS plays on the ebook's chapter IDs, even when the panel was opened
  /// from a fixed recording. Never send its tone to the recording's chapters.
  String? get _ttsBookId {
    if (!_hasFixedTone) return _bookId;
    final id = _extras.tones.relatedNovel?.id;
    return id != null && id.isNotEmpty && id != _bookId ? id : null;
  }

  List<AudioTone> get _ttsTones =>
      _ttsBookId == null ? const [] : _extras.tones.ttsTones;

  /// 这部剧/录音关联的原著书 id；书本身就是文本（智能朗读）时为 null。
  ///
  /// 「边听边读」打开的是这本原著，阅读页用的书 id 与章节 id 都和音频不是
  /// 一套。会话把它作为别名发布，阅读页才能继续匹配播放状态。
  String? get _linkedNovelBookId {
    final novel = _extras.tones.relatedNovel;
    if (novel == null) return null;
    final id = novel.id.trim();
    return id.isEmpty || id == _bookId ? null : id;
  }

  List<AudioTone> get _narratorTones => _extras.tones.narratorTones;

  bool get _hasFixedTone => _versionHasFixedTone ?? _extras.tones.hasFixedTone;

  /// Current family, derived from the selected tone so the voice card always
  /// describe what is actually playing: `tts` (智能朗读) or `narrator` (真人讲书).
  ///
  /// A fixed recording starts on its narrator. Selecting intelligent reading
  /// opens the associated novel instead of relabeling the current recording.
  String get _mode =>
      _hasFixedTone || _narratorTones.any((tone) => tone.id == _toneId)
      ? 'narrator'
      : 'tts';

  Future<void> _loadExcerpt(String itemId) async {
    final generation = ++_excerptGeneration;
    String? text;
    if (request.excerptLoader != null) {
      try {
        text = await request.excerptLoader!(itemId);
      } catch (_) {
        text = null;
      }
    } else if (!_offline) {
      try {
        final summary = await ApiClient.instance.chapterSummaries(_bookId, [
          itemId,
        ]);
        text = summary.forItem(itemId);
      } catch (_) {
        text = null;
      }
    }
    if (_closed || generation != _excerptGeneration) return;
    _update(() => _excerpt = text?.trim() ?? '');
  }

  bool get _offline =>
      request.sourceLoader != null ||
      request.voicesLoader != null ||
      request.playerFactory != null ||
      request.extrasLoader != null;

  /// 听书条目的归一化模型：本地收藏库同时服务书架页与这一页。
  MediaItem get _shelfItem => MediaItem(
    id: _bookId,
    title: _title,
    cover: _cover,
    author: '',
    badge: '',
    ep: _chapters.isEmpty ? '' : '${_chapters.length}',
    kind: 'audio',
  );

  /// 以 [ShelfStore] 为准；收藏库没起来时（例如纯离线测试环境）退回历史里的
  /// 旧 `inShelf` 字段。
  bool _resolveShelf(Map<String, dynamic>? saved) {
    final store = ShelfStore.instance;
    if (store.isReady) return store.containsItem(_shelfItem);
    return saved?['inShelf'] == true;
  }

  /// Stop playback before a route can open another native player. The restored
  /// route stays paused at its own position until the user explicitly plays.
  /// Note: .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md
  Future<_RoutePlayback?> _suspendForRoute(int generation) async {
    await _persistProgress();
    if (!_current(generation)) return null;
    final snapshot = (
      index: _index,
      position: _player?.position ?? _position.value,
      completed: _completed,
      autoplay: _wantPlay,
    );
    _cancelTrackRecovery(this);
    _update(() => _wantPlay = false);
    _publishListeningSession(playing: false);
    _discardNextAudio();
    final suspendedGeneration = ++_generation;
    _cancelTrackRequests();
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    await _releasePlayer();
    return _current(suspendedGeneration) ? snapshot : null;
  }

  Future<void> _restoreAfterRoute(_RoutePlayback? snapshot) async {
    if (_closed || snapshot == null) return;
    await _openChapter(
      snapshot.index,
      position: snapshot.position,
      autoplay: false,
      completed: snapshot.completed,
    );
  }

  Future<void> _switchBookVersion(
    String targetId, {
    required String title,
    required String cover,
    required String toneId,
  }) async {
    if (_closed ||
        _switchingVersion ||
        targetId.isEmpty ||
        targetId == _bookId) {
      return;
    }
    var generation = _generation;
    final targetHasFixedTone = _narratorTones.any(
      (tone) => tone.id == targetId,
    );
    _update(() => _switchingVersion = true);
    try {
      final chapters = await (request.directoryLoader ?? _defaultDirectory)(
        targetId,
      ).timeout(const Duration(seconds: 20));
      if (!_current(generation)) return;
      if (chapters.isEmpty) throw const FormatException('所选声音版本暂无目录');
      final start = _chapters.isEmpty
          ? 0
          : await _narratorChapterIndexAsync(chapters);
      await _persistProgress();
      if (!_current(generation)) return;
      _discardNextAudio();
      generation = ++_generation;
      _resetTrackRecovery(this);
      _cancelTrackRequests();
      ++_seekGeneration;
      _saveTimer?.cancel();
      _listenTime.stop();
      await _releasePlayer();
      if (!_current(generation)) return;
      _update(() {
        _bookId = targetId;
        _title = title;
        _cover = cover;
        _chapters = List<Chapter>.unmodifiable(chapters);
        _index = start;
        _toneId = _requestedToneId = toneId;
        _restoredLocalVoice = null;
        _versionHasFixedTone = targetHasFixedTone;
        _extras = const AudioExtras();
        _excerpt = '';
        _error = null;
        _position.value = Duration.zero;
        _duration = Duration.zero;
        _subtitles = SubtitleTrack.empty;
        _subtitlesEstimated = false;
        _timeTrack = AudioTimeTrack.empty;
      });
      _settingsReady = _prepareSettings(forceToneId: toneId);
      await _openChapter(
        start,
        restoreHistory: true,
        toneId: toneId,
        autoplay: _wantPlay,
        persistCurrent: false,
      );
    } finally {
      _update(() => _switchingVersion = false);
    }
  }

  /// `/api/directory` answers per volume, and the listening page wants one
  /// flat chapter list.
  Future<List<Chapter>> _defaultDirectory(String bookId) async {
    final volumes = await ApiClient.instance.directoryChapters(
      bookId,
      tab: '听书',
    );
    return [for (final volume in volumes) ...volume];
  }

  /// Index in [chapters] holding the same content as the chapter playing here.
  ///
  /// The two versions number the same text their own way (`第一章合着…` vs
  /// `001 合着…`), so the ordinal prefix is stripped before comparing; a
  /// version whose titles do not line up falls back to the same position.
  Future<int> _narratorChapterIndexAsync(List<Chapter> chapters) async {
    if (RustLib.instance.initialized) {
      final matched = await rust.audioMatchNarratorChapterNative(
        textTitle: _chapters[_index].title,
        candidateTitles: [for (final c in chapters) c.title],
      );
      if (matched != null) return matched;
      return _index < chapters.length ? _index : 0;
    }
    return _narratorChapterIndex(chapters);
  }

  int _narratorChapterIndex(List<Chapter> chapters) {
    final want = _chapterCore(_chapters[_index].title);
    if (want.isNotEmpty) {
      for (var i = 0; i < chapters.length; i++) {
        if (_chapterCore(chapters[i].title) == want) return i;
      }
    }
    // Some versions drop the chapter title and only number the installments
    // (`麻衣风水师01` for `第1章 八鬼抬轿`), often with an extra teaser in
    // front (`麻衣风水师00片花`). A positional fallback would land on the
    // teaser there, so match the ordinal number first.
    final ordinal = _chapterOrdinal(_chapters[_index].title);
    if (ordinal != null) {
      for (var i = 0; i < chapters.length; i++) {
        if (_chapterOrdinal(chapters[i].title) == ordinal) return i;
      }
    }
    return _index < chapters.length ? _index : 0;
  }

  /// First number a chapter title carries: `第1章 …`, `001 …` and
  /// `麻衣风水师01` all yield `1`; a title without any number yields `null`.
  static int? _chapterOrdinal(String title) {
    final match = RegExp(r'\d+').firstMatch(title);
    return match == null ? null : int.tryParse(match.group(0)!);
  }

  /// `第一章合着，我是出生头子！？` / `001 合着，我是出生头子！？`
  /// both reduce to `合着，我是出生头子！？`.
  static String _chapterCore(String title) => title
      .trim()
      .replaceFirst(
        RegExp(
          r'^(?:第\s*[0-9零一二三四五六七八九十百千]+\s*[章节集回话]?|\d+)'
          r'\s*[、.，,：:·\-]?\s*',
        ),
        '',
      )
      .trim();

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    AudioPreferences.instance.defaultVoice.removeListener(_defaultVoiceChanged);
    _discardNextAudio();
    _resetTrackRecovery(this);
    _unregisterFairMemoryFlush?.call();
    _unregisterFairMemoryFlush = null;
    ++_generation;
    _cancelTrackRequests();
    ++_seekGeneration;
    ++_settingsGeneration;
    _saveTimer?.cancel();
    _sleepTimer?.cancel();
    _sleepTimerTick?.cancel();
    _listenTime.stop();
    DesktopSystemSession.instance.removeListener(_systemSessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    AudioPreferences.instance.backgroundPlayback.removeListener(
      _preferencesChanged,
    );
    NativePlayer.clearRemoteCommandHandler(owner: _mediaOwner);
    ListeningSession.instance.clear();
    final saved = _persistProgress().catchError((Object _) {});
    final released = _releasePlayer();
    notifyListeners();
    // The foreground-service stop is best-effort: every other call site
    // fire-and-forgets it, and awaiting the platform reply here would block
    // session teardown forever if the platform never answers (engine
    // shutdown, or a widget test with no channel mock), which in turn
    // stalls the acquire queue waiting on close().
    unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
    await Future.wait([saved, released]);
    // Views/sheets may still be detaching during close; their listenables
    // remain readable until they release this controller for collection.
  }
}

class _NextAudioChapter {
  _NextAudioChapter(this.itemId, this.toneId);

  final String itemId;
  final String toneId;
  late Future<AudioSource?> ready;
  NativePlayer? player;
  bool cancelled = false;

  Future<void> dispose() async {
    cancelled = true;
    final unused = player;
    player = null;
    try {
      await unused?.dispose();
    } catch (_) {
      // The native player may already have released a failed allocation.
    }
  }
}
