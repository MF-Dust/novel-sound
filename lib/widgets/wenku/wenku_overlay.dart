// Ported from Wenku8_Flutter (revision ebcd7f1), `lib/app_ui.dart`
// (`showJellySheet`, `GlassMenuAnchor`, `showGlassMenu`,
// `_showGlassOverlay`, `GlassOverlaySurface`, `GlassMenuSource`,
// `GlassMenuSurface`, `GlassMenuItem`, `_GlassOverlayRoute`,
// `_popupSafeRect`, `_GlassMenuPlacement`, `_GlassSheet`) and the
// confirmation pattern from `lib/feature_pages.dart`
// (`confirmNovelAction` -> `confirmArchiveAction`).
//
// Mechanical substitutions:
// - `NativeGlassMorph` -> `WenkuGlassMorph`.
// - `NovelMotion` -> `WenkuMotion`.
// - `_captureGlassSource` resolves its box from the `LiquidGlass` element
//   instead of scanning for the removed `NativeBackdrop`; it folds the
//   compact main-page face scale through `wrapCompactGlassSource`.
// - The material and motion render objects live in
//   `src/glass_overlay_motion.dart`; the sheet/menu composition is unchanged.
//
// fqapp additions (recorded in ADAPTATIONS.md by the integration unit):
// - The route re-scopes the page's derived reduce-motion choice
//   (`MediaQuery.disableAnimations` + `PerformanceScope(explicitReduceMotion)`)
//   into its subtree, because the route is pushed above the page-level
//   `WenkuScope`; upstream relies on an app-level scope instead.
// - `GlassMenuItem` keeps desktop operable: focus ring, Enter/Space activate,
//   Up/Down traverse in `order` sequence, and an `enabled` state.
// - `confirmArchiveAction` carries `destructive`, `confirmKey` and `cancelKey`
//   so callers keep their frozen seams, and names the modal route after its
//   title for assistive technology.
// - `confirmArchiveAction` is the single seam for the history delete/clear
//   confirmation; swapping to `showDialog` only touches this function.

import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'src/app_text.dart';
import 'src/archive_motion.dart';
import 'src/glass_morph.dart';
import 'src/glass_overlay_motion.dart';
import 'src/performance_preferences.dart';
import 'wenku_glass.dart';
import 'wenku_icons.dart';
import '../apple_books/apple_books_design.dart';

part 'wenku_overlay_route.dart';

Future<T?> showJellySheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool reduceMotion = false,
  bool guardDragDismiss = false,
  ValueListenable<bool>? previewing,
  double? heightFactor,
  double maxWidth = 440,
  double? maxHeight,
  Widget Function(Widget)? surfaceWrapper,
  Rect? anchor,
  BuildContext? sourceContext,
}) => _showGlassOverlay<T>(
  context: context,
  builder: builder,
  reduceMotion: reduceMotion,
  kind: GlassOverlayKind.sheet,
  guardDragDismiss: guardDragDismiss,
  previewing: previewing,
  heightFactor: heightFactor,
  maxWidth: maxWidth,
  maxHeight: maxHeight,
  surfaceWrapper: surfaceWrapper,
  anchor: anchor,
  sourceContext: sourceContext,
);

/// The trigger holds its layout slot while its material stretches into the
/// route. Restore it after the reverse transition, never behind a second lens.
class GlassMenuAnchor extends StatefulWidget {
  const GlassMenuAnchor({super.key, required this.child});
  final Widget child;

  @override
  State<GlassMenuAnchor> createState() => _GlassMenuAnchorState();
}

class _GlassMenuAnchorState extends State<GlassMenuAnchor> {
  bool open = false;

  void setOpen(bool value) {
    if (mounted && open != value) setState(() => open = value);
  }

  @override
  Widget build(BuildContext context) {
    final hidden = open;
    return IgnorePointer(
      ignoring: hidden,
      child: ExcludeSemantics(
        excluding: hidden,
        child: Opacity(opacity: hidden ? 0 : 1, child: widget.child),
      ),
    );
  }
}

final _activeGlassOverlays = Expando<bool>('active-glass-overlay');

