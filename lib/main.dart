import 'services/audio_downloader.dart';
import 'widgets/desktop_app_frame.dart';
import 'widgets/desktop_shell_scope.dart';
import 'services/native_player.dart';
import 'services/desktop_platform.dart';
import 'services/platform_channel.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'dart:async';

import 'services/linux_platform.dart';
import 'services/ios_platform.dart';

import 'pages/home_page.dart';
import 'pages/api_service_page.dart';
import 'pages/audio_page.dart';
import 'pages/cached_books_page.dart';
import 'pages/library_page.dart';
import 'pages/mine_page.dart';
import 'pages/settings_page.dart';
import 'services/app_log.dart';
import 'services/frame_stats.dart';
import 'services/shell_visibility.dart';
import 'services/app_theme.dart';
import 'services/appearance_prewarm.dart';
import 'services/ai_reading/ai_controller.dart';
import 'services/audio_download_store.dart';
import 'services/audio_floating_routes.dart';
import 'services/audio_preferences.dart';
import 'services/backend_service.dart';
import 'services/boss_key_preferences.dart';
import 'services/boss_key_service.dart';
import 'services/chapter_cache_store.dart';
import 'services/network_proxy_preferences.dart';
import 'services/fanqie_account_service.dart';
import 'services/fair_memory.dart';
import 'services/connectivity_status.dart';
import 'services/home_feed_cache.dart';
import 'services/haptic_preferences.dart';
import 'services/library_store.dart';
import 'services/rank_cache.dart';
import 'services/reader_bookmark_store.dart';
import 'services/reader_underline_store.dart';
import 'services/reading_goal_preferences.dart';
import 'services/system_share.dart';
import 'services/poster_cache.dart';
import 'services/shelf_group_store.dart';
import 'services/shelf_store.dart';
import 'services/shelf_view_store.dart';
import 'services/third_party_licenses.dart';
import 'widgets/adaptive_nav_rail.dart';
import 'widgets/lazy_indexed_stack.dart';
import 'widgets/dock_auto_hide.dart';
import 'widgets/responsive_layout.dart';
import 'widgets/shell_dock.dart';
import 'widgets/home/home_design.dart';
import 'widgets/home/home_skeleton.dart';

part 'root_shell.dart';

Future<void> main() async {
  // 绑定初始化与 runApp 必须处在同一个 Zone：此前 `ensureInitialized` 在
  // Zone 外、`runApp` 在 `runZonedGuarded` 里，Flutter 每次冷启动都会断言
  // 「Zone mismatch」并把它当成框架异常抛出来（真机 app.log 每次启动一条
  // `[E] framework: Zone mismatch`，2026-10-25），把真正的异常淹没在启动
  // 噪声里。因此整条启动流程收进同一个受保护的 Zone。
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // 装配失败不许挡住界面：记一条错误后照常 runApp，各页面自行退化。
    try {
      await _prepareRuntime();
    } catch (error, stack) {
      AppLog.e('main', '启动装配失败，继续挂载界面', error: error, stack: stack);
    }
    // 首帧主题：本地数据还没读完就画骨架，会让「系统浅色 + 应用内强制深色 /
    // 墨水屏」的用户先闪一整屏浅色。外观偏好只有几个键，读它比整包本地数据
    // 快得多，所以先单独预热一次，再进 runApp。
    //
    // 但这条 I/O 走平台通道，不能无上限地挡住 runApp：超时就用默认值启动，
    // `_loadLocalData` 后面还会再读一次并纠正。
    await primeWithBudget(const Duration(milliseconds: 300));
    runApp(const ProviderScope(child: FqApp()));
  }, (error, stack) => AppLog.e('zone', '未捕获异步异常', error: error, stack: stack));
}

