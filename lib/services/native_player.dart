import 'platform_channel.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'app_log.dart';
import 'desktop_platform.dart' show isIOSPlatform;
import 'ios_audio_session.dart';
import 'audio_preferences.dart';
import 'linux_platform.dart' show isLinuxDesktop;

// Codec metadata only: never log the whole platform payload or exception text.
final _decoderToken = RegExp(r'^[A-Za-z0-9_.+/-]{1,160}$');

Map<String, Object> _safeDecoderDiagnostics(Object? value) {
  if (value is! Map) return const {};
  String? token(Object? raw) =>
      raw is String && _decoderToken.hasMatch(raw) ? raw : null;
  return {
    for (final key in ['name', 'mimeType', 'diagnosticInfo'])
      if (token(value[key]) case final String safe) key: safe,
    if (value['fallbackDecoders'] case final List fallbacks)
      'fallbackDecoders': [
        for (final name in fallbacks.take(8))
          if (token(name) case final String safe) safe,
      ],
  };
}

class NativePlaybackException implements Exception {
  final String message;
  final int? errorCode;
  final int? httpStatusCode;

  const NativePlaybackException(
    this.message, {
    this.errorCode,
    this.httpStatusCode,
  });

  factory NativePlaybackException.fromEvent(Object? value) {
    if (value is Map) {
      return NativePlaybackException(
        value['message'] is String
            ? value['message'] as String
            : 'Player error',
        errorCode: value['errorCode'] is int ? value['errorCode'] as int : null,
        httpStatusCode: value['httpStatusCode'] is int
            ? value['httpStatusCode'] as int
            : null,
      );
    }
    // Creation/probe errors and older hosts still send a plain string.
    return NativePlaybackException(value is String ? value : 'Player error');
  }

  @override
  String toString() => 'NativePlaybackException: $message';
}

/// Flutter-side wrapper of the native ExoPlayer host.
class NativePlayer {
  NativePlayer({this.audioOnly = false});

  static const _channel = AppMethodChannel('fqapp/native_player');
  static const _events = AppEventChannel('fqapp/native_player/events');
  static const _methodTimeout = Duration(seconds: 10);
  static const _createTimeout = Duration(seconds: 25);

  /// The app's listening owner coordinates audio with video playback. The
  /// generation below cancels a pending play if another player pauses it.
  static Future<void> Function(NativePlayer)? beforePlay;

  static Future<void> pauseOthers([NativePlayer? active]) async {
    for (final player in _instances.values.toList(growable: false)) {
      if (!identical(player, active) && player._playWhenReady) {
        await player.pause();
      }
    }
  }

  static void Function(String action)? _onRemoteAction;
  static void Function(int positionMs)? _onRemoteSeek;
  static int _remoteGeneration = 0;
  static String allocateRemoteOwner() => 'media-${++_remoteGeneration}';
  static String? _remoteOwner;
  static String? _remoteChapterId;
  static int _foregroundGeneration = 0;
  static bool ownsRemoteOwner(String owner) => _remoteOwner == owner;
  static final _remoteHandlers =
      <
        String,
        ({
          void Function(String)? action,
          void Function(int)? seek,
          VoidCallback? noisy,
          Future<double> Function(String, double)? setting,
        })
      >{};
  final String _defaultIosMediaOwner = allocateRemoteOwner();
  late String iosMediaOwner = _defaultIosMediaOwner;

  void _claimIosMediaSession() {
    if (!isIOSPlatform) return;
    if (_remoteHandlers.containsKey(iosMediaOwner)) {
      claimRemoteOwner(iosMediaOwner);
    } else {
      IosAudioSession.claim(
        owner: iosMediaOwner,
        onAction: _handleIosMediaAction,
      );
    }
  }

  void _handleIosMediaAction(String action, int? positionMs) {
    if (_disposed || !IosAudioSession.owns(iosMediaOwner)) return;
    switch (action) {
      case 'interruptionResume':
      case 'play':
        unawaited(play());
      case 'interruptionPause':
        unawaited(pauseForInterruption());
      case 'pause':
        unawaited(pause());
      case 'playPause':
        unawaited(playWhenReady ? pause() : play());
      case 'seek':
        if (positionMs != null) {
          unawaited(seek(Duration(milliseconds: positionMs)));
        }
      case 'stop':
        unawaited(pause());
        unawaited(IosAudioSession.stop(owner: iosMediaOwner));
    }
  }

