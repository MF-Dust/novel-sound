part of 'home_provider.dart';

/// Immutable view-model of the home recommendation feed.
class HomeState {
  final List<MediaItem> items;

  /// The same page keeping upstream block boundaries (see [HomeCell]).
  ///
  /// Empty when the payload had no recognisable blocks, or when the page came
  /// from the disk cache. Callers that render blocks must fall back to [items]
  /// rather than showing nothing.
  final List<HomeCell> cells;

  /// 这份 [cells] 属于哪个顶栏分类（加载它的那个 tab 的下标）。
  ///
  /// 渲染区块前必须拿它和 [tabIndex] 比一次：上游曾把 `tab_index` 写死成 0，
  /// 于是「听书」里画出了推荐榜。请求侧已经修好，这里让数据自己声明归属，
  /// 页面就不必猜这份区块是谁的。`null` 表示来源没有声明（旧快照/测试构造），
  /// 此时按原来的方式照常渲染。
  final int? cellsTabIndex;

  final int tabIndex;

  /// 服务端下发的顶栏分类（`data.tab_item`）。空时调用方用 [HomeNotifier.tabs]
  /// 的本地兜底表。
  final List<HomeTabItem> tabs;

  final bool isLoading;
  final bool isLoadMore;
  final bool hasMore;
  final String? error;

  const HomeState({
    this.items = const [],
    this.cells = const [],
    this.cellsTabIndex,
    this.tabs = const [],
    this.tabIndex = 0,
    this.isLoading = false,
    this.isLoadMore = false,
    this.hasMore = true,
    this.error,
  });

  HomeState copyWith({
    List<MediaItem>? items,
    List<HomeCell>? cells,
    int? cellsTabIndex,
    bool clearCellsTabIndex = false,
    List<HomeTabItem>? tabs,
    int? tabIndex,
    bool? isLoading,
    bool? isLoadMore,
    bool? hasMore,
    String? error,
    bool clearError = false,
  }) {
    return HomeState(
      items: items ?? this.items,
      cells: cells ?? this.cells,
      // 区块换了归属要能一起改；没给就沿用上一次的归属。
      cellsTabIndex: clearCellsTabIndex
          ? null
          : (cellsTabIndex ?? this.cellsTabIndex),
      tabs: tabs ?? this.tabs,
      tabIndex: tabIndex ?? this.tabIndex,
      isLoading: isLoading ?? this.isLoading,
      isLoadMore: isLoadMore ?? this.isLoadMore,
      hasMore: hasMore ?? this.hasMore,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Mutable pagination state owned by exactly one tab.
class _TabFeed {
  List<MediaItem> items = [];

  /// Upstream blocks for the current page; empty when none were recognised.
  List<HomeCell> cells = [];

  /// 追加页的书：区块管线渲染 `cells`，而分页响应不再带区块结构，新拉的
  /// 书若只进 [items] 就永远进不了网格。这里按去重顺序攒着，发布 state
  /// 时在全部原始区块之后形成一个唯一的流区块（见 [cellsForView]）。
  final List<MediaItem> appendedStreamItems = [];

  /// 服务端下发的顶栏分类，跟区块一起按整页替换（分页响应里只有第一页
  /// 带 `tab_item`，跟其他光标字段一样不能在追加时被空值冲掉）。
  List<HomeTabItem> tabs = [];
  int offset = 0;
  String? sessionId;
  int searchPage = 0;
  Map<String, int> searchPages = const {};
  Map<String, int> searchOffsets = const {};
  bool audioSearchExhausted = false;
  final Set<String> seen = {};
  bool recommendExhausted = false;
  bool hasMore = true;
  bool loaded = false;

  /// 上一次 load 的响应没落地（被切分类取消、或页面已换）：列表里可能是
  /// 快照种子而不是新数据，下次进入要回源。`loaded` 区分不了这种情况——
  /// 快照在 await 之前就铺了 items，取消时 `loaded` 仍是假但 items 非空。
  bool stale = false;

  void reset() {
    items = [];
    cells = [];
    appendedStreamItems.clear();
    _viewCache = null;
    offset = 0;
    sessionId = null;
    searchPage = 0;
    searchPages = const {};
    searchOffsets = const {};
    audioSearchExhausted = false;
    seen.clear();
    recommendExhausted = false;
    hasMore = true;
    loaded = false;
    stale = false;
  }

  /// 发布给 UI 的区块：追加页作为唯一的尾部卡片流。
  ///
  /// 上游的 339 书卡位于 385 的 children 里，而 flatten 会先返回 items。
  /// 若把追加卡写进原 385.items，它们会排到所有旧 children 前面；有多个
  /// 385 时还会把同一批卡复制到每个区块。独立的尾部 385 保持原始区块
  /// 不变，并让页面去重后的卡片顺序严格成为「原卡片 → 追加卡片」。
  ///
  /// 结果按需缓存：切回一个分类时 `selectTab` 会再读一次，若每次都拼一份
  /// 新列表，页面那边「数据没变就复用 body」的判据永远不成立，切一次就
  /// 重建一次整页。缓存随 `reset()` 与追加一并失效。
  List<HomeCell>? _viewCache;

  List<HomeCell> cellsForView() {
    if (appendedStreamItems.isEmpty) return cells;
    final cached = _viewCache;
    if (cached != null) return cached;
    return _viewCache = [
      ...cells,
      HomeCell(
        showType: kHomeCellDoubleRowFeedShowType,
        name: '',
        id: '',
        style: const {},
        items: List<MediaItem>.unmodifiable(appendedStreamItems),
        children: const [],
      ),
    ];
  }
}

class _FetchedFeed {
  final List<MediaItem> items;

  /// Upstream blocks, when this page came from the bookstore tab feed.
  /// Empty for search/other sources, which have no block structure.
  final List<HomeCell> cells;

  /// 服务端下发的顶栏分类；空表示这页没带 `tab_item`。
  final List<HomeTabItem> tabs;
  final int? nextOffset;
  final String? sessionId;
  final int searchPage;
  final Map<String, int> searchPages;
  final Map<String, int> searchOffsets;
  final bool audioSearchExhausted;
  final bool searchCanAdvance;
  final bool recommendExhausted;
  final bool hasMore;

  const _FetchedFeed({
    required this.items,
    this.cells = const [],
    this.tabs = const [],
    required this.nextOffset,
    required this.sessionId,
    required this.searchPage,
    this.searchPages = const {},
    this.searchOffsets = const {},
    this.audioSearchExhausted = false,
    this.searchCanAdvance = false,
    required this.recommendExhausted,
    required this.hasMore,
  });
}

class _Attempt<T> {
  final T? value;
  final Object? error;

  const _Attempt.value(T this.value) : error = null;
  const _Attempt.error(this.error) : value = null;
}

Future<_Attempt<T>> _attempt<T>(Future<T> future) async {
  try {
    return _Attempt<T>.value(await future);
  } catch (error) {
    return _Attempt<T>.error(error);
  }
}
