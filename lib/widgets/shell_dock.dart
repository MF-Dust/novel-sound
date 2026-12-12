import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_theme.dart';
import '../services/frame_stats.dart';
import 'apple_books/apple_books_design.dart';
import 'wenku/src/app_haptics.dart';

/// iOS 26 / Apple Books floating frosted pill dock for the main shell.
class ShellDock extends StatelessWidget {
  const ShellDock({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    this.overVideo = false,
    required this.staticMaterial,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool overVideo;

  /// When true (e.g. OLED or over video), skips live BackdropFilter blur and
  /// renders a solid surface instead.
  final bool staticMaterial;

  static const double _dockHeight = 58.0;
  static const double _dockMaxWidth = 330.0;

  static const _items = <({IconData icon, String label})>[
    (icon: CupertinoIcons.book_fill, label: '首页'),
    (icon: CupertinoIcons.rectangle_stack_fill, label: '书架'),
    (icon: CupertinoIcons.person_crop_circle_fill, label: '我的'),
  ];

  @override
  Widget build(BuildContext context) {
    if (!FrameStats.enabled) return _buildDock(context);
    final watch = Stopwatch()..start();
    final result = _buildDock(context);
    FrameStats.mark(
      'dock build ${watch.elapsedMicroseconds ~/ 1000}ms '
      'static=$staticMaterial overVideo=$overVideo',
    );
    return result;
  }

  Widget _buildDock(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final highContrast = MediaQuery.highContrastOf(context);
    final basePalette = AppleBooksPalette.of(context);
    final isEink = basePalette.eink;
    final isDark = !isEink && (overVideo || basePalette.dark);
    final isOled = !isEink && basePalette.oled && isDark;
    final palette = AppleBooksPalette(isDark, eink: isEink, oled: isOled);

    final reduceMotion =
        palette.eink || MediaQuery.disableAnimationsOf(context);
    final useBlur =
        !staticMaterial &&
        !palette.eink &&
        !palette.oled &&
        !highContrast;

    final Color fillColor;
    final BorderSide borderSide;
    final List<BoxShadow> shadows;

    if (palette.eink) {
      fillColor = Colors.white;
      borderSide = const BorderSide(color: Colors.black, width: 1);
      shadows = const [];
    } else if (palette.oled || staticMaterial) {
      fillColor = palette.surface;
      borderSide = BorderSide(color: palette.separator, width: 0.5);
      shadows = palette.oled
          ? const []
          : const [
              BoxShadow(
                color: Color(0x45000000),
                blurRadius: 20,
                offset: Offset(0, 8),
              ),
            ];
    } else if (palette.dark) {
      fillColor = const Color(
        0xFF1C1C1E,
      ).withValues(alpha: useBlur ? 0.86 : 0.96);
      borderSide = const BorderSide(color: Color(0x2EFFFFFF), width: 0.5);
      shadows = const [
        BoxShadow(
          color: Color(0x26000000),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
        BoxShadow(
          color: Color(0x45000000),
          blurRadius: 20,
          offset: Offset(0, 8),
        ),
      ];
    } else {
      fillColor = Colors.white.withValues(alpha: useBlur ? 0.84 : 0.96);
      borderSide = const BorderSide(color: Color(0x1F000000), width: 0.5);
      shadows = const [
        BoxShadow(
          color: Color(0x0D000000),
          blurRadius: 6,
          offset: Offset(0, 2),
        ),
        BoxShadow(
          color: Color(0x18000000),
          blurRadius: 20,
          offset: Offset(0, 8),
        ),
      ];
    }

    final indicatorColor = palette.eink
        ? Colors.black
        : (palette.dark
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.black.withValues(alpha: 0.06));
    final activeIndex = selectedIndex.clamp(0, _items.length - 1);
    final alignX = activeIndex - 1.0;

    final pillShape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
    );

    Widget pillBody = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
          side: borderSide,
        ),
      ),
      child: ColoredBox(
        color: fillColor,
        child: SizedBox(
          height: _dockHeight,
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: AnimatedAlign(
                      alignment: Alignment(alignX, 0),
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      child: FractionallySizedBox(
                        widthFactor: 1 / _items.length,
                        heightFactor: 1.0,
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            color: indicatorColor,
                            shape: pillShape,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < _items.length; i++)
                        Expanded(
                          child: _DockSegment(
                            icon: _items[i].icon,
                            label: _items[i].label,
                            selected: i == activeIndex,
                            palette: palette,
                            onTap: () {
                              AppHaptics.play(context, HapticCue.selection);
                              onSelected(i);
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (useBlur) {
      pillBody = BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: pillBody,
      );
    }

    final bottomMargin = math.max(12.0, padding.bottom + 4);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        16 + padding.left,
        0,
        16 + padding.right,
        bottomMargin,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _dockMaxWidth),
          child: DecoratedBox(
            key: const ValueKey('liquid-dock'),
            decoration: ShapeDecoration(shape: pillShape, shadows: shadows),
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
              child: pillBody,
            ),
          ),
        ),
      ),
    );
  }
}

class _DockSegment extends StatelessWidget {
  const _DockSegment({
    required this.icon,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final AppleBooksPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected
        ? (palette.eink ? Colors.white : palette.accent)
        : palette.secondaryInk;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox.expand(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: fg),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.15,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    letterSpacing: -0.1,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// OLED 纯黑只在深色外观下生效；壳层据此决定是否改用静态底板。
bool shellDockStaticMaterial({required bool overVideo}) =>
    overVideo || oledActive();
