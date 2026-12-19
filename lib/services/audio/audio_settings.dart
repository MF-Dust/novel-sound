part of '../../pages/audio_page.dart';

extension _AudioSettings on _AudioPlaybackController {
  Future<void> _prepareSettings({String? forceToneId}) async {
    final generation = ++_settingsGeneration;
    final history = _history.load(_bookId).catchError((Object _) => null);
    final voices = () async {
      try {
        return await (request.voicesLoader?.call() ??
                ApiClient.instance.audioVoices(_bookId))
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        return <AudioVoice>[_AudioPlaybackController._defaultVoice];
      }
    }();
    final extras = _loadExtrasSafely((tones) {
      if (_closed || generation != _settingsGeneration || tones.isEmpty) return;
      _applyExtras(
        AudioExtras(
          tones: tones,
          related: _extras.related,
          detail: _extras.detail,
        ),
      );
    });
    AudioExtras? readyExtras;
    unawaited(extras.then((value) => readyExtras = value));
    final saved = await history;
    final available = await voices;
    if (_closed || generation != _settingsGeneration) return;
    final byId = <String, AudioVoice>{
      '0': _AudioPlaybackController._defaultVoice,
    };
    for (final voice in available) {
      if (voice.id.trim().isNotEmpty && voice.label.trim().isNotEmpty) {
        byId[voice.id] = voice;
      }
    }
    final savedTone = saved?['requestedToneId'] ?? saved?['toneId'];
    final savedRate = saved?['rate'];
    final initialTone = request.initialToneId?.trim();
    // Downloaded audio proves the saved voice is playable even when voice
    // discovery is offline. Otherwise give decorations a bounded chance to
    // resolve it before falling back to the default voice.
    var savedToneDownloaded = false;
    AudioExtras? resolved;
    if ((initialTone == null || initialTone.isEmpty) &&
        savedTone is String &&
        savedTone.trim().isNotEmpty &&
        !byId.containsKey(savedTone)) {
      if (generation == 1 && _chapters.isNotEmpty) {
        savedToneDownloaded =
            await _localSource(_chapters[_index].itemId, savedTone) != null;
        if (_closed || generation != _settingsGeneration) return;
        if (savedToneDownloaded) {
          byId[savedTone] = AudioVoice(id: savedTone, label: '已保存音色');
        }
      }
      if (!savedToneDownloaded) {
        try {
          resolved = await extras.timeout(const Duration(seconds: 3));
        } catch (_) {
          resolved = null;
        }
        if (_closed || generation != _settingsGeneration) return;
        if (resolved != null) _mergeToneVoices(resolved, byId);
      }
    }
    // Voice metadata that is already available can guide the first chapter.
    // A slow decorations request must not delay a playable default source.
    if (resolved == null && readyExtras != null) {
      resolved = readyExtras;
      _mergeToneVoices(resolved!, byId);
    }
    _update(() {
      if (resolved != null) _extras = resolved;
      _voices = List.unmodifiable(byId.values);
      _restoredLocalVoice = savedToneDownloaded ? byId[savedTone] : null;
      if (generation == 1) {
        if (savedTone is String && byId.containsKey(savedTone)) {
          _automaticTone = saved?['automaticTone'] == true || savedTone == '0';
          _toneId = _requestedToneId = savedTone;
        }
        if (initialTone != null && initialTone.isNotEmpty) {
          _toneId = _requestedToneId = initialTone;
          _automaticTone = initialTone == '0';
        }
        if (savedRate is num &&
            _AudioPlaybackController.isSupportedRate(savedRate.toDouble())) {
          _rate = savedRate.toDouble();
        }
      }
      if (forceToneId != null && forceToneId.isNotEmpty) {
        _toneId = _requestedToneId = forceToneId;
        _automaticTone = forceToneId == '0';
      }
      if (saved?['autoAdvance'] case final bool enabled) {
        _autoAdvance = enabled;
      }
      // 是否已在书架以本地收藏库为准；收藏库不可用时退回历史里的旧字段，
      // 以免没有 Hive 的环境丢掉标记。
      _inShelf = _resolveShelf(saved);
    });
    _publishMoreState();
    unawaited(_publishExtras(extras, generation));
  }

  Future<AudioExtras> _loadExtrasSafely([
    ValueChanged<AudioToneSet>? onTones,
  ]) async {
    try {
      return await _loadExtras(onTones).timeout(const Duration(seconds: 10));
    } catch (_) {
      return const AudioExtras();
    }
  }

