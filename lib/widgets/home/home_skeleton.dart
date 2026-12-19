import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'home_archive.dart';
import '../apple_books/apple_books_design.dart';
import 'home_shelf.dart';

/// First-load skeleton, shaped like the shelf it is standing in for.
///
/// 首页改成「继续阅读一行字 / 榜单 / 书籍网格」之后，旧版照 `cmc.xml` 画的
/// 「白色区块 + 四行榜单」已经对不上真实版式：骨架屏价值在于让真卡片落位
/// 时不跳，形状错了反而更跳。这里只留一行字条、一个分区头、两行三列的书封。
class HomeSkeleton extends StatefulWidget {
  const HomeSkeleton({super.key});

  @override
  State<HomeSkeleton> createState() => _HomeSkeletonState();
}

class _HomeSkeletonState extends State<HomeSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Respect the OS "remove animations" setting: no pulse, just the shapes.
    final animate = !MediaQuery.disableAnimationsOf(context);
    final body = LayoutBuilder(
      builder: (context, constraints) {
        final paneWidth = constraints.maxWidth;
        final gutter = homeGutterFor(paneWidth);
        final gap = homeGridGapFor(paneWidth);
        final gridWidth = math.max(0.0, paneWidth - gutter * 2);
        final columns = homeShelfColumns(context, gridWidth, gap: gap);
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ContinueSkeleton(gutter: gutter),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  gutter,
                  homeSectionGap,
                  gutter,
                  homeHeaderGap,
                ),
                // 分区头：编号细条 + 粗标题，和 HomeSectionLabel 同形。
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Bar(width: 68, height: 8, radius: 2),
                    SizedBox(height: 7),
                    _Bar(width: 112, height: 20, radius: 3),
                  ],
                ),
              ),
              _GridSkeleton(gutter: gutter, gap: gap, columns: columns),
            ],
          ),
        );
      },
    );
    if (!animate) return body;
    return FadeTransition(
      // 0.6 -> 1.0：官方 SkeletonLayout 的呼吸透明度。
      opacity: Tween<double>(
        begin: 0.6,
        end: 1,
      ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
      child: body,
    );
  }
}

/// 「继续阅读」骨架：外框 + 动作 / 书名两条。
class _ContinueSkeleton extends StatelessWidget {
  const _ContinueSkeleton({required this.gutter});

  final double gutter;

  @override
  Widget build(BuildContext context) {
    const bars = Row(
      children: [
        _Bar(width: 52, height: 11, radius: 2),
        SizedBox(width: 8),
        Expanded(child: _Bar(height: 12, radius: 2)),
      ],
    );
    final palette = AppleBooksPalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 10, gutter, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: palette.secondarySurface,
          borderRadius: BorderRadius.circular(homePanelRadius),
        ),
        child: bars,
      ),
    );
  }
}

/// 两行动态列数的书封，与真网格的 5:7 比例、自适应栏距和列距一致。
class _GridSkeleton extends StatelessWidget {
  const _GridSkeleton({
    required this.gutter,
    required this.gap,
    required this.columns,
  });

  final double gutter;
  final double gap;
  final int columns;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Column(
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) const SizedBox(height: 20),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var column = 0; column < columns; column++) ...[
                  if (column > 0) SizedBox(width: gap),
                  const Expanded(child: _CardSkeleton()),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CardSkeleton extends StatelessWidget {
  const _CardSkeleton();

  @override
  Widget build(BuildContext context) {
    // 行高与 HomeMediaCard 的标题 / 编号 / 元信息三行对齐。
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: kAppleBooksBookAspectRatio,
          child: _Bar(radius: homeCoverRadius),
        ),
        SizedBox(height: 8),
        _Bar(height: homeCardTitleSize, radius: 2),
        SizedBox(height: 5),
        FractionallySizedBox(
          widthFactor: 0.36,
          alignment: Alignment.centerLeft,
          child: _Bar(height: 8, radius: 1.5),
        ),
        SizedBox(height: 4),
        FractionallySizedBox(
          widthFactor: 0.5,
          alignment: Alignment.centerLeft,
          child: _Bar(height: homeCardMetaSize, radius: 2),
        ),
      ],
    );
  }
}

/// One placeholder bar. Colour comes from the palette so the skeleton sits on
/// the canvas and on OLED the same way the real cards do.
class _Bar extends StatelessWidget {
  const _Bar({this.height, this.width, this.radius = 3});

  final double? height;
  final double? width;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.secondarySurface,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