/// `runApp` 之前的运行时装配：桌面窗口回调、应用内日志、分享与 Rust 日志的桥。
/// 这些都不决定界面能不能起来，所以失败只记日志（见 [main]）。
Future<void> _prepareRuntime() async {
  registerPortedUiLicenses();
  if (isLinuxDesktop) await LinuxPlatform.install();
  if (isWindowsDesktop || isMacOSDesktop) {
    await DesktopPlatform.instance.initialize();
  }
  // iOS 没有原生播放器通道也没有窗口管理器:把 fqapp/native_player 接到
  // 进程内的 media_kit,文件通路接到 Dart 侧实现(见 ios_platform.dart)。
  if (isIOSPlatform) await IosPlatform.install();
  // 应用内日志：接管 debugPrint 与 FlutterError.onError，未处理异步异常由
  // [main] 的 runZonedGuarded 捕获；文件持久化异步开启，失败只退回内存模式。
  AppLog.instance.install();
  unawaited(AppLog.instance.startPersistence());
  // 帧耗时采样（debug/profile）：真机上唯一能拿到 UI/raster 拆分的手段。
  // release 里 install() 直接返回，不产生任何开销。
  FrameStats.install();
  // 系统分享走 Android 的 Intent.ACTION_SEND。
  // 插件回 false 表示没能调起选择器（没有可分享的应用），必须原样返回。
  SharePlusLite.handler = ({required title, required text}) async {
    final launched = await const AppMethodChannel(
      'fqapp/share',
    ).invokeMethod<bool>('shareText', {'title': title, 'text': text});
    return launched ?? false;
  };
  // Rust 核心日志的读取入口：日志页「Rust」视图读 runtime_dir/rust.log。
  // 核心只在 Android 落盘（桌面/测试构建不装 logger），读不到时页面给空态。
  RustLogSource.reader = BackendService.instance.readRustLog;
  if (isMediaDesktop) {
    DesktopPlatform.instance.beforeClose = LinuxPlatform.beforeClose =
        () async {
          try {
            try {
              await BossKeyService.instance.shutdown();
            } catch (error, stack) {
              AppLog.w('exit', '退出前注销老板键失败', error: error, stack: stack);
            }
            AudioDownloader.instance.pauseAll();
            await FairMemoryService.instance.flushForExit();
            try {
              if (isMediaDesktop) await NativePlayer.pauseOthers();
            } catch (error, stack) {
              // 退出路径继续往下走，但失败要留痕：否则「关闭后还有声音」无从查起。
              AppLog.w('exit', '退出前暂停播放器失败', error: error, stack: stack);
            }
            try {
              await BackendService.instance.stop();
            } catch (error, stack) {
              AppLog.w('exit', '退出前停止后端失败', error: error, stack: stack);
            }
          } finally {
            await Hive.close();
          }
        };
  }
}

Future<void> _initializeLocalData() {
  final initialization = _loadLocalData();
  if (isLinuxDesktop) LinuxPlatform.localDataInitialization = initialization;
  return initialization;
}

