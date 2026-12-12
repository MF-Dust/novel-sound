part of 'wenku_glass.dart';

/// A compact icon action with the shared hit area, semantics and app haptic.
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.color,
    this.haptic = HapticCue.action,
    this.liveGlass = true,
    this.transparent = false,
  }) : child = null;

  const GlassIconButton.custom({
    super.key,
    required this.child,
    required this.label,
    required this.onPressed,
    this.haptic = HapticCue.action,
    this.liveGlass = true,
    this.transparent = false,
  }) : icon = null,
       color = null;

  final IconData? icon;
  final Widget? child;
  final String label;
  final VoidCallback? onPressed;
  final Color? color;
  final HapticCue? haptic;
  final bool liveGlass;
  final bool transparent;

  @override
  Widget build(BuildContext context) {
    const size = Size.square(46);
    final content = SizedBox(
      width: size.width,
      height: size.height,
      child:
          child ??
          ArchiveIcon(
            icon,
            size: 21,
            color:
                color ??
                (onPressed == null ? Theme.of(context).disabledColor : null),
          ),
    );
    final semanticLabel = appText(context, label);
    final action = Semantics(
      label: semanticLabel,
      button: true,
      enabled: onPressed != null,
      onTap: onPressed,
      excludeSemantics: true,
      child: Tooltip(
        message: semanticLabel,
        triggerMode: TooltipTriggerMode.manual,
        // Keep RawTooltip discoverable without exposing a second label.
        excludeFromSemantics: false,
        child: liveGlass
            ? LiquidGlass(
                radius: 24,
                elevated: false,
                semanticLabel: semanticLabel,
                onTap: onPressed,
                haptic: haptic,
                child: content,
              )
            : _PaintedIconAction(
                size: size,
                transparent: transparent,
                label: semanticLabel,
                onPressed: onPressed,
                haptic: haptic,
                child: content,
              ),
      ),
    );
    return action;
  }
}

class _PaintedIconAction extends StatefulWidget {
  const _PaintedIconAction({
    required this.label,
    required this.onPressed,
    required this.haptic,
    required this.child,
    required this.size,
    this.transparent = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final HapticCue? haptic;
  final Widget child;
  final bool transparent;
  final Size size;

  @override
  State<_PaintedIconAction> createState() => _PaintedIconActionState();
}

class _PaintedIconActionState extends State<_PaintedIconAction> {
  int _iconActivation = 0;

  @override
  Widget build(BuildContext context) {
    final appearance = GlassAppearance.of(context);
    final fill = widget.transparent
        ? Colors.transparent
        : MediaQuery.highContrastOf(context) || WenkuTheme.isEinkOf(context)
        ? Theme.of(context).colorScheme.surface
        : GlassAppearance.tintOf(
            context,
            opacity: appearance.opacity,
          ).withValues(alpha: appearance.opacity);
    return Semantics(
      label: widget.label,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: fill, shape: const CircleBorder()),
        child: Material(
          type: MaterialType.transparency,
          child: IconButton(
            onPressed: widget.onPressed == null
                ? null
                : () {
                    AppHaptics.play(context, widget.haptic);
                    setState(() => _iconActivation++);
                    widget.onPressed!();
                  },
            icon: widget.child,
            iconSize: 21,
            enableFeedback: false,
            padding: EdgeInsets.zero,
            constraints: BoxConstraints.tight(widget.size),
            visualDensity: VisualDensity.standard,
            splashColor: Colors.transparent,
            style:
                IconButton.styleFrom(
                  fixedSize: widget.size,
                  shape: const CircleBorder(),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  animationDuration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : WenkuMotion.contact,
                  splashFactory: NoSplash.splashFactory,
                ).copyWith(
                  foregroundBuilder: (context, states, child) =>
                      ArchiveIconContact(
                        pressed: states.contains(WidgetState.pressed),
                        activation: _iconActivation,
                        child: child!,
                      ),
                  overlayColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  backgroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.disabled)) {
                      return Colors.transparent;
                    }
                    final alpha =
                        states.contains(WidgetState.pressed) ||
                            states.contains(WidgetState.focused)
                        ? .08
                        : states.contains(WidgetState.hovered)
                        ? .04
                        : 0.0;
                    return Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: alpha);
                  }),
                ),
          ),
        ),
      ),
    );
  }
}

