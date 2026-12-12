import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smooth_sheets/smooth_sheets.dart';

import '../../services/app_theme.dart';

/// Unified Apple Books design tokens across iOS, macOS, and desktop modes.
class AppleBooksPalette {
  final bool dark;
  final bool eink;
  final bool oled;

  const AppleBooksPalette(this.dark, {this.eink = false, this.oled = false});

  factory AppleBooksPalette.of(BuildContext context) => AppleBooksPalette(
    Theme.of(context).brightness == Brightness.dark,
    eink: einkModeNotifier.value,
    oled: oledActive(),
  );

  static const accentLight = Color(0xFFE85D04);
  static const accentStrong = Color(0xFFC44D00);
  static const accentDark = Color(0xFFFF8A3D);

  Color get canvas {
    if (eink) return Colors.white;
    if (oled && dark) return Colors.black;
    return dark ? Colors.black : Colors.white;
  }

  Color get groupedCanvas {
    if (eink) return Colors.white;
    return dark ? Colors.black : const Color(0xFFF2F2F7);
  }

  Color get sidebar {
    if (eink) return Colors.white;
    if (oled && dark) return const Color(0xFF0C0C0E);
    return dark ? const Color(0xFF1C1C1E) : const Color(0xFFF5F5F7);
  }

  Color get surface {
    if (eink) return Colors.white;
    if (oled && dark) return const Color(0xFF121214);
    return dark ? const Color(0xFF1C1C1E) : Colors.white;
  }

  Color get secondarySurface {
    if (eink) return Colors.white;
    if (oled && dark) return const Color(0xFF1C1C1F);
    return dark ? const Color(0xFF2C2C2E) : const Color(0xFFF2F2F7);
  }

  Color get ink => eink
      ? Colors.black
      : (dark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E));

  Color get secondaryInk => eink
      ? Colors.black
      : (dark ? const Color(0xFF98989D) : const Color(0xFF6E6E73));

  Color get tertiaryInk => eink
      ? Colors.black
      : (dark ? const Color(0xFF636366) : const Color(0xFF8E8E93));

  Color get separator {
    if (eink) return Colors.black;
    if (oled && dark) return const Color(0xFF2C2C2E);
    return dark ? const Color(0x2E545458) : const Color(0x1F3C3C43);
  }

  Color get accent => eink ? ink : (dark ? accentDark : accentLight);

  Color get accentText => eink ? ink : (dark ? accentDark : accentStrong);

  Color get ctaFill =>
      eink ? Colors.black : (dark ? Colors.white : const Color(0xFF1C1C1E));

  Color get ctaOnFill =>
      eink ? Colors.white : (dark ? const Color(0xFF1C1C1E) : Colors.white);
}

/// Native G2 continuous superellipse geometry tokens for Apple Books.
abstract final class AppleBooksShape {
  static const double coverRadius = 8.0;
  static const double largeCoverRadius = 10.0;
  static const double cardRadius = 16.0;
  static const double sheetRadius = 26.0;
  static const double pillRadius = 999.0;

  static RoundedSuperellipseBorder superellipse(
    double radius, {
    BorderSide side = BorderSide.none,
  }) => RoundedSuperellipseBorder(
    borderRadius: BorderRadius.circular(radius),
    side: side,
  );

  static RoundedSuperellipseBorder topSuperellipse(
    double radius, {
    BorderSide side = BorderSide.none,
  }) => RoundedSuperellipseBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
    side: side,
  );
}

/// Clips [child] to a native G2 superellipse curve.
class AppleBooksClip extends StatelessWidget {
  const AppleBooksClip({
    super.key,
    required this.child,
    this.radius = AppleBooksShape.coverRadius,
  });

  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => ClipRSuperellipse(
    borderRadius: BorderRadius.circular(radius),
    child: child,
  );
}

/// Book cover container with continuous superellipse clipping, subtle spine
/// crease highlight, hairline perimeter, and physical elevation shadows.
class AppleBooksCoverFrame extends StatelessWidget {
  const AppleBooksCoverFrame({
    super.key,
    required this.child,
    this.radius = AppleBooksShape.coverRadius,
    this.showSpineCrease = true,
    this.elevated = true,
  });

  final Widget child;
  final double radius;
  final bool showSpineCrease;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);

    final inner = Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (!palette.eink && showSpineCrease)
          const Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 3,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0x2E000000),
                      Color(0x3DFFFFFF),
                      Color(0x14000000),
                    ],
                    stops: [0.0, 0.45, 1.0],
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    final framed = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(radius, side: borderSide),
      ),
      child: AppleBooksClip(radius: radius, child: inner),
    );

    if (palette.eink || !elevated) return framed;

    final shadows = palette.dark
        ? const [
            BoxShadow(
              color: Color(0x40000000),
              offset: Offset(0, 4),
              blurRadius: 12,
            ),
          ]
        : const [
            BoxShadow(
              color: Color(0x1A000000),
              offset: Offset(0, 2),
              blurRadius: 4,
            ),
            BoxShadow(
              color: Color(0x24000000),
              offset: Offset(0, 8),
              blurRadius: 18,
              spreadRadius: -2,
            ),
          ];

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(radius),
        shadows: shadows,
      ),
      child: framed,
    );
  }
}

