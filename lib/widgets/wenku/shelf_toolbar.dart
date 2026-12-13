// Ported from Wenku8_Flutter (revision ebcd7f1):
//   lib/library_toolbar.dart            -> ShelfToolbar (LibraryToolbar)
//   lib/pages.dart (today-reading pill) -> ShelfTodayReadingPill
//
// Mechanical substitutions for dependencies fqapp does not carry:
// - `native_effects.dart` NativeGlassGroup -> the vendored
//   `liquid_glass_easy` LiquidGlassBatch (same fresh, non-inherited batch;
//   `preserveMemberClip` and `enabled` forwarded). This is the same mapping
//   already used by `book_collection_layout.dart`.
// - `CompactMainPageControls` -> constant false (fqapp has no compact
//   main-page scope). The narrow/large-text count wrap is kept as a plain
//   width+text-scale rule so the toolbar still never overflows.
// - `app_ui.dart` AppText -> `src/app_text.dart`; ArchiveIcon/ArchiveCode ->
//   `wenku_archive.dart`/`wenku_icons.dart`; GlassTextButton/GlassIconButton ->
//   `wenku_glass.dart` (same APIs).
// - `package:cupertino_ui/cupertino_ui.dart` -> `package:material_ui/material_ui.dart` plus
//   `CupertinoIcons`; these widgets only use members both libraries expose.
//
// fqapp additions:
// - `ShelfToolbar.leading` hosts the page's today-reading pill without
//   changing the upstream category/count/filter/view lanes.
// - `ShelfTodayReadingPill` is the archive-styled replacement for the page's
//   old HomeChip pill (same text, e-ink keeps a black outline).

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';
import 'src/app_text.dart';
import 'wenku_loading.dart';
import 'wenku_theme.dart';

AppleBooksPalette _resolveToolbarPalette(BuildContext context) {
  final palette = AppleBooksPalette.of(context);
  final eink = palette.eink || WenkuTheme.isEinkOf(context);
  return eink == palette.eink
      ? palette
      : AppleBooksPalette(palette.dark, eink: true, oled: false);
}

/// A single quiet line shared by the shelf, history and collection tabs.
///
/// The category button owns the left lane, the count sits beside it, and the
/// filter/view icon actions keep their own 46dp hit areas. At very narrow
/// widths with large text the count drops to a second line instead of
/// squeezing the category label.
class ShelfToolbar extends StatelessWidget {
  const ShelfToolbar({
    super.key,
    required this.category,
    required this.count,
    this.onCategory,
    this.onFilter,
    this.onView,
    this.categoryKey,
    this.filterKey,
    this.viewKey,
    this.activeFilters = 0,
    this.loading = false,
    this.showCategory = true,
    this.showFilter = true,
    this.showView = true,
    this.leading,
  });
  final String category;
  final int count, activeFilters;
  final VoidCallback? onCategory, onFilter, onView;
  final Key? categoryKey, filterKey, viewKey;
  final bool loading, showCategory, showFilter, showView;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final palette = _resolveToolbarPalette(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final countLabel = loading
        ? const InlineSkeleton(width: 38, height: 18)
        : AppText(
            '${activeFilters == 0 ? '' : '筛选 · '}$count 本',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: palette.secondaryInk,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
    return LayoutBuilder(
      builder: (context, constraints) {
        final separateCount =
            constraints.maxWidth < 340 && textScaler.scale(14) > 17;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: 10)],
                if (showCategory)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _ToolbarCategoryPill(
                        key: categoryKey,
                        category: category,
                        palette: palette,
                        onPressed: onCategory,
                      ),
                    ),
                  )
                else
                  const Spacer(),
                if (!separateCount) ...[const SizedBox(width: 12), countLabel],
                if (showFilter) ...[
                  const SizedBox(width: 8),
                  Semantics(
                    value: activeFilters == 0 ? '未筛选' : '$activeFilters 项筛选',
                    child: _ToolbarIconPill(
                      key: filterKey,
                      icon: CupertinoIcons.line_horizontal_3_decrease,
                      label: '筛选',
                      palette: palette,
                      active: activeFilters > 0,
                      onPressed: onFilter,
                    ),
                  ),
                ],
                if (showView) ...[
                  const SizedBox(width: 6),
                  _ToolbarIconPill(
                    key: viewKey,
                    icon: CupertinoIcons.rectangle_grid_1x2,
                    label: '视图',
                    palette: palette,
                    onPressed: onView,
                  ),
                ],
              ],
            ),
            if (separateCount)
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 4),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: countLabel,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ToolbarCategoryPill extends StatelessWidget {
  const _ToolbarCategoryPill({
    super.key,
    required this.category,
    required this.palette,
    required this.onPressed,
  });

  final String category;
  final AppleBooksPalette palette;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final shape = AppleBooksShape.superellipse(
      AppleBooksShape.pillRadius,
      side: palette.eink
          ? const BorderSide(color: Colors.black, width: 1)
          : BorderSide.none,
    );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      child: Material(
        color: palette.eink ? Colors.white : palette.secondarySurface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          customBorder: shape,
          splashFactory: NoSplash.splashFactory,
          highlightColor: palette.eink
              ? Colors.transparent
              : palette.ink.withValues(alpha: 0.06),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 34, minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.folder, size: 15, color: palette.ink),
                  const SizedBox(width: 7),
                  Flexible(
                    child: AppText(
                      category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    CupertinoIcons.chevron_down,
                    size: 11,
                    color: palette.secondaryInk,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolbarIconPill extends StatelessWidget {
  const _ToolbarIconPill({
    super.key,
    required this.icon,
    required this.label,
    required this.palette,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final AppleBooksPalette palette;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final shape = AppleBooksShape.superellipse(
      AppleBooksShape.pillRadius,
      side: palette.eink
          ? const BorderSide(color: Colors.black, width: 1)
          : BorderSide.none,
    );
    final fill = palette.eink
        ? (active ? Colors.black : Colors.white)
        : palette.secondarySurface;
    final iconColor = palette.eink
        ? (active ? Colors.white : Colors.black)
        : (active ? palette.accentGraphic : palette.ink);
    return Semantics(
      label: label,
      button: true,
      enabled: onPressed != null,
      child: Tooltip(
        message: label,
        child: Material(
          color: fill,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: shape,
            splashFactory: NoSplash.splashFactory,
            highlightColor: palette.eink
                ? Colors.transparent
                : palette.ink.withValues(alpha: 0.06),
            child: SizedBox(
              width: 38,
              height: 34,
              child: Icon(icon, size: 17, color: iconColor),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Apple Books styled "今日已读 N 分钟" pill.
///
/// Regular appearance uses a subtle `secondarySurface` superellipse pill;
/// e-ink draws a 1px black outline so the white capsule stays visible on the
/// white canvas.
class ShelfTodayReadingPill extends StatelessWidget {
  const ShelfTodayReadingPill({super.key, required this.minutes});
  final int minutes;

  @override
  Widget build(BuildContext context) {
    final palette = _resolveToolbarPalette(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.eink ? Colors.white : palette.secondarySurface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(CupertinoIcons.clock, size: 13, color: palette.secondaryInk),
            const SizedBox(width: 5),
            AppText(
              '今日已读$minutes分钟',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: palette.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