  static void claimRemoteOwner(String owner) {
    final handler = _remoteHandlers[owner];
    if (handler == null) return;
    _remoteOwner = owner;
    _onRemoteAction = handler.action;
    _onRemoteSeek = handler.seek;
    _onBecomingNoisy = handler.noisy;
    IosAudioSession.claim(
      owner: owner,
      onAction: (action, positionMs) {
        if (action == 'seek') {
          if (positionMs != null) handler.seek?.call(positionMs);
        } else {
          handler.action?.call(action);
        }
      },
    );
  }

  static VoidCallback? _onBecomingNoisy;

  static void setRemoteCommandHandler({
    void Function(String action)? onAction,
    VoidCallback? onBecomingNoisy,
    String? owner,
    void Function(int positionMs)? onSeek,
    Future<double> Function(String, double)? onSetting,
  }) {
    if (owner != null) {
      _remoteHandlers[owner] = (
        action: onAction,
        seek: onSeek,
        noisy: onBecomingNoisy,
        setting: onSetting,
      );
    }
    _remoteOwner = owner;
    _onRemoteSeek = onSeek;
    _onRemoteAction = onAction;
    _onBecomingNoisy = onBecomingNoisy;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  static void clearRemoteCommandHandler({String? owner}) {
    if (owner != null) {
      _remoteHandlers.remove(owner);
      unawaited(IosAudioSession.stop(owner: owner));
    }
    if (owner != null && owner != _remoteOwner) return;
    _remoteOwner = null;
    _onRemoteSeek = null;
    _onRemoteAction = null;
    _onBecomingNoisy = null;
  }

  static StreamSubscription<dynamic>? _globalEventSub;
  static final Map<int, NativePlayer> _instances = {};
  static final Map<int, List<dynamic>> _pendingEvents = {};
  static final Map<int, Timer> _pendingExpiry = {};
  static final Map<int, Timer> _retiredExpiry = {};

  static void _ensureGlobalListener() {
    _channel.setMethodCallHandler(_handleMethodCall);
    if (_globalEventSub != null) return;
    late final StreamSubscription<dynamic> subscription;
    subscription = _events.receiveBroadcastStream().listen(
      _dispatchEvent,
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_globalEventSub, subscription)) {
          _globalEventSub = null;
        }
        for (final player in _instances.values.toList(growable: false)) {
          player._handleChannelError(error, stackTrace);
        }
        _clearPendingEvents();
      },
      onDone: () {
        if (identical(_globalEventSub, subscription)) {
          _globalEventSub = null;
        }
        final error = StateError('Native player event channel closed');
        for (final player in _instances.values.toList(growable: false)) {
          player._handleChannelError(error, StackTrace.current);
        }
        _clearPendingEvents();
      },
      cancelOnError: true,
    );
    _globalEventSub = subscription;
  }

  static Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onMediaSetting':
        final raw = call.arguments as Map;
        final owner = raw['owner'] as String?;
        final handler = _remoteHandlers[owner]?.setting;
        if (!isLinuxDesktop || owner != _remoteOwner || handler == null) {
          throw PlatformException(code: 'stale_owner');
        }
        final result = await handler(
          raw['property'] as String,
          (raw['value'] as num).toDouble(),
        );
        if (owner != _remoteOwner) throw PlatformException(code: 'stale_owner');
        return result;

      case 'onNotificationAction':
        final raw = call.arguments;
        final action = raw is Map
            ? raw['action'] as String?
            : raw is String
            ? raw
            : null;
        if (isLinuxDesktop) {
          if (raw is! Map || raw['owner'] != _remoteOwner) return null;
          final chapterId = raw['chapterId'];
          if (action == 'seekTo' &&
              (chapterId is! String || chapterId != _remoteChapterId)) {
            return null;
          }
        }
        if (action == 'seekTo' && raw is Map && raw['positionMs'] is int) {
          _onRemoteSeek?.call(raw['positionMs'] as int);
        } else if (action != null) {
          _onRemoteAction?.call(action);
        }
      case 'onAudioBecomingNoisy':
        _onBecomingNoisy?.call();
    }
    return null;
  }

  static void _dispatchEvent(dynamic event) {
    if (event is! Map) return;
    final rawPlayerId = event['playerId'];
    if (rawPlayerId is! num) return;
    final playerId = rawPlayerId.toInt();
    if (_retiredExpiry.containsKey(playerId)) return;
    final instance = _instances[playerId];
    if (instance != null) {
      instance._handleEvent(event);
      return;
    }

    final pending = _pendingEvents.putIfAbsent(playerId, () => []);
    if (pending.length < 16) pending.add(event);
    _pendingExpiry[playerId]?.cancel();
    _pendingExpiry[playerId] = Timer(const Duration(seconds: 15), () {
      _pendingEvents.remove(playerId);
      _pendingExpiry.remove(playerId);
    });
  }

  static void _clearPendingEvents() {
    _pendingEvents.clear();
    for (final timer in _pendingExpiry.values) {
      timer.cancel();
    }
    _pendingExpiry.clear();
  }

  static void _retire(int playerId) {
    _pendingEvents.remove(playerId);
    _pendingExpiry.remove(playerId)?.cancel();
    _retiredExpiry.remove(playerId)?.cancel();
    _retiredExpiry[playerId] = Timer(const Duration(seconds: 30), () {
      _retiredExpiry.remove(playerId);
    });
  }

  int? _playerId;
  bool _disposed = false;
  bool _creationFailed = false;
  Future<int>? _createFuture;
  Future<void>? _disposeFuture;
  Future<void>? _nativeRelease;
  int _seekGeneration = 0;
  int _appliedSeekGeneration = 0;
  int _playWhenReadyGeneration = 0;

  /// 是否纯音频（听书）。原生侧据此决定倍速用哪种变速实现：视频/短剧
  /// 仍用 Media3 内建的 Sonic，否则视频倍速会跟着变（音频处理与视频渲染
  /// 必须同步走同一套计时）。见 issue #129。
  final bool audioOnly;

  int? get playerId => _playerId;
  bool get isCreated => _playerId != null && !_disposed;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _playWhenReady = false;
  bool _completed = false;
  bool _buffering = false;
  Object? _lastError;

  Duration get position => _position;
  Duration get duration => _duration;
  bool get playing => _playing;

  /// Playback intent stays true while ExoPlayer is buffering or suppressed.
  bool get playWhenReady => _playWhenReady;
  bool get completed => _completed;
  bool get buffering => _buffering;
  Object? get lastError => _lastError;

  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _completedCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _errorCtrl = StreamController<Object>.broadcast();

  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<bool> get completedStream => _completedCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<Object> get errorStream => _errorCtrl.stream;

  final _createdCompleter = Completer<int>();

  /// 原地换源（后台切章）的等待者：`reopen` 的回包只说明请求已受理，
  /// 必须等 native 发回 `reopened` 才算真的打开（此时 duration 还是上一章
  /// 的残留值，用它判断会提前起播、连到已关闭的本地代理端口）。
  Completer<void>? _reopenCompleter;
  Future<void> _reopenQueue = Future<void>.value();
  int _reopenRequest = 0;
  static const _reopenTimeout = Duration(seconds: 15);

  /// 起播位置（毫秒）：> 0 才下发；原生在 prepare() 前应用，不是装载后再 seek。
  Future<int> create(String cdnUrl, String keyHex, {int? startMs}) {
    if (_disposed) {
      return Future<int>.error(StateError('NativePlayer is disposed'));
    }
    return _createFuture ??= _create(cdnUrl, keyHex, startMs);
  }

  Future<int> _create(String cdnUrl, String keyHex, int? startMs) async {
    _ensureGlobalListener();
    // An early native error can finish this future before the reply supplies an
    // id; observe it now, the await below still rethrows to create's caller.
    _createdCompleter.future.ignore();
    try {
      final reply = _channel
          .invokeMapMethod<String, dynamic>('create', {
            'cdnUrl': cdnUrl,
            'keyHex': keyHex,
            // 起播位置：原生在 prepare() 前应用，省一次「先按 0 开流再 seek」。
            if (startMs != null && startMs > 0) 'startPositionMs': startMs,
            if (audioOnly) ...{
              'audioOnly': true,
              'audioRateEngine': AudioRateEngineCache.current.name,
            },
          })
          .then((result) async {
            final rawPlayerId = result?['playerId'];
            if (rawPlayerId is! num) {
              throw StateError('Native player returned no playerId');
            }
            final playerId = _playerId = rawPlayerId.toInt();
            // Keep observing the original reply even after timeout. Otherwise
            // a late native allocation would never be released.
            if (_disposed || _creationFailed) {
              await _releaseNative();
              throw StateError('NativePlayer was disposed during creation');
            }
            return playerId;
          });
      final playerId = await reply.timeout(_methodTimeout);
      if (_disposed) {
        throw StateError('NativePlayer was disposed during creation');
      }

      _instances[playerId] = this;
      _pendingExpiry.remove(playerId)?.cancel();
      final pending = _pendingEvents.remove(playerId);
      if (pending != null) {
        for (final event in pending) {
          _handleEvent(event);
        }
      }

      final textureId = await _createdCompleter.future.timeout(_createTimeout);
      if (_disposed) {
        throw StateError('NativePlayer was disposed during creation');
      }
      if (startMs != null && startMs > 0) {
        _position = Duration(milliseconds: startMs);
        _positionCtrl.add(_position);
      }
      return textureId;
    } catch (_) {
      _creationFailed = true;
      await _releaseNative();
      rethrow;
    }
  }

  Future<void> play() => _setPlayWhenReady(true);
  Future<void> pause() {
    IosAudioSession.cancelInterruption(iosMediaOwner);
    return _setPlayWhenReady(false);
  }

  Future<void> pauseForInterruption() => _setPlayWhenReady(false);

  Future<void> _setPlayWhenReady(bool value) async {
    if (_disposed) return;
    final generation = ++_playWhenReadyGeneration;
    final previous = _playWhenReady;
    if (value) _claimIosMediaSession();
    final iosSession = IosAudioSession.generation;
    _playWhenReady = value;
    try {
      if (value) {
        await beforePlay?.call(this);
        if (_disposed || generation != _playWhenReadyGeneration) return;
        if (isIOSPlatform) {
          final prepared = await IosAudioSession.prepare(
            owner: iosMediaOwner,
            mode: audioOnly ? 'audio' : 'video',
          );
          if (_disposed || generation != _playWhenReadyGeneration) return;
          if (!prepared) {
            _playWhenReady = false;
            return;
          }
        }
      }
      await _invoke(value ? 'play' : 'pause');
      if (!_disposed && generation == _playWhenReadyGeneration) {
        await IosAudioSession.setPlaying(owner: iosMediaOwner, playing: value);
      }
      if (!value && !_instances.values.any((player) => player.playWhenReady)) {
        await IosAudioSession.releaseIfIdle(session: iosSession);
      }
    } catch (_) {
      if (!_disposed && generation == _playWhenReadyGeneration) {
        _playWhenReady = previous;
      }
      rethrow;
    }
  }

  /// 复用同一个 native 播放器打开新的音源（iOS 后台切章专用）。
  Future<void> reopen(String cdnUrl, String keyHex) {
    final operation = _reopenQueue.then((_) => _reopen(cdnUrl, keyHex));
    _reopenQueue = operation.then<void>((_) {}).catchError((Object _) {});
    return operation;
  }

  Future<void> _reopen(String cdnUrl, String keyHex) async {
    if (_disposed) throw StateError('NativePlayer was disposed');
    // Invalidate when this queued operation takes ownership, not when queued.
    _lastError = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _completed = false;
    final completer = Completer<void>();
    completer.future.ignore();
    final request = ++_reopenRequest;
    _reopenCompleter = completer;
    try {
      await _invoke('reopen', {
        'requestId': request,
        'cdnUrl': cdnUrl,
        'keyHex': keyHex,
      });
      await completer.future.timeout(_reopenTimeout);
    } finally {
      if (_reopenCompleter == completer) _reopenCompleter = null;
    }
  }

  Future<void> seek(Duration position) async {
    final generation = ++_seekGeneration;
    await _invoke('seek', {'positionMs': position.inMilliseconds});
    // Record every acknowledged seek: if a later overlapping seek fails, the
    // position ExoPlayer actually accepted must survive the stale pre-seek value.
    if (_disposed || generation <= _appliedSeekGeneration) return;
    _appliedSeekGeneration = generation;
    // ExoPlayer acknowledges seek before its next position tick. Preserve the
    // accepted position for immediate exit/reentry and during initial buffering.
    _position = position;
    _completed = false;
    _positionCtrl.add(position);
  }

  Future<void> setVolume(double volume) =>
      _invoke('setVolume', {'volume': volume});

  Future<void> setRate(double rate) => _invoke('setRate', {'rate': rate});

  Future<void> _invoke(
    String method, [
    Map<String, dynamic> arguments = const {},
  ]) async {
    if (_disposed) return;
    final playerId = _playerId;
    if (playerId == null) throw StateError('NativePlayer is not created');
    await _channel
        .invokeMethod<void>(method, {'id': playerId, ...arguments})
        .timeout(_methodTimeout);
  }

  /// [positionMs] / [durationMs] / [speed] 喂给系统媒体卡片：位置 + 倍速由系统外推，
  /// 总时长决定卡片两侧的时间。缺省 0/0/1 时卡片显示 00:00，所以调用方要尽量给真实值。
  ///
  /// [coverUrl] 是当前在读/在听内容的封面地址。官方（`dn2/i.java`
  /// `PlayNotificationImpl`）把它下载成 Bitmap 后同时写进通知的
  /// `setLargeIcon` 与媒体会话的 `METADATA_KEY_ALBUM_ART`，系统媒体卡片、
  /// 锁屏与通知左上角显示的都是它；拿不到或下载失败时退回应用图标。
  static Future<void> startListenForeground({
    required String title,
    required String episode,
    required String chapterId,
    String coverUrl = '',
    bool playing = true,
    bool hasPrev = true,
    bool hasNext = true,
    int positionMs = 0,
    int durationMs = 0,
    double speed = 1,
    String? owner,
    bool seeked = false,
    int? linuxPlayerId,
    bool linuxTts = false,
    double minimumRate = 0.5,
    double maximumRate = 3,
  }) async {
    if ((isLinuxDesktop || isIOSPlatform) &&
        (owner == null || owner != _remoteOwner)) {
      return;
    }
    if (isIOSPlatform && !IosAudioSession.hasOwner && owner != null) {
      claimRemoteOwner(owner);
    }
    final generation = ++_foregroundGeneration;
    _remoteChapterId = chapterId;
    try {
      Map? settings;
      if (isLinuxDesktop && (linuxPlayerId != null || linuxTts)) {
        settings = await AppMethodChannel(
          linuxTts ? 'fqapp/system_tts' : 'fqapp/native_player',
        ).invokeMethod<Map>('getPlaybackSettings', {'id': linuxPlayerId});
        if (owner != _remoteOwner || generation != _foregroundGeneration) {
          return;
        }
      }
      // No .timeout() here on purpose: the call is best-effort and the
      // plugin replies synchronously, while Future.timeout() leaves a
      // pending 10s timer that breaks widget tests under FakeAsync when
      // the fire-and-forget call is still in flight at test end.
      await _channel.invokeMethod<void>('startListenForeground', {
        if (isIOSPlatform) 'owner': owner,
        if (isLinuxDesktop) ...{
          'owner': owner,
          'chapterId': chapterId,
          'transportV2': true,
          'seekSupported': _onRemoteSeek != null,
          'seeked': seeked,
          'volume': settings?['volume'] ?? 1.0,
          'minimumRate': minimumRate,
          'maximumRate': maximumRate,
        },
        'title': title,
        'episode': episode,
        'coverUrl': coverUrl,
        'playing': playing,
        'hasPrev': hasPrev,
        'hasNext': hasNext,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'speed': settings?['rate'] ?? speed,
      });
    } on PlatformException catch (error) {
      if (isLinuxDesktop) AppLog.w('media', 'Linux 媒体会话不可用: ${error.code}');
    } catch (_) {
      // Optional platform integration.
    }
  }

  static Future<void> stopListenForeground({String? owner}) async {
    try {
      // Same as startListenForeground: no .timeout(), see above.
      await _channel.invokeMethod<void>(
        'stopListenForeground',
        (isLinuxDesktop || isIOSPlatform) && owner != null
            ? {'owner': owner}
            : null,
      );
    } on PlatformException catch (error) {
      if (isLinuxDesktop) AppLog.w('media', 'Linux 媒体会话不可用: ${error.code}');
    } catch (_) {
      // Optional platform integration.
    }
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    final iosSession = IosAudioSession.generation;
    if (iosMediaOwner == _defaultIosMediaOwner) {
      unawaited(IosAudioSession.stop(owner: iosMediaOwner));
    }
    _disposed = true;
    final reopen = _reopenCompleter;
    _reopenCompleter = null;
    if (reopen != null && !reopen.isCompleted) {
      reopen.completeError(
        StateError('NativePlayer disposed during reopen'),
      );
    }
    if (_createFuture != null && !_createdCompleter.isCompleted) {
      _createdCompleter.completeError(StateError('NativePlayer disposed'));
    }
    await _releaseNative();
    if (!_instances.values.any((player) => player.playWhenReady)) {
      await IosAudioSession.releaseIfIdle(session: iosSession);
    }
    await Future.wait<void>([
      _positionCtrl.close(),
      _durationCtrl.close(),
      _playingCtrl.close(),
      _completedCtrl.close(),
      _bufferingCtrl.close(),
      _errorCtrl.close(),
    ]);
  }

  Future<void> _releaseNative() {
    final playerId = _playerId;
    if (playerId == null) return Future<void>.value();
    return _nativeRelease ??= _disposeNative(playerId);
  }

  Future<void> _disposeNative(int playerId) async {
    _instances.remove(playerId);
    _retire(playerId);
    try {
      await _channel
          .invokeMethod<void>('dispose', {'id': playerId})
          .timeout(_methodTimeout);
    } catch (error) {
      // 本地状态已摘除，原生 teardown 仍尽力而为：失败不吞掉诊断（日志里
      // 只留类型，异常文本可能带原生载荷），并清掉记忆化，让下一次释放
      // （dispose 重入、迟到的 create 回复）还能重试。
      AppLog.w(
        'player-native',
        'dispose failed playerId=$playerId (${error.runtimeType})',
      );
      _nativeRelease = null;
    }
  }

  void _handleChannelError(Object error, StackTrace stackTrace) {
    if (_disposed) return;
    _lastError = error;
    if (!_createdCompleter.isCompleted) {
      _createdCompleter.completeError(error, stackTrace);
    }
    if (!_errorCtrl.isClosed) _errorCtrl.add(error);
  }

  void _handleEvent(dynamic event) {
    if (_disposed || event is! Map) return;
    final type = event['type'] as String?;
    switch (type) {
      case 'created':
        final value = event['value'];
        if (value is num && !_createdCompleter.isCompleted) {
          _createdCompleter.complete(value.toInt());
        }
      case 'reopened':
        if (event['requestId'] != _reopenRequest) return;
        final pending = _reopenCompleter;
        if (pending == null) return;
        _reopenCompleter = null;
        if (!pending.isCompleted) pending.complete();
      case 'error':
        if (event['requestId'] != null &&
            event['requestId'] != _reopenRequest) {
          return;
        }
        final error = NativePlaybackException.fromEvent(event['value']);
        final value = event['value'];
        AppLog.d(
          'player-decoder',
          jsonEncode({
            'playerId': _playerId,
            'phase': 'failed',
            'errorCode': error.errorCode,
            'httpStatusCode': error.httpStatusCode,
            ..._safeDecoderDiagnostics(value is Map ? value['decoder'] : null),
          }),
        );
        _lastError = error;
        if (!_createdCompleter.isCompleted) {
          _createdCompleter.completeError(error);
        }
        final pendingReopen = _reopenCompleter;
        _reopenCompleter = null;
        if (pendingReopen != null && !pendingReopen.isCompleted) {
          pendingReopen.completeError(error);
        }
        if (!_errorCtrl.isClosed) _errorCtrl.add(error);
      case 'decoderInitialized':
        AppLog.d(
          'player-decoder',
          jsonEncode({
            'playerId': _playerId,
            'phase': 'initialized',
            ..._safeDecoderDiagnostics(event['value']),
          }),
        );
      case 'position':
        final value = event['value'];
        if (value is! num) return;
        _position = Duration(milliseconds: value.toInt());
        _positionCtrl.add(_position);
      case 'duration':
        final value = event['value'];
        if (value is! num) return;
        final ms = value.toInt();
        // ExoPlayer 未知时长回的是 C.TIME_UNSET（一个巨大负数），当「还不知道」处理，
        // 别把它当成真实时长往下传。
        if (ms <= 0) return;
        _duration = Duration(milliseconds: ms);
        _durationCtrl.add(_duration);
      case 'playing':
        final value = event['value'];
        if (value is! bool) return;
        _playing = value;
        _playingCtrl.add(_playing);
      case 'playWhenReady':
        final value = event['value'];
        if (value is! bool) return;
        ++_playWhenReadyGeneration;
        _playWhenReady = value;
      case 'completed':
        final value = event['value'];
        if (value is! bool) return;
        _completed = value;
        _completedCtrl.add(_completed);
      case 'buffering':
        final value = event['value'];
        if (value is! bool) return;
        _buffering = value;
        _bufferingCtrl.add(_buffering);
    }
  }
}
