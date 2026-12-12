part of 'desktop_platform.dart';

/// `create` 下发的续播起点（`startPositionMs`，> 0 才有）落到 media_kit 的
/// [Media.start] 上。
///
/// media_kit 在 mpv 的 on_load 钩子里把它设成 `start` 属性，即 prepare 前生效，
/// 与 Android 端约定一致；Dart 侧 `NativePlayer` 也已按起点显示进度和弹幕锚点。
/// 加密流走本地 CENC 代理，起点处的读取是普通的 `Range: bytes=N-` 请求，
/// 与拖动进度条走同一条路。
Media desktopPlaybackMedia(String uri, Object? startPositionMs) {
  final startMs = startPositionMs is num ? startPositionMs.toInt() : 0;
  return Media(
    uri,
    start: startMs > 0 ? Duration(milliseconds: startMs) : null,
  );
}

const desktopPlayerDiagnostics = bool.fromEnvironment(
  'FQAPP_PLAYER_DIAGNOSTICS',
);

class _DesktopPlayer {
  _DesktopPlayer(this.id, this.emit) {
    void event(String type, dynamic value) {
      if (!disposed && !_reopening) {
        emit({'playerId': id, 'type': type, 'value': value});
      }
    }

    subscriptions.addAll([
      player.stream.position.listen((v) => event('position', v.inMilliseconds)),
      player.stream.duration.listen((v) => event('duration', v.inMilliseconds)),
      player.stream.playing.listen((v) {
        AppLog.d('desktop-player', 'id=$id playing=$v');
        event('playing', v);
      }),
      player.stream.buffering.listen((v) => event('buffering', v)),
      player.stream.completed.listen((v) => event('completed', v)),
      player.stream.error.listen((message) {
        // 界面只给通用提示；原始错误（解码器、HTTP 状态、解密）留在日志里排查。
        AppLog.w('desktop-player', 'id=$id mpv error: $message');
        event('error', {'message': '媒体播放失败，请重试或切换清晰度'});
      }),
      // 默认只有 error 级会到这里；诊断构建放宽到 info，能看到开流、
      // 选轨、编码格式、硬解是否生效等起播过程。
      player.stream.log.listen(
        (log) => AppLog.d(
          'mpv',
          'id=$id [${log.prefix}] ${log.level}: ${log.text.trimRight()}',
        ),
      ),
    ]);
  }
  final int id;
  final void Function(Map<String, dynamic>) emit;
  final player = Player(
    configuration: const PlayerConfiguration(
      logLevel: desktopPlayerDiagnostics ? MPVLogLevel.info : MPVLogLevel.error,
    ),
  );
  final subscriptions = <StreamSubscription<dynamic>>[];
  final ready = Completer<void>();
  DesktopMedia? media;
  bool disposed = false;
  bool _reopening = false;
  Future<void> _reopenQueue = Future<void>.value();
  Future<void> open(String url, String key, {Object? startPositionMs}) async {
    ready.future.ignore();
    try {
      var playbackUrl = url;
      if (key.isNotEmpty) {
        final session = await DesktopMedia.open(url, key);
        if (disposed) {
          session.close();
          return;
        }
        media = session;
        playbackUrl = session.url;
      }
      // Plain audio/video follows the original URI player contract. Some
      // public audio origins return 200 only and must not require CENC Range I/O.
      if (disposed) return;
      await player.open(
        desktopPlaybackMedia(playbackUrl, startPositionMs),
        play: false,
      );
      AppLog.d('desktop-player', 'id=$id opened paused');
      if (disposed) return;
      ready.complete();
      emit({'playerId': id, 'type': 'created', 'value': id});
    } catch (error) {
      if (!ready.isCompleted) ready.completeError(StateError('无法打开媒体'));
      final value = desktopOpenFailure(id, error);
      if (!disposed) {
        emit({'playerId': id, 'type': 'error', 'value': value});
      }
      media?.close();
    }
  }

  /// 复用当前 mpv 实例换源，新源打开后才释放旧代理会话。
  ///
  /// 这条路径专门给 iOS 后台用：后台新建 `Player()` 会卡在音频输出初始化
  /// （实测 25 秒超时都回不来），而同一个实例 `open()` 新地址是可行的。
  Future<void> reopen(String url, String key, int request) {
    final operation = _reopenQueue.then((_) => _reopen(url, key, request));
    _reopenQueue = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _reopen(String url, String key, int request) async {
    if (disposed) return;
    DesktopMedia? nextMedia;
    final previousMedia = media;
    _reopening = true;
    try {
      var playbackUrl = url;
      if (key.isNotEmpty) {
        final session = await DesktopMedia.open(url, key);
        nextMedia = session;
        if (disposed) {
          session.close();
          return;
        }
        playbackUrl = session.url;
      }
      if (disposed) return;
      await player.open(desktopPlaybackMedia(playbackUrl, null), play: false);
      AppLog.d('desktop-player', 'id=$id reopened paused');
      if (disposed) return;
      media = nextMedia;
      previousMedia?.close();
      _reopening = false;
      for (final entry in {
        'position': player.state.position.inMilliseconds,
        'duration': player.state.duration.inMilliseconds,
        'playing': false,
        'playWhenReady': false,
        'completed': false,
      }.entries) {
        emit({'playerId': id, 'type': entry.key, 'value': entry.value});
      }
      emit({
        'playerId': id,
        'type': 'reopened',
        'value': id,
        'requestId': request,
      });
    } catch (error) {
      nextMedia?.close();
      final value = desktopOpenFailure(id, error);
      if (!disposed) {
        emit({
          'playerId': id,
          'type': 'error',
          'value': value,
          'requestId': request,
        });
      }
    } finally {
      _reopening = false;
      if (disposed) nextMedia?.close();
    }
  }

  Future<void> command(String method, Map args) async {
    await ready.future;
    if (disposed) return;
    AppLog.d('desktop-player', 'id=$id command=$method');
    switch (method) {
      case 'play':
        await player.play();
        emit({'playerId': id, 'type': 'playWhenReady', 'value': true});
      case 'pause':
        await player.pause();
        emit({'playerId': id, 'type': 'playWhenReady', 'value': false});
      case 'seek':
        await player.seek(
          Duration(milliseconds: (args['positionMs'] as num).toInt()),
        );
      case 'setRate':
        await player.setRate((args['rate'] as num).toDouble());
      case 'setVolume':
        await player.setVolume(
          (args['volume'] as num).toDouble().clamp(0, 1) * 100,
        );
      default:
        throw MissingPluginException(method);
    }
  }

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    if (!ready.isCompleted) ready.complete();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    try {
      await player.dispose();
    } finally {
      media?.close();
    }
  }
}
