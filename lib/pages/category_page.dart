import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/category_front.dart';
import '../services/api_client.dart';
import '../services/app_theme.dart';
import '../services/desktop_platform.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/category/category_dim_rail.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_feed_states.dart';
import 'search_page.dart';

/// 分类浏览页（Apple Books 侧边维度栏 + 超椭圆分类瓦片网格）。
///
/// 数据一次 GET 一个频道（`category_tab` 不同瓦片不同）。
class CategoryPage extends StatefulWidget {
  const CategoryPage({super.key, this.loader});

  /// 数据源注入（生产默认 [ApiClient.categoryFront]；测试替换，同
  /// [SearchPage] 的 loader 规矩——页测不落网络）。
  final Future<CategoryFront> Function({int tab})? loader;

  @override
  State<CategoryPage> createState() => _CategoryPageState();
}

/// 右侧内容区的一个分组（官方 `CategoryCellItem` 的老 schema 重建）。
class _Section {
  const _Section(this.title, this.tiles);

  final String title;
  final List<CategoryTile> tiles;
}

/// 官方收起态每组只显示前 30 颗（`CollectionsKt.take(_, 30)`）。
const _collapsedCount = 30;

/// 桌面下每颗 chip 的目标宽度。
const double _chipTargetWidth = 170;

/// 列数夹取区间：下限固定为三列，上限防超宽屏排出过窄瓦片。
const int _chipMinColumns = 3;
const int _chipMaxColumns = 10;

/// 按内容区可用宽度（已扣掉左右 padding）算列数。
int _chipColumnsFor(double contentWidth) => (contentWidth / _chipTargetWidth)
    .floor()
    .clamp(_chipMinColumns, _chipMaxColumns);

class _CategoryPageState extends State<CategoryPage> {
  CategoryFront? _front;
  String? _error;
  int _tabValue = 1;
  int _selected = 0;
  bool _loading = false;

  /// 每次 [_load] 自增。请求回来时只有最新一代能落地：加载期间再切频道
  /// 不会被丢掉，先发后到的旧频道响应也不会覆盖新频道的内容。
  int _loadGeneration = 0;

  List<_Section> _sections = const [];
  final Set<int> _expanded = <int>{};
  final ScrollController _scroll = ScrollController();
  bool _programmaticScroll = false;

  /// 当前列数，由 [build] 里的 `LayoutBuilder` 按实际宽度写回。
  int _columns = _chipMinColumns;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<CategoryFront> _fetch({required int tab}) =>
      widget.loader?.call(tab: tab) ??
      ApiClient.instance.categoryFront(tab: tab);

