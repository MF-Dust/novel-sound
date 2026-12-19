import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smooth_sheets/smooth_sheets.dart';

import '../../services/app_theme.dart';
import '../responsive_layout.dart';

/// Unified Apple Books design tokens (light and dark modes).
class AppleBooksPalette {
  final bool dark;

  const AppleBooksPalette(this.dark);

  factory AppleBooksPalette.of(BuildContext context) =>
      AppleBooksPalette(Theme.of(context).brightness == Brightness.dark);

  static const accentLight = AppTheme.accent;

  /// Fixed badge orange for grouped settings category icon tiles.
  static const booksOrangeLight = Color(0xFFFF9500);
  static const accentStrong = AppTheme.accentStrong;
  static const accentDark = AppTheme.accentDark;
  static const accentDarkText = AppTheme.accentDarkText;

  Color _pair(int light, int night) => Color(dark ? night : light);
  Color get brandKey => _pair(0xff000000, 0xffffffff);
  Color get brandCharcoal => _pair(0xff262626, 0xffffffff);
  Color get booksCyan => accent;
  Color get booksRed => _pair(0xffc83c3c, 0xff943434);
  Color get booksOrange => _pair(0xffff9500, 0xffb35d12);
  Color get booksGreen => _pair(0xff369462, 0xff286346);
  Color get booksBlue => _pair(0xff07478e, 0xff1d4675);
  Color get booksPurple => _pair(0xff545494, 0xff3f3f6e);
  Color get booksMagenta => _pair(0xffef274c, 0xffc93c4d);
  Color get tableSelection => _pair(0x2604040f, 0x1febebf5);
  Color get axSeparator => _pair(0x733c3c43, 0x59ebebf5);
  Color get toolbarTitle => _pair(0xFF4D4D4D, 0xFFE5E5E5);
  Color get sliderFill => _pair(0xB2000000, 0x33FFFFFF);
  Color get readingStreakBackground => _pair(0x4D3C3C43, 0xFF333333);
  Color get readingStreakControl => _pair(0xFFE5E5E5, 0xFF333333);
  Color get readingStreakPreviousDayBorder => _pair(0x26000000, 0x26FFFFFF);
  Color get highlightedRow => _pair(0xFFDAD9D8, 0x29F9F9FC);
  Color get searchField => _pair(0xFFF2F2F7, 0xFF1C1C1E);
  // Light #66666B on #F2F2F7 = 5.12:1; Dark #AEAEB2 on #1C1C1E = 7.69:1.
  Color get searchFieldPlaceholder => _pair(0xFF66666B, 0xFFAEAEB2);
  Color get booksIconBackground => _pair(0xFF000000, 0x99EBEBF5);
  Color get booksSecondaryIconBackground => _pair(0xFF000000, 0x38EBEBF5);
  Color get widgetOverlayTop => _pair(0x00000000, 0x1FFFFFFF);
  Color get widgetOverlayBottom => _pair(0x0F000000, 0x00FFFFFF);

  Color get canvas => dark ? Colors.black : Colors.white;
  Color get groupedCanvas => dark ? Colors.black : const Color(0xFFF2F2F7);
  Color get sidebar => dark ? const Color(0xFF1C1C1E) : const Color(0xFFF5F5F7);
  Color get surface => dark ? const Color(0xFF1C1C1E) : Colors.white;
  Color get secondarySurface =>
      dark ? const Color(0xFF2C2C2E) : const Color(0xFFF2F2F7);

