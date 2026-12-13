import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/reading_stats.dart';
import '../services/audio_download_store.dart';
import '../services/book_open_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/desktop_platform.dart';
import '../services/fanqie_account_service.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';
import '../services/reading_goal_preferences.dart';
import '../services/shell_visibility.dart';
import '../services/shelf_store.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/mine/mine_entries.dart';
import '../widgets/mine/mine_recent_reading.dart';
import '../widgets/mine/reading_goal_sheet.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';
import 'fanqie_account_page.dart';
import 'reading_statistics_page.dart';

class MinePage extends StatefulWidget {
  const MinePage({super.key, this.shellIndex = 2});

  /// 本页在壳层里的下标，用来判断 [shellVisibleTab] 是否指向自己。
  final int shellIndex;

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  ReadingStats _stats = ReadingStats.empty;
  List<Map<String, dynamic>> _recentHistory = const [];
  int _shelfCount = 0;
  int? _noteCount;
  int? _cachedBookCount;
  int? _cachedBytes;

  Listenable? _historyChanges;
  Listenable? _readTimeChanges;
  Listenable? _shelfChanges;
  Timer? _reloadTimer;
  bool _visible = false;
  bool _storeDirty = true;
  bool _metricsDirty = true;
  int _asyncGeneration = 0;

  @override
  void initState() {
    super.initState();
    shellVisibleTab.addListener(_onShellVisibility);
    unawaited(ReadingGoalPreferences.instance.load());
    unawaited(_initAccountSession());
    ReaderBookmarkStore.instance.changes.addListener(_metricsChanged);
    ReaderUnderlineStore.instance.changes.addListener(_metricsChanged);
    ChapterCacheStore.instance.changes.addListener(_metricsChanged);
    HiveAudioDownloadStore.instance.changes.addListener(_metricsChanged);
    ReadingGoalPreferences.instance.addListener(_onGoalChanged);
  }

  Future<void> _initAccountSession() async {
    final account = FanqieAccountService.instance;
    await account.initialize();
    if (!mounted || !account.available) return;
    final loggedIn = await account.refreshSession();
    // 顶部头像与昵称只在已登录时才有意义；未登录保持本地身份。
    if (loggedIn) await account.loadIdentity();
  }

  void _onGoalChanged() {
    if (mounted) setState(() {});
  }

