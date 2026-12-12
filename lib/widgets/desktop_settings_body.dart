import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/settings_category_page.dart';
import 'apple_books/apple_books_design.dart';

class DesktopSettingsBody extends StatefulWidget {
  const DesktopSettingsBody({super.key, required this.categories});
  final List<SettingsCategory> categories;
  @override
  State<DesktopSettingsBody> createState() => _DesktopSettingsBodyState();
}

class _DesktopSettingsBodyState extends State<DesktopSettingsBody> {
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final category = widget.categories[_selected];
    final dividerWidth = palette.eink ? 1.0 : 0.5;
    return LayoutBuilder(
      builder: (context, constraints) {
        final railWidth = constraints.maxWidth >= 960 ? 264.0 : 232.0;
        return Row(
          children: [
            SizedBox(
              width: railWidth,
              child: ColoredBox(
                color: palette.sidebar,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 16, 12),
                      child: Text(
                        '设置',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                          color: palette.ink,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                        children: [
                          for (var i = 0; i < widget.categories.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: _categoryRow(i, palette),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            VerticalDivider(
              width: dividerWidth,
              thickness: dividerWidth,
              color: palette.separator,
            ),
            Expanded(
              child: ColoredBox(
                color: palette.groupedCanvas,
                child: KeyedSubtree(
                  key: ValueKey(_selected),
                  child: Navigator(
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder:
                          category.pageBuilder ??
                          (_) => SettingsCategoryPage(
                            title: category.title,
                            items: category.items,
                            itemsBuilder: category.itemsBuilder,
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// macOS System Settings / `books-plus` style 10dp superellipse pill selection
  /// with clean trailing value and check indicator.
  Widget _categoryRow(int index, AppleBooksPalette palette) {
    final category = widget.categories[index];
    final selected = _selected == index;
    final value = category.value;
    final einkSelected = palette.eink && selected;
    final pillColor = !selected
        ? Colors.transparent
        : palette.eink
        ? Colors.black
        : palette.dark
        ? palette.secondarySurface
        : Colors.black.withValues(alpha: 0.06);
    final titleColor = einkSelected ? Colors.white : palette.ink;
    final subtitleColor = einkSelected ? Colors.white : palette.secondaryInk;
    final iconColor = einkSelected
        ? Colors.white
        : (selected ? palette.accentText : palette.secondaryInk);

    return Material(
      color: pillColor,
      shape: AppleBooksShape.superellipse(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _selected = index),
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(category.icon, size: 18, color: iconColor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      category.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        height: 1.25,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: titleColor,
                      ),
                    ),
                    if (category.subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        category.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.3,
                          color: subtitleColor,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (value != null || selected) ...[
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (value != null)
                      Text(
                        value,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: subtitleColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (value != null && selected) const SizedBox(width: 6),
                    if (selected)
                      Icon(
                        LucideIcons.check,
                        size: 15,
                        color: einkSelected ? Colors.white : palette.accentText,
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
