import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/reading_stats.dart';
import '../services/app_style_tokens.dart';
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
import '../services/shelf_store.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/mine/classic_mine_entries.dart';
import '../widgets/mine/classic_mine_heatmap.dart';
import '../widgets/mine/classic_mine_summary.dart';
import '../widgets/mine/classic_mine_top_books.dart';
import '../widgets/mine/mine_entries.dart';
import '../widgets/mine/mine_recent_reading.dart';
import '../widgets/mine/reading_goal_sheet.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';
import 'fanqie_account_page.dart';
import 'reading_statistics_page.dart';
import 'settings_page.dart';

/// Both presentations keep one page state. Classic restores the statistics-first
/// page from issue #288 (f329399), while archive keeps its separate stats route
/// and surfaces live archive metrics, recent reading, and account/sync status.
class MinePage extends StatefulWidget {
  const MinePage({super.key});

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
  bool _extraListenersBound = false;
  Timer? _reloadTimer;
  bool _visible = false;
  bool _storeDirty = true;
  int _asyncGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(ReadingGoalPreferences.instance.load());
    unawaited(_initAccountSession());
    _bindExtraListeners();
  }

  Future<void> _initAccountSession() async {
    final account = FanqieAccountService.instance;
    await account.initialize();
    if (mounted && account.available) {
      await account.refreshSession();
    }
  }

  void _bindExtraListeners() {
    if (_extraListenersBound) return;
    _extraListenersBound = true;
    ReaderBookmarkStore.instance.changes.addListener(_scheduleReload);
    ReaderUnderlineStore.instance.changes.addListener(_scheduleReload);
    ChapterCacheStore.instance.changes.addListener(_scheduleReload);
    HiveAudioDownloadStore.instance.changes.addListener(_scheduleReload);
    ReadingGoalPreferences.instance.addListener(_onGoalChanged);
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
    final visible = TickerMode.valuesOf(context).enabled;
    final becameVisible = visible && !_visible;
    _visible = visible;
    if (!visible) {
      _reloadTimer?.cancel();
    } else if (becameVisible || _storeDirty) {
      _reload();
    }
  }

  void _scheduleReload() {
    _storeDirty = true;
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
    final shelfCount = shelf.isReady ? shelf.records().length : 0;
    setState(() {
      _recentHistory = history;
      _stats = stats;
      _shelfCount = shelfCount;
    });
    if (store.isInitialized) {
      unawaited(_reloadAsyncMetrics());
    }
  }

  Future<void> _reloadAsyncMetrics() async {
    final generation = ++_asyncGeneration;
    int? noteCount;
    int? cachedBookCount;
    int? cachedBytes;

    final bookmarkStore = ReaderBookmarkStore.instance;
    final underlineStore = ReaderUnderlineStore.instance;
    if (bookmarkStore.isReady || underlineStore.isReady) {
      try {
        final bookmarks = bookmarkStore.isReady
            ? await bookmarkStore.loadAll(failWhenUnavailable: false)
            : const [];
        final underlines = underlineStore.isReady
            ? await underlineStore.loadAll(failWhenUnavailable: false)
            : (paragraphs: const [], ranges: const []);
        noteCount =
            bookmarks.length +
            underlines.paragraphs.length +
            underlines.ranges.length;
      } catch (_) {}
    }

    if (ChapterCacheStore.instance.isCatalogReady) {
      try {
        final books = await ChapterCacheStore.instance.books();
        var bytes = 0;
        for (final summary in books) {
          bytes += summary.stats.byteCount;
        }
        if (HiveAudioDownloadStore.instance.isReady) {
          bytes += await HiveAudioDownloadStore.instance.totalBytes();
        }
        cachedBookCount = books.length;
        cachedBytes = bytes;
      } catch (_) {}
    } else if (HiveAudioDownloadStore.instance.isReady) {
      try {
        cachedBookCount = 0;
        cachedBytes = await HiveAudioDownloadStore.instance.totalBytes();
      } catch (_) {}
    }

    if (!mounted || generation != _asyncGeneration) return;
    setState(() {
      if (noteCount != null) _noteCount = noteCount;
      if (cachedBookCount != null) _cachedBookCount = cachedBookCount;
      if (cachedBytes != null) _cachedBytes = cachedBytes;
    });
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    _historyChanges?.removeListener(_scheduleReload);
    _readTimeChanges?.removeListener(_scheduleReload);
    _shelfChanges?.removeListener(_scheduleReload);
    ReaderBookmarkStore.instance.changes.removeListener(_scheduleReload);
    ReaderUnderlineStore.instance.changes.removeListener(_scheduleReload);
    ChapterCacheStore.instance.changes.removeListener(_scheduleReload);
    HiveAudioDownloadStore.instance.changes.removeListener(_scheduleReload);
    ReadingGoalPreferences.instance.removeListener(_onGoalChanged);
    super.dispose();
  }

  // 刷新节奏（250ms 防抖 + TickerMode 可见性门）与 reading_statistics_page
  // 同构；两处抽取见后续 issue。
  void _openEntry(Map<String, dynamic> entry) => openBookDetail(
    context,
    MediaItem(
      id: historyContentId(entry),
      title: '${entry['title'] ?? ''}',
      cover: '${entry['cover'] ?? ''}',
      author: '${entry['author'] ?? ''}',
      badge: '',
      ep: '',
      kind: '${entry['kind'] ?? 'book'}',
      source: historySource(entry),
      seriesId: entry['seriesId']?.toString(),
      episodeId: entry['episodeId']?.toString(),
    ),
    entry: BookOpenEntry.shelf,
  );

  void _openGoalPicker() {
    unawaited(showReadingGoalSheet(context));
  }

  @override
  Widget build(BuildContext context) {
    final style = AppStyleTokens.of(context);
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final goalMinutes = ReadingGoalPreferences.instance.value;

    if (style.isClassic) {
      final palette = HomePalette.of(context);
      final today = DateUtils.dateOnly(DateTime.now());
      if (isWindowsDesktop) {
        return Scaffold(
          backgroundColor: palette.canvas,
          appBar: inDesktopFrame
              ? null
              : AppBar(
                  title: const Text('我的'),
                  centerTitle: false,
                  backgroundColor: palette.canvas,
                  surfaceTintColor: Colors.transparent,
                  scrolledUnderElevation: 0,
                  actions: [
                    IconButton(
                      key: const ValueKey('classic-mine-settings'),
                      tooltip: '应用设置',
                      icon: const Icon(LucideIcons.settings, size: 21),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsPage(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 960;
              final desktopTopBar = inDesktopFrame
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          Text(
                            '我的',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              color: palette.ink,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            key: const ValueKey('classic-mine-settings'),
                            tooltip: '应用设置',
                            icon: Icon(
                              LucideIcons.settings,
                              size: 20,
                              color: palette.ink,
                            ),
                            onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const SettingsPage(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink();
              if (wide) {
                return ListView(
                  key: const PageStorageKey('my-page-classic'),
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1180),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            desktopTopBar,
                            Row(
                              key: const Key('windows-mine-two-column'),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      ClassicMineSummary(
                                        stats: _stats,
                                        today: today,
                                        goalMinutes: goalMinutes,
                                        onTapGoal: _openGoalPicker,
                                      ),
                                      ClassicMineHeatmap(
                                        stats: _stats,
                                        today: today,
                                      ),
                                      ClassicMineTopBooks(
                                        rank: _stats.rank,
                                        onOpen: _openEntry,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 24),
                                Expanded(
                                  flex: 4,
                                  child: ClassicMineEntries(
                                    noteCount: _noteCount,
                                    cachedBookCount: _cachedBookCount,
                                    cachedBytes: _cachedBytes,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }
              return ListView(
                key: const PageStorageKey('my-page-classic'),
                padding: EdgeInsets.fromLTRB(
                  16,
                  inDesktopFrame ? 16 : 0,
                  16,
                  homeBottomClearance(context),
                ),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          desktopTopBar,
                          ClassicMineSummary(
                            stats: _stats,
                            today: today,
                            goalMinutes: goalMinutes,
                            onTapGoal: _openGoalPicker,
                          ),
                          ClassicMineHeatmap(stats: _stats, today: today),
                          ClassicMineTopBooks(
                            rank: _stats.rank,
                            onOpen: _openEntry,
                          ),
                          ClassicMineEntries(
                            noteCount: _noteCount,
                            cachedBookCount: _cachedBookCount,
                            cachedBytes: _cachedBytes,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      }
      return Scaffold(
        backgroundColor: palette.canvas,
        appBar: AppBar(
          title: const Text('我的'),
          centerTitle: false,
          backgroundColor: palette.canvas,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          actions: [
            IconButton(
              key: const ValueKey('classic-mine-settings'),
              tooltip: '应用设置',
              icon: const Icon(LucideIcons.settings, size: 21),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
              ),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            // 600dp 起按平板处理,更窄才启用手机顺序。
            final phone = constraints.maxWidth < 600;
            return ListView(
              key: const PageStorageKey('my-page-classic'),
              padding: EdgeInsets.only(bottom: homeBottomClearance(context)),
              children: [
                ClassicMineSummary(
                  stats: _stats,
                  today: today,
                  goalMinutes: goalMinutes,
                  onTapGoal: _openGoalPicker,
                ),
                if (phone) const ClassicMinePrimaryTools(),
                ClassicMineHeatmap(stats: _stats, today: today),
                ClassicMineTopBooks(
                  rank: _stats.rank,
                  onOpen: _openEntry,
                  previewCount: phone
                      ? 3
                      : ClassicMineTopBooks.defaultPreviewCount,
                ),
                ClassicMineEntries(
                  showTools: !phone,
                  noteCount: _noteCount,
                  cachedBookCount: _cachedBookCount,
                  cachedBytes: _cachedBytes,
                ),
              ],
            );
          },
        ),
      );
    }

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

    if (isWindowsDesktop) {
      final palette = HomePalette.of(context);
      Widget buildDesktopBody() => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 920;
          if (wide) {
            return ListView(
              key: const PageStorageKey('my-page'),
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (inDesktopFrame) ...[
                          const ArchiveMasthead(
                            title: '我的',
                            code: '04 / PERSONAL ARCHIVE',
                          ),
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
                                  SizedBox(height: style.sectionGap),
                                  statsEntry,
                                  if (_recentHistory.isNotEmpty) ...[
                                    SizedBox(height: style.sectionGap),
                                    MineRecentReading(
                                      history: _recentHistory,
                                      onOpen: _openEntry,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 20),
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
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  if (inDesktopFrame) ...[
                    const ArchiveMasthead(
                      title: '我的',
                      code: '04 / PERSONAL ARCHIVE',
                    ),
                    const SizedBox(height: 16),
                  ],
                  identityPanel,
                  SizedBox(height: style.sectionGap),
                  statsEntry,
                  if (_recentHistory.isNotEmpty) ...[
                    SizedBox(height: style.sectionGap),
                    MineRecentReading(
                      history: _recentHistory,
                      onOpen: _openEntry,
                    ),
                  ],
                  SizedBox(height: style.entryGap),
                  entries,
                ],
              ),
            ),
          );
        },
      );
      if (inDesktopFrame) {
        return Scaffold(
          backgroundColor: palette.canvas,
          body: buildDesktopBody(),
        );
      }
      return WenkuPage(
        header: const Align(
          alignment: Alignment.centerLeft,
          child: ArchiveMasthead(title: '我的', code: '04 / PERSONAL ARCHIVE'),
        ),
        child: Padding(
          padding: EdgeInsets.only(top: featurePadding(context).top),
          child: buildDesktopBody(),
        ),
      );
    }
    return WenkuPage(
      header: const Align(
        alignment: Alignment.centerLeft,
        child: ArchiveMasthead(title: '我的', code: '04 / PERSONAL ARCHIVE'),
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: const PageStorageKey('my-page'),
            padding: featurePadding(
              context,
            ).copyWith(bottom: DockLayout.scrollPaddingOf(context)),
            children: [
              identityPanel,
              SizedBox(height: style.sectionGap),
              statsEntry,
              if (_recentHistory.isNotEmpty) ...[
                SizedBox(height: style.sectionGap),
                MineRecentReading(
                  history: _recentHistory,
                  onOpen: _openEntry,
                ),
              ],
              SizedBox(height: style.entryGap),
              entries,
            ],
          ),
        ),
      ),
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
    final scheme = Theme.of(context).colorScheme;
    final palette = HomePalette.of(context);
    final todayMinutes = stats.minutesOn(today);
    final streak = stats.streakDays(today);

    return ListenableBuilder(
      listenable: FanqieAccountService.instance,
      builder: (context, _) {
        final account = FanqieAccountService.instance;
        final loggedIn = account.available && account.loggedIn;
        return ContentPanel(
          key: const ValueKey('mine-local-identity'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Image.asset(
                      'assets/images/app_logo.webp',
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      cacheWidth:
                          (48 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                      cacheHeight:
                          (48 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                      excludeFromSemantics: true,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            const Text(
                              '什锦铺',
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w600,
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
                                  decoration: BoxDecoration(
                                    color: palette.eink
                                        ? Colors.transparent
                                        : scheme.primaryContainer,
                                    border: palette.eink
                                        ? Border.all(
                                            color: Colors.black,
                                            width: 0.7,
                                          )
                                        : null,
                                    borderRadius: BorderRadius.circular(6),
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
                                            : scheme.onPrimaryContainer,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '本地阅读档案 · 小说、漫画与听书',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Divider(height: 1, thickness: 0.6, color: palette.line),
              const SizedBox(height: 10),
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
              const SizedBox(height: 10),
              _ArchiveGoalStrip(
                todayMinutes: todayMinutes,
                goalMinutes: goalMinutes,
                onTap: onTapGoal,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _IdentityMetric extends StatelessWidget {
  const _IdentityMetric({
    super.key,
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          AppText(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              height: 1.25,
              fontWeight: FontWeight.w600,
              fontFeatures: [ui.FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ArchiveGoalStrip extends StatelessWidget {
  const _ArchiveGoalStrip({
    required this.todayMinutes,
    required this.goalMinutes,
    required this.onTap,
  });

  final double todayMinutes;
  final int goalMinutes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = HomePalette.of(context);
    final active = goalMinutes > 0;
    final ratio = active ? (todayMinutes / goalMinutes).clamp(0.0, 1.0) : 0.0;
    final reached = active && todayMinutes >= goalMinutes;
    final label = !active
        ? '设定每日阅读目标'
        : reached
        ? '已达成今日目标（$goalMinutes 分钟）'
        : '今日目标 ${todayMinutes.round()} / $goalMinutes 分钟';

    return InkWell(
      key: const ValueKey('archive-mine-goal-strip'),
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.eink
              ? Colors.white
              : scheme.primary.withValues(alpha: 0.055),
          borderRadius: BorderRadius.circular(8),
          border: palette.eink
              ? Border.all(color: Colors.black, width: 0.7)
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    reached ? LucideIcons.circle_check : LucideIcons.target,
                    size: 14,
                    color: palette.eink
                        ? Colors.black
                        : (reached ? scheme.primary : scheme.onSurfaceVariant),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: AppText(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        fontWeight: FontWeight.w500,
                        color: reached
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                        fontFeatures: const [ui.FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AppText(
                    active ? '调整' : '开启',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: palette.eink ? Colors.black : scheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
              if (active) ...[
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 3,
                    backgroundColor: palette.eink
                        ? Colors.black.withValues(alpha: 0.14)
                        : scheme.onSurface.withValues(alpha: 0.10),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      palette.eink ? Colors.black : scheme.primary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