GlassMenuSource? _captureGlassSource(
  BuildContext context,
  NavigatorState navigator,
) {
  GlassMenuSource? source;
  void capture(Element element) {
    if (source != null) return;
    final widget = element.widget;
    if (widget is LiquidGlass) {
      final render = element.findRenderObject();
      final foreground = Padding(padding: widget.padding, child: widget.child);
      source = GlassMenuSource(
        box: render is RenderBox && render.attached && render.hasSize
            ? render
            : null,
        radius: widget.radius,
        thickness: widget.thickness,
        blur: widget.blur ?? 0,
        foreground: InheritedTheme.capture(
          from: element,
          to: navigator.context,
        ).wrap(foreground),
      );
      return;
    }
    element.visitChildElements(capture);
  }

  capture(context as Element);
  return source;
}

Future<T?> showGlassMenu<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool reduceMotion = false,
  bool preferBelow = false,
  // The settings row adapter keeps its previous behaviour: the trigger stays
  // in the tree (hidden by `GlassMenuAnchor`) and the route does not paint a
  // second copy of its foreground. Archive menus keep the upstream morph.
  bool captureSource = true,
}) async {
  if (!context.mounted) return null;
  if (_activeGlassOverlays[context] == true) return null;
  final owner = context.findAncestorStateOfType<_GlassMenuAnchorState>();
  if (owner?.open ?? false) return null;
  final navigator = Navigator.of(context);
  final box = context.findRenderObject();
  final overlay = navigator.overlay?.context.findRenderObject();
  if (box is! RenderBox ||
      overlay is! RenderBox ||
      !box.attached ||
      !box.hasSize ||
      box.size.isEmpty) {
    return null;
  }
  final appearance = GlassAppearance.of(context);
  final source = captureSource ? _captureGlassSource(context, navigator) : null;
  final sourceBox = source?.box ?? box;
  // The page's performance/e-ink/reduce-motion choice lives below the root
  // Navigator (`WenkuScope` is inside the page), so the route must carry it
  // for its contents to read the same choice.
  final reduce =
      reduceMotion ||
      PerformanceScope.reduceMotionOf(context) ||
      MediaQuery.disableAnimationsOf(context);
  final route = _GlassOverlayRoute<T>(
    builder: builder,
    reduceMotion: reduce,
    performance: PerformanceScope.of(context),
    appearance: appearance,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    kind: GlassOverlayKind.menu,
    preferBelow: preferBelow,
    // Layout, stretching and hit testing all use the owning Overlay's space.
    // A global offset is wrong for an inset/scaled/nested Navigator.
    anchor: MatrixUtils.transformRect(
      sourceBox.getTransformTo(overlay),
      Offset.zero & sourceBox.size,
    ),
    source: source,
  );
  owner?.setOpen(true);
  _activeGlassOverlays[context] = true;
  try {
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await navigator.push<T>(route);
    await route.completed;
    return result;
  } finally {
    _activeGlassOverlays[context] = false;
    owner?.setOpen(false);
  }
}

Future<T?> _showGlassOverlay<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool reduceMotion,
  required GlassOverlayKind kind,
  bool guardDragDismiss = false,
  Rect? anchor,
  BuildContext? sourceContext,
  ValueListenable<bool>? previewing,
  double? heightFactor,
  double maxWidth = 440,
  double? maxHeight,
  Widget Function(Widget)? surfaceWrapper,
}) async {
  if (!context.mounted) return null;
  if (_activeGlassOverlays[context] == true) return null;
  final navigator = Navigator.of(context);
  final sourceBox = sourceContext?.findRenderObject();
  final source = sourceContext == null
      ? null
      : _captureGlassSource(sourceContext, navigator);
  final owner = sourceContext?.findAncestorStateOfType<_GlassMenuAnchorState>();
  final reduce =
      reduceMotion ||
      PerformanceScope.reduceMotionOf(context) ||
      MediaQuery.disableAnimationsOf(context);
  final route = _GlassOverlayRoute<T>(
    builder: builder,
    kind: kind,
    anchor: anchor,
    anchorBox: sourceBox is RenderBox && sourceBox.attached && sourceBox.hasSize
        ? sourceBox
        : null,
    source: source,
    reduceMotion: reduce,
    performance: PerformanceScope.of(context),
    appearance: GlassAppearance.of(context),
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    previewing: previewing,
    heightFactor: heightFactor,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
    surfaceWrapper: surfaceWrapper,
    guardDragDismiss: guardDragDismiss,
  );
  _activeGlassOverlays[context] = true;
  owner?.setOpen(true);
  try {
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await navigator.push<T>(route);
    // Do not reflow/load the obscured page during the reverse animation.
    await route.completed;
    return result;
  } finally {
    _activeGlassOverlays[context] = false;
    owner?.setOpen(false);
  }
}

