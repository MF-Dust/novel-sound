import 'package:material_ui/material_ui.dart';

import '../../models/rank.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart' show homeGutter;

/// Apple Books superellipse pill segment shared by rank board tabs and
/// category chips (`ctaFill`/`ctaOnFill` when selected, `secondarySurface`
/// when unselected, 1px black border on e-ink).
class RankPillSegment extends StatelessWidget {
  const RankPillSegment({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.semanticLabel,
    this.horizontalPadding = 14,
  });

  static const double minTapTarget = 44;
  static const double visualHeight = 32;

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? semanticLabel;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final background = selected ? palette.ctaFill : palette.secondarySurface;
    final foreground = selected ? palette.ctaOnFill : palette.ink;
    final side = palette.eink && !selected
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide.none;

    return Semantics(
      selected: selected,
      button: true,
      label: semanticLabel,
      excludeSemantics: semanticLabel != null,
      onTap: onTap,
      child: HomePressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: 48,
            minHeight: minTapTarget,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: background,
                shape: AppleBooksShape.superellipse(
                  AppleBooksShape.pillRadius,
                  side: side,
                ),
              ),
              child: SizedBox(
                height: visualHeight,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                  child: Center(
                    widthFactor: 1,
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.2,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: foreground,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 榜单层级：Apple Books superellipse pill segments.
class RankBoardTabs extends StatelessWidget {
  const RankBoardTabs({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<RankTab> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: RankPillSegment.minTapTarget,
      child: ListView.separated(
        key: const Key('rank_tabs'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: homeGutter),
        itemCount: tabs.length,
        separatorBuilder: (context, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final tab = tabs[index];
          return Center(
            child: RankPillSegment(
              key: ValueKey('rank_tab_${tab.algo}'),
              label: tab.name,
              selected: index == selectedIndex,
              semanticLabel: '查看${tab.name}',
              onTap: () => onSelect(index),
            ),
          );
        },
      ),
    );
  }
}

/// 分类筛选层级：Apple Books superellipse pill segments.
class RankCategoryChips extends StatelessWidget {
  const RankCategoryChips({
    super.key,
    required this.categories,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<RankCategory> categories;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: RankPillSegment.minTapTarget,
      child: ListView.separated(
        key: const Key('rank_categories'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: homeGutter),
        itemCount: categories.length,
        separatorBuilder: (context, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final category = categories[index];
          return Center(
            child: RankPillSegment(
              key: ValueKey('rank_category_${category.id}'),
              label: category.name,
              selected: index == selectedIndex,
              semanticLabel: '筛选${category.name}',
              onTap: () => onSelect(index),
            ),
          );
        },
      ),
    );
  }
}
