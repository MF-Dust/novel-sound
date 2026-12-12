import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:liquid_glass_easy/liquid_glass_easy.dart' as easy;

import '../responsive_layout.dart';
import 'src/app_haptics.dart';
import 'src/app_text.dart';
import 'src/dock_layout.dart';
import 'src/easy_glass.dart';
import 'src/glass_morph.dart';
import 'src/glass_optics.dart';
import 'src/performance_preferences.dart';
import 'wenku_archive.dart';
import 'wenku_icons.dart';
import 'wenku_theme.dart';

export 'src/app_haptics.dart';

part 'wenku_glass_buttons.dart';

/// Live appearance values are shared by controls, navigation and scroll edges.
class GlassAppearance extends InheritedWidget {
  const GlassAppearance({
    super.key,
    required super.child,
    this.blur = 8,
    this.opacity = .87,
  });

  final double blur;
  final double opacity;

  static GlassAppearance of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassAppearance>() ??
      const GlassAppearance(child: SizedBox.shrink());

  static Color tintOf(BuildContext context, {required double opacity}) =>
      Theme.of(context).extension<WenkuTonalColors>()?.tint(
        Theme.of(context).brightness,
        opacity,
      ) ??
      ArchiveDesign.glassTint(Theme.of(context).brightness, opacity: opacity);

  @override
  bool updateShouldNotify(GlassAppearance oldWidget) =>
      blur != oldWidget.blur || opacity != oldWidget.opacity;
}

class Atmosphere extends StatelessWidget {
  const Atmosphere({
    super.key,
    required this.child,
    this.archiveBackdrop = true,
  });

  final Widget child;
  final bool archiveBackdrop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tonal = theme.extension<WenkuTonalColors>();
    final appearance = WenkuTheme.appearanceOf(context);
    final plain = appearance.eink || MediaQuery.highContrastOf(context);
    final background = archiveBackdrop && !plain
        ? Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: ArchiveBackdrop(
                  filmColor: tonal?.milk ?? theme.colorScheme.surface,
                ),
              ),
              child,
            ],
          )
        : child;
    final grouped = easy.LiquidGlassScrollEdgeGroup(
      enabled: !plain && PerformanceScope.of(context).edgeBlur,
      child: background,
    );
    if (plain) {
      return ColoredBox(color: theme.colorScheme.surface, child: grouped);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: tonal != null
              ? [tonal.pageStart, tonal.pageEnd]
              : [theme.scaffoldBackgroundColor, theme.scaffoldBackgroundColor],
        ),
      ),
      child: grouped,
    );
  }
}

/// Route titles are centered on the navigation plane, not on the space left
/// over after the back button. Both sides reserve the wider control group.
class ArchiveHeaderBar extends StatelessWidget {
  const ArchiveHeaderBar({
    super.key,
    required this.title,
    required this.leading,
    this.actions = const [],
  });

  final Widget title;
  final Widget leading;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 48,
    child: CustomMultiChildLayout(
      delegate: _ArchiveHeaderLayout(),
      children: [
        LayoutId(id: 'leading', child: leading),
        LayoutId(id: 'title', child: title),
        LayoutId(
          id: 'actions',
          child: Row(mainAxisSize: MainAxisSize.min, children: actions),
        ),
      ],
    ),
  );
}

class _ArchiveHeaderLayout extends MultiChildLayoutDelegate {
  @override
  void performLayout(Size size) {
    final sideConstraints = BoxConstraints(
      maxWidth: size.width / 2,
      maxHeight: size.height,
    );
    final leading = layoutChild('leading', sideConstraints);
    final actions = layoutChild('actions', sideConstraints);
    positionChild('leading', Offset(0, (size.height - leading.height) / 2));
    positionChild(
      'actions',
      Offset(size.width - actions.width, (size.height - actions.height) / 2),
    );
    final gutter = math.max(leading.width, actions.width) + 8;
    final title = layoutChild(
      'title',
      BoxConstraints(
        maxWidth: math.max(0, size.width - gutter * 2),
        maxHeight: size.height,
      ),
    );
    positionChild(
      'title',
      Offset((size.width - title.width) / 2, (size.height - title.height) / 2),
    );
  }

  @override
  bool shouldRelayout(_ArchiveHeaderLayout oldDelegate) => false;
}