  Color get ink => dark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E);
  // Light #626267: 6.07:1 on #FFFFFF, 5.44:1 on #F2F2F7, 4.83:1 on #E5E5EA.
  // Dark #AEAEB2: 7.69:1 on #1C1C1E, 6.30:1 on #2C2C2E, 5.13:1 on #3A3A3C.
  Color get secondaryInk =>
      dark ? const Color(0xFFAEAEB2) : const Color(0xFF626267);
  // Light #6B6B70: 5.30:1 on #FFFFFF, 4.75:1 on #F2F2F7, 4.87:1 on #F5F5F7.
  // Dark #939398: 5.56:1 on #1C1C1E, 4.56:1 on #2C2C2E.
  Color get tertiaryInk =>
      dark ? const Color(0xFF939398) : const Color(0xFF6B6B70);

  Color get separator =>
      dark ? const Color(0x2E545458) : const Color(0x1F3C3C43);

  Color get accent => dark ? accentDark : accentLight;

  /// Accent as a perceivable **graphic** (ring, track, dot): fitted to 3:1
  /// against the worst surface of the active appearance.
  Color get accentGraphic =>
      _fitAccent(dark ? accentDarkText : accentLight, 3);

  /// Accent as **text** (4.5:1) fitted against stacked surfaces.
  Color get accentText =>
      _fitAccent(dark ? accentDarkText : accentStrong, 4.5);

  Color _fitAccent(Color preferred, double minRatio) => contrastSafe(
    contrastSafe(preferred, dark ? surface : groupedCanvas, minRatio: minRatio),
    secondarySurface,
    minRatio: minRatio,
  );

  Color get ctaFill => brandKey;
  Color get ctaOnFill => !dark ? Colors.white : Colors.black;

  /// Elevated sheet surface (dark sheets lift above the black canvas).
  Color get sheetSurface => dark ? surface : canvas;

  /// Grouped card surface inside sheets.
  Color get sheetCardSurface => dark ? secondarySurface : surface;

  /// Consistent rounded top border for bottom sheets.
  RoundedSuperellipseBorder sheetShape({
    double top = AppleBooksShape.sheetRadius,
  }) => RoundedSuperellipseBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(top)),
    side: dark
        ? BorderSide(color: separator.withValues(alpha: 0.8), width: 0.8)
        : BorderSide.none,
  );
}

/// Adaptive Apple Books style tier switched by window size & dimensions.
///
/// Wide, non-short windows (`width >= 840 && height >= 500`) render macOS
/// Books styling (sidebar navigation, 32pt serif titles, 19pt section headers,
/// 24pt gutters, floating popover sheets); narrower or short viewports (phones,
/// landscape phones, split-view narrow windows) switch seamlessly to iOS Books
/// styling (floating pill dock, 34pt serif titles, 22pt section headers, 16pt
/// gutters, 32pt bottom sheets).
enum AppleBooksStyle { ios, macos }

/// Resolves iOS vs macOS Apple Books styling from the active window size.
abstract final class AppleBooksLayout {
  static const double macosMinWidth = kSideNavBreakpoint;
  static const double macosMinHeight = kShortViewportHeight;
  static const double compactSheetMaxWidth = 520.0;
  static const double readerPopoverMaxWidth = 440.0;

  static AppleBooksStyle styleForSize(Size size) =>
      size.width >= macosMinWidth && size.height >= macosMinHeight
      ? AppleBooksStyle.macos
      : AppleBooksStyle.ios;

  static AppleBooksStyle styleOf(BuildContext context) {
    final size = MediaQuery.maybeSizeOf(context);
    if (size != null) return styleForSize(size);
    return switch (Theme.of(context).platform) {
      TargetPlatform.linux ||
      TargetPlatform.windows ||
      TargetPlatform.macOS => AppleBooksStyle.macos,
      _ => AppleBooksStyle.ios,
    };
  }

  static bool isMacOS(BuildContext context) =>
      styleOf(context) == AppleBooksStyle.macos;

  static bool isIOS(BuildContext context) => !isMacOS(context);

  static double gutterOf(BuildContext context) =>
      isMacOS(context) ? AppleBooksGutter.regular : AppleBooksGutter.compact;

  static double pageMarginOf(BuildContext context) {
    final size = MediaQuery.maybeSizeOf(context);
    if (size == null) {
      return isMacOS(context) ? 32.0 : 16.0;
    }
    if (size.width >= 1000 && size.height >= macosMinHeight) return 40.0;
    if (styleForSize(size) == AppleBooksStyle.macos) return 32.0;
    return size.width >= kCompactWidthBreakpoint ? 24.0 : 16.0;
  }
}

const kAppleBooksBookAspectRatio = 1 / 1.56;
const kAppleBooksAudiobookAspectRatio = 1.0;

