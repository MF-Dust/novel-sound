part of 'wenku_overlay.dart';

class _GlassOverlayRoute<T> extends PopupRoute<T>
    with AppHapticModalBarrier<T> {
  _GlassOverlayRoute({
    required this.builder,
    required this.kind,
    required this.reduceMotion,
    required this.performance,
    required this.appearance,
    required this.themes,
    this.anchor,
    this.anchorBox,
    this.source,
    this.previewing,
    this.heightFactor,
    this.maxWidth = 440,
    this.maxHeight,
    this.surfaceWrapper,
    this.preferBelow = false,
    this.guardDragDismiss = false,
  });
  final WidgetBuilder builder;
  final GlassOverlayKind kind;
  final bool reduceMotion;
  final PerformancePreferences performance;
  final GlassAppearance appearance;
  final CapturedThemes themes;

  final Rect? anchor;
  final RenderBox? anchorBox;
  final GlassMenuSource? source;
  final ValueListenable<bool>? previewing;
  final double? heightFactor;
  final double maxWidth;
  final double? maxHeight;
  final Widget Function(Widget)? surfaceWrapper;
  final bool preferBelow;
  final bool guardDragDismiss;

  @override
  void install() {
    super.install();
    previewing?.addListener(changedInternalState);
  }

  @override
  void dispose() {
    previewing?.removeListener(changedInternalState);
    super.dispose();
  }

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : AppleBooksMotion.enter;
  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : AppleBooksMotion.exit;
  @override
  bool get barrierDismissible => true;

  @override
  Color get barrierColor =>
      kind == GlassOverlayKind.menu || (previewing?.value ?? false)
      ? Colors.transparent
      : Colors.black.withValues(alpha: .16);

  @override
  String get barrierLabel => '关闭弹层';

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final overlay =
        navigator!.overlay!.context.findRenderObject()! as RenderBox;
    final trigger = anchorBox;
    final origin = trigger != null && trigger.attached && trigger.hasSize
        ? MatrixUtils.transformRect(
            trigger.getTransformTo(overlay),
            Offset.zero & trigger.size,
          )
        : anchor;
    final dockSheet =
        kind == GlassOverlayKind.sheet && origin != null && source != null;
    final content = Builder(builder: builder);
    final Widget material;
    if (kind == GlassOverlayKind.menu) {
      final menuScroll = SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(8),
        child: ArchiveMotionScope(
          animation: animation,
          enabled: !reduceMotion,
          child: content,
        ),
      );
      material = GlassOverlayTransition(
        animation: animation,
        kind: GlassOverlayKind.menu,
        reduceMotion: reduceMotion,
        anchor: origin,
        coordinateSpace: overlay,
        child: GlassMenuSurface(
          animation: animation,
          anchor: origin!,
          source: source,
          reduceMotion: reduceMotion,
          child: menuScroll,
        ),
      );
    } else {
      material = GlassOverlayTransition(
        animation: animation,
        kind: dockSheet ? GlassOverlayKind.menu : kind,
        reduceMotion: reduceMotion,
        anchor: origin,
        coordinateSpace: overlay,
        child: _GlassSheet(
          reduceMotion: reduceMotion,
          guardDragDismiss: guardDragDismiss,
          previewing: previewing,
          animation: animation,
          anchor: dockSheet ? origin : null,
          source: dockSheet ? source : null,
          child: ArchiveMotionScope(
            animation: animation,
            enabled: !reduceMotion,
            child: content,
          ),
        ),
      );
    }
    final surface = surfaceWrapper?.call(material) ?? material;
    // Scope the page's reduce-motion choice into the route subtree. The route
    // is pushed on the root Navigator, so it does not inherit the page-level
    // `MediaQuery`/`PerformanceScope`; without this, controls inside
    // the sheet (jelly press, animated segments) keep animating.
    return themes.wrap(
      MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations:
              MediaQuery.disableAnimationsOf(context) || reduceMotion,
        ),
        child: PerformanceScope(
          preferences: performance,
          explicitReduceMotion: reduceMotion,
          child: GlassAppearance(
            blur: appearance.blur,
            opacity: appearance.opacity,
            child: Material(
              type: MaterialType.transparency,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final safe = _popupSafeRect(
                    overlay,
                    constraints.biggest,
                    MediaQuery.of(context),
                  );
                  if (kind == GlassOverlayKind.menu) {
                    return CustomSingleChildLayout(
                      delegate: _GlassMenuPlacement(origin!, safe, preferBelow),
                      child: surface,
                    );
                  }
                  final width = math.min(
                    maxWidth,
                    math.max(0.0, safe.width - 24),
                  );
                  final sheetBottom = math.min(
                    dockSheet ? origin.bottom : origin?.top ?? safe.bottom,
                    safe.bottom,
                  );
                  final height = math.min(
                    maxHeight ?? double.infinity,
                    math.max(0.0, sheetBottom - safe.top - 22),
                  );
                  return Stack(
                    children: [
                      Positioned(
                        left: safe.center.dx - width / 2,
                        bottom:
                            math.max(0, constraints.maxHeight - sheetBottom) +
                            (dockSheet
                                ? 0
                                : origin == null
                                ? 10
                                : 8),
                        width: width,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: height),
                          child: heightFactor == null
                              ? surface
                              : SizedBox(
                                  height: math.min(760, height * heightFactor!),
                                  child: surface,
                                ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// Window insets are expressed in view coordinates, not an inset Navigator's
// local coordinates. Intersect once; do not add keyboard + bottom safe area.
Rect _popupSafeRect(RenderBox overlay, Size size, MediaQueryData media) {
  final padding = media.padding;
  final keyboard = media.viewInsets;
  final left = math.max(padding.left, keyboard.left);
  final top = math.max(padding.top, keyboard.top);
  final global = Rect.fromLTRB(
    left,
    top,
    math.max(left, media.size.width - math.max(padding.right, keyboard.right)),
    math.max(
      top,
      media.size.height - math.max(padding.bottom, keyboard.bottom),
    ),
  );
  final inverse = Matrix4.tryInvert(overlay.getTransformTo(null));
  final local = inverse == null
      ? Rect.zero
      : MatrixUtils.transformRect(inverse, global);
  final clipped = local.intersect(Offset.zero & size);
  if (clipped.width >= 0 && clipped.height >= 0) return clipped;
  return Rect.fromLTWH(
    local.left.clamp(0, size.width),
    local.top.clamp(0, size.height),
    0,
    0,
  );
}

class _GlassMenuPlacement extends SingleChildLayoutDelegate {
  _GlassMenuPlacement(this.anchor, this.safe, this.preferBelow);
  final Rect anchor;
  final Rect safe;
  final bool preferBelow;
  Rect get available => Rect.fromLTWH(
    safe.left + math.min(12, safe.width / 2),
    math.min(safe.top + math.min(12, safe.height / 2), math.max(0, anchor.top)),
    math.max(0, safe.width - 24),
    math.max(0, safe.height - 24),
  );
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final double maxWidth = math.min(248.0, available.width);
    return BoxConstraints(
      minWidth: maxWidth,
      maxWidth: maxWidth,
      maxHeight: available.height,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final area = available;
    final x = (anchor.right - childSize.width).clamp(
      area.left,
      math.max(area.left, area.right - childSize.width),
    );
    final below = preferBelow ? anchor.bottom + 8 : anchor.top;
    final y = below + childSize.height <= area.bottom
        ? below
        : (preferBelow ? anchor.top - 8 : anchor.bottom) - childSize.height;
    return Offset(
      x.toDouble(),
      y.clamp(area.top, math.max(area.top, area.bottom - childSize.height)),
    );
  }

  @override
  bool shouldRelayout(_GlassMenuPlacement oldDelegate) =>
      anchor != oldDelegate.anchor ||
      safe != oldDelegate.safe ||
      preferBelow != oldDelegate.preferBelow;
}

class _GlassSheet extends StatefulWidget {
  const _GlassSheet({
    required this.child,
    required this.reduceMotion,
    this.guardDragDismiss = false,
    this.previewing,
    this.animation,
    this.anchor,
    this.source,
  });
  final Widget child;
  final bool reduceMotion;
  final bool guardDragDismiss;
  final ValueListenable<bool>? previewing;
  final Animation<double>? animation;
  final Rect? anchor;
  final GlassMenuSource? source;
  @override
  State<_GlassSheet> createState() => _GlassSheetState();
}

class _GlassSheetState extends State<_GlassSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drag = AnimationController.unbounded(
    vsync: this,
  );
  final _surfaceKey = GlobalKey();
  bool _cancelled = false;
  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  void _restore() {
    if (widget.reduceMotion || MediaQuery.disableAnimationsOf(context)) {
      _drag.value = 0;
    } else {
      _drag.animateTo(
        0,
        duration: AppleBooksMotion.enter,
        curve: AppleBooksMotion.ease,
      );
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _cancelled = false,
    onPointerCancel: (_) => _cancelled = true,
    child: GestureDetector(
      onVerticalDragStart: (_) => _drag.stop(),
      onVerticalDragUpdate: (details) =>
          _drag.value = math.max(0, _drag.value + details.delta.dy),
      onVerticalDragEnd: (details) {
        if (_cancelled) {
          _restore();
          return;
        }
        final box =
            _surfaceKey.currentContext!.findRenderObject()! as RenderBox;
        if ((details.primaryVelocity ?? 0) > 550 ||
            _drag.value > box.size.height * .24) {
          AppHaptics.play(context, HapticCue.action);
          if (widget.guardDragDismiss) {
            // Editors opt in without changing existing sheets' drag contract.
            if (ModalRoute.of(context)?.popDisposition ==
                RoutePopDisposition.doNotPop) {
              _restore();
            }
            Navigator.of(context).maybePop();
          } else {
            Navigator.of(context).pop();
          }
        } else {
          _restore();
        }
      },
      onVerticalDragCancel: _restore,
      child: AnimatedBuilder(
        animation: _drag,
        child: RepaintBoundary(
          child: ValueListenableBuilder<bool>(
            valueListenable:
                widget.previewing ?? const AlwaysStoppedAnimation(false),
            builder: (context, previewing, child) {
              return GlassOverlaySurface(
                key: _surfaceKey,
                radius: GlassOverlayRadii.sheet,
                transparent: previewing,
                preserveOptics: widget.source != null,
                morph:
                    widget.source == null ||
                        widget.reduceMotion ||
                        MediaQuery.disableAnimationsOf(context)
                    ? null
                    : WenkuGlassMorph(
                        animation: widget.animation!,
                        radius: widget.source!.radius,
                        thickness: widget.source!.thickness,
                        blur: widget.source!.blur,
                      ),
                child: child!,
              );
            },
            child: _contents(context),
          ),
        ),
        builder: (context, child) => Transform.translate(
          key: const ValueKey('glass-sheet-drag'),
          offset: Offset(0, _drag.value),
          child: child,
        ),
      ),
    ),
  );

  Widget _contents(BuildContext context) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 12),
        ValueListenableBuilder<bool>(
          valueListenable:
              widget.previewing ?? const AlwaysStoppedAnimation(false),
          builder: (context, previewing, child) =>
              Opacity(opacity: previewing ? 0 : 1, child: child),
          child: Container(
            width: 36,
            height: 4,
            decoration: ShapeDecoration(
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: .22),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ),
        Flexible(child: widget.child),
      ],
    );
    if (widget.source == null ||
        widget.reduceMotion ||
        MediaQuery.disableAnimationsOf(context)) {
      return content;
    }
    return GlassMenuContents(
      animation: widget.animation!,
      sourceSize: widget.anchor!.size,
      sourceRadius: widget.source!.radius,
      source: widget.source!.foreground,
      child: content,
    );
  }
}