/// Compact pill badge for reading percentages and cover metadata.
class AppleBooksProgressBadge extends StatelessWidget {
  const AppleBooksProgressBadge({
    super.key,
    required this.label,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
  });

  final String label;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.eink ? Colors.white : const Color(0xB81C1C1E),
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: padding,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 10.5,
            height: 1.2,
            fontWeight: FontWeight.w600,
            color: palette.eink ? Colors.black : Colors.white,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// Apple Books 30sp bold large title bar with trailing actions.
class AppleBooksLargeTitle extends StatelessWidget {
  const AppleBooksLargeTitle({
    super.key,
    required this.title,
    this.actions = const [],
    this.padding = EdgeInsets.zero,
  });

  final String title;
  final List<Widget> actions;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.7,
                height: 1.15,
                color: palette.ink,
              ),
            ),
          ),
          if (actions.isNotEmpty) ...actions,
        ],
      ),
    );
  }
}

/// Clean Apple Books section header with optional top hairline and subtitle.
class AppleBooksSectionHeader extends StatelessWidget {
  const AppleBooksSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
    this.showTopDivider = false,
    this.padding = EdgeInsets.zero,
  });

  final String title;
  final String? subtitle;
  final Widget? action;
  final bool showTopDivider;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showTopDivider) ...[
            Divider(
              height: palette.eink ? 1 : 0.5,
              thickness: palette.eink ? 1 : 0.5,
              color: palette.separator,
            ),
            const SizedBox(height: 12),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.4,
                    height: 1.25,
                    color: palette.ink,
                  ),
                ),
              ),
              ?action,
            ],
          ),
          if (hasSubtitle) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: palette.secondaryInk,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Grouped superellipse card with inset hairline dividers between rows.
class AppleBooksGroupedCard extends StatelessWidget {
  const AppleBooksGroupedCard({
    super.key,
    required this.children,
    this.radius = AppleBooksShape.cardRadius,
    this.dividerIndent = 16,
    this.showDividers = true,
    this.backgroundColor,
  });

  final List<Widget> children;
  final double radius;
  final double dividerIndent;
  final bool showDividers;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);

    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && showDividers) {
        items.add(
          Divider(
            height: palette.eink ? 1 : 0.5,
            thickness: palette.eink ? 1 : 0.5,
            indent: dividerIndent,
            color: palette.separator,
          ),
        );
      }
      items.add(children[i]);
    }

    return Material(
      color: backgroundColor ?? palette.surface,
      shape: AppleBooksShape.superellipse(radius, side: borderSide),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: items),
    );
  }
}

/// Presents an Apple Books modal sheet using `smooth_sheets` physics and
/// native G2 top superellipse corners, respecting e-ink and reduced motion.
Future<T?> showAppleBooksSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? title,
  bool showGrabber = true,
  bool showCloseButton = true,
  bool useRootNavigator = true,
  bool barrierDismissible = true,
  bool swipeDismissible = true,
  Color? backgroundColor,
}) {
  final eink = einkModeNotifier.value;
  final reduceMotion = eink || MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    ModalSheetRoute<T>(
      barrierDismissible: barrierDismissible,
      swipeDismissible: swipeDismissible,
      barrierColor: eink ? Colors.black38 : Colors.black54,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 300),
      builder: (sheetContext) {
        final palette = AppleBooksPalette.of(sheetContext);
        final sheetBg = backgroundColor ?? palette.surface;
        final borderSide = palette.eink
            ? const BorderSide(color: Colors.black, width: 1)
            : palette.dark
            ? BorderSide(color: palette.separator, width: 0.5)
            : BorderSide.none;

        return Sheet(
          scrollConfiguration: const SheetScrollConfiguration(
            scrollSyncMode: SheetScrollHandlingBehavior.onlyFromTop,
          ),
          decoration: MaterialSheetDecoration(
            size: SheetSize.fit,
            color: sheetBg,
            shape: AppleBooksShape.topSuperellipse(
              AppleBooksShape.sheetRadius,
              side: borderSide,
            ),
            clipBehavior: Clip.antiAlias,
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showGrabber)
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: ShapeDecoration(
                        color: palette.eink
                            ? Colors.black
                            : palette.tertiaryInk.withValues(alpha: 0.45),
                        shape: AppleBooksShape.superellipse(
                          AppleBooksShape.pillRadius,
                        ),
                      ),
                    ),
                  ),
                if (title != null || showCloseButton)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: title != null
                              ? Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.3,
                                    color: palette.ink,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        if (showCloseButton)
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size.square(32),
                            onPressed: () =>
                                Navigator.of(sheetContext).maybePop(),
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                color: palette.eink
                                    ? Colors.white
                                    : palette.secondarySurface,
                                shape: AppleBooksShape.superellipse(
                                  AppleBooksShape.pillRadius,
                                  side: palette.eink
                                      ? const BorderSide(
                                          color: Colors.black,
                                          width: 1,
                                        )
                                      : BorderSide.none,
                                ),
                              ),
                              child: SizedBox(
                                width: 30,
                                height: 30,
                                child: Icon(
                                  CupertinoIcons.xmark,
                                  size: 15,
                                  color: palette.secondaryInk,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                Flexible(child: builder(sheetContext)),
              ],
            ),
          ),
        );
      },
    ),
  );
}