abstract final class AppleBooksTypography {
  static const navBarTitle = TextStyle(
    fontFamily: 'Home Serif',
    fontSize: 18,
    fontWeight: FontWeight.w700,
  );
  static const sectionHeader = TextStyle(
    fontFamily: 'Home Serif',
    fontSize: 22,
    fontWeight: FontWeight.w700,
    height: 1.25,
  );
  static const smallSectionHeader = TextStyle(
    fontFamily: 'Home Serif',
    fontSize: 17,
    fontWeight: FontWeight.w600,
  );
  /// `BooksUI.FontConstants.SectionHeader.preheader` / `Hero.eyebrow`.
  static const eyebrow = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.2,
  );
  /// `BooksUI.FontConstants.GridItem.title` / `subtitle`.
  static const gridItemTitle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w700,
    height: 1.25,
  );
  static const gridItemSubtitle = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 1.25,
  );
  static const chartNumber = TextStyle(
    fontFamily: 'Home Serif',
    fontSize: 26,
    fontWeight: FontWeight.w600,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  static TextStyle largeTitle(BuildContext context) => navBarTitle.copyWith(
    fontSize: AppleBooksLayout.isMacOS(context) ? 32 : 34,
    height: 1.15,
  );
  static TextStyle navBarTitleFor(BuildContext context) => navBarTitle.copyWith(
    fontSize: AppleBooksLayout.isMacOS(context) ? 16 : 18,
  );
  static TextStyle sectionHeaderFor(BuildContext context) {
    final macos = AppleBooksLayout.isMacOS(context);
    return sectionHeader.copyWith(
      fontSize: macos ? 19 : 22,
      fontWeight: macos ? FontWeight.w600 : FontWeight.w700,
    );
  }

  static TextStyle smallSectionHeaderFor(BuildContext context) =>
      smallSectionHeader.copyWith(
        fontSize: AppleBooksLayout.isMacOS(context) ? 15 : 17,
      );
  static TextStyle chartNumberFor(BuildContext context) => chartNumber.copyWith(
    fontSize: AppleBooksLayout.isMacOS(context) ? 22 : 26,
  );
  static TextStyle codeStyle(BuildContext context, {Color? color}) => TextStyle(
    fontFamily: 'Home Mono',
    fontSize: 11,
    height: 1.35,
    letterSpacing: 1.05,
    fontWeight: FontWeight.w500,
    color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
  );

  static TextStyle goalHeroNumber({required bool narrow}) =>
      chartNumber.copyWith(
        fontSize: narrow ? 56 : 72,
        fontWeight: FontWeight.w700,
        height: 1.1,
      );
}

abstract final class AppleBooksSpacing {
  static const xxxs = 2.0,
      xxs = 4.0,
      xs = 6.0,
      s = 8.0,
      m = 12.0,
      l = 16.0,
      xl = 20.0,
      xxl = 24.0,
      xxxl = 32.0,
      xxxxl = 40.0;
}

/// `BooksUI.SizeConstants.Gutter` (macOS 27.3 Books.app v9.0).
abstract final class AppleBooksGutter {
  static const compact = 16.0,
      regular = 24.0,
      s = 10.0,
      m = 25.0,
      l = 28.0;
}

abstract final class AppleBooksMotion {
  static const defaultSpring = SpringDescription(
    mass: 1,
    stiffness: 300,
    damping: 30,
  );
  static const goalCheckSpring = SpringDescription(
    mass: 1,
    stiffness: 200,
    damping: 22,
  );
  static const readBadgeSpring = SpringDescription(
    mass: 1,
    stiffness: 325,
    damping: 25,
  );
  static const coverPressedScale = 0.95, buttonPressedScale = 0.98;
  static const flipCurve = Cubic(0.395, 0.005, 0.399, 1);
  static const pushCurve = Cubic(0.497, 0, 0.498, 0.996);
  /// `_BEChromeScaleDuration = 0.25s`, `_BKScrubberFadeInDuration = 0.25s`,
  /// `_BKScrubberFadeOutDuration = 0.5s`, `playLabelAnimationDuration = 0.3s`.
  static const chromeScaleDuration = Duration(milliseconds: 250);
  static const scrubberFadeInDuration = Duration(milliseconds: 250);
  static const scrubberFadeOutDuration = Duration(milliseconds: 500);
  static const playLabelDuration = Duration(milliseconds: 300);
  // Shared interaction & route transition timings (consolidated from legacy WenkuMotion).
  static const contact = Duration(milliseconds: 120);
  static const enter = Duration(milliseconds: 420);
  static const exit = Duration(milliseconds: 320);
  static const ease = Curves.easeOutCubic;
  static const retract = Curves.easeInCubic;
  static const settle = Cubic(.2, 1.08, .34, 1);
  static const spring = SpringDescription(
    mass: .64,
    stiffness: 270,
    damping: 19,
  );
}

