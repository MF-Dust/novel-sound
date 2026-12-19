import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';

class HomeCategory {
  final String label;

  const HomeCategory(this.label);
}

const homeCategories = [
  HomeCategory('推荐'),
  HomeCategory('小说'),
  HomeCategory('听书'),
  HomeCategory('短篇'),
];

/// 首页分类固定在顶部：Apple Books 胶囊切换条。
class HomeTabBar extends StatelessWidget {
  static const double sidePadding = 16;
  static const double tabSpacing = 8;
  static const double selectedSize = 14;
  static const double unselectedSize = 14;

  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final List<HomeCategory> categories;

  /// Kept for caller compatibility; Apple Books pill tabs do not draw a bottom border.
  final bool showBottomBorder;
  final double horizontalPadding;

  const HomeTabBar({
    super.key,
    required this.selectedIndex,
    required this.onSelect,
    this.categories = homeCategories,
    this.showBottomBorder = true,
    this.horizontalPadding = sidePadding,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final duration = false || MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return ColoredBox(
      color: palette.canvas,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          6,
          horizontalPadding,
          10,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var index = 0; index < categories.length; index++) ...[
              if (index > 0) const SizedBox(width: tabSpacing),
              _tab(index, duration, palette),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tab(int index, Duration duration, AppleBooksPalette palette) {
    final selected = index == selectedIndex;
    final category = categories[index];
    return Semantics(
      selected: selected,
      child: HomePressable(
        key: ValueKey('home_category_$index'),
        onTap: () => onSelect(index),
        borderRadius: BorderRadius.circular(999),
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
          decoration: ShapeDecoration(
            color: selected
                ? palette.ctaFill
                : (false ? Colors.white : palette.secondarySurface),
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(999),
              side: false && !selected
                  ? const BorderSide(color: Colors.black, width: 1)
                  : BorderSide.none,
            ),
          ),
          child: AnimatedDefaultTextStyle(
            duration: duration,
            curve: Curves.easeOutCubic,
            style: TextStyle(
              fontSize: selected ? selectedSize : unselectedSize,
              height: 1.2,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? palette.ctaOnFill : palette.secondaryInk,
            ),
            child: Text(category.label, maxLines: 1),
          ),
        ),
      ),
    );
  }
}