/// Content may bounce under this header; its controls never join the scroll
/// viewport's transform or stretching overscroll layer.
class FrostedHeader extends StatelessWidget {
  const FrostedHeader({super.key, required this.child, this.extraHeight = 0});

  static const toolbarHeight = 56.0;
  static const featherHeight = 56.0;
  final Widget child;
  final double extraHeight;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final gutter = responsiveArchiveGutter(MediaQuery.sizeOf(context).width);
    final statusHeight = math.max(
      padding.top,
      MediaQuery.viewPaddingOf(context).top,
    );
    final appearance = GlassAppearance.of(context);
    final highContrast = MediaQuery.highContrastOf(context);
    final eink = WenkuTheme.isEinkOf(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final performance = PerformanceScope.of(context);
    final showShade = !highContrast && !eink && appearance.blur > 0;
    final showBlur = showShade && performance.edgeBlur;
    final edgeColor = dark
        ? Colors.black.withValues(alpha: DockLayout.topEdgeShadeOpacity)
        : Colors.white.withValues(alpha: 0.72);
    return SizedBox(
      key: const ValueKey('frosted-navigation-plane'),
      height:
          statusHeight +
          toolbarHeight +
          extraHeight +
          (highContrast || eink ? 0 : featherHeight),
      child: Stack(
        children: [
          if (showShade)
            Positioned.fill(
              child: IgnorePointer(
                child: LayoutBuilder(
                  builder: (context, constraints) => Stack(
                    fit: StackFit.expand,
                    children: [
                      if (showBlur)
                        EasyScrollEdge(
                          blur: appearance.blur,
                          plateau: statusHeight,
                          fromBottom: false,
                          child: const SizedBox.expand(),
                        ),
                      if (DockLayout.topEdgeShadeOpacity > 0)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                edgeColor,
                                edgeColor,
                                Colors.transparent,
                              ],
                              stops: [
                                0,
                                (statusHeight / constraints.maxHeight).clamp(
                                  0.0,
                                  1.0,
                                ),
                                1,
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          if (highContrast || eink)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: Theme.of(context).colorScheme.surface),
              ),
            ),
          Positioned(
            top: statusHeight,
            left: padding.left + gutter,
            right: padding.right + gutter,
            height: toolbarHeight + extraHeight,
            child: easy.LiquidGlassBatch(child: child),
          ),
        ],
      ),
    );
  }
}

/// Reusable pinned navigation plane. The blur paints after the scrollable,
/// while its feather is pointer-transparent and never covers a button's hitbox.
class GlassHeaderLayout extends StatelessWidget {
  const GlassHeaderLayout({
    super.key,
    required this.body,
    required this.header,
    this.showHeader = true,
    this.extraHeight = 0,
  });

  final Widget body;
  final Widget header;
  final bool showHeader;
  final double extraHeight;

  @override
  Widget build(BuildContext context) => !showHeader
      ? body
      : Stack(
          children: [
            Positioned.fill(child: body),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FrostedHeader(extraHeight: extraHeight, child: header),
            ),
          ],
        );
}

class WenkuPage extends StatelessWidget {
  const WenkuPage({
    super.key,
    required this.child,
    this.header,
    this.showHeader = true,
    this.archiveBackdrop = true,
    this.resizeToAvoidBottomInset = true,
    this.extraHeight = 0,
    this.bottomNavigationBar,
  });

  final Widget child;
  final Widget? header;
  final bool showHeader;
  final bool archiveBackdrop;
  final bool resizeToAvoidBottomInset;
  final double extraHeight;

  /// Forwarded to the page [Scaffold] unchanged.
  final Widget? bottomNavigationBar;

  @override
  Widget build(BuildContext context) {
    if (WenkuScope.isActive(context)) return _buildPage(context);
    return WenkuScope(child: Builder(builder: _buildPage));
  }