class AppleBooksFinishedBadge extends StatefulWidget {
  const AppleBooksFinishedBadge({super.key, this.goal = false});
  final bool goal;
  @override
  State<AppleBooksFinishedBadge> createState() => _FinishedBadgeState();
}

class _FinishedBadgeState extends State<AppleBooksFinishedBadge>
    with SingleTickerProviderStateMixin {
  late final scale = AnimationController.unbounded(vsync: this);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      scale.value = 1;
    } else if (scale.value == 0 && !scale.isAnimating) {
      scale.animateWith(
        SpringSimulation(
          widget.goal
              ? AppleBooksMotion.goalCheckSpring
              : AppleBooksMotion.readBadgeSpring,
          0,
          1,
          0,
        ),
      );
    }
  }

  @override
  void dispose() {
    scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScaleTransition(
    scale: scale,
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppleBooksPalette.of(context).accentGraphic,
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Icon(
          CupertinoIcons.check_mark,
          semanticLabel: widget.goal ? '已达成今日阅读目标' : '已读完',
          color: Colors.white,
          size: 14,
        ),
      ),
    ),
  );
}

/// Native G2 continuous superellipse geometry tokens for Apple Books.
abstract final class AppleBooksShape {
  static const double coverRadius = 8.0;
  static const double largeCoverRadius = 10.0;
  /// `BooksUI.SizeConstants.CornerRadius.smallButton = 8.0`.
  static const double smallButtonRadius = 8.0;
  static const double cardRadius = 16.0;
  /// `BooksUI.SizeConstants.CornerRadius.sheet = 32.0` (iOS / Liquid Glass sheet).
  static const double sheetRadius = 32.0;
  /// Floating popover / sheet corner radius in macOS window style.
  static const double macosSheetRadius = 20.0;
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
    this.isAudiobook = false,
    this.elevated = true,
  });

  final Widget child;
  final double radius;
  final bool showSpineCrease;
  final bool isAudiobook;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final borderSide = BorderSide(color: palette.separator, width: 0.5);

    final inner = Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (isAudiobook)
          Positioned(
            right: 4,
            bottom: 4,
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.ctaFill,
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black54,
                    offset: Offset(0, 2),
                    blurRadius: 4,
                  ),
                ],
              ),
              child: Icon(
                CupertinoIcons.headphones,
                semanticLabel: '有声书',
                size: 13,
                color: palette.ctaOnFill,
              ),
            ),
          ),
        if (!isAudiobook && showSpineCrease)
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

    if (!elevated) return framed;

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
              color: Color(0x4D000000),
              offset: Offset(0, 8),
              blurRadius: 8,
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
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: const Color(0xB81C1C1E),
        shape: AppleBooksShape.superellipse(AppleBooksShape.pillRadius),
      ),
      child: Padding(
        padding: padding,
        child: Text(
          label,
          maxLines: 1,
          style: const TextStyle(
            fontSize: 11,
            height: 1.2,
            fontWeight: FontWeight.w600,
            color: Colors.white,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// Apple Books serif large title bar with trailing actions.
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
              style: AppleBooksTypography.largeTitle(
                context,
              ).copyWith(color: palette.ink),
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
              height: 0.5,
              thickness: 0.5,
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
                  style: AppleBooksTypography.sectionHeaderFor(
                    context,
                  ).copyWith(color: palette.ink),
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
    final borderSide = BorderSide(color: palette.separator, width: 0.5);

    final items = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && showDividers) {
        items.add(
          Divider(
            height: 0.5,
            thickness: 0.5,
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

/// Scrollable version of [AppleBooksGroupedCard] for unbounded collections.
/// Keep the header and rows in one viewport so only nearby rows are mounted.
class AppleBooksGroupedList extends StatelessWidget {
  const AppleBooksGroupedList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.padding,
    this.header = const [],
    this.dividerIndent = 16,
    this.shrinkWrap = false,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsetsGeometry padding;
  final List<Widget> header;
  final double dividerIndent;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    const thickness = 0.5;
    const radius = Radius.circular(AppleBooksShape.cardRadius);
    return CustomScrollView(
      shrinkWrap: shrinkWrap,
      slivers: [
        SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(
            slivers: [
              if (header.isNotEmpty) SliverList.list(children: header),
              if (itemCount > 0)
                DecoratedSliver(
                  decoration: ShapeDecoration(
                    color: palette.surface,
                    shape: AppleBooksShape.superellipse(
                      AppleBooksShape.cardRadius,
                      side: BorderSide(
                        color: palette.separator,
                        width: thickness,
                      ),
                    ),
                  ),
                  sliver: SliverList.separated(
                    itemCount: itemCount,
                    separatorBuilder: (_, _) => Divider(
                      height: thickness,
                      thickness: thickness,
                      indent: dividerIndent,
                      color: palette.separator,
                    ),
                    itemBuilder: (context, index) {
                      final row = itemBuilder(context, index);
                      if (index != 0 && index != itemCount - 1) return row;
                      return ClipRSuperellipse(
                        borderRadius: BorderRadius.vertical(
                          top: index == 0 ? radius : Radius.zero,
                          bottom: index == itemCount - 1 ? radius : Radius.zero,
                        ),
                        child: row,
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Shared circular close button used by Apple Books sheets.
class AppleBooksSheetCloseButton extends StatelessWidget {
  const AppleBooksSheetCloseButton({
    super.key,
    required this.onPressed,
    this.tooltip = '关闭',
  });

  final VoidCallback onPressed;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        excludeSemantics: true,
        child: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(44),
          onPressed: onPressed,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: palette.secondarySurface,
              shape: AppleBooksShape.superellipse(AppleBooksShape.pillRadius),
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
      ),
    );
  }
}

/// Presents an Apple Books modal sheet using `smooth_sheets` physics and
/// native G2 top superellipse corners, respecting reduced motion.
Future<T?> showAppleBooksSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? title,
  String closeTooltip = '关闭',
  bool showGrabber = true,
  bool showCloseButton = true,
  bool useRootNavigator = true,
  bool barrierDismissible = true,
  bool swipeDismissible = true,
  double? maxHeightFactor,
  EdgeInsetsGeometry? contentPadding,
  Color? backgroundColor,
}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    ModalSheetRoute<T>(
      barrierDismissible: barrierDismissible,
      swipeDismissible: swipeDismissible,
      barrierColor: Colors.black54,
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 300),
      builder: (sheetContext) {
        final palette = AppleBooksPalette.of(sheetContext);
        final macosStyle = AppleBooksLayout.isMacOS(sheetContext);
        final sheetBg = backgroundColor ?? palette.surface;
        final borderSide = (palette.dark || macosStyle)
            ? BorderSide(color: palette.separator, width: 0.5)
            : BorderSide.none;
        final rawBody = builder(sheetContext);
        final body = contentPadding == null
            ? rawBody
            : Padding(padding: contentPadding, child: rawBody);
        final sheetContent = SafeArea(
          top: false,
          bottom: !macosStyle,
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showGrabber && !macosStyle)
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 4),
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: ShapeDecoration(
                        color: palette.tertiaryInk.withValues(alpha: 0.45),
                        shape: AppleBooksShape.superellipse(
                          AppleBooksShape.pillRadius,
                        ),
                      ),
                    ),
                  ),
                if (title != null || showCloseButton)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      20,
                      macosStyle ? 14 : 6,
                      8,
                      8,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: title != null
                              ? Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppleBooksTypography.navBarTitleFor(
                                    sheetContext,
                                  ).copyWith(color: palette.ink),
                                )
                              : const SizedBox.shrink(),
                        ),
                        if (showCloseButton)
                          AppleBooksSheetCloseButton(
                            tooltip: closeTooltip,
                            onPressed: () =>
                                Navigator.of(sheetContext).maybePop(),
                          ),
                      ],
                    ),
                  ),
                Flexible(
                  child: Material(
                    type: MaterialType.transparency,
                    child: body,
                  ),
                ),
              ],
            ),
          ),
        );

        final sheet = Sheet(
          scrollConfiguration: const SheetScrollConfiguration(
            scrollSyncMode: SheetScrollHandlingBehavior.onlyFromTop,
          ),
          decoration: MaterialSheetDecoration(
            size: SheetSize.fit,
            color: sheetBg,
            elevation: macosStyle ? 16 : 0,
            shape: macosStyle
                ? AppleBooksShape.superellipse(
                    AppleBooksShape.macosSheetRadius,
                    side: borderSide,
                  )
                : AppleBooksShape.topSuperellipse(
                    AppleBooksShape.sheetRadius,
                    side: borderSide,
                  ),
            clipBehavior: Clip.antiAlias,
          ),
          child: maxHeightFactor == null
              ? sheetContent
              : ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight:
                        MediaQuery.sizeOf(sheetContext).height * maxHeightFactor,
                  ),
                  child: sheetContent,
                ),
        );
        if (!macosStyle) return sheet;
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: AppleBooksLayout.compactSheetMaxWidth,
              ),
              child: sheet,
            ),
          ),
        );
      },
    ),
  );
}