class GlassOverlaySurface extends StatefulWidget {
  const GlassOverlaySurface({
    super.key,
    required this.child,
    this.preserveOptics = false,
    this.morph,
    this.transparent = false,
    this.radius = GlassOverlayRadii.menu,
  });
  final Widget child;
  final bool preserveOptics;
  final WenkuGlassMorph? morph;
  final bool transparent;
  final double radius;

  @override
  State<GlassOverlaySurface> createState() => _GlassOverlaySurfaceState();
}

/// The corner radii of a glass overlay and the rows inside it.
///
/// The menu's frame and its rows are one object: a selected row that fills a
/// corner needs the frame's radius less the inset the menu pads its content
/// by, so the two stay concentric instead of reading as two shapes.
class GlassOverlayRadii {
  const GlassOverlayRadii._();

  /// The menu's frame (Apple Books continuous card corner).
  static const double menu = 16;

  /// The sheet's frame (`BooksUI.SizeConstants.CornerRadius.sheet = 32`).
  static const double sheet = 32;

  /// A row inside the menu: the frame's radius less the inset so a selected
  /// row stays concentric with the 16dp frame.
  static const double menuItem = 10;
}

class _GlassOverlaySurfaceState extends State<GlassOverlaySurface> {
  // Keep the active slider/gesture state when switching between the filtered
  // surface and its transparent preview, including lightweight renderers.
  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final eink = false;
    final highContrast = MediaQuery.highContrastOf(context);
    final dark = theme.brightness == Brightness.dark;
    final surfaceTint = eink
        ? Colors.white
        : dark
        ? const Color(0xFF1C1C1E)
        : Colors.white;
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    final glass = LiquidGlass(
      transparent: widget.transparent,
      radius: widget.radius,
      thickness: 20,
      elevated: false,
      preserveOptics: widget.preserveOptics,
      morph: widget.morph,
      tintColor: surfaceTint,
      // Panels contain several labels: soften the underlying text/controls so
      // they do not read as a second, stationary set of foreground glyphs.
      // The shared tint/opacity stays untouched; navigation keeps its clear
      // core.
      blur: math.min(12, GlassAppearance.of(context).blur),
      child: content,
    );
    if (widget.transparent) return glass;
    final borderSide = eink || highContrast
        ? BorderSide.none
        : BorderSide(color: theme.dividerColor, width: 0.5);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(widget.radius),
          side: borderSide,
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(widget.radius),
        child: glass,
      ),
    );
  }
}

class GlassMenuSource {
  const GlassMenuSource({
    required this.foreground,
    this.radius = 24,
    this.thickness = 20,
    this.blur = 0,
    this.box,
  });
  final Widget foreground;
  final double radius;
  final double thickness;
  final double blur;
  final RenderBox? box;
}

/// Both the route and rendering fixtures use this same material/content split.
class GlassMenuSurface extends StatelessWidget {
  const GlassMenuSurface({
    super.key,
    required this.animation,
    required this.anchor,
    required this.child,
    this.source,
    this.reduceMotion = false,
  });
  final Animation<double> animation;
  final Rect anchor;
  final Widget child;
  final GlassMenuSource? source;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final reduced = reduceMotion || MediaQuery.disableAnimationsOf(context);
    return GlassOverlaySurface(
      radius: GlassOverlayRadii.menu,
      preserveOptics: true,
      morph: reduced
          ? null
          : WenkuGlassMorph(
              animation: animation,
              radius: source?.radius ?? 24,
              thickness: source?.thickness ?? 20,
              blur: source?.blur ?? 0,
            ),
      child: reduced
          ? child
          : GlassMenuContents(
              animation: animation,
              sourceSize: anchor.size,
              sourceRadius: source?.radius ?? 24,
              source: source?.foreground ?? const SizedBox.shrink(),
              child: ArchiveMotionScope(animation: animation, child: child),
            ),
    );
  }
}

/// One menu row. Upstream semantics and paint are kept; fqapp adds a visible
/// focus ring, keyboard activation and traversal so the desktop build is
/// operable without a pointer.
class GlassMenuItem extends StatefulWidget {
  const GlassMenuItem({
    super.key,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.enabled = true,
    this.order = 0,
    this.icon,
    this.autofocus = false,
  });
  final String label;
  final VoidCallback onPressed;
  final bool selected, enabled;
  final int order;
  final IconData? icon;
  final bool autofocus;