  Widget _buildPage(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: resizeToAvoidBottomInset,
    backgroundColor: Colors.transparent,
    bottomNavigationBar: bottomNavigationBar,
    body: Atmosphere(
      archiveBackdrop: archiveBackdrop,
      child: GlassHeaderLayout(
        showHeader: showHeader && header != null,
        header: header ?? const SizedBox.shrink(),
        body: child,
        extraHeight: extraHeight,
      ),
    ),
  );
}

class LiquidGlass extends StatefulWidget {
  const LiquidGlass({
    super.key,
    required this.child,
    this.radius = 28,
    this.padding = EdgeInsets.zero,
    this.onTap,
    this.haptic = HapticCue.action,
    this.semanticLabel,
    this.elevated = false,
    this.thickness = 20,
    this.blur,
    this.tintColor,
    this.activation = 0,
    this.touchPosition = .5,
    this.preserveOptics = false,
    this.transparent = false,
    this.morph,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final HapticCue? haptic;
  final String? semanticLabel;
  final bool elevated;
  final double thickness;
  final double? blur;
  final Color? tintColor;
  final double activation;
  final double touchPosition;
  final bool preserveOptics;
  final bool transparent;

  /// Overlay menus resolve the material from their originating control.
  final WenkuGlassMorph? morph;

  @override
  State<LiquidGlass> createState() => _LiquidGlassState();
}

class _LiquidGlassState extends State<LiquidGlass> {
  bool _pressed = false;
  bool _cancelledPress = false;
  int _iconActivation = 0;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final media = MediaQuery.of(context);
    final appearance = GlassAppearance.of(context);
    final settings = PerformanceScope.of(context);
    final highContrast = media.highContrast;
    final eink = WenkuTheme.isEinkOf(context);
    final opaque =
        !widget.transparent && (highContrast || eink || !settings.glass);
    final surface = Theme.of(context).colorScheme.surface;
    final tintOpacity = appearance.opacity;
    final tint =
        widget.tintColor ??
        GlassAppearance.tintOf(context, opacity: tintOpacity);
    final interaction = Material(
      color: Colors.transparent,
      child: Semantics(
        button: widget.onTap != null,
        label: widget.semanticLabel,
        child: InkWell(
          enableFeedback: false,
          onTap: widget.onTap == null
              ? null
              : () {
                  AppHaptics.play(context, widget.haptic);
                  setState(() => _iconActivation++);
                  widget.onTap!();
                },
          onTapCancel: widget.onTap == null
              ? null
              : () => setState(() => _cancelledPress = true),
          onHighlightChanged: widget.onTap == null
              ? null
              : (pressed) => setState(() {
                  _pressed = pressed;
                  if (pressed) _cancelledPress = false;
                }),
          splashFactory: NoSplash.splashFactory,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          child: Padding(
            padding: widget.padding,
            child: ArchiveIconContact(
              pressed: _pressed,
              activation: _iconActivation,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
    final Widget material;
    if (widget.transparent) {
      material = interaction;
    } else if (opaque) {
      material = Material(
        color: highContrast || eink
            ? surface
            : tint.withValues(alpha: tintOpacity),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(widget.radius),
          side: highContrast || eink
              ? BorderSide(color: Theme.of(context).colorScheme.outline)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: interaction,
      );
    } else {
      material = EasyGlassSurface(
        radius: widget.radius,
        thickness: widget.thickness,
        blur: widget.blur ?? 0,
        refractiveIndex: GlassOptics.refractiveIndex,
        tint: tint.withValues(alpha: tintOpacity),
        emission:
            (dark ? .024 : .010) *
            (1 + .12 * math.max(widget.activation, _pressed ? 1 : 0)),
        activation: widget.activation,
        physicalOptics: widget.preserveOptics,
        morph: widget.morph,
        child: interaction,
      );
    }
    return AnimatedScale(
      scale: _pressed && !media.disableAnimations ? .97 : 1,
      duration: media.disableAnimations || _cancelledPress
          ? Duration.zero
          : _pressed
          ? WenkuMotion.contact
          : WenkuMotion.enter,
      curve: WenkuMotion.settle,
      child: material,
    );
  }
}

Widget sectionHeader(BuildContext context, String title, String subtitle) =>
    ArchiveSection(
      title: title,
      subtitle: subtitle,
      code: switch (title) {
        '更多书籍' => '02 / ARCHIVE INDEX',
        '简介' => '01 / SYNOPSIS',
        '目录' => '02 / CONTENTS',
        '使用方式' => '00 / READING MODE',
        '阅读偏好' => '01 / READING PROFILE',
        '阅读记录' || '最近阅读' => '02 / READING LOG',
        '离线阅读' => '03 / LOCAL ARCHIVE',
        '玻璃外观' => '04 / OPTICAL SURFACE',
        '本地数据' => '05 / DATA MANAGEMENT',
        '性能诊断' => '06 / DIAGNOSTICS',
        _ => '01 / CATALOG',
      },
    );

class ContentPanel extends StatefulWidget {
  const ContentPanel({
    super.key,
    required this.child,
    this._padding,
    this._radius,
    this.backgroundColor,
    this.onTap,
    this.haptic = HapticCue.action,
  });

  final Widget child;
  final EdgeInsetsGeometry? _padding;
  final double? _radius;

  /// Default geometry remains observable for callers without a theme scope.
  EdgeInsetsGeometry get padding => _padding ?? const EdgeInsets.all(16);
  double get radius => _radius ?? ArchiveDesign.panelRadius;
  final Color? backgroundColor;
  final VoidCallback? onTap;
  final HapticCue? haptic;

  @override
  State<ContentPanel> createState() => _ContentPanelState();
}

class _ContentPanelState extends State<ContentPanel> {
  bool _pressed = false;
  int _iconActivation = 0;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final eink = WenkuTheme.isEinkOf(context);
    final borderSide = eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: Theme.of(context).dividerColor, width: 0.5);
    return AnimatedScale(
      scale: _pressed && !reduceMotion ? .975 : 1,
      duration: reduceMotion
          ? Duration.zero
          : _pressed
          ? WenkuMotion.contact
          : WenkuMotion.enter,
      curve: WenkuMotion.settle,
      child: Material(
        color: widget.backgroundColor ?? Theme.of(context).colorScheme.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(
            widget._radius ?? ArchiveDesign.panelRadius,
          ),
          side: borderSide,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          enableFeedback: false,
          onTap: widget.onTap == null
              ? null
              : () {
                  AppHaptics.play(context, widget.haptic);
                  setState(() => _iconActivation++);
                  widget.onTap!();
                },
          onHighlightChanged: widget.onTap == null
              ? null
              : (pressed) => setState(() => _pressed = pressed),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          child: ArchiveIconContact(
            pressed: _pressed,
            activation: _iconActivation,
            child: Padding(
              padding: widget._padding ?? const EdgeInsets.all(16),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

class JellyTapSurface extends StatefulWidget {
  const JellyTapSurface({
    super.key,
    required this.child,
    required this.onTap,
    this.haptic = HapticCue.action,
  });

  final Widget child;
  final VoidCallback? onTap;
  final HapticCue? haptic;

  @override
  State<JellyTapSurface> createState() => _JellyTapSurfaceState();
}

class _JellyTapSurfaceState extends State<JellyTapSurface> {
  bool _pressed = false;
  bool _cancelledPress = false;
  int _iconActivation = 0;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedScale(
      scale: _pressed && !reduceMotion ? .985 : 1,
      duration: reduceMotion || _cancelledPress
          ? Duration.zero
          : _pressed
          ? WenkuMotion.contact
          : WenkuMotion.enter,
      curve: WenkuMotion.settle,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          enableFeedback: false,
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
          onTapCancel: widget.onTap == null
              ? null
              : () => _cancelledPress = true,
          onHighlightChanged: widget.onTap == null
              ? null
              : (pressed) => setState(() {
                  _pressed = pressed;
                  if (pressed) _cancelledPress = false;
                }),
          onTap: widget.onTap == null
              ? null
              : () {
                  AppHaptics.play(context, widget.haptic);
                  setState(() => _iconActivation++);
                  widget.onTap!();
                },
          child: ArchiveIconContact(
            pressed: _pressed,
            activation: _iconActivation,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Consistent recovery/empty states use the same typography, spacing and glass
/// action as the rest of the archive.
class ContentNotice extends StatelessWidget {
  const ContentNotice({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.onRetry,
    this.actionLabel = '重试',
    this.secondaryAction,
  });

  final IconData icon;
  final String title;
  final String? message;
  final VoidCallback? onRetry;
  final String actionLabel;
  final Widget? secondaryAction;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ArchiveIcon(
            icon,
            ambient: true,
            size: 34,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 16),
          AppText(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          if (message != null) ...[
            const SizedBox(height: 8),
            AppText(
              message!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (onRetry != null) ...[
            const SizedBox(height: 16),
            GlassTextButton(onPressed: onRetry, child: AppText(actionLabel)),
          ],
          ?secondaryAction,
        ],
      ),
    ),
  );
}