({bool stacked, double height, double extent}) glassActionDockGeometry(
  BuildContext context, {
  required String primary,
  required String secondary,
}) {
  final media = MediaQuery.of(context);
  final width = math.min(
    DockLayout.actionMaxWidth,
    media.size.width -
        media.viewPadding.horizontal -
        DockLayout.actionSideInset * 2,
  );
  final textStyle =
      Theme.of(context).textTheme.bodyMedium ??
      DefaultTextStyle.of(context).style;
  ({double width, double height}) actionSize(String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: appText(context, text),
        style: textStyle.merge(
          const TextStyle(
            fontSize: DockLayout.labelFontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: media.textScaler,
    )..layout();
    final result = (
      width: painter.width + DockLayout.iconSize + 37,
      height: painter.height + 24,
    );
    painter.dispose();
    return result;
  }

  final first = actionSize(primary);
  final second = actionSize(secondary);
  final rowWidth = math.max(0.0, width - DockLayout.actionGap);
  final stacked =
      second.width > rowWidth * 5 / 12 || first.width > rowWidth * 7 / 12;
  final actionHeight = math.max(
    DockLayout.heightOf(context),
    math.max(first.height, second.height),
  );
  final height = stacked
      ? actionHeight * 2 + DockLayout.actionGap
      : actionHeight;
  return (
    stacked: stacked,
    height: height,
    extent:
        height + DockLayout.bottomPaddingOf(context, viewPadding: true) + 12,
  );
}

class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.height = 54,
    this.iconSize = 18,
    this.fontSize = 14,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool loading;
  final double height;
  final double iconSize;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final action = loading ? null : onPressed;
    final color =
        (theme.extension<WenkuTonalColors>()?.action ?? scheme.onSurface)
            .withValues(alpha: action == null ? .45 : 1);
    return Semantics(
      button: true,
      enabled: action != null,
      child: LiquidGlass(
        radius: height / 2,
        thickness: 16,
        elevated: false,
        onTap: action,
        semanticLabel: label,
        child: SizedBox(
          width: 196,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: loading
                  ? SizedBox(
                      width: 128,
                      height: 18,
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: color,
                          ),
                        ),
                      ),
                    )
                  : ArchivePart(
                      start: .58,
                      end: 1,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          ArchiveIcon(icon, size: iconSize, color: color),
                          const SizedBox(width: 9),
                          Flexible(
                            child: AppText(
                              label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: color,
                                fontSize: fontSize,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact secondary actions use the same material/press model, not a separate
/// stock button theme.
class GlassTextButton extends StatelessWidget {
  const GlassTextButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.compact = false,
    this.selected,
    this.haptic = HapticCue.action,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final bool compact;
  final bool? selected;
  final HapticCue? haptic;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Semantics(
        button: true,
        enabled: onPressed != null,
        selected: selected,
        child: LiquidGlass(
          radius: 22,
          elevated: false,
          tintColor: selected == true
              ? Color.lerp(
                  GlassAppearance.tintOf(
                    context,
                    opacity: GlassAppearance.of(context).opacity,
                  ),
                  Theme.of(context).extension<WenkuTonalColors>()?.action ??
                      Theme.of(context).colorScheme.onSurface,
                  .10,
                )
              : null,
          onTap: onPressed,
          haptic: selected != null && haptic == HapticCue.action
              ? HapticCue.selection
              : haptic,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: compact ? 48 : 64,
              minHeight: 48,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 14,
                vertical: 10,
              ),
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color:
                        ((selected == true
                                    ? Theme.of(
                                        context,
                                      ).extension<WenkuTonalColors>()?.action
                                    : null) ??
                                Theme.of(context).colorScheme.onSurface)
                            .withValues(alpha: onPressed == null ? .45 : 1),
                  ),
                  child: ArchivePart(
                    start: .24,
                    end: .88,
                    travel: const Offset(0, 6),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
