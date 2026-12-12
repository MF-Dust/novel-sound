import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_theme.dart';
import '../services/frame_stats.dart';
import 'wenku/src/easy_glass.dart';
import 'wenku/wenku_ui.dart';

/// 主壳层底部导航：上游 Wenku8 `HomeShell` 的 `GlassDock` + `DockUnderlay`，
/// 入口换成 fqapp 的首页 / 书架 / 我的。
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

  /// OLED 纯黑画布时不跑实时折射/模糊，改用上游轻量模式的同色底板。
  final bool staticMaterial;

  static const _items = [
    GlassDockItem(CupertinoIcons.book_fill, '首页'),
    GlassDockItem(CupertinoIcons.rectangle_stack_fill, '书架'),
    GlassDockItem(CupertinoIcons.person_crop_circle, '我的'),
  ];

  static const _lightweight = PerformancePreferences(
    enabled: true,
    effects: {
      PerformanceEffect.motion,
      PerformanceEffect.animatedIcons,
      PerformanceEffect.shelf3d,
    },
  );

  @override
  Widget build(BuildContext context) {
    // Record the dock build time for debug frame diagnostics.
    // release 下 enabled 恒假，连 Stopwatch 都不创建。
    if (!FrameStats.enabled) return _buildShell(context);
    final watch = Stopwatch()..start();
    final result = _buildShell(context);
    FrameStats.mark(
      'dock build ${watch.elapsedMicroseconds ~/ 1000}ms '
      'static=$staticMaterial overVideo=$overVideo',
    );
    return result;
  }

  Widget _buildShell(BuildContext context) {
    Widget dock = WenkuScope(
      entrance: false,
      performance: staticMaterial
          ? _lightweight
          : const PerformancePreferences(),
      child: Builder(builder: _buildDock),
    );
    if (overVideo && Theme.of(context).brightness != Brightness.dark) {
      dock = Theme(
        data: Theme.of(context).copyWith(brightness: Brightness.dark),
        child: dock,
      );
    }
    return dock;
  }

  Widget _buildDock(BuildContext context) {
    final media = MediaQuery.of(context);
    final eink = WenkuTheme.isEinkOf(context);
    final underlay =
        !staticMaterial &&
        !eink &&
        !media.highContrast &&
        PerformanceScope.of(context).edgeBlur;
    final blur = GlassAppearance.of(context).blur;
    return SizedBox(
      height: DockLayout.underlayExtentOf(context),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (underlay)
            Positioned.fill(
              child: IgnorePointer(
                key: const ValueKey('dock-underlay'),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final plateau = DockLayout.bottomPaddingOf(
                      context,
                      viewPadding: true,
                    );
                    final isDark =
                        overVideo ||
                        Theme.of(context).brightness == Brightness.dark;
                    final edgeColor = isDark
                        ? Colors.black.withValues(
                            alpha: DockLayout.edgeShadeOpacity,
                          )
                        : Colors.white.withValues(alpha: 0.78);
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        EasyScrollEdge(
                          blur: blur,
                          plateau: plateau,
                          fromBottom: true,
                          child: const SizedBox.expand(),
                        ),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                edgeColor,
                                edgeColor,
                                Colors.transparent,
                              ],
                              stops: [
                                0,
                                (plateau / constraints.maxHeight).clamp(
                                  0.0,
                                  1.0,
                                ),
                                1,
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                22 + media.padding.left,
                0,
                22 + media.padding.right,
                DockLayout.bottomPaddingOf(context),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomCenter,
                child: GlassDock(
                  key: const ValueKey('liquid-dock'),
                  selectedIndex: selectedIndex,
                  reduceMotion: eink,
                  onSelected: onSelected,
                  onReselected: onSelected,
                  items: _items,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// OLED 纯黑只在深色外观下生效；壳层据此决定是否改用静态底板。
bool shellDockStaticMaterial({required bool overVideo}) =>
    overVideo || oledActive();
