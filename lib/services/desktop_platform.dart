import 'package:screen_retriever/screen_retriever.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/storage_audio_dto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:smtc_windows/smtc_windows.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../widgets/desktop_login.dart';
import 'desktop_media.dart';
import 'app_log.dart';
import 'platform_channel.dart';
import 'linux_platform.dart';

bool get isMediaDesktop =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        isMacOSDesktop);

bool get isMacOSDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

bool get isWindowsDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// iOS 与桌面共用进程内的 media_kit 播放器、Dart 侧文件通路与
/// [DesktopPlatform] 的通道契约。
///
/// 判定放在这里、而不是 `ios_platform.dart`:`ios_platform.dart` 需要 import
/// 本文件里的 [DesktopPlatform],反向再 import 会绕成一对循环依赖。
bool get isIOSPlatform =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// 打开文件时的类型筛选。
///
/// `file_selector` 的 iOS 实现只认 `uniformTypeIdentifiers`:只给 `extensions`
/// 的组会直接抛 `ArgumentError`(见 file_selector_ios 的
/// `_allowedUtiListFromTypeGroups`),UIDocumentPicker 不会退回去看扩展名。
/// 于是同一处入口按平台给两种表达,而不是在 iOS 上留一个必崩的路径。
XTypeGroup _openTypeGroup({
  required String label,
  required List<String> extensions,
  required List<String> iosTypes,
}) => isIOSPlatform
    ? XTypeGroup(label: label, uniformTypeIdentifiers: iosTypes)
    : XTypeGroup(label: label, extensions: extensions);

/// 桌面窗口只是失焦时，是否仍算「在前台」。
///
/// Flutter 3.13 起桌面端有真正的生命周期：窗口失去焦点报 `inactive`，
/// 最小化报 `hidden` / `paused`。**失焦不是退到后台** —— 窗口还在、渲染还在
/// 跑；把它当后台会让听书跟随停止翻页（鼠标点一下别的窗口，页面就不跟了）。
///
/// 管阅读页的跟随与高亮；三个桌面平台都成立。
bool desktopInactiveStillVisible(AppLifecycleState state) =>
    !(isLinuxDesktop && DesktopSystemSession.instance.blocked) &&
    (state == AppLifecycleState.resumed ||
        ((!kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.windows ||
                    defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.linux)) &&
            state == AppLifecycleState.inactive));

/// logind hints are observable, but compositor lock reliability is unverified.
class DesktopSystemSession extends ChangeNotifier {
  static final instance = DesktopSystemSession();
  bool locked = false;
  bool suspended = false;
  bool serviceAvailable = false;
  bool get blocked => locked || suspended;
  void accept(dynamic event) {
    if (event is! Map || event['value'] is! bool) return;
    final value = event['value'] as bool;
    switch (event['type']) {
      case 'locked':
        if (locked == value) return;
        locked = value;
      case 'suspend':
        if (suspended == value) return;
        suspended = value;
      case 'service':
        serviceAvailable = value;
        if (!value) AppLog.w('session', 'logind 不可用，无法保证锁屏/挂起通知');
      default:
        return;
    }
    notifyListeners();
  }

  AppLifecycleState get lifecycle => blocked
      ? AppLifecycleState.hidden
      : WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;
}

class DesktopPlatform with WindowListener {
  DesktopPlatform._();
  static final instance = DesktopPlatform._();
  static final navigatorKey = GlobalKey<NavigatorState>();
  static final readerBrightness = ValueNotifier<double>(1);
  static final fullscreen = ValueNotifier<bool>(false);
  static final maximized = ValueNotifier<bool>(false);
  final _events = <String, StreamController<dynamic>>{};
  final _players = <int, _DesktopPlayer>{};
  final _tts = FlutterTts();
  SMTCWindows? _smtc;
  String? _utterance;
  int _nextId = 1000000;
  bool _closing = false;
  Future<void> Function()? beforeClose;
  Future<void> _awakeQueue = Future.value();
  bool _readerAwake = false;
  bool _playerAwake = false;
  String? _readerSession;
  Timer? _readerTimer;