  @override
  State<GlassMenuItem> createState() => _GlassMenuItemState();
}

class _GlassMenuItemState extends State<GlassMenuItem> {
  bool _focused = false;

  void _activate() {
    if (!widget.enabled) return;
    widget.onPressed();
  }

  @override
  Widget build(BuildContext context) {
    final body = _archiveRow(context);
    return FocusTraversalOrder(
      order: NumericFocusOrder(widget.order.toDouble()),
      child: FocusableActionDetector(
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        onShowFocusHighlight: (value) {
          if (mounted && _focused != value) setState(() => _focused = value);
        },
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activate();
              return null;
            },
          ),
          NextFocusIntent: CallbackAction<NextFocusIntent>(
            onInvoke: (_) {
              FocusScope.of(context).nextFocus();
              return null;
            },
          ),
          PreviousFocusIntent: CallbackAction<PreviousFocusIntent>(
            onInvoke: (_) {
              FocusScope.of(context).previousFocus();
              return null;
            },
          ),
        },
        // Keep the row a single focus target: the jelly tap surface's InkWell
        // would otherwise add a second, inner node and swallow traversal.
        child: ExcludeFocus(
          child: Opacity(opacity: widget.enabled ? 1 : .42, child: body),
        ),
      ),
    );
  }

  Widget _archiveRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = widget.selected && widget.enabled;
    return Semantics(
      selected: selected,
      enabled: widget.enabled,
      child: JellyTapSurface(
        onTap: widget.enabled ? _activate : null,
        haptic: HapticCue.selection,
        child: ArchivePart(
          start: .06 + widget.order.clamp(0, 8) * .025,
          end: .62 + widget.order.clamp(0, 8) * .025,
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: ShapeDecoration(
              color: selected
                  ? scheme.onSurface.withValues(alpha: .9)
                  : Colors.transparent,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(GlassOverlayRadii.menuItem),
                side: _focused && widget.enabled
                    // Invert against the fill so the ring stays visible on the
                    // selected row, whose fill is `onSurface`.
                    ? BorderSide(
                        color: selected ? scheme.surface : scheme.onSurface,
                        width: 1.6,
                      )
                    : BorderSide.none,
              ),
            ),
            child: Row(
              children: [
                if (widget.icon != null)
                  ArchiveIcon(widget.icon, size: 20)
                else
                  ExcludeSemantics(
                    child: SizedBox(
                      width: 3,
                      height: 3,
                      child: ColoredBox(
                        color: selected
                            ? scheme.surface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                SizedBox(width: widget.icon == null ? 10 : 14),
                Expanded(
                  child: AppText(
                    widget.label,
                    style: TextStyle(
                      color: selected ? scheme.surface : null,
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (selected)
                  ArchiveIcon(
                    CupertinoIcons.check_mark,
                    size: 17,
                    color: scheme.surface,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Only an explicit confirmation returns true; the barrier, the system back
/// gesture and the cancel row all return false.
///
/// This is the single seam for the history delete/clear confirmation. Keeping
/// the `showJellySheet` call here means a host that must fall back to
/// `showDialog` changes one function, not its call sites.
Future<bool> confirmArchiveAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool reduceMotion = false,
  bool destructive = true,
  Key? confirmKey,
  Key? cancelKey,
}) async =>
    await _showGlassOverlay<bool>(
      context: context,
      reduceMotion: reduceMotion,
      kind: GlassOverlayKind.sheet,
      builder: (sheet) => Semantics(
        key: const ValueKey('archive-confirm'),
        namesRoute: true,
        label: title,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppText(
                title,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 14),
              AppText(message),
              const SizedBox(height: 24),
              GlassTextButton(
                key: confirmKey,
                onPressed: () => Navigator.pop(sheet, true),
                haptic: destructive ? HapticCue.warning : HapticCue.action,
                child: AppText(confirmLabel),
              ),
              const SizedBox(height: 8),
              GlassTextButton(
                key: cancelKey,
                onPressed: () => Navigator.pop(sheet, false),
                child: const AppText('取消'),
              ),
            ],
          ),
        ),
      ),
    ) ==
    true;