  Future<void> _load({int? tab}) async {
    final target = tab ?? _tabValue;
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final front = await _fetch(tab: target);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _tabValue = target;
        _front = front;
        _error = front.isEmpty ? '分类暂时没有内容，稍后再试' : null;
        _sections = front.isEmpty ? const <_Section>[] : _sectionsFor(front);
        _selected = 0;
        _expanded.clear();
      });
      // 频道重取后回到顶部（控制器复用，extent 已变，须等布局落地）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = userFacingError(error));
    } finally {
      // 失败也要复位：否则转圈永远挡在重试前面，重试会被 `_loading` 吞掉。
      if (mounted && generation == _loadGeneration) {
        setState(() => _loading = false);
      }
    }
  }

  static List<_Section> _sectionsFor(CategoryFront front) {
    final out = <_Section>[_Section('热门标签', front.tiles)];
    for (final dim in front.dims) {
      if (dim.value == '0') continue;
      final tiles = front.tiles.where((t) => t.dim == dim.value).toList();
      if (tiles.isNotEmpty) out.add(_Section(dim.name, tiles));
    }
    return out;
  }

  // —— 滚动 ↔ 左栏联动（前缀和定位 + 反向高亮）——
  // 所有行高都是定值：组头上距 16 + 组头 24 + 每网格行 40（上4+32+下4）。
  double _sectionHeight(int index) {
    final section = _sections[index];
    final visible = _expanded.contains(index)
        ? section.tiles.length
        : (section.tiles.length > _collapsedCount
              ? _collapsedCount
              : section.tiles.length);
    final rows = (visible / _columns).ceil();
    return 16 + 24 + rows * 40.0;
  }

  double _sectionOffset(int index) {
    var offset = 0.0;
    for (var i = 0; i < index; i++) {
      offset += _sectionHeight(i);
    }
    return offset;
  }

  void _onScroll() {
    if (_programmaticScroll) return;
    var selected = 0;
    for (var i = 0; i < _sections.length; i++) {
      if (_sectionOffset(i) <= _scroll.offset + 1) selected = i;
    }
    if (selected != _selected) setState(() => _selected = selected);
  }

  void _scrollToSection(int index) {
    if (!_scroll.hasClients) return;
    setState(() => _selected = index);
    final target = _sectionOffset(
      index,
    ).clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
    final reduceMotion =
        einkModeNotifier.value || MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) {
      _programmaticScroll = true;
      _scroll.jumpTo(target);
      _programmaticScroll = false;
      return;
    }
    _programmaticScroll = true;
    _scroll
        .animateTo(
          target,
          duration: const Duration(milliseconds: 300),
          curve: Curves.ease,
        )
        .whenComplete(() {
          _programmaticScroll = false;
          if (mounted && _selected != index) {
            setState(() => _selected = index);
          }
        });
  }

  void _toggle(int index) {
    setState(() {
      if (!_expanded.remove(index)) _expanded.add(index);
    });
  }

  void _openSearch({String? query, String? tag}) {
    final category = switch (_tabValue) {
      3 => SearchCategory.audio,
      _ => SearchCategory.book,
    };
    Navigator.of(context).push(
      SearchRoute.open<void>(
        context,
        builder: (_) => SearchPage(
          initialQuery: query,
          initialTag: tag,
          initialCategory: category,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final front = _front;
    return Scaffold(
      backgroundColor: palette.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _TopBar(
              tabs: front?.tabs ?? const [],
              selected: _tabValue,
              onSelect: (v) => _load(tab: int.tryParse(v) ?? 1),
              onSearch: _openSearch,
            ),
            if (_loading)
              Padding(
                padding: const EdgeInsets.only(top: 120),
                child: CircularProgressIndicator(color: palette.accentGraphic),
              )
            else if (_error != null)
              Expanded(
                child: Center(
                  child: HomeStateView(
                    key: const Key('category_retry'),
                    icon: LucideIcons.cloud_off,
                    title: _error!,
                    actionLabel: '重试',
                    actionIcon: LucideIcons.refresh_cw,
                    onAction: () => _load(),
                  ),
                ),
              )
            else if (front != null)
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = _chipColumnsFor(
                      constraints.maxWidth - categoryDimRailWidth - 32,
                    );
                    _columns = columns;
                    return Row(
                      children: [
                        CategoryDimRail(
                          titles: [
                            for (final section in _sections) section.title,
                          ],
                          selectedIndex: _selected,
                          onSelect: _scrollToSection,
                        ),
                        Expanded(
                          child: _SectionList(
                            state: this,
                            columns: columns,
                            onSearch: (name) => _openSearch(tag: name),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 顶栏：返回 + 横向频道 tab + 搜索。
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.tabs,
    required this.selected,
    required this.onSelect,
    required this.onSearch,
  });

  final List<CategoryTab> tabs;
  final int selected;
  final ValueChanged<String> onSelect;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(color: palette.separator, width: hairline),
        ),
      ),
      child: Row(
        children: [
          if (isWindowsDesktop)
            const SizedBox(width: 16)
          else
            const Padding(
              padding: EdgeInsets.only(left: 10, right: 6),
              child: HomeBackButton(key: Key('category_back')),
            ),
          Expanded(
            child: tabs.isEmpty
                ? const SizedBox.shrink()
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(right: 8),
                    itemCount: tabs.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 22),
                    itemBuilder: (context, index) {
                      final tab = tabs[index];
                      final isSelected = int.tryParse(tab.value) == selected;
                      return GestureDetector(
                        key: ValueKey('category_tab_${tab.value}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onSelect(tab.value),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                tab.name,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isSelected
                                      ? palette.ink
                                      : (palette.eink
                                            ? palette.ink
                                            : palette.secondaryInk),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Container(
                                width: 16,
                                height: 2,
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? palette.ink
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(1),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          if (!inDesktopFrame)
            IconButton(
              key: const Key('category_search'),
              icon: Icon(LucideIcons.search, size: 20, color: palette.ink),
              tooltip: '搜索',
              onPressed: onSearch,
            ),
        ],
      ),
    );
  }
}

/// 右侧内容区：纯画布底色 + `13sp` 粗体组头 + 10dp superellipse 分类瓦片网格。
class _SectionList extends StatelessWidget {
  const _SectionList({
    required this.state,
    required this.columns,
    required this.onSearch,
  });

  final _CategoryPageState state;
  final int columns;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return ColoredBox(
      color: palette.canvas,
      child: ListView.builder(
        key: const ValueKey('category_tile_list'),
        controller: state._scroll,
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: state._sections.length,
        itemBuilder: (context, index) => _SectionView(
          state: state,
          index: index,
          section: state._sections[index],
          columns: columns,
          onSearch: onSearch,
        ),
      ),
    );
  }
}

class _SectionView extends StatelessWidget {
  const _SectionView({
    required this.state,
    required this.index,
    required this.section,
    required this.columns,
    required this.onSearch,
  });

  final _CategoryPageState state;
  final int index;
  final _Section section;
  final int columns;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    final collapsible = section.tiles.length > _collapsedCount;
    final visible = collapsible && !state._expanded.contains(index)
        ? section.tiles.take(_collapsedCount).toList()
        : section.tiles;

    return Column(
      children: [
        _SectionHeader(
          keyIndex: index,
          title: section.title,
          collapsible: collapsible,
          expanded: state._expanded.contains(index),
          onToggle: () => state._toggle(index),
        ),
        for (var i = 0; i < visible.length; i += columns)
          _ChipRow(
            tiles: visible.sublist(i, (i + columns).clamp(0, visible.length)),
            columns: columns,
            onSearch: onSearch,
          ),
      ],
    );
  }
}

/// 组头行：上距 16、行高 24；左端组名（13sp 粗体），>30 的组右端挂「展开/收起」。
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.keyIndex,
    required this.title,
    required this.collapsible,
    required this.expanded,
    required this.onToggle,
  });

  final int keyIndex;
  final String title;
  final bool collapsible;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: SizedBox(
        height: 24,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.1,
                color: palette.ink,
              ),
            ),
            if (collapsible)
              GestureDetector(
                key: ValueKey('category_expand_toggle_$keyIndex'),
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Row(
                  children: [
                    Text(
                      expanded ? '收起' : '展开',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: palette.secondaryInk,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      expanded
                          ? LucideIcons.chevron_up
                          : LucideIcons.chevron_down,
                      size: 13,
                      color: palette.secondaryInk,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChipRow extends StatelessWidget {
  const _ChipRow({
    required this.tiles,
    required this.columns,
    required this.onSearch,
  });

  final List<CategoryTile> tiles;
  final int columns;
  final ValueChanged<String> onSearch;

  @override
  Widget build(BuildContext context) {
    final cells = <Widget>[];
    for (var i = 0; i < columns; i++) {
      if (i > 0) cells.add(const SizedBox(width: 8));
      cells.add(
        Expanded(
          child: i < tiles.length
              ? _CategoryChip(
                  tile: tiles[i],
                  onTap: () => onSearch(tiles[i].name),
                )
              : const SizedBox(),
        ),
      );
    }
    return Row(children: cells);
  }
}

/// Apple Books 分类瓦片：10dp superellipse、`secondarySurface` 底色
/// （墨水屏白底 + 1px 黑框），行高 40dp（上 4 + 32 + 下 4）。
class _CategoryChip extends StatelessWidget {
  const _CategoryChip({required this.tile, required this.onTap});

  final CategoryTile tile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: HomePressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        semanticLabel: '搜索${tile.name}分类',
        child: Container(
          key: ValueKey('category_tile_${tile.id}_${tile.name}'),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: ShapeDecoration(
            color: palette.eink ? Colors.white : palette.secondarySurface,
            shape: AppleBooksShape.superellipse(
              10,
              side: palette.eink
                  ? const BorderSide(color: Colors.black, width: 1)
                  : BorderSide.none,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (tile.hot) ...[
                Icon(
                  LucideIcons.flame,
                  size: 14,
                  color: palette.eink ? palette.ink : palette.accentText,
                ),
                const SizedBox(width: 3),
              ],
              Flexible(
                child: Text(
                  tile.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
