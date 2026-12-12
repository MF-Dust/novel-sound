import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import 'home_design.dart';

/// 书城顶栏：Apple Books 大标题 + 右端两个轻量胶囊入口（搜索 / 分类）。
///
/// 高度固定，不随内容滚动。
class HomeMasthead extends StatelessWidget {
  /// 应用名（`android:label` 同值）。
  static const String brand = '什锦铺';

  static const double actionSize = 36;

  final VoidCallback onSearch;

  /// 分类入口。null 时不占位。
  final VoidCallback? onCategory;

  /// 左右栏距。
  final double gutter;

  const HomeMasthead({
    super.key,
    required this.onSearch,
    this.onCategory,
    this.gutter = 16,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              brand,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 30,
                height: 1.15,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.7,
                color: palette.ink,
              ),
            ),
          ),
          const SizedBox(width: 12),
          _HeaderAction(
            key: const Key('home_search_button'),
            icon: LucideIcons.search,
            label: '搜索',
            palette: palette,
            onTap: onSearch,
          ),
          if (onCategory != null) ...[
            const SizedBox(width: 8),
            _HeaderAction(
              key: const Key('home_category_button'),
              icon: LucideIcons.layout_grid,
              label: '分类',
              palette: palette,
              onTap: onCategory!,
            ),
          ],
        ],
      ),
    );
  }
}

class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    super.key,
    required this.icon,
    required this.label,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final HomePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const radius = HomeMasthead.actionSize / 2;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: palette.eink ? Colors.white : palette.soft,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(radius),
            side: palette.eink
                ? const BorderSide(color: Colors.black, width: 1)
                : BorderSide.none,
          ),
        ),
        child: HomePressable(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          semanticLabel: label,
          child: SizedBox.square(
            dimension: HomeMasthead.actionSize,
            child: Icon(icon, size: 18, color: palette.ink),
          ),
        ),
      ),
    );
  }
}
