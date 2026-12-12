part of '../../pages/audio_page.dart';

extension _AudioChapter on _AudioPlaybackController {
  Future<void> _switchChapter(int target, {int? expectedGeneration}) {
    final operation = _chapterSwitches.then((_) async {
      if (expectedGeneration != null && !_current(expectedGeneration)) return;
      await _switchChapterNow(target);
    });
    _chapterSwitches = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _switchChapterNow(int target) async {
    if (_closed || target < 0 || target >= _chapters.length) return;
    if (target == _index) return;
    final player = _player;
    if (!isIOSPlatform || _appActive || player == null || !player.isCreated) {
      await _openChapter(target);
      return;
    }
    if (!IosAudioSession.owns(_mediaOwner)) return;
    IosAudioSession.cancelInterruption(_mediaOwner);
    _update(() {
      _wantPlay =
          _appActive || AudioPreferences.instance.backgroundPlayback.value;
    });
    final window = await IosAudioSession.beginBackgroundWindow(
      owner: _mediaOwner,
    );
    try {
      if (_closed ||
          !identical(player, _player) ||
          !IosAudioSession.owns(_mediaOwner)) {
        return;
      }
      await _advanceInBackground(target);
    } finally {
      await IosAudioSession.endBackgroundWindow(window);
    }
  }

  /// 后台复用同一播放器换章（配合 [IosAudioSession.beginBackgroundWindow]）。
  Future<void> _advanceInBackground(int target) async {
    final player = _player;
    if (player == null || !player.isCreated) {
      await _openChapter(target);
      return;
    }
    _discardNextAudio();
    final generation = ++_generation;
    _resetTrackRecovery(this);
    _cancelTrackRequests();
    final trackCancellation = Completer<void>();
    _trackCancellation = trackCancellation;
    final trackCancelled = trackCancellation.future;
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    unawaited(_persistProgress());
    final subscriptions = List.of(_subscriptions);
    _subscriptions.clear();
    await Future.wait([for (final sub in subscriptions) sub.cancel()]);
    if (!_current(generation, player)) return;
    _update(() {
      _index = target;
      _loading = true;
      _error = null;
      _completed = false;
      _position.value = Duration.zero;
      _duration = Duration.zero;
      _seekPreview.value = null;
      _subtitles = SubtitleTrack.empty;
      _subtitlesEstimated = false;
      _timeTrack = AudioTimeTrack.empty;
      _timeTrackReady = false;
      _skipOutroFired = false;
      _toneSwitchedForChapter = false;
    });
    _publishReadAlong();
    _publishMoreState();
    try {
      final itemId = _chapters[target].itemId;
      final lookupTone = _automaticTone ? '0' : _requestedToneId;
      final source = await _loadSourceWithRetry(itemId, lookupTone);
      if (!_current(generation, player)) return;
      _AudioPlaybackController._validateAudioSource(source, itemId);
      _toneSwitchedForChapter =
          lookupTone != '0' && source.toneId != lookupTone;
      await player.reopen(source.url, source.keyHex);
      if (!_current(generation, player)) return;
      if (player.lastError case final Object error) throw error;
      _subscribe(player, generation);
      await player.setRate(_rate);
      if (!_current(generation, player)) return;
      final duration = player.duration > Duration.zero
          ? player.duration
          : (source.duration ?? Duration.zero);
      _skipPoints = AudioSkipPoints(
        introSeconds: AudioPreferences.instance.skipIntroSeconds(_bookId),
        outroSeconds: AudioPreferences.instance.skipOutroSeconds(_bookId),
      );
      final intro = _skipPoints.introSeek(duration);
      if (intro != null) {
        await player.seek(intro);
        if (!_current(generation, player)) return;
      }
      _update(() {
        _activeIndex = target;
        _toneId = source.toneId;
        _duration = duration;
        _position.value = _AudioPlaybackController._boundedPosition(
          player.position,
          duration,
        );
        _loading = false;
      });
      _publishReadAlong();
      _publishMoreState();
      unawaited(_loadExcerpt(itemId));
      unawaited(
        _refreshSubtitles(generation, itemId, source.toneId, trackCancelled),
      );
      unawaited(
        _refreshTimePoints(generation, itemId, source.toneId, trackCancelled),
      );
      if (_wantPlay) await _play(player, generation);
      if (!_current(generation, player)) return;
      _syncForeground();
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!player.playing) return;
        unawaited(_persistProgress());
        _syncForeground();
      });
      _syncListenClock();
    } catch (error) {
      if (_current(generation, player)) _fail(error, generation);
    }
  }

  Future<void> _openChapter(
    int index, {
    bool restoreHistory = false,
    Duration? position,
    ({int? paraIndex, int ordinal})? paragraph,
    double? fraction,
    String? toneId,
    bool autoplay = true,
    bool? completed,
    bool persistCurrent = true,
    bool refreshSource = false,
    AudioSource? resolvedSource,
  }) async {
    IosAudioSession.cancelInterruption(_mediaOwner);
    if (_closed || index < 0 || index >= _chapters.length) return;
    _resetTrackRecovery(this);
    final generation = ++_generation;
    _cancelTrackRequests();
    final trackCancellation = Completer<void>();
    _trackCancellation = trackCancellation;
    final trackCancelled = trackCancellation.future;
    ++_seekGeneration;
    _saveTimer?.cancel();
    _listenTime.stop();
    if (persistCurrent) unawaited(_persistProgress());
    final released = _releasePlayer();
    _update(() {
      _index = index;
      _loading = true;
      _error = null;
      _completed = false;
      _position.value = position ?? Duration.zero;
      _duration = Duration.zero;
      _seekPreview.value = null;
      _subtitles = SubtitleTrack.empty;
      _subtitlesEstimated = false;
      _timeTrack = AudioTimeTrack.empty;
      _timeTrackReady = false;
      _wantPlay =
          autoplay &&
          (_appActive || AudioPreferences.instance.backgroundPlayback.value);
    });
    _publishReadAlong();
    _publishMoreState();
    unawaited(_loadExcerpt(_chapters[index].itemId));
    NativePlayer? candidate;
    _NextAudioChapter? claimed;
    try {
      await _settingsReady;
      if (!_current(generation)) return;
      if (toneId != null) {
        _toneId = _requestedToneId = toneId;
        _automaticTone = toneId == '0';
      }
      _skipOutroFired = false;
      _toneSwitchedForChapter = false;
      Map<String, dynamic>? saved;
      if (restoreHistory) {
        try {
          saved = await _history.load(_bookId);
        } catch (_) {
          // Listening can still start when local storage is unavailable.
        }
      }
      if (!_current(generation)) return;
      final sameChapter = resumeAudioChapterIndex(saved, _chapters) == index;
      final resume =
          position ??
          (sameChapter
              ? _AudioPlaybackController._savedDuration(saved?['position'])
              : Duration.zero);
      final savedDuration = sameChapter
          ? _AudioPlaybackController._savedDuration(saved?['duration'])
          : Duration.zero;
      // A position handed in from outside is a deliberate start point, not a
      // resume: the chapter's saved "played to the end" state must not turn it
      // into a replay-from-zero or a skip to the next chapter.
      // A start position handed in from outside is a deliberate new start, not
      // a resume: a chapter saved as "played to the end" must not turn it into
      // a replay-from-zero on the next play tap, nor skip to the next chapter.
      final wasCompleted =
          completed ??
          (position == null && sameChapter && saved?['completed'] == true);
      final itemId = _chapters[index].itemId;
      final lookupTone = _automaticTone ? '0' : _requestedToneId;
      if (lookupTone == '0' && !_hasFixedTone && _preferredToneIds.isEmpty) {
        _lateToneLookupGeneration = generation;
      }
      final next = _nextAudio;
      if (resolvedSource == null &&
          !refreshSource &&
          next != null &&
          next.itemId == itemId &&
          next.toneId == lookupTone) {
        claimed = next;
        _nextAudio = null;
      } else if (resolvedSource == null) {
        _discardNextAudio();
      }
      final prepared = await claimed?.ready;
      if (claimed != null) await released;
      if (!_current(generation)) return;
      final warmedPlayer = claimed?.player;
      final reuse =
          prepared != null &&
          warmedPlayer != null &&
          warmedPlayer.lastError == null;
      final source =
          resolvedSource ??
          (reuse
              ? prepared
              : await _loadSourceWithRetry(
                  itemId,
                  lookupTone,
                  refresh: refreshSource,
                ));
      _AudioPlaybackController._validateAudioSource(source, itemId);
      if (!_current(generation)) return;
      _toneSwitchedForChapter =
          lookupTone != '0' && source.toneId != lookupTone;
      await released;
      if (!_current(generation)) return;
      final player = candidate = reuse
          ? warmedPlayer
          : request.playerFactory?.call() ?? NativePlayer(audioOnly: true);
      if (reuse) claimed = null;
      player.iosMediaOwner = _mediaOwner;
      _player = player;
      if (!reuse) await player.create(source.url, source.keyHex);
      if (!_current(generation, player)) {
        await player.dispose();
        return;
      }
      if (player.lastError case final Object error) throw error;
      _subscribe(player, generation);
      await player.setRate(_rate);
      if (!_current(generation, player)) return;
      final duration = player.duration > Duration.zero
          ? player.duration
          : (source.duration ?? Duration.zero) > Duration.zero
          ? source.duration!
          : savedDuration;
      // 跳过片头只对「从头开始」生效：带进来的 resume 位置是用户的真实进度，
      // 不能再被片头跳点覆盖。这里同步读缓存，不 await 读盘。
      _skipPoints = AudioSkipPoints(
        introSeconds: AudioPreferences.instance.skipIntroSeconds(_bookId),
        outroSeconds: AudioPreferences.instance.skipOutroSeconds(_bookId),
      );
      final introSeek = resume <= Duration.zero
          ? _skipPoints.introSeek(duration)
          : null;
      // 段落锚定（从本段听/从本页播放，正文没有 `<span start_time>` 的章）：
      // 阅读页算不出毫秒，把段落交给这里，用本章 /timepoints 换算起播点。
      // 拉到的轨直接喂给朗读高亮，下面的高亮刷新就不必重复请求。换算失败
      // 保持外部传入的位置（阅读页会传 Duration.zero = 从章首开始），绝不
      // 回退到历史进度——锚定请求要的正是"这一段"，不是"上次听到的地方"。
      var timeTrackReady = false;
      Duration? anchorPosition;
      if (paragraph != null && paragraph.ordinal >= 0) {
        final anchorCancellation = Completer<void>();
        final anchorTimer = Timer(
          const Duration(seconds: 8),
          anchorCancellation.complete,
        );
        try {
          final track = await _loadTimePoints(
            itemId,
            source.toneId,
            cancel: Future.any<void>([
              trackCancelled,
              anchorCancellation.future,
            ]),
          ).timeout(const Duration(seconds: 8));
          if (!_current(generation)) return;
          _timeTrack = track;
          _timeTrackReady = true;
          timeTrackReady = true;
          final ms = RustLib.instance.initialized
              ? await rust.audioEstimateStartMsNative(
                  points: [
                    for (final point in track.points)
                      AudioTimePointInputDto(
                        startTimeMs: point.startTime,
                        startPara: point.startPara,
                        isTitle: point.isTitle,
                      ),
                  ],
                  paraIndex: paragraph.paraIndex,
                  ordinal: paragraph.ordinal,
                  fraction: fraction,
                  durationMs: duration.inMilliseconds,
                )
              : startMsForParagraph(
                  track,
                  paraIndex: paragraph.paraIndex,
                  ordinal: paragraph.ordinal,
                );
          if (ms != null) anchorPosition = Duration(milliseconds: ms);
        } catch (_) {
          // 没有映射不是错误：这本书没生成过时间轴，或请求超时。
        } finally {
          anchorTimer.cancel();
          if (!anchorCancellation.isCompleted) anchorCancellation.complete();
        }
      }
      final restoredPosition =
          anchorPosition ??
          _AudioPlaybackController._estimatedFromFraction(fraction, duration) ??
          introSeek ??
          _AudioPlaybackController._boundedPosition(resume, duration);
      if (restoredPosition > Duration.zero) {
        AppLog.d(
          'audio',
          'event=seek generation=$generation '
              'position_ms=${restoredPosition.inMilliseconds}',
        );
        await player.seek(restoredPosition);
        if (!_current(generation, player)) return;
      }
      _update(() {
        _activeIndex = index;
        _toneId = source.toneId;
        _duration = duration;
        _position.value = _AudioPlaybackController._boundedPosition(
          player.position,
          duration,
        );
        _completed = wasCompleted;
        if (wasCompleted) _wantPlay = false;
        _loading = false;
      });
      _publishReadAlong();
      _publishMoreState();
      // Subtitles are decoration: they arrive whenever the book has generated
      // speech text and are ignored otherwise.
      unawaited(
        _refreshSubtitles(generation, itemId, source.toneId, trackCancelled),
      );
      // 同步映射决定阅读页的朗读高亮；与字幕同时拉取，两个请求互不依赖。
      // 段落锚定已经拉过并且命中时跳过，避免同一章重复请求。
      if (!timeTrackReady) {
        unawaited(
          _refreshTimePoints(generation, itemId, source.toneId, trackCancelled),
        );
      } else {
        _publishListeningSession(playing: _player?.playing ?? false);
      }
      if (_wantPlay) await _play(player, generation);
      if (!_current(generation, player)) return;
      _syncForeground();
      _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!player.playing) return;
        unawaited(_persistProgress());
        // 每 5 秒回一次真实位置：系统进度条靠外推前进，缓冲/卡顿时会跑偏。
        _syncForeground();
      });
      _syncListenClock();
    } catch (error) {
      if (_current(generation)) {
        _fail(error, generation);
      } else {
        await candidate?.dispose();
      }
    } finally {
      await claimed?.dispose();
    }
  }

  Future<AudioSource> _loadSourceWithRetry(
    String itemId,
    String toneId, {
    bool refresh = false,
  }) async {
    final bookId = _bookId;
    final preferred = _preferredToneIds;
    final fallback = _hasFixedTone
        ? _extras.tones.narratorTones.firstOrNull?.id
        : _firstSelectableTone();
    final candidates = <String>{
      if (toneId != '0') toneId,
      ...preferred,
      if (toneId == '0') '0',
      ?fallback,
    };
    AppLog.d('audio', 'event=source origin=network refresh=$refresh');
    ApiException? unavailable;
    for (final tone in candidates) {
      final local = await _localSource(itemId, tone);
      if (local != null) {
        AppLog.d('audio', 'event=source origin=local');
        return local;
      }
      try {
        final loader = request.sourceLoader;
        return await (loader == null
            ? _fetchSource(bookId, itemId, tone)
            : loader(
                itemId,
                toneId: tone,
              ).timeout(const Duration(seconds: 30)));
      } on ApiException catch (error) {
        if (!error.message.contains('NO_THIS_TONE')) rethrow;
        unavailable = error;
      }
    }
    throw unavailable!;
  }

  /// 默认音色与换音色回退共用同一套重试策略。每次尝试最多等 30 秒；超时、
  /// 404/403 和业务错误码（NO_THIS_TONE、审核失败）再试也是同一个结果，
  /// 只有网络中断、HTTP 408/429/5xx 值得再来一次——否则一次失败最坏要拖
  /// 近三分钟才告诉用户。
  Future<AudioSource> _fetchSource(
    String bookId,
    String itemId,
    String toneId,
  ) => retryTransient(
    () => ApiClient.instance
        .audioSource(itemId, bookId: bookId, toneId: toneId)
        .timeout(const Duration(seconds: 30)),
    shouldRetry: isTransientNetworkFailure,
  );

  /// 离线命中：当前音色下这一章已下载完成时直接用本地文件。
  ///
  /// 记录箱没就绪、记录不存在，或文件被外部删掉，都只意味着「这次不能
  /// 离线」，一律返回 null 让调用方继续走在线取流。
  Future<AudioSource?> _localSource(String itemId, String toneId) async {
    final store = request.downloadStore ?? HiveAudioDownloadStore.instance;
    if (!store.isReady) return null;
    try {
      final cached = await store.chapter(itemId, toneId: toneId);
      if (cached == null) return null;
      // 用同步探测：这一层会在 widget 测试的 fake-async 区域里跑，真异步
      // 文件 I/O 在那里永不完成（CRIT-014 同源）。
      if (!File(cached.filePath).existsSync()) return null;
      return cached.toSource();
    } catch (_) {
      return null;
    }
  }

  /// First non-default voice the page knows, for books without a default one.
  String? _firstSelectableTone() {
    for (final tone in _extras.tones.ttsTones) {
      if (tone.id.trim().isNotEmpty) return tone.id;
    }
    for (final tone in _extras.tones.narratorTones) {
      if (tone.id.trim().isNotEmpty) return tone.id;
    }
    for (final voice in _voices) {
      if (voice.id != '0' && voice.id.trim().isNotEmpty) return voice.id;
    }
    return null;
  }
}