  void _bindStore() {
    final store = LibraryStore.instance;
    if (_historyChanges == null && store.isInitialized) {
      _historyChanges = store.historyListenable..addListener(_scheduleReload);
      _readTimeChanges = store.readTimeListenable..addListener(_scheduleReload);
    }
    final shelf = ShelfStore.instance;
    if (_shelfChanges == null && shelf.isReady) {
      _shelfChanges = shelf.listenable..addListener(_scheduleReload);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindStore();
    // 可见性由壳层的 [shellVisibleTab] 通知，不再读 `TickerMode`：后者会让
    // 整页在每次底部切页时 `didChangeDependencies` → 重建。
    final shown = shellVisibleTab.value;
    _applyVisibility(shown == null || shown == widget.shellIndex);
  }

  void _onShellVisibility() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final shown = shellVisibleTab.value;
        _applyVisibility(shown == null || shown == widget.shellIndex);
      });
      return;
    }
    final shown = shellVisibleTab.value;
    _applyVisibility(shown == null || shown == widget.shellIndex);
  }

  void _applyVisibility(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _reloadTimer?.cancel();
    } else if (_storeDirty || _metricsDirty) {
      _reload();
    }
  }

  // Cache and note writes don't change the history, time or shelf snapshots.
  void _metricsChanged() {
    _metricsDirty = true;
    _debounceReload();
  }

  void _scheduleReload() {
    _storeDirty = true;
    _debounceReload();
  }

  void _debounceReload() {
    _reloadTimer?.cancel();
    if (_visible) {
      _reloadTimer = Timer(const Duration(milliseconds: 250), _reload);
    }
  }

  void _reload() {
    if (!mounted || !_visible) return;
    _reloadTimer?.cancel();
    final store = LibraryStore.instance;
    final shelf = ShelfStore.instance;
    if (!store.isInitialized && !shelf.isReady) return;
    if (store.isInitialized &&
        (_metricsDirty ||
            _noteCount == null ||
            _cachedBytes == null ||
            _cachedBookCount == null)) {
      _metricsDirty = false;
      unawaited(_reloadAsyncMetrics());
    }
    if (!_storeDirty) return;
    _storeDirty = false;
    final history = store.isInitialized
        ? store.historySnapshot()
        : const <Map<String, dynamic>>[];
    final stats = store.isInitialized
        ? ReadingStats.from(
            history: history,
            readTime: store.readTimeSnapshot(),
            readTimeKinds: store.readTimeKindSnapshot(),
          )
        : ReadingStats.empty;
    final shelfCount = shelf.isReady
        ? shelf.records().where((record) => record.item.kind != 'manga').length
        : 0;
    setState(() {
      _recentHistory = history
          .where((entry) => entry['kind'] != 'manga')
          .toList();
      _stats = stats;
      _shelfCount = shelfCount;
    });
  }

  Future<void> _reloadAsyncMetrics() async {
    final generation = ++_asyncGeneration;
    int? noteCount;
    int? cachedBookCount;
    int? cachedBytes;

    final bookmarkStore = ReaderBookmarkStore.instance;
    final underlineStore = ReaderUnderlineStore.instance;
    final notesFuture = (bookmarkStore.isReady || underlineStore.isReady)
        ? Future.wait<int?>([
            bookmarkStore.isReady
                ? bookmarkStore
                      .loadAll(failWhenUnavailable: false)
                      .then<int?>((v) => v.length, onError: (_, _) => null)
                : Future<int?>.value(0),
            underlineStore.isReady
                ? underlineStore
                      .loadAll(failWhenUnavailable: false)
                      .then<int?>(
                        (v) => v.paragraphs.length + v.ranges.length,
                        onError: (_, _) => null,
                      )
                : Future<int?>.value(0),
          ])
        : Future<List<int?>>.value(const []);

    final catalogReady = ChapterCacheStore.instance.isCatalogReady;
    final audioReady = HiveAudioDownloadStore.instance.isReady;
    final cacheFuture = catalogReady
        ? ChapterCacheStore.instance.stats().then<dynamic>(
            (v) => v,
            onError: (_, _) => null,
          )
        : Future<dynamic>.value(null);
    final audioFuture = audioReady
        ? HiveAudioDownloadStore.instance.totalBytes().then<int?>(
            (v) => v,
            onError: (_, _) => null,
          )
        : Future<int?>.value(null);

    final results = await Future.wait<Object?>([
      notesFuture,
      cacheFuture,
      audioFuture,
    ]);
    final notes = results[0] as List<int?>;
    if (notes.length == 2 && notes[0] != null && notes[1] != null) {
      noteCount = notes[0]! + notes[1]!;
    }
    final stats = results[1] as dynamic;
    final audioBytes = results[2] as int?;
    if (stats != null) {
      cachedBookCount = stats.bookCount as int;
      cachedBytes = (stats.byteCount as int) + (audioBytes ?? 0);
    } else if (audioBytes != null) {
      cachedBookCount = 0;
      cachedBytes = audioBytes;
    }

    if (!mounted || generation != _asyncGeneration) return;
    if ((noteCount == null || noteCount == _noteCount) &&
        (cachedBookCount == null || cachedBookCount == _cachedBookCount) &&
        (cachedBytes == null || cachedBytes == _cachedBytes)) {
      return;
    }
    setState(() {
      if (noteCount != null) _noteCount = noteCount;
      if (cachedBookCount != null) _cachedBookCount = cachedBookCount;
      if (cachedBytes != null) _cachedBytes = cachedBytes;
    });
  }

  @override
  void dispose() {
    shellVisibleTab.removeListener(_onShellVisibility);
    _reloadTimer?.cancel();
    _historyChanges?.removeListener(_scheduleReload);
    _readTimeChanges?.removeListener(_scheduleReload);
    _shelfChanges?.removeListener(_scheduleReload);
    ReaderBookmarkStore.instance.changes.removeListener(_metricsChanged);
    ReaderUnderlineStore.instance.changes.removeListener(_metricsChanged);
    ChapterCacheStore.instance.changes.removeListener(_metricsChanged);
    HiveAudioDownloadStore.instance.changes.removeListener(_metricsChanged);
    ReadingGoalPreferences.instance.removeListener(_onGoalChanged);
    super.dispose();
  }

  // 刷新节奏（250ms 防抖 + TickerMode 可见性门）与 reading_statistics_page
  // 同构；两处抽取见后续 issue。
  void _openEntry(Map<String, dynamic> entry) => openBookDetail(
    context,
    mediaItemFromHistory(entry),
    entry: BookOpenEntry.shelf,
  );

  void _openGoalPicker() {
    unawaited(showReadingGoalSheet(context));
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final usesSideNav =
        MainShellLayoutScope.usesSideNavigationOf(context) || isWindowsDesktop;
    final goalMinutes = ReadingGoalPreferences.instance.value;

    final today = DateUtils.dateOnly(DateTime.now());
    final identityPanel = _LocalIdentityPanel(
      stats: _stats,
      today: today,
      shelfCount: _shelfCount,
      goalMinutes: goalMinutes,
      onTapGoal: _openGoalPicker,
    );
    final statsEntry = FeatureEntry(
      key: const ValueKey('mine-statistics'),
      title: '统计',
      subtitle: _statsSubtitle(),
      trailingText: _stats.totalMinutes > 0
          ? '累计 ${formatReadingDuration(_stats.totalMinutes)}'
          : null,
      icon: CupertinoIcons.chart_bar,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const ReadingStatisticsPage()),
      ),
    );
    final entries = MineEntries(
      noteCount: _noteCount,
      cachedBookCount: _cachedBookCount,
      cachedBytes: _cachedBytes,
    );

    Widget buildBody() {
      final size = MediaQuery.sizeOf(context);
      final padding = MediaQuery.paddingOf(context);
      final gutter = responsiveArchiveGutter(size.width);
      final topPad = inDesktopFrame ? 16.0 : featurePadding(context).top;
      final bottomPad = usesSideNav
          ? padding.bottom + 24.0
          : DockLayout.scrollPaddingOf(context);
      final bodyPadding = EdgeInsets.fromLTRB(
        padding.left + gutter,
        topPad,
        padding.right + gutter,
        bottomPad,
      );
      return LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 880;
          if (wide) {
            return ListView(
              key: const PageStorageKey('my-page'),
              padding: bodyPadding,
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1160),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (inDesktopFrame) ...[
                          const AppleBooksLargeTitle(title: '我的'),
                          const SizedBox(height: 16),
                        ],
                        Row(
                          key: const Key('windows-mine-two-column'),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 5,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  identityPanel,
                                  const SizedBox(height: 24),
                                  statsEntry,
                                  if (_recentHistory.isNotEmpty) ...[
                                    const SizedBox(height: 24),
                                    MineRecentReading(
                                      history: _recentHistory,
                                      onOpen: _openEntry,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 24),
                            Expanded(flex: 6, child: entries),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          }
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                key: const PageStorageKey('my-page'),
                padding: bodyPadding,
                children: [
                  if (inDesktopFrame) ...[
                    const AppleBooksLargeTitle(title: '我的'),
                    const SizedBox(height: 16),
                  ],
                  identityPanel,
                  const SizedBox(height: 24),
                  statsEntry,
                  if (_recentHistory.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    MineRecentReading(
                      history: _recentHistory,
                      onOpen: _openEntry,
                    ),
                  ],
                  const SizedBox(height: 14),
                  entries,
                ],
              ),
            ),
          );
        },
      );
    }

    if (inDesktopFrame) {
      return Scaffold(
        backgroundColor: palette.groupedCanvas,
        body: buildBody(),
      );
    }
    return WenkuPage(
      header: const Align(
        alignment: Alignment.centerLeft,
        child: AppleBooksLargeTitle(title: '我的'),
      ),
      child: ColoredBox(color: palette.groupedCanvas, child: buildBody()),
    );
  }

  String _statsSubtitle() {
    if (_shelfCount == 0 && _stats.rank.isEmpty) {
      return '阅读记录、藏书与阅读时长';
    }
    return '藏书 $_shelfCount 本 · 共 ${_stats.rank.length} 本有阅读记录';
  }
}

