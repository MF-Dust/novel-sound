import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';

/// 左侧维度栏宽度（官方 88dp 定值）。
const double categoryDimRailWidth = 88;

/// 左侧 88dp 维度栏：Apple Books 侧边栏底色 + 0.5dp 右分割线，选中态为
/// 10dp superellipse 强调胶囊（墨水屏退化为黑底白字）。
class CategoryDimRail extends StatelessWidget {
  const CategoryDimRail({
    super.key,
    required this.titles,
    required this.selectedIndex,
    required this.onSelect,
  });

  final List<String> titles;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    return SizedBox(
      width: categoryDimRailWidth,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.sidebar,
          border: Border(
            right: BorderSide(color: palette.separator, width: hairline),
          ),
        ),
        child: ListView.builder(
          padding: EdgeInsets.only(
            top: 8,
            bottom: 8 + MediaQuery.paddingOf(context).bottom,
          ),
          itemCount: titles.length,
          itemBuilder: (context, index) {
            final selected = index == selectedIndex;
            final einkSelected = palette.eink && selected;
            final pillColor = !selected
                ? Colors.transparent
                : palette.eink
                ? Colors.black
                : palette.accent.withValues(alpha: 0.12);
            final textColor = !selected
                ? palette.ink
                : einkSelected
                ? Colors.white
                : palette.accentText;

            return SizedBox(
              height: 48,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Material(
                  key: ValueKey('category_dim_$index'),
                  color: pillColor,
                  shape: AppleBooksShape.superellipse(10),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => onSelect(index),
                    splashFactory: NoSplash.splashFactory,
                    highlightColor: palette.eink
                        ? Colors.transparent
                        : palette.ink.withValues(alpha: 0.04),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          titles[index],
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: textColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
