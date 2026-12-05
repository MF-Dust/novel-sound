import 'package:material_ui/material_ui.dart';

import 'home_archive.dart';
import 'home_design.dart';
import 'home_shelf.dart';

/// First-load skeleton, shaped like the shelf it is standing in for.
///
/// 首页改成「继续阅读一行字 / 榜单 / 书籍网格」之后，旧版照 `cmc.xml` 画的
/// 「白色区块 + 四行榜单」已经对不上真实版式：骨架屏价值在于让真卡片落位
/// 时不跳，形状错了反而更跳。这里只留一行字条、一个分区头、两行三列的书封。
///
/// [classic] 是 f329399 的经典皮肤：继续阅读没有面板外框、分区头是一条
/// 粗横条、书封下面的三行文字更厚，和经典首页的卡片比例对齐。
class HomeSkeleton extends StatefulWidget {
  const HomeSkeleton({super.key}) : classic = false;

  const HomeSkeleton.classic({super.key}) : classic = true;

  final bool classic;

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
    final classic = widget.classic;
    final body = Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ContinueSkeleton(classic: classic),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              homeGutter,
              homeSectionGap,
              homeGutter,
              homeHeaderGap,
            ),
            child: classic
                ? const _Bar(width: 96, height: 18, radius: 4)
                // 分区头：编号细条 + 粗标题，和 HomeSectionLabel 同形。
                : const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Bar(width: 68, height: 8, radius: 2),
                      SizedBox(height: 7),
                      _Bar(width: 112, height: 20, radius: 3),
                    ],
                  ),
          ),
          _GridSkeleton(classic: classic),
        ],
      ),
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

/// 「继续阅读」骨架：档案皮肤是外框 + 动作 / 书名两条；经典皮肤只有那两条。
class _ContinueSkeleton extends StatelessWidget {
  const _ContinueSkeleton({required this.classic});

  final bool classic;

  @override
  Widget build(BuildContext context) {
    final bars = Row(
      children: [
        _Bar(width: 52, height: 11, radius: classic ? 4 : 2),
        const SizedBox(width: 8),
        Expanded(child: _Bar(height: 12, radius: classic ? 4 : 2)),
      ],
    );
    if (classic) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(homeGutter, 10, homeGutter, 10),
        child: bars,
      );
    }
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 10, homeGutter, 10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: palette.soft,
          borderRadius: BorderRadius.circular(homePanelRadius),
        ),
        child: bars,
      ),
    );
  }
}

/// 两行三列的书封，与真网格的 5:7 比例、12dp 列距一致。
class _GridSkeleton extends StatelessWidget {
  const _GridSkeleton({required this.classic});

  final bool classic;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: homeGutter),
      child: Column(
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) const SizedBox(height: 20),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var column = 0; column < 3; column++) ...[
                  if (column > 0) const SizedBox(width: homeGridGap),
                  Expanded(child: _CardSkeleton(classic: classic)),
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
  const _CardSkeleton({required this.classic});

  final bool classic;

  @override
  Widget build(BuildContext context) {
    if (classic) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(aspectRatio: 5 / 7, child: _Bar(radius: 12)),
          SizedBox(height: 8),
          _Bar(height: 14, radius: 4),
          SizedBox(height: 6),
          FractionallySizedBox(
            widthFactor: 0.55,
            alignment: Alignment.centerLeft,
            child: _Bar(height: 14, radius: 4),
          ),
          SizedBox(height: 6),
          FractionallySizedBox(
            widthFactor: 0.4,
            alignment: Alignment.centerLeft,
            child: _Bar(height: 10, radius: 4),
          ),
        ],
      );
    }
    // 行高与 HomeMediaCard 的标题 / 编号 / 元信息三行对齐。
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 5 / 7,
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
    final palette = HomePalette.of(context);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