class _LocalIdentityPanel extends StatelessWidget {
  const _LocalIdentityPanel({
    required this.stats,
    required this.today,
    required this.shelfCount,
    required this.goalMinutes,
    required this.onTapGoal,
  });

  final ReadingStats stats;
  final DateTime today;
  final int shelfCount;
  final int goalMinutes;
  final VoidCallback onTapGoal;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final todayMinutes = stats.minutesOn(today);
    final streak = stats.streakDays(today);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);

    return ListenableBuilder(
      listenable: FanqieAccountService.instance,
      builder: (context, _) {
        final account = FanqieAccountService.instance;
        final loggedIn = account.available && account.loggedIn;
        final identity = loggedIn ? account.identity : null;
        // 顶部身份区：已登录且有番茄身份时展示真实头像与昵称，否则回退到
        // 本地品牌。下面四个指标与每日阅读目标圆环不受影响。
        final displayName = identity?.name.isNotEmpty == true
            ? identity!.name
            : '什锦铺';
        final subtitle = identity != null ? '番茄账号 · 本地阅读档案' : '本地阅读档案 · 小说与听书';
        return Material(
          key: const ValueKey('mine-local-identity'),
          color: palette.surface,
          shape: AppleBooksShape.superellipse(
            AppleBooksShape.cardRadius,
            side: borderSide,
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) {
                    final nameAndBadge = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.3,
                                color: palette.ink,
                              ),
                            ),
                            if (loggedIn)
                              GestureDetector(
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder: (_) => const FanqieAccountPage(),
                                  ),
                                ),
                                child: DecoratedBox(
                                  decoration: ShapeDecoration(
                                    color: palette.eink
                                        ? Colors.transparent
                                        : palette.accent.withValues(
                                            alpha: 0.12,
                                          ),
                                    shape: AppleBooksShape.superellipse(
                                      6,
                                      side: palette.eink
                                          ? const BorderSide(
                                              color: Colors.black,
                                              width: 0.8,
                                            )
                                          : BorderSide.none,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    child: Text(
                                      '番茄已登录',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                        color: palette.eink
                                            ? Colors.black
                                            : palette.accentText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.35,
                            color: palette.secondaryInk,
                          ),
                        ),
                      ],
                    );
                    final avatar = _IdentityAvatar(
                      avatarUrl: identity?.avatarUrl,
                      loading: account.identityLoading,
                    );
                    final goalRing = _DailyGoalRing(
                      todayMinutes: todayMinutes,
                      goalMinutes: goalMinutes,
                      onTap: onTapGoal,
                    );
                    if (constraints.maxWidth < 210) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              avatar,
                              const SizedBox(width: 12),
                              Expanded(child: nameAndBadge),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerRight,
                            child: goalRing,
                          ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        avatar,
                        const SizedBox(width: 14),
                        Expanded(child: nameAndBadge),
                        const SizedBox(width: 12),
                        goalRing,
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                Divider(
                  height: palette.eink ? 1 : 0.5,
                  thickness: palette.eink ? 1 : 0.5,
                  color: palette.separator,
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= 420 ? 4 : 2;
                    const gap = 10.0;
                    final cellWidth = math.max(
                      0.0,
                      (constraints.maxWidth - gap * (columns - 1)) / columns,
                    );
                    final metrics = [
                      (
                        label: '今日阅读',
                        value: todayMinutes > 0
                            ? formatReadingDuration(todayMinutes)
                            : '未开始',
                        key: const ValueKey('mine-identity-today'),
                      ),
                      (
                        label: '连续阅读',
                        value: '$streak天',
                        key: const ValueKey('mine-identity-streak'),
                      ),
                      (
                        label: '累计时长',
                        value: stats.totalMinutes > 0
                            ? formatReadingDuration(stats.totalMinutes)
                            : '0分钟',
                        key: const ValueKey('mine-identity-total'),
                      ),
                      (
                        label: '本地藏书',
                        value: '$shelfCount本',
                        key: const ValueKey('mine-identity-shelf'),
                      ),
                    ];
                    return Wrap(
                      spacing: gap,
                      runSpacing: 10,
                      children: [
                        for (final metric in metrics)
                          SizedBox(
                            width: cellWidth,
                            child: _IdentityMetric(
                              key: metric.key,
                              label: metric.label,
                              value: metric.value,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 「我的」页顶部的头像。
///
/// 已登录时显示番茄头像，未登录或加载失败时回退到本地 logo：头像只是身份
/// 装饰，不能因为网络失败就变成空白。
class _IdentityAvatar extends StatelessWidget {
  const _IdentityAvatar({this.avatarUrl, this.loading = false});

  final String? avatarUrl;
  final bool loading;

  static const double _size = 50;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final url = avatarUrl;
    final fallback = Image.asset(
      'assets/images/app_logo.webp',
      width: _size,
      height: _size,
      fit: BoxFit.cover,
      cacheWidth: (_size * dpr).ceil(),
      cacheHeight: (_size * dpr).ceil(),
      excludeFromSemantics: true,
    );
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: _size,
        height: _size,
        child: url == null || url.isEmpty
            ? fallback
            : Image.network(
                url,
                width: _size,
                height: _size,
                fit: BoxFit.cover,
                cacheWidth: (_size * dpr).ceil(),
                cacheHeight: (_size * dpr).ceil(),
                excludeFromSemantics: true,
                // 头像加载失败时回退到本地 logo，而不是留一块空白。
                errorBuilder: (_, _, _) => fallback,
                loadingBuilder: (context, child, progress) =>
                    progress == null ? child : fallback,
              ),
      ),
    );
  }
}

class _IdentityMetric extends StatelessWidget {
  const _IdentityMetric({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Semantics(
      label: '$label $value',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppText(
            label,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.3,
              color: palette.secondaryInk,
            ),
          ),
          const SizedBox(height: 4),
          AppText(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              height: 1.25,
              fontWeight: FontWeight.w600,
              color: palette.ink,
              fontFeatures: const [ui.FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// Apple Books style Daily Reading Goal circular progress ring.
class _DailyGoalRing extends StatelessWidget {
  const _DailyGoalRing({
    required this.todayMinutes,
    required this.goalMinutes,
    required this.onTap,
  });

  final double todayMinutes;
  final int goalMinutes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final active = goalMinutes > 0;
    final ratio = active ? (todayMinutes / goalMinutes).clamp(0.0, 1.0) : 0.0;
    final reached = active && todayMinutes >= goalMinutes;
    final semanticLabel = !active
        ? '设定每日阅读目标'
        : reached
        ? '已达成今日目标（$goalMinutes 分钟）'
        : '今日目标 ${todayMinutes.round()} / $goalMinutes 分钟';
    final reduceMotion =
        palette.eink || MediaQuery.disableAnimationsOf(context);

    final trackColor = palette.eink
        ? Colors.black.withValues(alpha: 0.16)
        : palette.ink.withValues(alpha: 0.10);
    final ringColor = palette.eink ? Colors.black : palette.accent;

    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('archive-mine-goal-strip'),
        onTap: onTap,
        customBorder: AppleBooksShape.superellipse(12),
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: 54,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: ratio),
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 420),
                  curve: Curves.easeOutCubic,
                  builder: (context, animatedRatio, _) => CustomPaint(
                    painter: _GoalRingPainter(
                      ratio: animatedRatio,
                      ringColor: ringColor,
                      trackColor: trackColor,
                    ),
                    child: Center(
                      child: active
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (reached)
                                  Icon(
                                    LucideIcons.check,
                                    size: 16,
                                    color: ringColor,
                                  )
                                else
                                  Text(
                                    '${todayMinutes.round()}',
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.05,
                                      fontWeight: FontWeight.w700,
                                      color: palette.ink,
                                      fontFeatures: const [
                                        ui.FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                Text(
                                  '/${goalMinutes}m',
                                  style: TextStyle(
                                    fontSize: 9,
                                    height: 1.1,
                                    color: palette.secondaryInk,
                                    fontFeatures: const [
                                      ui.FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Icon(
                              LucideIcons.target,
                              size: 18,
                              color: palette.secondaryInk,
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                !active
                    ? '设目标'
                    : reached
                    ? '已达标'
                    : '今日目标',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: reached ? ringColor : palette.secondaryInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GoalRingPainter extends CustomPainter {
  const _GoalRingPainter({
    required this.ratio,
    required this.ringColor,
    required this.trackColor,
  });

  final double ratio;
  final Color ringColor;
  final Color trackColor;

  static final Paint _trackPaint = Paint()..style = PaintingStyle.stroke;
  static final Paint _progressPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 4.5;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2 + 1);
    final trackPaint = _trackPaint
      ..color = trackColor
      ..strokeWidth = strokeWidth;
    canvas.drawArc(rect, -math.pi / 2, math.pi * 2, false, trackPaint);

    if (ratio <= 0) return;
    final progressPaint = _progressPaint
      ..color = ringColor
      ..strokeWidth = strokeWidth;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * ratio.clamp(0.0, 1.0),
      false,
      progressPaint,
    );
  }

  @override
  bool shouldRepaint(_GoalRingPainter old) =>
      ratio != old.ratio ||
      ringColor != old.ringColor ||
      trackColor != old.trackColor;
}
