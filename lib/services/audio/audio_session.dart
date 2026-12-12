part of '../../pages/audio_page.dart';

extension _AudioSession on _AudioPlaybackController {
  void _syncForeground({bool seeked = false}) {
    if (_closed || _index < 0 || _index >= _chapters.length) return;
    if (!isLinuxDesktop &&
        !AudioPreferences.instance.backgroundPlayback.value &&
        (!isIOSPlatform || !_appActive)) {
      unawaited(NativePlayer.stopListenForeground(owner: _mediaOwner));
      return;
    }
    final player = _player;
    final isPlaying =
        (player?.playing ?? false) && _wantPlay && !_completed && !_loading;
    unawaited(
      NativePlayer.startListenForeground(
        owner: _mediaOwner,
        seeked: seeked,
        linuxPlayerId: player?.playerId,
        title: _title,
        episode: _chapters[_index].title,
        chapterId: _chapters[_index].itemId,
        // 通知大图 / 媒体卡封面用的是当前书籍封面，不是应用图标。
        coverUrl: _cover,
        playing: isPlaying,
        hasPrev: _index > 0,
        hasNext: _index < _chapters.length - 1,
        // 位置 + 倍速交给系统外推，媒体卡片的进度条才会动；总时长是两侧时间的来源。
        positionMs: player?.position.inMilliseconds ?? 0,
        durationMs: _duration.inMilliseconds,
        speed: _rate,
      ),
    );
  }

  void _handleRemoteAction(String action) {
    if (_closed) return;
    switch (action) {
      case 'interruptionResume':
      case 'play':
        if (!_wantPlay) unawaited(_togglePlayback());
      case 'interruptionPause':
        unawaited(_pauseForOtherMedia(forInterruption: true));
      case 'pause':
        unawaited(_pauseForOtherMedia());
      case 'playPause':
        unawaited(_togglePlayback());
      case 'prev':
        unawaited(_switchChapter(_index - 1));
      case 'next':
        unawaited(_switchChapter(_index + 1));
      case 'stop':
        if (onStop case final stop?) {
          stop();
        } else {
          unawaited(close());
        }
    }
  }

  void _handleBecomingNoisy() {
    unawaited(_pauseForOtherMedia());
  }

  Future<void> _pauseForOtherMedia({bool forInterruption = false}) async {
    if (!forInterruption) IosAudioSession.cancelInterruption(_mediaOwner);
    _visibilityResumeGeneration = null;
    if (_closed) return;
    _cancelTrackRecovery(this);
    if (!_wantPlay) return;
    _update(() => _wantPlay = false);
    _listenTime.stop();
    final player = _player;
    if (player != null && player.isCreated) {
      await _pause(player, _generation, forInterruption: forInterruption);
    }
    _syncForeground();
  }

  void _preferencesChanged() {
    if (_closed) return;
    if (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) {
      unawaited(_pauseForOtherMedia());
    }
    _syncForeground();
  }

  void _systemSessionChanged() =>
      didChangeAppLifecycleState(DesktopSystemSession.instance.lifecycle);

  Future<void> _resumeAfterVisibility() async {
    final generation = _visibilityResumeGeneration;
    if (generation == null) return;
    await _visibilityPause;
    if (_closed ||
        (!_appActive && !AudioPreferences.instance.backgroundPlayback.value) ||
        !NativePlayer.ownsRemoteOwner(_mediaOwner) ||
        DesktopSystemSession.instance.suspended ||
        _generation != generation ||
        _visibilityResumeGeneration != generation) {
      return;
    }
    _visibilityResumeGeneration = null;
    _update(() => _wantPlay = true);
    final player = _player;
    if (_ready && player != null) await _play(player, generation);
  }
}