/// Paint-only 3D Cover Flow transform and opacity layer driven directly by a
/// [PageController], avoiding per-frame widget rebuilds and layout passes.
class CoverFlowTransformLayer extends SingleChildRenderObjectWidget {
  const CoverFlowTransformLayer({
    super.key,
    required this.controller,
    required this.pageIndex,
    required this.initialPage,
    required this.scaleDrop,
    required this.rotationRadians,
    required this.perspective,
    required this.fadeDrop,
    required this.minOpacity,
    this.maxFadeDistance = 1.0,
    this.opacityThreshold = 0.999,
    this.clampMinScale = 0.0,
    required super.child,
  });

  final PageController controller;
  final int pageIndex;
  final double initialPage;
  final double scaleDrop;
  final double rotationRadians;
  final double perspective;
  final double fadeDrop;
  final double minOpacity;
  final double maxFadeDistance;
  final double opacityThreshold;
  final double clampMinScale;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCoverFlowLayer(
        controller: controller,
        pageIndex: pageIndex,
        initialPage: initialPage,
        scaleDrop: scaleDrop,
        rotationRadians: rotationRadians,
        perspective: perspective,
        fadeDrop: fadeDrop,
        minOpacity: minOpacity,
        maxFadeDistance: maxFadeDistance,
        opacityThreshold: opacityThreshold,
        clampMinScale: clampMinScale,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderCoverFlowLayer).updateConfig(
      controller: controller,
      pageIndex: pageIndex,
      initialPage: initialPage,
      scaleDrop: scaleDrop,
      rotationRadians: rotationRadians,
      perspective: perspective,
      fadeDrop: fadeDrop,
      minOpacity: minOpacity,
      maxFadeDistance: maxFadeDistance,
      opacityThreshold: opacityThreshold,
      clampMinScale: clampMinScale,
    );
  }
}

