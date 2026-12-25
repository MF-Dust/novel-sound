part of '../../pages/audio_page.dart';

extension _AudioPlaybackControls on _AudioPlaybackController {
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

  Future<void> _seekTo(Duration position, {bool startPlayback = false}) async {
    final player = _player;
    if (!_ready || player == null) return;
    final resume = startPlayback && !_wantPlay;
    if (resume) _update(() => _wantPlay = true);
    final generation = _generation;
    final seekGeneration = ++_seekGeneration;
    final target = _AudioPlaybackController._boundedPosition(
      position,
      _duration,
    );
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
      if (resume && _wantPlay) {
        await _play(player, generation);
        if (!_current(generation, player) ||
            seekGeneration != _seekGeneration) {
          return;
        }
      }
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
}
