import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/home_cell.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';
import '../services/book_open_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/frame_stats.dart';
import '../services/shell_visibility.dart';
import '../services/home_continue_preferences.dart';
import '../services/home_page_affinity.dart';
import '../services/library_store.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/home/home_archive.dart';
import '../widgets/home/home_cell_blocks.dart';
import '../widgets/home/home_cell_renderers.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_feed_states.dart';
import '../widgets/home/home_masthead.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_reading_row.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/home/home_skeleton.dart';
import '../widgets/home/home_tab_bar.dart';
import '../widgets/home/ugc_story_feed.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/tab_swipe_area.dart';
import 'cached_book_reader.dart';
import 'category_page.dart';
import 'detail_page.dart';
import 'rank_page.dart';
import 'search_page.dart';
import 'home_provider.dart';

part 'home_feed_slivers.dart';

/// 书城首页：以书为主的书架。
///
/// 版式（用户 2026-10-26 起的设计方向）：
///
/// ```
/// 搜索行（固定）
/// 分类条（固定，仅下方内容横滑）
/// 继续阅读          ← 只有「推荐」且有阅读史：一行字，无封面无卡面
/// 排行榜            ← 上游 RankCellV3，横滑大封面 + 名次
/// 为你推荐 / 分类名  ← 统一的书籍网格
/// 流尾 / 加载中 / 重试
/// ```
///
/// 「推荐」只画书：上游的卡片流是混排（短剧、漫剧、听书都夹在里面），这里按
/// 当前分类的种类过滤，其余媒介留在各自分类里。上游的其余区块仍然按
/// `show_type` 分发（见 [HomeCellRenderers]），没登记的类型不会让页面变空。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({
    super.key,
    this.readerStore,
    this.scrollController,
    this.shellIndex = 0,
  });

  /// 本页在壳层里的下标，用来判断 [shellVisibleTab] 是否指向自己。
  final int shellIndex;

  final ReaderStore? readerStore;

  /// 首页 feed 的滚动控制器，由壳层持有。
  ///
  /// 官方「重复点击底部书城 tab 回顶部」发生在底部栏
  /// （`onBottomTabRepeatClick` → `scrollToPosition(0)`），不在首页内部，
  /// 所以控制器要能被外面拿到。为 null 时首页自建并自行释放，测试与独立
  /// 使用不受影响。
  final ScrollController? scrollController;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final Map<int, ScrollController> _tabScrolls = {};
  final Map<int, HomeState> _tabStates = {};
  ScrollPosition? _externalPosition;
  ScrollController get _scroll => _scrollFor(ref.read(homeProvider).tabIndex);

  ScrollController _scrollFor(int tab) => _tabScrolls.putIfAbsent(tab, () {
    return ScrollController()..addListener(() {
      if (mounted && ref.read(homeProvider).tabIndex == tab) _onScroll();
    });
  });

  // 壳层的「再次点击回顶部」仅代理当前页的 position，不把多个保活页接到同一控制器。
  bool _externalSyncScheduled = false;

  void _scheduleExternalSync() {
    if (_externalSyncScheduled) return;
    _externalSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _externalSyncScheduled = false;
      _syncExternalScroll();
    });
  }

  void _syncExternalScroll() {
    if (!mounted) return;
    final external = widget.scrollController;
    final position = _scroll.hasClients ? _scroll.position : null;
    if (external == null || identical(position, _externalPosition)) return;
    if (_externalPosition != null) external.detach(_externalPosition!);
    _externalPosition = position;
    if (position != null) external.attach(position);
  }

  bool _hadContent = false;
  final Map<int, List<Widget>> _tabBodies = {};

  /// 每个分类的 body 是按哪份状态建出来的。
  ///
  /// 切回一个已经建过的分类时，只要数据实例和分页标志都没变，就复用同一份
  /// sliver 列表：保活页里那份子树的 widget 完全 identical，`updateChild`
  /// 会直接短路，提交那一帧不再重建整页。
  final Map<int, Object> _tabBodyKeys = {};
  final Set<int> _markedBuiltTabs = <int>{};
  int _localRevision = 0;
  Timer? _loadMoreTimer;
  bool _visible = false;

  /// Item keys whose entrance animation already played. A sliver disposes the
  /// children that leave its cache extent, so without this each scroll back up
  /// the feed replays a fade layer for every card it re-mounts.
  final _entered = <String>{};

  /// The fallback grid, reused while it still describes the same feed.
  Widget? _gridSliver;
  List<MediaItem>? _gridItems;
  String? _gridLeadKey;
  List<MediaItem>? _visibleSource;
  String? _visibleKind;
  List<MediaItem> _filteredItems = const [];
  int? _gridTabIndex;
  double? _gridWidth;
  double? _gridGutter;
  double? _gridGap;
  double? _gridTitleScale;
  double? _gridMetaScale;

  /// The block pipeline's content slivers, given the same reuse contract.
  ///
  /// Without this cache, every state publish during pagination — `isLoadMore`
  /// turning on and back off — rebuilt the whole block list with fresh grid
  /// slivers and child delegates, and `SliverChildBuilderDelegate
  /// .shouldRebuild` is always true, so every mounted card rebuilt twice per
  /// page load. `cellsForView()` mints a new list whenever a page appends, so
  /// the identity check below is also exactly the invalidation signal.
  List<Widget>? _blocksBody;
  List<HomeCell>? _blocksCells;
  int? _blocksTabIndex;
  String? _blocksLeadKey;
  double? _blocksWidth;
  double? _blocksGutter;
  double? _blocksGap;
  bool? _blocksUsesSideNav;
  double? _blocksTitleScale;
  double? _blocksMetaScale;

  /// Last logged render shape; keeps the diagnostic to one line per change.
  String? _loggedShape;

  /// 阅读史存在 Hive 里，不经过 provider；「继续阅读」那一行要跟着阅读
  /// 进度换书，所以页面自己订阅盒子的变更。
  Listenable? _historyListenable;
  ReadingNow? _latestReading;
  bool _historyRead = false;

  @override
  void initState() {
    super.initState();
    final store = LibraryStore.instance;
    if (store.isInitialized) {
      _historyListenable = store.historyListenable
        ..addListener(_onLocalDataChanged);
    }
    // 关闭「继续阅读」是个持久化开关，加载完成后要重画这一行。
    HomeContinuePreferences.instance.dismissedId.addListener(
      _onLocalDataChanged,
    );
    unawaited(HomeContinuePreferences.instance.load());
    shellVisibleTab.addListener(_onShellVisibility);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(homeProvider.notifier).load();
    });
  }

  void _onLocalDataChanged() {
    if (!mounted) return;
    // 阅读史/开关变了：继续阅读那一行要跟着换，「复用旧 body」的判据也失效。
    _historyRead = false;
    _localRevision++;
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible =
        shellVisibleTab.value == null ||
        shellVisibleTab.value == widget.shellIndex;
    if (_visible == visible) return;
    _visible = visible;
    // Muting tickers does not stop this page's pagination timer.
    // Note: .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md
    if (!_visible) {
      _loadMoreTimer?.cancel();
      _loadMoreTimer = null;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onScroll());
    }
  }

  /// 壳层切走/切回：只处理定时器与续页，不做任何 `setState`。
  ///
  /// 旧写法读 `TickerMode` 这个 InheritedWidget，可见性一变整页就要重建一次
  /// （真机每次切底部 tab 都跟着一帧 50–280ms 的 UI 耗时）。
  void _onShellVisibility() {
    if (!mounted) return;
    final visible =
        shellVisibleTab.value == null ||
        shellVisibleTab.value == widget.shellIndex;
    if (_visible == visible) return;
    _visible = visible;
    if (!_visible) {
      _loadMoreTimer?.cancel();
      _loadMoreTimer = null;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onScroll();
      });
    }
  }

  @override
  void dispose() {
    _loadMoreTimer?.cancel();
    shellVisibleTab.removeListener(_onShellVisibility);
    _historyListenable?.removeListener(_onLocalDataChanged);
    HomeContinuePreferences.instance.dismissedId.removeListener(
      _onLocalDataChanged,
    );
    if (_externalPosition != null) {
      widget.scrollController?.detach(_externalPosition!);
    }
    for (final controller in _tabScrolls.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onScroll() {
    if (!mounted || !_visible) return;
    if (_isUgcTab(ref.read(homeProvider).tabIndex)) return;
    if (!_scroll.hasClients) {
      final state = ref.read(homeProvider);
      if (state.error == null && _visibleItems(state).isEmpty) _maybeLoadMore();
      return;
    }
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 600) _maybeLoadMore();
  }

  /// Short and empty pages must continue even without a user scroll event.
  void _maybeLoadMore() {
    if (!mounted || !_visible || _loadMoreTimer != null) return;
    final state = ref.read(homeProvider);
    if (_isUgcTab(state.tabIndex)) return;
    if (state.isLoading || state.isLoadMore || !state.hasMore) return;
    _loadMoreTimer = Timer(const Duration(milliseconds: 500), () {
      _loadMoreTimer = null;
      if (mounted) _onScroll();
    });
    ref.read(homeProvider.notifier).loadMore();
  }

  void _selectTab(int index) {
    if (index == ref.read(homeProvider).tabIndex) return;
    FrameStats.mark('selectTab $index');
    // 上一个分类的续页轮询不该跟着新分类继续跑。
    _loadMoreTimer?.cancel();
    _loadMoreTimer = null;
    // 每个分类有自己的 ScrollController，不需要在这里回顶。
    ref.read(homeProvider.notifier).selectTab(index);
    _scheduleExternalSync();
  }

  /// 下拉与冷启动错误里的「重试」都走手动刷新：手动刷新会跳过续接快照，
  /// 用服务端的第一页整体替换列表（官方 `SaasClientReqType.Refresh`）。
  Future<void> _refresh() =>
      ref.read(homeProvider.notifier).load(manualRefresh: true);

  /// 追加失败后 footer 的重试：`loadMore` 失败会把 `hasMore` 置 false，必须
  /// 让 notifier 先把游标恢复，否则重试会被「已经没有下一页」挡住。
  Future<void> _retryLoadMore() =>
      ref.read(homeProvider.notifier).retryLoadMore();

  /// 当前分类的种类：「推荐」与「全部」都会落到 `book`。
  String _kindOf(HomeState state) =>
      ref.read(homeProvider.notifier).identityOf(state.tabIndex).kind;

  bool _isUgcTab(int tabIndex) =>
      ref.read(homeProvider.notifier).identityOf(tabIndex).kind == 'ugc';

  List<MediaItem> _visibleItems(HomeState state) {
    final kind = _kindOf(state);
    if (identical(_visibleSource, state.items) && _visibleKind == kind) {
      return _filteredItems;
    }
    _visibleSource = state.items;
    _visibleKind = kind;
    return _filteredItems = [
      for (final item in state.items)
        if (item.kind == kind) item,
    ];
  }

  /// 当前分类的区块，或空表示这份 `cells` 不属于这里。
  ///
  /// 归属由数据自己声明（[HomeState.cellsTabIndex]），不再靠页面猜：上游曾把
  /// `tab_index` 写死成 0 返回推荐流，于是「听书」里画出了推荐榜。请求侧已经
  /// 修好，这里再兜一道——不属于当前分类的区块一律不画，别把别人的内容
  /// 当成自己这份。
  List<HomeCell> _cellsOfCurrentTab(HomeState state) {
    final cells = state.cells;
    if (cells.isEmpty) return const [];
    final owner = state.cellsTabIndex;
    if (owner == null) return cells;
    return owner == state.tabIndex ? cells : const [];
  }

  /// 顶栏分类：固定用本地分类（推荐/小说/听书/短篇）。
  ///
  /// 2026-10-24 用户决定回退服务端 11 项方案——服务端表没有「短剧/漫剧」，
  /// 跨媒介入口只能本地给；点击身份由 `homeProvider` 的 `usesLocalTabs`
  /// 本地表驱动，与这里的下标一一对应。
  List<HomeCategory> _categoriesOf(HomeState state) => homeCategories;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(homeProvider);
    _tabStates[state.tabIndex] = state;
    _scheduleExternalSync();
    final palette = HomePalette.of(context);
    final categories = _categoriesOf(state);
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return Scaffold(
      backgroundColor: palette.canvas,
      body: Align(
        alignment: Alignment.topCenter,
        // 阅读宽度：手机/平板压 840（一屏三到五列，再宽眼睛就散）。
        //
        // 桌面不吃固定 1440：2560 的窗口里只占一半多，两侧各空 560dp。
        // 宽度交给窗口后，列数由 homeShelfColumns 按「一格 190dp，钳 6–9 列」
        // 反推（见 `widgets/home/home_shelf.dart`）：默认六列、全屏九列，
        // 窗口再宽只把卡片放大，不会往格子里塞更多小封面。
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kHomeMaxContentWidth),
          child: SafeArea(
            bottom: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final paneWidth = constraints.maxWidth;
                final gutter = homeGutterFor(paneWidth);
                final gap = homeGridGapFor(paneWidth);
                final gridWidth = math.max(0.0, paneWidth - gutter * 2);
                final usesSideNav = MainShellLayoutScope.usesSideNavigationOf(
                  context,
                );
                // 短页要能自己续上：没有滚动事件时，也让页面在布局后
                // 检查一次是否已经到底。
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _onScroll();
                });
                return Column(
                  children: [
                    if (isWindowsDesktop &&
                        DesktopShellScope.hasFrameOf(context))
                      _buildDesktopTopBar(
                        context,
                        state: state,
                        categories: categories,
                        gutter: gutter,
                      )
                    else ...[
                      HomeMasthead(
                        onSearch: _openSearch,
                        onCategory: _openCategory,
                        gutter: gutter,
                      ),
                      HomeTabBar(
                        selectedIndex: state.tabIndex,
                        onSelect: _selectTab,
                        categories: categories,
                        horizontalPadding: gutter,
                      ),
                    ],
                    Expanded(
                      // Headers stay outside both the horizontal transform and
                      // the vertical viewport, including loading/error states.
                      child: ClipRect(
                        child: TabSwipeArea.pages(
                          index: state.tabIndex,
                          count: categories.length,
                          onSelect: _selectTab,
                          pageBuilder: (context, target) => _buildTabPage(
                            target,
                            gridWidth,
                            textScale,
                            gutter: gutter,
                            gap: gap,
                            usesSideNav: usesSideNav,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopTopBar(
    BuildContext context, {
    required HomeState state,
    required List<HomeCategory> categories,
    required double gutter,
  }) {
    final palette = AppleBooksPalette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(
            color: palette.separator,
            width: palette.eink ? 1 : 0.5,
          ),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '首页',
                style: TextStyle(
                  fontSize: 22,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.5,
                  color: palette.ink,
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: HomeTabBar(
                selectedIndex: state.tabIndex,
                onSelect: _selectTab,
                categories: categories,
                showBottomBorder: false,
                horizontalPadding: 0,
              ),
            ),
            const SizedBox(width: 12),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: palette.eink ? Colors.white : palette.secondarySurface,
                  shape: AppleBooksShape.superellipse(
                    AppleBooksShape.pillRadius,
                    side: BorderSide(
                      color: palette.eink ? Colors.black : palette.separator,
                      width: palette.eink ? 1 : 0.5,
                    ),
                  ),
                ),
                child: HomePressable(
                  key: const Key('home_category_button'),
                  onTap: _openCategory,
                  borderRadius: BorderRadius.circular(
                    AppleBooksShape.pillRadius,
                  ),
                  semanticLabel: '分类',
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 7,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.layout_grid,
                          size: 14,
                          color: palette.ink,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '分类',
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 每个分类的 body：数据没变就直接复用上一次那份 sliver 列表。
  ///
  /// 切回一个建过的分类时，`selectTab` 发布的是同一份 `items` / `cells`
  /// 实例；复用同一份 widget 列表后，保活页里的子树拿到的是 identical 的
  /// 配置，Flutter 会跳过重建——提交那一帧不再重排整页。
  List<Widget> _bodyFor(
    int tab,
    HomeState state,
    double gridWidth,
    double textScale, {
    required double gutter,
    required double gap,
    required bool usesSideNav,
  }) {
    final key = (
      state.items,
      state.cells,
      state.cellsTabIndex,
      state.tabIndex,
      state.isLoading,
      state.isLoadMore,
      state.hasMore,
      state.error,
      _localRevision,
      gridWidth,
      gutter,
      gap,
      usesSideNav,
      textScale,
    );
    final cached = _tabBodies[tab];
    if (cached != null && _tabBodyKeys[tab] == key) return cached;
    FrameStats.mark('body build tab=$tab items=${state.items.length}');
    final body = _contentSlivers(
      state,
      gridWidth,
      gutter: gutter,
      gap: gap,
      usesSideNav: usesSideNav,
    );
    _tabBodies[tab] = body;
    _tabBodyKeys[tab] = key;
    return body;
  }

  Widget _buildTabPage(
    int target,
    double gridWidth,
    double textScale, {
    required double gutter,
    required double gap,
    required bool usesSideNav,
  }) {
    final palette = HomePalette.of(context);
    final kind = ref.read(homeProvider.notifier).identityOf(target).kind;
    if (kind == 'ugc') {
      return ValueListenableBuilder<int?>(
        valueListenable: shellVisibleTab,
        builder: (context, shellTab, _) => UgcStoryFeed(
          scrollController: _scrollFor(target),
          active:
              (shellTab == null || shellTab == widget.shellIndex) &&
              ref.read(homeProvider).tabIndex == target,
        ),
      );
    }
    final saved = _tabStates[target];
    // 只记每个分类「第一次被建出来」的时刻：和 stall 行对齐就能看出
    // 那一下停顿是不是花在建页上。
    if (_markedBuiltTabs.add(target)) {
      FrameStats.mark('page first build tab=$target');
    }
    final isActive = target == ref.read(homeProvider).tabIndex;
    final body = !isActive && _tabBodies[target] != null
        ? _tabBodies[target]!
        : saved == null
        ? _tabBodies[target] ??= [SliverToBoxAdapter(child: _skeleton())]
        : _bodyFor(
            target,
            saved,
            gridWidth,
            textScale,
            gutter: gutter,
            gap: gap,
            usesSideNav: usesSideNav,
          );
    return ColoredBox(
      color: palette.canvas,
      child: RefreshIndicator(
        color: HomePalette.accent,
        backgroundColor: palette.surface,
        onRefresh: _refresh,
        child: CustomScrollView(
          key: const Key('home_feed'),
          controller: _scrollFor(target),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: body,
        ),
      ),
    );
  }

  Widget _skeleton() => const HomeSkeleton();

  List<Widget> _contentSlivers(
    HomeState state,
    double gridWidth, {
    required double gutter,
    required double gap,
    required bool usesSideNav,
  }) {
    if (state.error != null &&
        state.items.isEmpty &&
        _cellsOfCurrentTab(state).isEmpty) {
      return [
        SliverToBoxAdapter(
          child: HomeFeedError(
            headline: '故事还在路上',
            message: '暂时无法加载推荐，稍后再试一次。',
            detail: state.error!,
            onRetry: _refresh,
          ),
        ),
      ];
    }

    final items = _visibleItems(state);
    if (items.isNotEmpty) _hadContent = true;
    final now = _readingNow(state);
    final lead = now?.item;
    final blockBody = _blockBodySlivers(
      state,
      gridWidth,
      kind: _kindOf(state),
      lead: lead,
      gutter: gutter,
      gap: gap,
      usesSideNav: usesSideNav,
    );
    _logShape(state, blockBody != null);

    if (blockBody != null) {
      return [
        if (now != null) _continueRow(now, gutter: gutter),
        ...blockBody,
        _footer(state),
        _bottomSpacer(context),
      ];
    }
    if (items.isNotEmpty) {
      return [
        if (now != null) _continueRow(now, gutter: gutter),
        ..._fallbackGrid(
          state,
          items,
          gridWidth,
          lead: lead,
          gutter: gutter,
          gap: gap,
        ),
        _footer(state),
        _bottomSpacer(context),
      ];
    }
    if (state.isLoading || state.hasMore) {
      if (!state.isLoading &&
          state.tabIndex == ref.read(homeProvider).tabIndex) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _maybeLoadMore());
      }
      // `alx.xml` points its `SkeletonLayout` at `cmc`, so a cold first load
      // paints the skeleton rather than a spinner.
      if (_hadContent) {
        return [const SliverToBoxAdapter(child: HomeFeedLoading())];
      }
      return [SliverToBoxAdapter(child: _skeleton())];
    }
    return [
      SliverFillRemaining(
        hasScrollBody: false,
        child: HomeFeedEmpty(
          title: '暂无内容',
          message: '换个分类，或刷新发现新故事',
          actionLabel: '刷新推荐',
          onRefresh: _refresh,
        ),
      ),
    ];
  }

  /// 「继续阅读」显示哪一本：只在推荐页、有阅读史、且这一本没被关掉时出现。
  ReadingNow? _readingNow(HomeState state) {
    if (state.tabIndex != 0) return null;
    // Pagination and layout changes don't invalidate the Hive snapshot.
    if (!_historyRead) {
      _latestReading = latestReadingNow();
      _historyRead = _historyListenable != null;
    }
    final now = _latestReading;
    if (now == null) return null;
    return HomeContinuePreferences.instance.isDismissed(now.item) ? null : now;
  }

  Widget _continueRow(ReadingNow now, {required double gutter}) =>
      SliverToBoxAdapter(
        child: HomeContinueRow(
          now: now,
          onOpen: () => _resumeItem(now.item),
          onDismiss: () => HomeContinuePreferences.instance.dismiss(now.item),
          gutter: gutter,
        ),
      );

  void _logShape(HomeState state, bool blocks) {
    // 设备日志：分类页到底画的是区块还是卡片网格、画了多少张。听书出问题时
    // 这一行直接说明它被画成了哪一种版式。
    final shape = blocks
        ? 'blocks tab=${state.tabIndex} '
              'cells=${describeHomeCells(_cellsOfCurrentTab(state))}'
        : 'grid tab=${state.tabIndex} items=${_visibleItems(state).length}';
    if (shape == _loggedShape) return;
    _loggedShape = shape;
    AppLog.d('home', '渲染 $shape');
  }

  void _openSearch() {
    Navigator.push(
      context,
      SearchRoute.open<void>(context, builder: (_) => const SearchPage()),
    );
  }

  /// 官方搜索行右上角的「分类」入口（`alx.xml` `i_y`）。官方点它走
  /// `turnToCategoryTab` → `//category` 路由（`BookCategoryActivity` →
  /// `KmpCategoryFragment`）；这里打开同结构的分类页。
  void _openCategory() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const CategoryPage()),
    );
  }

  /// The rank board. Its catalogue (and the rank id the entries endpoint needs)
  /// only exist inside the novel homepage response the app already fetches.
  ///
  /// Note: 榜单目录与 rank_id 的来源 — 见
  /// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
  void _openRanks() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const RankPage()),
    );
  }

  /// Reloads the homepage rank preview for one board.
  ///
  /// Official flow: `RankMixContentHolder.K7` fetches the picked board through
  /// the same rank endpoint and swaps the preview in place, so the page stays
  /// put. Only the first page is needed — the rail scrolls the rest.
  Future<List<MediaItem>> _loadRankPreview(String rankId, int algo) async {
    final board = await ApiClient.instance.rankBoard(
      rankId: rankId,
      algo: algo,
    );
    return [
      for (final entry in board.entries)
        if (entry.id.isNotEmpty) entry.toMediaItem(),
    ];
  }

  void _openItem(MediaItem item) {
    openBookDetail(context, item);
  }

  Future<void> _resumeItem(MediaItem item) async {
    if (await openRecentBook(context, item, readerStore: widget.readerStore)) {
      return;
    }
    if (!mounted) return;
    await openBookDetail(context, item, entry: BookOpenEntry.shelf);
  }
}