Future<void> _loadLocalData() async {
  await Hive.initFlutter();
  // 以下初始化互相独立（各开各的 box / 各读各的配置），串行等只会把
  // 磁盘 I/O 叠加到冷启动里；并行发起，失败语义与串行时一致：必需项
  // （书架/历史）失败仍使启动失败，可选项各自吞错退化。
  Future<void> optional(Future<void> Function() run) async {
    try {
      await run();
    } catch (error, stack) {
      // 可选项失败时启动照常继续，但必须留下可检索的记录，否则一个永远
      // 打不开的可选 box 会以「某功能默默不生效」的形式表现出来。
      AppLog.w('startup', '可选本地数据初始化失败，已跳过', error: error, stack: stack);
    }
  }

  // SharedPreferences 与各存储原本串在并行段之后：闸门要等它们依次返回，
  // 冷启动因此多出一轮顺序 I/O。并入并行段后，闸门时长从「两段串行」变成
  // 「取最慢的一段」——等待感来自最慢的那项，不是项数之和（#318）。
  final spFuture = SharedPreferences.getInstance();

  await Future.wait<void>([
    // Load before interactive pages mount, so a saved opt-out applies at launch.
    optional(HapticPreferences.instance.load),
    LibraryStore.instance.init(),
    // The 加入书架 collection is optional data: a failure here must not block
    // startup, which is why it shares the retryable bootstrap with the history.
    ShelfStore.instance.init(),
    // 书架分组与视图偏好都在书架数据之后装配：页面首帧就能读到版式，
    // 分组只在就绪后参与筛选（未就绪时读 API 安全降级）。两者都是可选数据，
    // 打不开时页面退化为「全部 / 默认版式」而不是拖住启动。
    optional(ShelfGroupStore.instance.init),
    optional(ShelfViewStore.instance.load),
    // 首页 feed 的冷启动缓存也是可选数据：打不开就当没有缓存，
    // 首页退化为先加载再显示，其余行为不变。
    optional(() async {
      HomeFeedCache.hiveReady = true;
      await HomeFeedCache.instance.warmUp();
      // HomeFeedCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 榜单缓存同理：开箱失败只是退化为每次现拉。
    optional(() async {
      RankCache.hiveReady = true;
      await RankCache.instance.warmUp();
      // RankCache 自己把「不可用」当成「没有缓存」处理。
    }),
    // 听书音频离线记录箱：只在就绪时才查离线命中。
    optional(HiveAudioDownloadStore.instance.warmUp),
    // AI 设置/缓存/反馈箱：失败只让 AI 功能退化，不能拖住阅读。
    optional(AiReadingController.instance.init),
    // SharedPreferences 是启动链上的必要项，prefs 读失败即启动失败(失败页 + 重试)。
    spFuture,
  ]);
  unawaited(optional(AudioPreferences.instance.load));
  unawaited(optional(ReadingGoalPreferences.instance.load));
  unawaited(optional(ChapterCacheStore.instance.warmUp));
  unawaited(optional(ReaderBookmarkStore.instance.warmUp));
  unawaited(optional(ReaderUnderlineStore.instance.warmUp));
  // 番茄账号的自动同步开关与上次同步时间：只读本地偏好，真正的网络同步
  // 等后端就绪后由 autoSyncIfDue 触发，失败只记日志。
  unawaited(optional(FanqieAccountService.instance.initialize));
  // 书架变动即上行（对齐官方：书架是账号上的东西）。挂在这里而不是在
  // ShelfStore 里直接依赖账号服务，见 ShelfStore.onRemoteChange 的注释。
  ShelfStore.onRemoteChange = (added, removed) {
    unawaited(
      FanqieAccountService.instance.pushShelf(add: added, remove: removed),
    );
  };
  // Until the saved profile loads, retain history so a startup write cannot
  // turn old cloud records into deletions.
  LibraryStore.instance.keepHistoryForSync = true;
  // 桌面端老板键偏好与全局热键监听：可选能力，失败只退化为未启用。
  if (isMediaDesktop) {
    unawaited(
      optional(() async {
        await BossKeyPreferences.instance.load();
        await BossKeyService.instance.initialize();
      }),
    );
  }
  // 离线缓存的网络门（官方 onNetChangeCheck）：断网/只剩计费链路时
  // 自动暂停下载队列，半成品保留。监听失败只退化为「无自动暂停」。
  try {
    Connectivity().onConnectivityChanged.listen((results) {
      final view = foldConnectivity(results);
      AudioDownloader.instance.updateConnectivity(
        online: view.online,
        metered: view.metered,
      );
    });
  } catch (_) {
    // 监听连通性只为自动暂停下载；拿不到不构成启动失败，但值得留一条记录，
    // 否则「断网没自动暂停」会被当成下载器自己的 bug。
    AppLog.w('startup', '连通性监听注册失败，自动暂停下载不可用');
  }
  // 海报缓存的字节预算清扫：超额时删最旧的图。失败不影响任何页面。
  unawaited(PosterCache.instance.enforceBudget());
  // 小米澎湃 OS 公平运行内存：注册 TRIM/KILL 通道回调。必须在启动时构造，
  // 否则广播到达时 Dart 侧还没有处理函数，原生侧只能按“未处理”回。
  FairMemoryService.instance.init();
  final sp = await spFuture;
  // Note: Optional preference schemas cannot block local data startup; see
  // .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md.
  final savedTheme = sp.get(themeModeKey);
  themeModeNotifier.value = themeModeFromName(
    savedTheme is String ? savedTheme : null,
  );
  // 墨水屏模式与深色模式同为可选偏好：读不到退化为关闭，不拖住启动。
  einkModeNotifier.value = sp.getBool(einkModeKey) ?? false;
  // OLED 纯黑与墨水屏互斥；两个旧值同时为 true 时墨水屏优先。
  oledModeNotifier.value = sp.getBool(oledModeKey) ?? false;
}

class FqApp extends StatefulWidget {
  const FqApp({super.key});

  @override
  State<FqApp> createState() => _FqAppState();
}

class _FqAppState extends State<FqApp> {
  // Official tabbar + 18dp applies on every page. Our bottom chrome is a
  // floating dock: 54 high with a 12dp gap in the archive style (issue #478).
  // 72 keeps the floating audio pill clear; the desktop shell has no bottom bar.
  final _audioRoutes = AudioFloatingRoutes(
    defaultBottomInset: isWindowsDesktop ? 0 : 72,
  );
  final _desktopRoutes = DesktopRouteObserver();
  // Desktop fullscreen reparents the content; keep the playback owner alive.
  final _audioScopeKey = GlobalKey();
  final _navigatorKey = isMediaDesktop
      ? DesktopPlatform.navigatorKey
      : GlobalKey<NavigatorState>();
  final _localDataReady = Completer<void>();

  void _onLocalDataReady() {
    if (!_localDataReady.isCompleted) _localDataReady.complete();
    // Local stores are ready; the service starts the backend itself before the
    // optional pull, so an automatic sync cannot merge into unopened boxes.
    unawaited(FanqieAccountService.instance.autoSyncIfDue());
  }

  Future<RecentListen?> _loadRecentListenWhenReady() async {
    // Keep the Navigator and playback owner mounted during startup/retries,
    // but read history only after the local stores have opened successfully.
    await _localDataReady.future;
    if (!mounted) return null;
    return loadRecentListen();
  }

  @override
  void dispose() {
    if (!_localDataReady.isCompleted) _localDataReady.complete();
    BackendService.instance.cancelStartupTimeout();
    _audioRoutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: einkModeNotifier,
          builder: (context, eink, _) {
            return ValueListenableBuilder<bool>(
              valueListenable: oledModeNotifier,
              builder: (context, oled, _) {
                // 墨水屏强制浅色纯黑白：深色反白在墨水屏上残影最重。
                final effectiveMode = eink ? ThemeMode.light : mode;
                return MaterialApp(
                  navigatorKey: _navigatorKey,
                  navigatorObservers: [
                    _audioRoutes,
                    if (isWindowsDesktop) _desktopRoutes,
                  ],
                  builder: (context, child) {
                    final palette = HomePalette.of(context);
                    final playback = AudioPlaybackScope(
                      key: _audioScopeKey,
                      navigatorKey: _navigatorKey,
                      recentListen: _loadRecentListenWhenReady,
                      child: child ?? const SizedBox.shrink(),
                    );
                    return AnnotatedRegion<SystemUiOverlayStyle>(
                      // Routes without an AppBar need a live fallback above
                      // the Navigator; the covered root route cannot paint
                      // its style. Reader/video annotations still override
                      // this default.
                      value:
                          (palette.dark
                                  ? SystemUiOverlayStyle.light
                                  : SystemUiOverlayStyle.dark)
                              .copyWith(
                                statusBarColor: palette.canvas,
                                systemNavigationBarColor: palette.canvas,
                                systemNavigationBarDividerColor: palette.canvas,
                                systemNavigationBarIconBrightness: palette.dark
                                    ? Brightness.light
                                    : Brightness.dark,
                              ),
                      child: AudioFloatingRouteScope(
                        routes: _audioRoutes,
                        child: isWindowsDesktop
                            ? DesktopAppFrame(child: playback)
                            : playback,
                      ),
                    );
                  },
                  title: '什锦铺',
                  debugShowCheckedModeBanner: false,
                  // OLED 纯黑只在深色下生效（浅色时 createTheme 直接忽略）。
                  theme: _theme(Brightness.light, eink: eink, oled: oled),
                  darkTheme: _theme(Brightness.dark, eink: eink, oled: oled),
                  themeMode: effectiveMode,
                  // 全 App 文案是中文，系统文本菜单（复制/粘贴/全选）与 Material
                  // 内置文案也必须跟着中文：缺 delegates 时一律回退英文（#79）。
                  locale: const Locale('zh', 'CN'),
                  supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
                  localizationsDelegates: GlobalMaterialLocalizations.delegates,
                  home: AppBootstrap(
                    onReady: _onLocalDataReady,
                    child: const RootShell(),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  ThemeData _theme(
    Brightness brightness, {
    bool eink = false,
    bool oled = false,
  }) => AppTheme.createTheme(brightness, einkMode: eink, oledMode: oled);
}

/// Opens local data before any page can access LibraryStore's boxes. Failed
/// initialization is retryable without clearing or replacing the user's data.
/// See .agents/notes/implemented/bug-fix/2026-09-17-reviewed-runtime-boundaries.md.
///
/// The backend starts concurrently with local-data init instead of waiting for
/// it (the two chains are independent: the backend only needs the asset bundle
/// + app dir, never Hive/SharedPrefs stores). The backend future is
/// deliberately NOT awaited here: RootShell awaits the same shared future
/// (BackendService.start is idempotent) and owns backend-error UI.
class AppBootstrap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onReady;

  const AppBootstrap({super.key, required this.child, this.onReady});

  @override
  State<AppBootstrap> createState() => _AppBootstrapState();
}

class _AppBootstrapState extends State<AppBootstrap> {
  bool _initializing = false;
  bool _ready = false;
  bool _failed = false;
  Future<void>? _backendFuture;

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    if (_initializing || _ready) return;
    setState(() {
      _initializing = true;
      _failed = false;
    });
    // Start the backend before awaiting local data (see class doc): the
    // two chains run concurrently; a retry must not start it twice.
    _backendFuture ??= BackendService.instance.start();
    // Attach a no-op error handler so a backend failure is never reported
    // as an unhandled async error if RootShell never mounts to await the
    // same future (e.g. local-data init keeps failing). RootShell awaiting
    // the original future still observes the error.
    unawaited(_backendFuture?.then<void>((_) {}, onError: (_) {}));
    try {
      await _initializeLocalData();
      widget.onReady?.call();
      if (mounted) {
        setState(() => _ready = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(
            LibraryStore.instance.maintainReadTime().catchError((
              Object error,
              StackTrace stack,
            ) {
              AppLog.w('startup', '阅读时长清理失败', error: error, stack: stack);
            }),
          );
        });
      }
    } catch (_) {
      // 这里不写日志：启动失败发生在持久化开启之前，而 AppLog 的写入会排到
      // 那条尚未完成的 I/O 之后（test/app_bootstrap_test.dart 的失败路径用例
      // 因此会挂到超时）。失败本身已经由界面的重试入口与 runZonedGuarded 呈现。
      if (mounted) setState(() => _failed = true);
    } finally {
      _initializing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    if (_failed) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.triangle_alert,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  const Text('无法读取本地数据'),
                  const SizedBox(height: 8),
                  const Text('请检查设备可用空间后重试。', textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: _initialize,
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    // 成功路径不再整屏「转圈 + 文案」：本地数据就绪前用首页骨架占住版式。
    // 骨架屏的价值正是让真卡片落位时不跳，而一句「正在读取本地数据…」配
    // 转圈只会让人读成应用卡住。提示语留给失败路径——那一屏必须说清
    // 「没读到」并给出重试（#318）。
    return Scaffold(
      body: SafeArea(
        child: Semantics(
          // 骨架是纯形状，读屏用户拿不到任何加载提示：旧实现有一句
          // 「正在读取本地数据…」，这里把它降级成无障碍标签——文案不再占屏，
          // 但状态仍然说得出。
          label: '正在读取本地数据…',
          liveRegion: true,
          child: ExcludeSemantics(
            child: CustomScrollView(
              // 滚动物理跟真实首页一致，否则骨架 → 首页时手感会变一次。
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              slivers: [
                SliverToBoxAdapter(
                  // 骨架自带的脉动保留：它在说「还在加载」，而不是界面卡住。
                  //
                  // 代价是「本地数据未就绪」态没有静止的一帧——测试里不能靠
                  // `pumpAndSettle()` 等它停下来（会卡到超时），要用有界推进
                  // 推到目标出现为止（见 test/support/pump_until.dart 的
                  // pumpUntilFound）。
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: kHomeMaxContentWidth,
                      ),
                      child: const HomeSkeleton(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