  /// Mirrors the upstream tone list as-is: same names, same order. Two
  /// different tones may share a display name (the official panel shows them
  /// as two cards distinguished by their description); the ids stay distinct.
  List<AudioTone> _uniqueTones(List<AudioTone> tones) {
    final seen = <String>{};
    final out = <AudioTone>[];
    for (final tone in tones) {
      if (!seen.add('${tone.id}\u0000${tone.title}')) continue;
      out.add(tone);
    }
    return out;
  }

  void _mergeToneVoices(AudioExtras loaded, Map<String, AudioVoice> byId) {
    // Real tone names beat the CSV fallback's placeholder labels. 真人讲书
    // narrators only arrive here; their ids were resolved exactly by
    // AudioToneSet.fromPayload, which drops any unresolved narrator.
    final tones = _uniqueTones([
      ...loaded.tones.ttsTones,
      ...loaded.tones.narratorTones,
    ]);
    final labels = <String, String>{
      for (final voice in byId.values) voice.label: voice.id,
    };
    for (final tone in tones) {
      final id = tone.id.trim();
      final title = tone.title.trim();
      if (id.isEmpty || title.isEmpty) continue;
      var label = title;
      if (labels.containsKey(label) && labels[label] != id) {
        label = '$title（$id）';
        var bump = 2;
        while (labels.containsKey(label) && labels[label] != id) {
          label = '$title（$id·${bump++})';
        }
      }
      labels[label] = id;
      byId[id] = AudioVoice(id: id, label: label);
    }
  }

  Future<void> _publishExtras(
    Future<AudioExtras> extras, [
    int? generation,
  ]) async {
    AudioExtras loaded;
    try {
      loaded = await extras;
    } catch (_) {
      loaded = const AudioExtras();
    }
    if (_closed) return;
    if (generation != null && generation != _settingsGeneration) return;
    _applyExtras(
      AudioExtras(
        tones: loaded.tones.isEmpty ? _extras.tones : loaded.tones,
        related: loaded.related,
        detail: loaded.detail,
      ),
    );
  }

  List<String> get _preferredToneIds => _hasFixedTone
      ? const []
      : _extras.tones
            .listeningTones(AudioPreferences.instance.defaultVoice.value)
            .map((tone) => tone.id.trim())
            .where(_selectableTone)
            .toList(growable: false);

  void _defaultVoiceChanged() {
    if (_closed || !_automaticTone) return;
    _discardNextAudio();
    _syncListenClock();
  }

  void _applyExtras(AudioExtras loaded) {
    final previous = _preferredToneIds;
    final byId = <String, AudioVoice>{
      for (final voice in _voices) voice.id: voice,
    };
    _mergeToneVoices(loaded, byId);
    _update(() {
      _extras = loaded;
      _voices = List.unmodifiable(byId.values);
    });
    if (!listEquals(previous, _preferredToneIds)) {
      _discardNextAudio();
      _syncListenClock();
    }
  }

  Future<void> _applyLateAutomaticTone(NativePlayer player) async {
    final generation = _generation;
    final preferred = _preferredToneIds;
    if (_lateToneLookupGeneration != generation ||
        !_automaticTone ||
        !_appActive ||
        !_wantPlay ||
        _loading ||
        _completed ||
        _activeIndex != _index ||
        !player.playing ||
        preferred.isEmpty) {
      return;
    }
    _lateToneLookupGeneration = null;
    // Already on the best preferred tone (the first one); nothing to change.
    if (_toneId == preferred.first) return;

    final index = _index;
    final itemId = _chapters[index].itemId;
    try {
      final source = await _loadSourceWithRetry(itemId, '0');
      if (!_current(generation, player) ||
          !_automaticTone ||
          !_appActive ||
          !_wantPlay ||
          _completed) {
        return;
      }
      // Resolve first: a preferred tone may have fallen back to a later
      // preferred id (or to automatic 0), so only replace the current audio
      // when the lookup resolved to a preferred voice better than the current
      // one.
      final currentPreferred = _preferredToneIds;
      final resolvedRank = currentPreferred.indexOf(source.toneId);
      final currentRank = currentPreferred.indexOf(_toneId);
      if (source.toneId == _toneId ||
          resolvedRank < 0 ||
          (currentRank >= 0 && resolvedRank >= currentRank)) {
        return;
      }
      _AudioPlaybackController._validateAudioSource(source, itemId);
      await _openChapter(
        index,
        position: player.position,
        resolvedSource: source,
      );
    } catch (_) {
      // A failed source lookup leaves the current chapter playing; keep the
      // late marker armed so a later clock sync can retry.
      if (_current(generation, player) &&
          _automaticTone &&
          _appActive &&
          _wantPlay &&
          !_completed &&
          _activeIndex == _index &&
          _preferredToneIds.isNotEmpty) {
        _lateToneLookupGeneration = generation;
      }
    }
  }
}