class _RenderCoverFlowLayer extends RenderProxyBox {
  _RenderCoverFlowLayer({
    required PageController controller,
    required int pageIndex,
    required double initialPage,
    required double scaleDrop,
    required double rotationRadians,
    required double perspective,
    required double fadeDrop,
    required double minOpacity,
    required double maxFadeDistance,
    required double opacityThreshold,
    required double clampMinScale,
  }) : this._raw(
         controller,
         pageIndex,
         initialPage,
         scaleDrop,
         rotationRadians,
         perspective,
         fadeDrop,
         minOpacity,
         maxFadeDistance,
         opacityThreshold,
         clampMinScale,
       );

  _RenderCoverFlowLayer._raw(
    this._controller,
    this._pageIndex,
    this._initialPage,
    this._scaleDrop,
    this._rotationRadians,
    this._perspective,
    this._fadeDrop,
    this._minOpacity,
    this._maxFadeDistance,
    this._opacityThreshold,
    this._clampMinScale,
  ) {
    _lastPage = _currentPage();
  }

  PageController _controller;
  int _pageIndex;
  double _initialPage;
  double _scaleDrop;
  double _rotationRadians;
  double _perspective;
  double _fadeDrop;
  double _minOpacity;
  double _maxFadeDistance;
  double _opacityThreshold;
  double _clampMinScale;

  double _lastPage = 0.0;
  final Matrix4 _effectiveMatrix = Matrix4.identity();
  final Matrix4 _localMatrix = Matrix4.identity();
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();
  final LayerHandle<OpacityLayer> _opacityLayer = LayerHandle<OpacityLayer>();