  Stream<dynamic> events(String name) =>
      (_events[name] ??= StreamController<dynamic>.broadcast()).stream;
  void _emit(String name, dynamic event) => _events[name]?.add(event);

  Future<void> initialize() async {
    if (!isWindowsDesktop && !isMacOSDesktop) return;
    MediaKit.ensureInitialized();
    await windowManager.ensureInitialized();
    PlatformChannels.invoke = invoke;
    PlatformChannels.events = events;
    windowManager.addListener(this);
    await windowManager.setPreventClose(true);
    final display = await screenRetriever.getPrimaryDisplay();
    final available = display.visibleSize ?? display.size;
    final minWidth = min(640.0, available.width);
    final minHeight = min(440.0, available.height);
    final initialWidth = (available.width * 0.80)
        .clamp(minWidth, min(1440.0, available.width * 0.92))
        .toDouble();
    final initialHeight = (available.height * 0.82)
        .clamp(minHeight, min(900.0, available.height * 0.90))
        .toDouble();
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: Size(initialWidth, initialHeight),
        minimumSize: Size(minWidth, minHeight),
        center: true,
        title: '什锦铺',
        titleBarStyle: isMacOSDesktop
            ? TitleBarStyle.normal
            : TitleBarStyle.hidden,
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
        try {
          maximized.value = await windowManager.isMaximized();
        } catch (_) {}
      },
    );
    initializeSpeech();
    if (isMacOSDesktop) return;
    // Optional system media integration must not prevent reading or startup.
    try {
      await SMTCWindows.initialize();
      _smtc = SMTCWindows();
      _smtc!.buttonPressStream.listen((button) {
        final action = switch (button) {
          PressedButton.play => 'playPause',
          PressedButton.pause => 'playPause',
          PressedButton.next => 'next',
          PressedButton.previous => 'prev',
          PressedButton.stop => 'stop',
          _ => null,
        };
        if (action != null) {
          unawaited(
            PlatformChannels.notify(
              'fqapp/native_player',
              'onNotificationAction',
              {'action': action},
            ),
          );
        }
      });
      await _smtc!.disableSmtc();
    } catch (_) {
      _smtc = null;
    }
  }

  Future<void> disposeMedia() async {
    final hosts = _players.values.toList();
    _players.clear();
    for (final host in hosts) {
      await host.dispose();
    }
  }

  /// 装配系统朗读的完成/错误回调。
  ///
  /// 回调把 flutter_tts 的完成/失败翻成 `fqapp/system_tts_events` 的 `done` /
  /// `error`,与 Android 原生实现是同一份契约。
  void initializeSpeech() {
    _tts.setCompletionHandler(() {
      final id = _utterance;
      if (id != null) {
        _utterance = null;
        _emit('fqapp/system_tts_events', {'type': 'done', 'id': id});
      }
    });
    _tts.setErrorHandler((dynamic _) {
      final id = _utterance;
      _utterance = null;
      _emit('fqapp/system_tts_events', {'type': 'error', 'id': id});
    });
  }

  Future<void> setFullscreen(bool value) async {
    try {
      await windowManager.setFullScreen(value);
    } catch (_) {}
    fullscreen.value = value;
    if (!value) {
      try {
        maximized.value = await windowManager.isMaximized();
      } catch (_) {}
    }
  }

  Future<void> minimizeWindow() async {
    if (!isWindowsDesktop) return;
    try {
      await windowManager.minimize();
    } catch (_) {}
  }

  Future<void> toggleMaximizeWindow() async {
    if (!isWindowsDesktop) return;
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {}
  }

  Future<void> closeWindow() async {
    if (!isWindowsDesktop) return;
    try {
      await windowManager.close();
    } catch (_) {}
  }

  Future<void> startWindowDragging() async {
    if (!isWindowsDesktop) return;
    try {
      await windowManager.startDragging();
    } catch (_) {}
  }

  @override
  void onWindowMaximize() {
    maximized.value = true;
  }

  @override
  void onWindowUnmaximize() {
    maximized.value = false;
  }

  @override
  void onWindowLeaveFullScreen() {
    fullscreen.value = false;
  }

  @override
  void onWindowEnterFullScreen() {
    fullscreen.value = true;
  }

  @override
  void onWindowClose() async {
    if (_closing) return;
    _closing = true;
    try {
      try {
        await beforeClose?.call();
      } catch (_) {}
      for (final host in _players.values.toList()) {
        await host.dispose();
      }
      _players.clear();
      _utterance = null;
      await _tts.stop();
      await _smtc?.disableSmtc();
      _readerTimer?.cancel();
      _readerAwake = _playerAwake = false;
      _updateAwake();
    } finally {
      await windowManager.destroy();
    }
  }

  Future<dynamic> invoke(
    String channel,
    String method,
    dynamic arguments,
  ) async {
    final args = arguments is Map ? arguments : const <dynamic, dynamic>{};
    switch (channel) {
      case 'fqapp/native_player':
        if (method == 'create') {
          MediaKit.ensureInitialized();
          final id = _nextId++;
          final host = _DesktopPlayer(
            id,
            (event) => _emit('fqapp/native_player/events', event),
          );
          _players[id] = host;
          unawaited(
            host.open(
              args['cdnUrl'] as String,
              args['keyHex'] as String,
              startPositionMs: args['startPositionMs'],
            ),
          );
          return {'playerId': id};
        }
        if (method == 'reopen') {
          // 后台切章不能新建 mpv（音频输出初始化会挂住），改为复用同一个
          // 播放器原地换源；完成时发 `reopened` 事件，由 Dart 侧等待。
          final rawId = args['id'];
          final host = rawId is num ? _players[rawId.toInt()] : null;
          if (host == null) {
            throw StateError('Player is unavailable for reopen');
          }
          unawaited(
            host.reopen(
              args['cdnUrl'] as String,
              args['keyHex'] as String,
              args['requestId'] as int,
            ),
          );
          return null;
        }
        if (method == 'setKeepScreenOn') {
          await _setAwake(player: args['on'] == true);
          return null;
        }
        if (method == 'startListenForeground') {
          final smtc = _smtc;
          if (smtc == null) return null;
          await smtc.updateMetadata(
            MusicMetadata(
              title: args['title'] as String?,
              artist: args['episode'] as String?,
              // Windows 的「正在播放」卡片同样用作品封面（issue #123）；
              // SMTC 自己按 URL 拉图，取不到就保留应用图标。
              thumbnail: switch (args['coverUrl']) {
                final String url when url.isNotEmpty => url,
                _ => null,
              },
            ),
          );
          await smtc.setIsPrevEnabled(args['hasPrev'] == true);
          await smtc.setIsNextEnabled(args['hasNext'] == true);
          await smtc.updateTimeline(
            PlaybackTimeline(
              startTimeMs: 0,
              endTimeMs: (args['durationMs'] as num?)?.toInt() ?? 0,
              positionMs: (args['positionMs'] as num?)?.toInt() ?? 0,
              minSeekTimeMs: 0,
              maxSeekTimeMs: (args['durationMs'] as num?)?.toInt() ?? 0,
            ),
          );
          await smtc.setPlaybackStatus(
            args['playing'] == true
                ? PlaybackStatus.playing
                : PlaybackStatus.paused,
          );
          await smtc.enableSmtc();
          return null;
        }
        if (method == 'stopListenForeground') {
          await _smtc?.disableSmtc();
          return null;
        }
        if (isLinuxDesktop &&
            !const {
              'dispose',
              'play',
              'pause',
              'seek',
              'setRate',
              'setVolume',
              'getPlaybackSettings',
            }.contains(method)) {
          throw PlatformException(
            code: 'unsupported_platform',
            message: method,
          );
        }
        final id = (args['id'] as num?)?.toInt();
        final host = _players[id];
        if (method == 'dispose') {
          _players.remove(id);
          await host?.dispose();
          return null;
        }
        if (host == null) {
          throw PlatformException(code: 'player_closed', message: '播放器已关闭');
        }
        if (method == 'getPlaybackSettings') {
          return {
            'volume': host.player.state.volume / 100,
            'rate': host.player.state.rate,
          };
        }
        await host.command(method, args);
        return null;
      case 'fqapp/library_backup':
        return _backup(method, args);
      case 'fqapp/local_books':
        if (method == 'pickBookFile') return pickBook();
      case 'fqapp/downloads':
        if (method == 'saveText') {
          final path = await _save(
            args['fileName'] as String,
            Uint8List.fromList(utf8.encode(args['text'] as String)),
            ['txt'],
          );
          if (path == null) {
            throw PlatformException(code: 'cancelled', message: '已取消保存');
          }
          // iOS 的分享面板写的是应用私有临时目录,不能报成「下载目录」。
          return {'path': path, 'public': !isIOSPlatform};
        }
      case 'fqapp/reader':
        return _reader(method, args);
      case 'fqapp/system_tts':
        return _speech(method, args);
      case 'fqapp/fanqie_account':
        if (isMacOSDesktop &&
            const {
              'login',
              'cancelLogin',
              'session',
              'clearSession',
            }.contains(method)) {
          return const MethodChannel('fqapp/macos').invokeMethod(method);
        }
        if (method == 'session') return DesktopLogin.session();
        if (method == 'login') {
          final context = navigatorKey.currentContext;
          if (context == null) {
            throw PlatformException(code: 'not_ready', message: '窗口尚未就绪');
          }
          return DesktopLogin.open(context);
        }
        if (method == 'cancelLogin') {
          DesktopLogin.cancel();
          return null;
        }
        if (method == 'clearSession') {
          await DesktopLogin.clearSession();
          return null;
        }
      case 'fqapp/eink-refresh':
        return false;
      case 'fqapp/volume-key':
        return null;
      case 'fqapp/fair_memory':
        return null;
    }
    throw MissingPluginException('$channel/$method');
  }

  Future<dynamic> _speech(String method, Map args) async {
    switch (method) {
      case 'engines':
        final voices = await _tts.getVoices;
        // 默认项不是真实音色:选中它时 initialize 退回 setLanguage('zh-CN'),
        // 由系统挑一个默认中文语音。
        return {
          'defaultEngine': 'windows',
          'engines': [
            {'package': 'windows', 'label': 'Windows 默认语音'},
            if (voices is List)
              for (final voice in voices)
                if (voice is Map && voice['name'] is String)
                  {
                    'package': jsonEncode({
                      'name': voice['name'],
                      'locale': voice['locale'],
                    }),
                    'label': '${voice['name']} (${voice['locale']})',
                  },
          ],
        };
      case 'initialize':
        await _tts.stop();
        _utterance = null;
        final engine = args['engine'];
        if (engine is String && engine.startsWith('{')) {
          final voice = (jsonDecode(engine) as Map).cast<String, String>();
          await _tts.setVoice(voice);
        } else {
          await _tts.setLanguage('zh-CN');
        }
        // Windows flutter_tts adds the SAPI 0.5 baseline internally.
        final rate = (args['rate'] as num?)?.toDouble() ?? 1;
        await _tts.setSpeechRate(rate - .5);
        return 300;
      case 'speak':
        _utterance = args['id'] as String;
        final result = await _tts.speak(args['text'] as String);
        if (result == 0) {
          throw PlatformException(
            code: 'tts_failed',
            message: 'Windows 语音不可用，请安装中文语音',
          );
        }
        return null;
      case 'setVolume':
        // flutter_tts expects 0.0-1.0; the media slider already sends 0..1.
        await _tts.setVolume(
          ((args['volume'] as num?)?.toDouble() ?? 1)
              .clamp(0.0, 1.0)
              .toDouble(),
        );
        return null;
      case 'pause':
        // Android's native pause stops the engine but keeps audio focus. The
        // shared flutter_tts path has no separate pause, so stopping the
        // current utterance and clearing it is equivalent; the session/focus
        // stays put until stopListenForeground releases it (AudioSessionBridge).
        _utterance = null;
        await _tts.stop();
        return null;
      case 'stop':
      case 'shutdown':
        _utterance = null;
        await _tts.stop();
        return null;
      case 'settings':
        if (isMacOSDesktop) {
          await Process.run('open', [
            'x-apple.systempreferences:com.apple.Accessibility-Settings.extension',
          ]);
        } else {
          await Process.run('explorer.exe', ['ms-settings:speech']);
        }
        return null;
    }
    throw MissingPluginException(method);
  }

  Future<dynamic> _reader(String method, Map args) async {
    if (isLinuxDesktop &&
        (method == 'setImmersive' || method == 'setBrightness')) {
      throw PlatformException(
        code: 'unsupported_platform',
        message: 'Linux does not provide this Android device control',
      );
    }
    switch (method) {
      case 'start':
        _readerSession = args['session'] as String?;
        _readerTimer?.cancel();
        _readerTimer = Timer.periodic(
          const Duration(minutes: 1),
          (_) => _emit('fqapp/reader/events', _readerStatus()),
        );
        if (!isLinuxDesktop) _setBrightness(args['brightness']);
        return _readerStatus();
      case 'setBrightness':
        _setBrightness(args['brightness']);
        return true;
      case 'keepScreenOn':
        await _setAwake(reader: args['on'] == true);
        return null;
      case 'stop':
      case 'suspend':
        _readerTimer?.cancel();
        readerBrightness.value = 1;
        await _setAwake(reader: false);
        return null;
      case 'setImmersive':
        return null;
      case 'pickFont':
        final file = await openFile(
          acceptedTypeGroups: [
            _openTypeGroup(
              label: '字体',
              extensions: ['ttf', 'otf', 'ttc'],
              iosTypes: ['public.font'],
            ),
          ],
        );
        if (file == null) return null;
        if (await file.length() > 32 * 1024 * 1024) {
          throw PlatformException(code: 'file_size', message: '字体不能超过 32 MB');
        }
        final root = await getApplicationSupportDirectory();
        final fonts = await Directory(
          '${root.path}/fonts',
        ).create(recursive: true);
        final target = File(
          '${fonts.path}/${DateTime.now().microsecondsSinceEpoch}-${_safeName(file.name)}',
        );
        await File(file.path).copy(target.path);
        return {'path': target.path, 'name': file.name};
    }
    if (isLinuxDesktop) {
      throw PlatformException(code: 'unsupported_platform', message: method);
    }
    return null;
  }

  void _setBrightness(dynamic raw) {
    final value = raw is num ? raw.toDouble() : -1.0;
    readerBrightness.value = value < 0 ? 1 : value.clamp(.05, 1);
  }

  Map<String, dynamic> _readerStatus() => {
    'session': _readerSession,
    'timestamp': DateTime.now().millisecondsSinceEpoch,
    if (!isLinuxDesktop) 'systemBrightness': 1.0,
  };
  Future<void> _setAwake({bool? reader, bool? player}) {
    final request = _awakeQueue.then((_) async {
      final oldReader = _readerAwake, oldPlayer = _playerAwake;
      _readerAwake = reader ?? oldReader;
      _playerAwake = player ?? oldPlayer;
      try {
        await _updateAwake();
      } catch (_) {
        _readerAwake = oldReader;
        _playerAwake = oldPlayer;
        rethrow;
      }
    });
    _awakeQueue = request.catchError((Object _) {});
    return request;
  }

  Future<void> _updateAwake() async {
    if (isLinuxDesktop) {
      await const MethodChannel('fqapp/desktop_session').invokeMethod<void>(
        'setKeepScreenOn',
        {'on': _readerAwake || _playerAwake},
      );
      return;
    }
    if (isIOSPlatform) {
      // iOS 只有一个进程级亮屏开关,reader/player 两份投票已经在 _setAwake
      // 里合成为一个值:某一方撤回自己的票,不能让另一方的常亮跟着一起没。
      if (_readerAwake || _playerAwake) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
      return;
    }
    final call = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<Uint32 Function(Uint32), int Function(int)>(
          'SetThreadExecutionState',
        );
    call(0x80000000 | (_readerAwake || _playerAwake ? 3 : 0));
  }

  String _safeName(String name) =>
      name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
  Future<String?> _save(
    String name,
    Uint8List bytes,
    List<String> extensions,
  ) async {
    // iOS 没有「另存为」面板(file_selector_ios 没实现 getSaveLocation),
    // 改成写临时文件再弹系统分享面板,由用户决定存到「文件」、发出去还是
    // 取消。返回的是分享文件在**应用私有临时目录**里的路径,调用方不能把
    // 它当成「下载目录」。
    if (isIOSPlatform) {
      return const MethodChannel('fqapp/ios_files').invokeMethod<String>(
        'saveFile',
        {'name': _safeName(name), 'bytes': bytes},
      );
    }
    final location = await getSaveLocation(
      suggestedName: _safeName(name),
      acceptedTypeGroups: [XTypeGroup(label: '文件', extensions: extensions)],
    );
    if (location == null) return null;
    if (isLinuxDesktop) {
      if (!await _saveLinux(location.path, bytes)) return null;
    } else {
      await XFile.fromData(bytes, name: name).saveTo(location.path);
    }
    return location.path;
  }

  Future<bool> _saveLinux(String path, Uint8List bytes) async {
    final libc = DynamicLibrary.process();
    final open = libc
        .lookupFunction<
          Int32 Function(Pointer<Utf8>, Int32, Uint32),
          int Function(Pointer<Utf8>, int, int)
        >('open');
    final close = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
      'close',
    );
    final errno = libc
        .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
          '__errno_location',
        );
    // Linux open flags: write-only, no symlink following, nonblocking, close-on-exec.
    const flags = 0x1 | 0x20000 | 0x800 | 0x80000;
    final nativePath = path.toNativeUtf8();
    int fd;
    var existing = false;
    try {
      fd = open(
        nativePath,
        flags | 0x40 | 0x80,
        0x1b6,
      ); // O_CREAT | O_EXCL, 0666
      if (fd < 0 && errno().value == 17) {
        // EEXIST
        existing = true;
        fd = open(nativePath, flags, 0);
      }
      if (fd < 0) {
        throw FileSystemException('无法打开保存文件', path, OSError('', errno().value));
      }
    } finally {
      malloc.free(nativePath);
    }
    try {
      // Pin the opened inode: a replaced path must never redirect this write.
      final file = File('/proc/self/fd/$fd');
      final before = await file.stat();
      if (before.type != FileSystemEntityType.file) {
        throw FileSystemException('只能保存到普通文件', path);
      }
      if (existing) {
        final context = navigatorKey.currentContext;
        if (context == null || !context.mounted) {
          throw PlatformException(code: 'not_ready', message: '窗口尚未就绪');
        }
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('覆盖已有文件？'),
            content: Text('文件已存在，覆盖后无法撤销：\n$path'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('覆盖'),
              ),
            ],
          ),
        );
        if (confirmed != true) return false;
      }
      final after = await file.stat();
      if (await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file ||
          await Link(file.path).target() !=
              await File(path).resolveSymbolicLinks() ||
          before.size != after.size ||
          before.modified != after.modified ||
          before.changed != after.changed ||
          before.mode != after.mode) {
        throw PlatformException(
          code: 'file_changed',
          message: '目标文件已变化，请重新选择保存位置',
        );
      }
      await file.writeAsBytes(bytes, flush: true);
      if (await Link(file.path).target() !=
          await File(path).resolveSymbolicLinks()) {
        throw PlatformException(code: 'file_changed', message: '保存期间目标文件已被替换');
      }
      return true;
    } finally {
      close(fd);
    }
  }

  Future<Directory> _captureDirectory() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/fanqie_capture').create(recursive: true);
  }

  bool _validPart(String name) =>
      RegExp(r'^part-[0-9]+-[a-fA-F0-9-]+\.json$').hasMatch(name);
  Future<dynamic> _backup(String method, Map args) async {
    switch (method) {
      case 'saveBackup':
        return await _save(args['name'] as String, args['bytes'] as Uint8List, [
              'json',
            ]) !=
            null;
      case 'openBackup':
        final selected = await openFile(
          acceptedTypeGroups: [
            _openTypeGroup(
              label: '备份文件',
              extensions: ['json'],
              iosTypes: ['public.json'],
            ),
          ],
        );
        if (selected == null) return null;
        if (await selected.length() > 128 * 1024 * 1024) {
          throw PlatformException(code: 'file_size', message: '备份文件过大');
        }
        return selected.readAsBytes();
      case 'storeFanqieCapture':
        final root = await _captureDirectory();
        final temp = File('${root.path}/latest.tmp');
        await temp.writeAsBytes(args['bytes'] as Uint8List, flush: true);
        await temp.rename('${root.path}/latest.json');
        return true;
      case 'latestFanqieCapture':
        final root = await _captureDirectory();
        final file = File('${root.path}/latest.json');
        return await file.exists() ? file.readAsBytes() : null;
      case 'storeFanqieCapturePart':
        final root = await _captureDirectory();
        final random = Random.secure();
        final suffix = List.generate(
          12,
          (_) => random.nextInt(16).toRadixString(16),
        ).join();
        final name =
            'part-${DateTime.now().microsecondsSinceEpoch}-$suffix.json';
        await File(
          '${root.path}/$name',
        ).writeAsBytes(args['bytes'] as Uint8List, flush: true);
        return name;
      case 'readFanqieCapturePart':
        final name = args['name'] as String;
        if (!_validPart(name)) {
          throw PlatformException(code: 'invalid_part', message: '分卷名称无效');
        }
        final root = await _captureDirectory();
        final file = File('${root.path}/$name');
        return await file.exists() ? file.readAsBytes() : null;
      case 'exportFanqieCapture':
        if (!RustLib.instance.initialized) {
          throw PlatformException(
            code: 'rust_unavailable',
            message: '原生核心未初始化，无法导出采集归档',
          );
        }
        final root = await _captureDirectory();
        final partNames = (args['parts'] as List).cast<String>().toSet();
        for (final name in partNames) {
          if (!_validPart(name)) throw PlatformException(code: 'invalid_part');
        }
        final entries = <ZipEntryInputDto>[
          ZipEntryInputDto(
            name: 'capture.json',
            bytes: args['bytes'] as Uint8List,
          ),
          for (final name in partNames)
            ZipEntryInputDto(
              name: name,
              bytes: await File('${root.path}/$name').readAsBytes(),
            ),
        ];
        final zipped = await rust.createZipBytesNative(entries: entries);
        return await _save(args['name'] as String, zipped, ['zip']) != null;
    }
    throw MissingPluginException(method);
  }

  Future<Map<String, dynamic>?> pickBook() async {
    final file = await openFile(
      acceptedTypeGroups: [
        _openTypeGroup(
          label: '本地书籍',
          extensions: ['txt', 'epub'],
          iosTypes: ['public.plain-text', 'org.idpf.epub-container'],
        ),
      ],
    );
    if (file == null) return null;
    if (await file.length() > 32 * 1024 * 1024) {
      throw PlatformException(code: 'file_size', message: '书籍不能超过 32 MB');
    }
    final bytes = await file.readAsBytes();
    return {'name': file.name, 'bytes': bytes};
  }
}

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
