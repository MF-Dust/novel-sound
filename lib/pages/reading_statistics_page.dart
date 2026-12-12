// Upstream source: Wenku8_Flutter rev ebcd7f1 `lib/reading_statistics_page.dart`
// (ArchiveFeaturePage shell, ArchiveSection rhythm, featurePadding).
//
// `ReadingStatisticsData` (range picker, bookmarks, collection, touch modules)
// is not ported wholesale: every section fqapp's stores can fill is rendered,
// 「当前文库」 reads `ShelfStore.records()` and `ReadingStats.rank`, and no
// upstream-only statistic is invented. The category `GlassDock` is not mounted
// because fqapp opens statistics as a standalone route.
//
// The store reload / visibility gating (TickerMode, debounce, history and
// read-time listeners) is unchanged.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../models/reading_stats.dart';
import '../services/book_open_preferences.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/shelf_store.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/mine/mine_heatmap.dart';
import '../widgets/mine/mine_summary.dart';
import '../widgets/mine/mine_top_books.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/wenku/reading_charts.dart';
import 'detail_page.dart';

/// 统计：Apple Books 风格的阅读档案统计页，数据来自 fqapp 本机阅读历史与阅读时长。
class ReadingStatisticsPage extends StatefulWidget {
  const ReadingStatisticsPage({super.key});

  @override
  State<ReadingStatisticsPage> createState() => _ReadingStatisticsPageState();
}

class _ReadingStatisticsPageState extends State<ReadingStatisticsPage> {
  static const _rhythmDays = 30;

  ReadingStats _stats = ReadingStats.empty;
  int _shelfBooks = 0;
  bool _loading = true;
  late final Listenable _historyChanges;
  late final Listenable _readTimeChanges;
  late final Listenable _shelfChanges;
  Timer? _reloadTimer;
  bool _visible = false;
  bool _storeDirty = true;
  int _rhythmSelected = _rhythmDays - 1;

  @override
  void initState() {
    super.initState();
    _historyChanges = LibraryStore.instance.historyListenable
      ..addListener(_scheduleStoreReload);
    _readTimeChanges = LibraryStore.instance.readTimeListenable
      ..addListener(_scheduleStoreReload);
    _shelfChanges = ShelfStore.instance.listenable
      ..addListener(_scheduleStoreReload);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wasVisible = _visible;
    _visible = TickerMode.valuesOf(context).enabled;
    if (!_visible) {
      _reloadTimer?.cancel();
      _reloadTimer = null;
    } else if (!wasVisible || _storeDirty) {
      _reloadFromStore();
    }
  }

  @override
  void dispose() {
    _reloadTimer?.cancel();
    _historyChanges.removeListener(_scheduleStoreReload);
    _readTimeChanges.removeListener(_scheduleStoreReload);
    _shelfChanges.removeListener(_scheduleStoreReload);
    super.dispose();
  }

  void _scheduleStoreReload() {
    _storeDirty = true;
    _reloadTimer?.cancel();
    _reloadTimer = null;
    if (!_visible) return;
    _reloadTimer = Timer(const Duration(milliseconds: 250), _reloadFromStore);
  }

  void _reloadFromStore() {
    if (!mounted || !_visible) return;
    _reloadTimer?.cancel();
    _reloadTimer = null;
    _storeDirty = false;
    final store = LibraryStore.instance;
    final stats = ReadingStats.from(
      history: store.historySnapshot(),
      readTime: store.readTimeSnapshot(),
      readTimeKinds: store.readTimeKindSnapshot(),
    );
    setState(() {
      _stats = stats;
      _shelfBooks = ShelfStore.instance
          .records()
          .where((record) => record.item.kind != 'manga')
          .length;
      _loading = false;
    });
  }

  void _openEntry(Map<String, dynamic> entry) => openBookDetail(
    context,
    mediaItemFromHistory(entry),
    entry: BookOpenEntry.shelf,
  );

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final today = DateUtils.dateOnly(DateTime.now());
    final width = MediaQuery.sizeOf(context).width;
    final padding = MediaQuery.paddingOf(context);
    final gutter = responsiveArchiveGutter(width);
    return Scaffold(
      backgroundColor: palette.groupedCanvas,
      appBar: AppBar(
        backgroundColor: palette.groupedCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        automaticallyImplyLeading: false,
        leading: Navigator.of(context).canPop()
            ? IconButton(
                tooltip: '返回',
                onPressed: () => Navigator.maybePop(context),
                icon: Icon(CupertinoIcons.back, color: palette.ink, size: 22),
              )
            : null,
        title: Text(
          '统计',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
            color: palette.ink,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(palette.eink ? 1 : 0.5),
          child: Divider(
            height: palette.eink ? 1 : 0.5,
            thickness: palette.eink ? 1 : 0.5,
            color: palette.separator,
          ),
        ),
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(
                color: palette.eink ? Colors.black : palette.accent,
              ),
            )
          : ListView(
              key: const ValueKey('reading-statistics-list'),
              padding: EdgeInsets.fromLTRB(
                padding.left + gutter,
                20,
                padding.right + gutter,
                padding.bottom + 32,
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        MineSummary(stats: _stats, today: today),
                        const SizedBox(height: 24),
                        MineLibraryOverview(
                          today: today,
                          shelfBooks: _shelfBooks,
                          readingBooks: _stats.rank.length,
                        ),
                        const SizedBox(height: 24),
                        _rhythm(context, today, palette),
                        const SizedBox(height: 24),
                        MineHeatmap(stats: _stats, today: today),
                        const SizedBox(height: 24),
                        MineTopBooks(rank: _stats.rank, onOpen: _openEntry),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _rhythm(
    BuildContext context,
    DateTime today,
    AppleBooksPalette palette,
  ) {
    final dates = [
      for (var back = _rhythmDays - 1; back >= 0; back--)
        DateTime(today.year, today.month, today.day - back),
    ];
    // The rhythm treats a day with no measured minutes as zero so the 7-day
    // average is defined at every point; the calendar is where fqapp encodes
    // "recorded zero" versus "no record" separately (a day-map key).
    final minutes = [for (final day in dates) _stats.minutesOn(day)];
    final averages = <double?>[
      for (var i = 0; i < minutes.length; i++)
        i < 6 ? null : _averageOf(minutes.sublist(i - 6, i + 1)),
    ];
    final selected = _rhythmSelected.clamp(0, dates.length - 1);
    final selectedMinutes = minutes[selected];
    final muted = TextStyle(
      fontSize: 12.5,
      height: 1.4,
      color: palette.secondaryInk,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppleBooksSectionHeader(title: '阅读节律'),
        const SizedBox(height: 12),
        AppleBooksGroupedCard(
          showDividers: false,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ReadingRhythmChart(
                    dates: dates,
                    minutes: minutes,
                    averageMinutes: averages,
                    selectedIndex: selected,
                    reduceMotion: palette.eink,
                    onSelected: (index) =>
                        setState(() => _rhythmSelected = index),
                  ),
                  const SizedBox(height: 12),
                  Divider(
                    height: palette.eink ? 1 : 0.5,
                    thickness: palette.eink ? 1 : 0.5,
                    color: palette.separator,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${dates[selected].year}年${dates[selected].month}月'
                          '${dates[selected].day}日',
                          style: muted,
                        ),
                      ),
                      if (selectedMinutes > 0)
                        Flexible(
                          child: Text(
                            formatReadingDuration(selectedMinutes),
                            textAlign: TextAlign.end,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: palette.ink,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  static double _averageOf(List<double> values) =>
      values.fold<double>(0, (sum, value) => sum + value) / values.length;
}