  void updateConfig({
    required PageController controller,
    required int pageIndex,
    required double initialPage,
    required double scaleDrop,
    required double rotationRadians,
    required double perspective,
    required double fadeDrop,
    required double minOpacity,
    required double maxFadeDistance,
    required double opacityThreshold,
    required double clampMinScale,
  }) {
    final controllerChanged = !identical(_controller, controller);
    if (controllerChanged && attached) {
      _controller.removeListener(_onScroll);
    }
    _controller = controller;
    if (controllerChanged && attached) {
      _controller.addListener(_onScroll);
    }
    final changed =
        controllerChanged ||
        _pageIndex != pageIndex ||
        _initialPage != initialPage ||
        _scaleDrop != scaleDrop ||
        _rotationRadians != rotationRadians ||
        _perspective != perspective ||
        _fadeDrop != fadeDrop ||
        _minOpacity != minOpacity ||
        _maxFadeDistance != maxFadeDistance ||
        _opacityThreshold != opacityThreshold ||
        _clampMinScale != clampMinScale;
    _pageIndex = pageIndex;
    _initialPage = initialPage;
    _scaleDrop = scaleDrop;
    _rotationRadians = rotationRadians;
    _perspective = perspective;
    _fadeDrop = fadeDrop;
    _minOpacity = minOpacity;
    _maxFadeDistance = maxFadeDistance;
    _opacityThreshold = opacityThreshold;
    _clampMinScale = clampMinScale;
    if (changed) {
      _lastPage = _currentPage();
      markNeedsPaint();
    }
  }

  double _currentPage() {
    if (_controller.hasClients && _controller.position.hasContentDimensions) {
      return _controller.page ?? _initialPage;
    }
    return _initialPage;
  }

  void _onScroll() {
    final next = _currentPage();
    if ((next - _lastPage).abs() < 1e-4) return;
    _lastPage = next;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(_onScroll);
    final next = _currentPage();
    if (next != _lastPage) {
      _lastPage = next;
      markNeedsPaint();
    }
  }

  @override
  void detach() {
    _controller.removeListener(_onScroll);
    super.detach();
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    _opacityLayer.layer = null;
    super.dispose();
  }

  ({double scale, double angle, int alpha}) _metrics() {
    final page = _currentPage();
    final distance = (_pageIndex - page).clamp(-1.6, 1.6);
    final absDist = distance.abs();
    final tScale = absDist.clamp(0.0, 1.0);
    final scale = (1.0 - _scaleDrop * tScale).clamp(_clampMinScale, 1.0);
    final angle = _rotationRadians == 0.0
        ? 0.0
        : distance.clamp(-1.0, 1.0) * _rotationRadians;
    final opacity = _fadeDrop <= 0.0
        ? 1.0
        : (1.0 - _fadeDrop * absDist.clamp(0.0, _maxFadeDistance)).clamp(
            _minOpacity,
            1.0,
          );
    final alpha = opacity < _opacityThreshold
        ? (opacity * 255).round().clamp(0, 255)
        : 255;
    return (scale: scale, angle: angle, alpha: alpha);
  }

  Matrix4? _computeMatrix(double scale, double angle) {
    if (scale == 1.0 && angle == 0.0) return null;
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    _localMatrix.setIdentity();
    if (_perspective != 0.0 && angle != 0.0) {
      _localMatrix.setEntry(3, 2, _perspective);
    }
    if (angle != 0.0) {
      _localMatrix.rotateY(angle);
    }
    if (scale != 1.0) {
      _localMatrix.scaleByDouble(scale, scale, 1.0, 1.0);
    }
    _effectiveMatrix.setIdentity();
    _effectiveMatrix.translateByDouble(cx, cy, 0.0, 1.0);
    _effectiveMatrix.multiply(_localMatrix);
    _effectiveMatrix.translateByDouble(-cx, -cy, 0.0, 1.0);
    return _effectiveMatrix;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (child == null) return false;
    final m = _metrics();
    final matrix = _computeMatrix(m.scale, m.angle);
    if (matrix == null) {
      return super.hitTestChildren(result, position: position);
    }
    return result.addWithPaintTransform(
      transform: matrix,
      position: position,
      hitTest: (result, transformed) =>
          super.hitTestChildren(result, position: transformed),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final m = _metrics();
    final matrix = _computeMatrix(m.scale, m.angle);
    if (matrix != null) {
      transform.multiply(matrix);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) {
      _transformLayer.layer = null;
      _opacityLayer.layer = null;
      return;
    }
    final m = _metrics();
    _lastPage = _currentPage();
    final matrix = _computeMatrix(m.scale, m.angle);

    void paintChildOrTransform(PaintingContext ctx, Offset off) {
      if (matrix == null) {
        _transformLayer.layer = null;
        ctx.paintChild(child, off);
        return;
      }
      _transformLayer.layer = ctx.pushTransform(
        needsCompositing,
        off,
        matrix,
        (ctx, off) => ctx.paintChild(child, off),
        oldLayer: _transformLayer.layer,
      );
    }

    if (m.alpha >= 255) {
      _opacityLayer.layer = null;
      paintChildOrTransform(context, offset);
      return;
    }
    _opacityLayer.layer = context.pushOpacity(
      offset,
      m.alpha,
      paintChildOrTransform,
      oldLayer: _opacityLayer.layer,
    );
  }
}

/// Pointer, keyboard and accessibility activation share the same action.
class HomePressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final BorderRadius borderRadius;
  final String? semanticLabel;
  final double pressedScale;

