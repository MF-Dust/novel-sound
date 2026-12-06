import 'package:material_ui/material_ui.dart';

import '../../services/desktop_platform.dart';
import '../responsive_layout.dart';

import 'home_archive.dart';
import 'home_design.dart';

// The home shelf: one card language, one gutter, one rhythm.
//
// 首页按「以书为主」重做（用户 2026-10-26 拍板），不再逐像素对齐官方书城。
// 这一层只放共享的版式：16dp 栏距、12dp 列距、统一的分区头；卡片在
// home_media_card.dart，榜单在 home_cell_blocks.dart，继续阅读那一行在
// home_reading_row.dart，页面组合在 home_page.dart。

/// The only side gutter on the home surface. 搜索行、分类条、分区头和网格都
/// 落在同一条 16dp 竖线上——旧版 12/16/20 三套栏距是页面看起来「没对齐」
/// 的主因。
const double homeGutter = 16;

/// Column gutter of the book grid. 8dp（官方卡片流的值）在 16dp 栏距下显得
/// 挤，12dp 让两列之间的留白与栏距成比例。
const double homeGridGap = 12;

/// 随可用宽度自适应的首页左右栏距。
double homeGutterFor(double width) => responsiveHorizontalGutter(width);

/// 随可用宽度自适应的书籍网格列间距。
double homeGridGapFor(double width) => responsiveGridGap(width);

/// 网格标题到正文的间距。
const double homeHeaderGap = 12;

/// 分区之间的呼吸。用户 2026-10-30 反馈：收起「继续阅读」后顶部留白显空，
/// 所以从上往下压紧——20dp 对 19sp 标题、12dp 到内容。
const double homeSectionGap = 20;

/// Bottom clearance above the floating navigation bar: bar 64 + its 8dp
/// padding + the system inset + 24dp of breathing room (side-navigation and
/// desktop shells omit the bottom bar).
double homeBottomClearance(BuildContext context) =>
    MainShellLayoutScope.usesSideNavigationOf(context) || isWindowsDesktop
    ? MediaQuery.paddingOf(context).bottom + 24
    : 64 + 8 + MediaQuery.paddingOf(context).bottom + 24;

/// 宽屏（≥900dp）上一格卡片的目标宽度：列数由它反推，不再按断点给固定列数。
const double homeShelfCardTarget = 190;

/// Columns for the book grid.
///
/// 窄屏手机保持 3 列基准，平板/折叠屏平滑过渡到 3–5 列，宽屏与桌面（≥900dp）
/// 按目标卡片宽度反推并限制在 5–8 列（配合 1680dp 内容上限）。
int homeShelfColumns(
  BuildContext context,
  double width, {
  double gap = homeGridGap,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  final textFactor = (scaler.scale(15) / 15).clamp(1.0, 1.8);
  if (width < 520) {
    if (scaler.scale(15) > 22 || width < 324) return 2;
    return 3;
  }
  if (width < 900) {
    final tabletTarget = 155 * textFactor;
    return ((width + gap) / (tabletTarget + gap)).floor().clamp(3, 5);
  }
  // 大字号把目标卡宽一起放大：190dp 里塞 2.4 倍的字会挤成竖条。
  final target = homeShelfCardTarget * textFactor;
  return ((width + gap) / (target + gap)).floor().clamp(5, 8);
}

/// Laid-out width of one card, handed down so the card can decode its cover at
/// exactly this size (and skip a LayoutBuilder of its own).
double homeShelfCardWidth(
  BuildContext context,
  double width, {
  double gap = homeGridGap,
}) {
  final columns = homeShelfColumns(context, width, gap: gap);
  return (width - (columns - 1) * gap) / columns;
}

SliverGridDelegate homeShelfDelegate(
  BuildContext context,
  double width, {
  double gap = homeGridGap,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  final cardWidth = homeShelfCardWidth(context, width, gap: gap);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: homeShelfColumns(context, width, gap: gap),
    crossAxisSpacing: gap,
    mainAxisSpacing: 20,
    mainAxisExtent: homeCardExtent(context, cardWidth, scaler),
  );
}

/// Cover (5:7), two title lines, code row, and metadata.
double homeCardExtent(
  BuildContext context,
  double cardWidth,
  TextScaler scaler,
) {
  return cardWidth * 1.4 +
      8 +
      scaler.scale(homeCardTitleSize) * 1.35 * 2 +
      5 +
      scaler.scale(homeCardCodeSize) * 1.35 +
      2 +
      scaler.scale(homeCardMetaSize) * 1.3 +
      2;
}

/// A section title on the shelf: 19sp, tight tracking, no accent bar, no icon.
///
/// 旧版的「橙色竖条 + 罗盘图标 + 20sp 副标题」是三件套装饰，去掉了；层级
/// 由字号和留白承担。`action` 放在同一行右端（榜单的「更多」）。
///
/// `action` 会参与行高；若它的热区高于标题、且下方紧接标签行，调用方
/// 应将操作区放在「标题 + 标签」旁边的独立列，保持标题下方的间距。
class HomeSectionHeader extends StatelessWidget {
  final String title;
  final Widget? action;

  /// 左右栏距。设置类页面已在外层给卡片留了 16dp，分区头放进卡片时可传
  /// 0 避免与卡片边距叠加。
  final double gutter;

  const HomeSectionHeader({
    super.key,
    required this.title,
    this.action,
    this.gutter = homeGutter,
    this.topPadding = homeSectionGap,
    this.bottomPadding = homeHeaderGap,
  });

  /// 与上一段内容的间距。默认 [homeSectionGap]；紧跟分类条的第一段传小值。
  final double topPadding;

  /// 与下一段内容的间距。默认 [homeHeaderGap]；下一段自带上下留白（如
  /// 榜单标签的 48dp 热区）时传 0，避免两段空白叠加。
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, topPadding, gutter, bottomPadding),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 19,
                height: 1.25,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
                color: palette.ink,
              ),
            ),
          ),
          if (action != null) ...[const SizedBox(width: 12), action!],
        ],
      ),
    );
  }
}
