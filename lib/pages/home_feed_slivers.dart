part of 'home_page.dart';

extension _HomeFeedSlivers on _HomePageState {
  /// The block pipeline's content slivers, reused verbatim while they still
  /// describe the same cells, width, text scale and lead book.
  List<Widget>? _blockBodySlivers(
    HomeState state,
    double gridWidth, {
    required String kind,
    required MediaItem? lead,
    required double gutter,
    required double gap,
    required bool usesSideNav,
  }) {
    // 每个书城分类都渲染自己那份 `cell_data`（官方 `m0` 对 `tab_type` 一视
    // 同仁地建区块），所以这里不再只放行「推荐」。没带区块的分类照旧落到
    // 下面的兜底网格，不会被空掉。
    final cells = _cellsOfCurrentTab(state);
    if (cells.isEmpty) return null;
    registerDefaultHomeCells(
      onOpenRankBoard: _openRanks,
      loadBoard: _loadRankPreview,
    );

    final scaler = MediaQuery.textScalerOf(context);
    final titleScale = scaler.scale(15);
    final metaScale = scaler.scale(11);
    final leadKey = lead == null ? null : '${lead.kind}:${lead.id}';
    final cached = _blocksBody;
    if (cached != null &&
        identical(_blocksCells, cells) &&
        _blocksTabIndex == state.tabIndex &&
        _blocksLeadKey == leadKey &&
        _blocksWidth == gridWidth &&
        _blocksGutter == gutter &&
        _blocksGap == gap &&
        _blocksUsesSideNav == usesSideNav &&
        _blocksTitleScale == titleScale &&
        _blocksMetaScale == metaScale) {
      return cached;
    }
    _blocksCells = cells;
    _blocksTabIndex = state.tabIndex;
    _blocksLeadKey = leadKey;
    _blocksWidth = gridWidth;
    _blocksGutter = gutter;
    _blocksGap = gap;
    _blocksUsesSideNav = usesSideNav;
    _blocksTitleScale = titleScale;
    _blocksMetaScale = metaScale;

    final slivers = <Widget>[];
    final entries = <MediaItem>[];
    final seen = <String>{};
    var rendered = false;
    for (final cell in cells) {
      // 只有真拿到 widget 才算处理过。handles() 为真但 build() 返回 null 时
      // 要落到 card 分支，否则这个块会被静默跳过。
      final custom = HomeCellRenderers.handles(cell.showType)
          ? HomeCellRenderers.build(context, cell, onOpen: _openItem)
          : null;
      if (custom != null) {
        slivers.add(SliverToBoxAdapter(child: custom));
        rendered = true;
        continue;
      }
      if (!isHomeGridBlock(cell)) continue;
      for (final item in homeCellEntries(cell)) {
        // 以书为主：推荐页的卡片流里混着短剧和听书，这里只留当前
        // 分类的书；其余媒介在自己的分类里出现。
        if (item.kind != kind) continue;
        final key = '${item.kind}:${item.id}';
        // 主视觉已经在上面独占一张卡，网格里不再重复。
        if (key == leadKey || !seen.add(key)) continue;
        entries.add(item);
      }
    }
    if (entries.isNotEmpty) {
      // 多个卡片流合并成一个网格：首页只保留一个「为你推荐」段落，块与块
      // 之间的边界对读书的人没有意义。
      //
      // 只有网格前面还有别的块时才加分区头：听书等分类
      // 没有排行榜，网格就是第一段，再顶着分类名（「短剧」）当标题，等于把
      // 顶栏已经选中的标签又念了一遍。推荐页（tab 0）保留「为你推荐」。
      if (slivers.isNotEmpty || state.tabIndex == 0) {
        slivers.add(
          SliverToBoxAdapter(child: _gridHeader(state, gutter: gutter)),
        );
      } else {
        // 没有分区头时网格直接顶在标签条下面：选中背景块的底边会和第一行
        // 封面贴在一起。用一段留白替掉被去掉的分区头位置（与短剧页同一档）。
        slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 16)));
      }
      slivers.add(_gridBody(entries, gridWidth, gutter: gutter, gap: gap));
      rendered = true;
    }
    if (!rendered) {
      // 这份 `cells` 一个块都没画出来（听书的 337、老后端的未知类型…）：
      // **必须把缓存清掉**。`_blocksCells` 已经在上面改成了这份列表，
      // 若把 `_blocksBody`（上上个分类建的那套 widget）留着，下一次带着
      // **同一份列表实例**的重建就会命中缓存、把上一个分类的排行榜画到
      // 当前分类上——真机上「听书第二次加载变成推荐」就是这么来的。
      _blocksBody = null;
      _blocksCells = null;
      _blocksTabIndex = null;
      _blocksLeadKey = null;
      _blocksWidth = null;
      _blocksGutter = null;
      _blocksGap = null;
      _blocksUsesSideNav = null;
      _blocksTitleScale = null;
      _blocksMetaScale = null;
      return null;
    }
    return _blocksBody = slivers;
  }

  /// 兜底：上游没给区块时，把当前分类的条目排成同一个书架网格。
  List<Widget> _fallbackGrid(
    HomeState state,
    List<MediaItem> items,
    double gridWidth, {
    required MediaItem? lead,
    required double gutter,
    required double gap,
  }) {
    final leadKey = lead == null ? null : '${lead.kind}:${lead.id}';
    final scaler = MediaQuery.textScalerOf(context);
    final titleScale = scaler.scale(15);
    final metaScale = scaler.scale(11);
    // 兜底网格只有在「前面还有继续阅读那一行」或者是推荐页时才带分区头；
    // 其余分类的网格就在标签条下面，标题会重复已选中的分类名。
    final withHeader = lead != null || state.tabIndex == 0;
    var sliver = _gridSliver;
    if (sliver == null ||
        !identical(_gridItems, items) ||
        _gridLeadKey != leadKey ||
        _gridTabIndex != state.tabIndex ||
        _gridWidth != gridWidth ||
        _gridGutter != gutter ||
        _gridGap != gap ||
        _gridTitleScale != titleScale ||
        _gridMetaScale != metaScale) {
      final entries = lead == null
          ? items
          : [
              for (final item in items)
                if (item.kind != lead.kind || item.id != lead.id) item,
            ];
      if (entries.isEmpty) return const [];
      _gridItems = items;
      _gridLeadKey = leadKey;
      _gridTabIndex = state.tabIndex;
      _gridWidth = gridWidth;
      _gridGutter = gutter;
      _gridGap = gap;
      _gridTitleScale = titleScale;
      _gridMetaScale = metaScale;
      sliver = _gridSliver = _gridBody(
        entries,
        gridWidth,
        gutter: gutter,
        gap: gap,
      );
    }
    return [
      if (withHeader)
        SliverToBoxAdapter(child: _gridHeader(state, gutter: gutter))
      else
        // 无分区头时留一段空白，别让选中标签的背景块贴着第一行封面。
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
      sliver,
    ];
  }

  Widget _gridHeader(HomeState state, {required double gutter}) =>
      HomeSectionLabel(
        code: _gridCode(state),
        title: _gridTitle(state),
        gutter: gutter,
      );

  /// 分区编号：排行榜占了 01，网格就是 02；没有排行榜时网格自己从 01 起。
  String _gridCode(HomeState state) {
    final hasRank = _cellsOfCurrentTab(
      state,
    ).any((cell) => cell.showType == kHomeCellRank);
    return hasRank ? '02 / FOR YOU' : '01 / FOR YOU';
  }

  /// One book grid: cover, title, one meta line, nothing else.
  Widget _gridBody(
    List<MediaItem> entries,
    double gridWidth, {
    required double gutter,
    required double gap,
  }) {
    final cardWidth = homeShelfCardWidth(context, gridWidth, gap: gap);
    return SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      sliver: SliverGrid(
        gridDelegate: homeShelfDelegate(context, gridWidth, gap: gap),
        delegate: SliverChildBuilderDelegate((context, index) {
          final item = entries[index];
          final key = '${item.kind}:${item.id}';
          return HomeEntrance(
            key: ValueKey(key),
            index: index,
            // Only the first appearance of an item animates; see HomeEntrance.
            animate: _entered.add(key),
            child: HomeMediaCard(
              item: item,
              coverWidth: cardWidth,
              radius: homeCoverRadius,
              titleSize: homeCardTitleSize,
              archiveCode: homeFileCode(item),
              onTap: () => _openItem(item),
            ),
          );
        }, childCount: entries.length),
      ),
    );
  }

  String _gridTitle(HomeState state) {
    if (state.tabIndex == 0) return '为你推荐';
    return ref.read(homeProvider.notifier).identityOf(state.tabIndex).name;
  }

  /// 流尾三态：加载中 / 追加失败可重试 / 已到底。
  Widget _footer(HomeState state) {
    if (state.isLoadMore) {
      return SliverToBoxAdapter(
        child: HomeStreamFooter.loading(onRetry: _retryLoadMore),
      );
    }
    if (state.error != null) {
      return SliverToBoxAdapter(
        child: HomeStreamFooter.retry(onRetry: _retryLoadMore),
      );
    }
    if (!state.hasMore) {
      return const SliverToBoxAdapter(child: HomeStreamFooter.done());
    }
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  SliverToBoxAdapter _bottomSpacer(BuildContext context) =>
      SliverToBoxAdapter(child: SizedBox(height: homeBottomClearance(context)));
}