  const HomePressable({
    super.key,
    required this.child,
    required this.onTap,
    this.onLongPress,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
    this.semanticLabel,
    this.pressedScale = AppleBooksMotion.buttonPressedScale,
  });

  @override
  State<HomePressable> createState() => _HomePressableState();
}

class _HomePressableState extends State<HomePressable>
    with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);
  bool _focusHighlighted = false;

  static const _activateShortcuts = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
  };

  void _press(bool pressed) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _scale.stop();
      _scale.value = 1;
      return;
    }
    _scale.animateWith(
      SpringSimulation(
        AppleBooksMotion.defaultSpring,
        _scale.value,
        pressed ? widget.pressedScale : 1,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return AnimatedBuilder(
      animation: _scale,
      builder: (context, child) =>
          Transform.scale(scale: _scale.value, child: child),
      child: FocusableActionDetector(
        shortcuts: _activateShortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (show) {
          if (_focusHighlighted != show) {
            setState(() => _focusHighlighted = show);
          }
        },
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: _focusHighlighted
              ? ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: widget.borderRadius,
                    side: BorderSide(color: palette.accentGraphic, width: 2),
                  ),
                )
              : const BoxDecoration(),
          child: Semantics(
            label: widget.semanticLabel,
            button: true,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                canRequestFocus: false,
                onTap: widget.onTap,
                onLongPress: widget.onLongPress,
                onTapDown: (_) => _press(true),
                onTapUp: (_) => _press(false),
                onTapCancel: () => _press(false),
                borderRadius: widget.borderRadius,
                customBorder: RoundedSuperellipseBorder(
                  borderRadius: widget.borderRadius,
                ),
                splashFactory: NoSplash.splashFactory,
                splashColor: Colors.transparent,
                highlightColor: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.04),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fades and lifts a newly arrived child into place.
class HomeEntrance extends StatelessWidget {
  final int index;
  final bool animate;
  final Widget child;

  const HomeEntrance({
    super.key,
    this.index = 0,
    this.animate = true,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + index.clamp(0, 5) * 45),
      curve: Curves.easeOutCubic,
      child: RepaintBoundary(child: child),
      builder: (context, value, child) => Opacity(
        opacity: 0.5 + value * 0.5,
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - value)),
          child: child,
        ),
      ),
    );
  }
}

class ArchiveMasthead extends StatelessWidget {
  const ArchiveMasthead({
    super.key,
    required this.title,
    this.code = '',
    this.brand = false,
  });
  final String title;
  final String code;
  final bool brand;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (brand) ...[
        ExcludeSemantics(
          child: SizedBox(
            width: 30,
            height: 34,
            child: Center(
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.circular(7),
                child: Image.asset(
                  'assets/images/app_logo.webp',
                  key: const ValueKey('discovery-app-icon'),
                  width: 30,
                  height: 30,
                  fit: BoxFit.contain,
                  cacheWidth: (30 * MediaQuery.devicePixelRatioOf(context))
                      .ceil(),
                  excludeFromSemantics: true,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
      ],
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              title,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 28,
                height: 1.15,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.7,
                shadows: [],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class ArchiveSection extends StatelessWidget {
  const ArchiveSection({
    super.key,
    required this.title,
    this.code = '',
    this.subtitle = '',
  });
  final String title;
  final String code;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 20,
          height: 1.25,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
      ),
      if (subtitle.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 13,
            height: 1.45,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ],
  );
}

/// Centered route title in Apple Books style.
class ArchiveRouteTitle extends StatelessWidget {
  const ArchiveRouteTitle({super.key, required this.title, this.code = ''});
  final String title;
  final String code;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: constraints.maxWidth,
        child: Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 17,
            letterSpacing: -0.2,
          ),
        ),
      ),
    ),
  );
}
