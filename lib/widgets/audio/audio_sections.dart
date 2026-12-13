import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/audio_extra.dart';
import '../../services/audio_page_theme.dart';
import '../../services/playback_format.dart';
import '../../services/poster_cache.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_design.dart';
import 'audio_tone_chip.dart';

part 'sections/audio_book_card.dart';
part 'sections/audio_related_row.dart';
part 'sections/audio_subtitle_list.dart';
part 'sections/audio_progress_tone.dart';
part 'sections/audio_mode_intro.dart';

/// Listening page header.
///
/// 官方 `layout/hy.xml` 把「智能朗读 │ 真人讲书」放在页头正中央（`a4y` 紧跟
/// `jz4` 这个 81dp 的头部占位），不是标题位置；左右两侧分别是收起箭头与更多
/// 菜单，右侧还有一个橙色星标圆钮。`center` 为空时才退回旧的「听书」标题。
///
/// 手机按样稿取 44dp（桌面窗口沿用 52dp）：返回键 24dp 距左 20dp、更多
/// 22dp 距右 16dp。两者都保留 48dp 宽的点击区，图标在区内居中，所以整块
/// 点击区要再往内收 (48 − 图标)/2，图标的实际外缘才落在规格位置上。
class AudioTopBar extends StatelessWidget {
  final VoidCallback onCollapse;
  final VoidCallback onMore;
  final Widget? center;
  final AudioPageTheme? theme;

  /// 手机顶栏高度（样稿）。
  static const double phoneHeight = 44;

  /// 桌面窗口顶栏高度（沿用旧值）。
  static const double desktopHeight = 52;

  const AudioTopBar({
    super.key,
    required this.onCollapse,
    required this.onMore,
    this.center,
    this.theme,
  });

  @override
  Widget build(BuildContext context) {
    final colors = theme ?? AudioPageThemeScope.of(context);
    final height = MediaQuery.sizeOf(context).width < 600
        ? phoneHeight
        : desktopHeight;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Align(
            alignment: Alignment.center,
            child: Semantics(
              header: true,
              // 页签是「智能朗读…｜真人讲书」两颗 16sp 文字，系统字体放大后
              // 整行会比 44dp 的顶栏更宽/更高。保留字号给读屏，但整体按需
              // 等比缩小；两侧各留 56dp 给收起/更多按钮，避免叠在图标上。
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 56),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child:
                      center ??
                      Text(
                        '听书',
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: _HeaderIconButton(
              tooltip: '收起',
              icon: LucideIcons.chevron_down,
              iconSize: 24,
              height: height,
              color: colors.ink,
              onPressed: onCollapse,
              edgeInset: 20,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: _HeaderIconButton(
              tooltip: '更多',
              icon: LucideIcons.ellipsis_vertical,
              iconSize: 22,
              height: height,
              color: colors.ink,
              onPressed: onMore,
              edgeInset: 16,
              fromRight: true,
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶栏两端的图标钮：点击区固定 48dp，整块按 [edgeInset] 让出边距。
///
/// 官方顶部右二那颗橙色星标圆钮是**广告位**，不是功能入口；复刻广告没有
/// 意义，所以这里只保留收起与更多两个按钮。
class _HeaderIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final double height;
  final Color color;
  final VoidCallback onPressed;

  /// 图标外缘到屏幕边的距离。
  final double edgeInset;
  final bool fromRight;

  const _HeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.height,
    required this.color,
    required this.onPressed,
    required this.edgeInset,
    this.fromRight = false,
  });

  static const double _tapWidth = 48;

  @override
  Widget build(BuildContext context) {
    final inset = edgeInset - (_tapWidth - iconSize) / 2;
    return Padding(
      padding: fromRight
          ? EdgeInsets.only(right: inset)
          : EdgeInsets.only(left: inset),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        iconSize: iconSize,
        style: IconButton.styleFrom(
          foregroundColor: color,
          padding: EdgeInsets.zero,
          minimumSize: Size(_tapWidth, height),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Icon(icon),
      ),
    );
  }
}
