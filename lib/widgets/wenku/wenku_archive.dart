import 'package:material_ui/material_ui.dart';

import 'src/app_text.dart';
import 'src/archive_motion.dart';

export 'src/archive_motion.dart';

/// Shared geometry and color tokens for Wenku / Apple Books surfaces.
abstract final class ArchiveDesign {
  static const background = Colors.white;
  static const surface = Colors.white;
  static const milk = Color(0xFFFDFDFE);
  static const darkBackground = Colors.black;
  static const darkSurface = Color(0xFF1C1C1E);
  static const darkRaised = Color(0xFF2C2C2E);
  static const darkRaisedHigh = Color(0xFF3A3A3C);
  static const darkOutline = Color(0x2E545458);
  static const darkInk = Color(0xFFF5F5F7);
  static const darkMuted = Color(0xFF98989D);
  static const darkMilk = Color(0xFFF6F6F6);
  static const panelRadius = 16.0;
  static const coverRadius = 8.0;

  /// A thin neutral milk layer, not a white opaque sheet or another blur pass.
  static Color glassTint(Brightness brightness, {required double opacity}) =>
      brightness == Brightness.dark
      // Keep white labels legible even at the user's opaque endpoint.
      ? Color.lerp(darkMilk, darkSurface, opacity.clamp(0.0, 1.0))!
      : milk;

  static TextStyle codeStyle(BuildContext context, {Color? color}) => TextStyle(
    fontFamily: 'monospace',
    fontSize: 11,
    height: 1.35,
    letterSpacing: 1.05,
    fontWeight: FontWeight.w500,
    color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
  );

  static String fileCode(int id) => 'WK-${id.toString().padLeft(5, '0')}';
}

class ArchiveMasthead extends StatelessWidget {
  const ArchiveMasthead({
    super.key,
    required this.title,
    required this.code,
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
        // Keep the fixed 56 px toolbar usable with large system text, without
        // shrinking any reading content or enlarging its pinned hitbox plane.
        child: Align(
          alignment: Alignment.centerLeft,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: AppText(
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

class ArchiveCode extends StatelessWidget {
  const ArchiveCode(
    this.text, {
    super.key,
    this.inverse = false,
    this.color,
    this.decorative = true,
  });
  final String text;
  final bool inverse;
  final Color? color;
  final bool decorative;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = AppText(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textScaler: TextScaler.noScaling,
      style: ArchiveDesign.codeStyle(
        context,
        color: color ?? (inverse ? scheme.surface : null),
      ),
    );
    return ExcludeSemantics(
      child: inverse
          ? ColoredBox(
              color: scheme.onSurface,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: label,
              ),
            )
          : label,
    );
  }
}

class ArchiveSection extends StatelessWidget {
  const ArchiveSection({
    super.key,
    required this.title,
    required this.code,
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
      ArchivePart(
        start: .16,
        end: .82,
        child: AppText(
          title,
          style: const TextStyle(
            fontSize: 20,
            height: 1.25,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
      ),
      if (subtitle.isNotEmpty) ...[
        const SizedBox(height: 4),
        AppText(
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
  const ArchiveRouteTitle({super.key, required this.title, required this.code});
  final String title;
  final String code;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: constraints.maxWidth,
        child: AppText(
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

class ArchiveRegistration extends StatelessWidget {
  const ArchiveRegistration({super.key, required this.child, this.inset = 0});
  final Widget child;
  final double inset;

  @override
  Widget build(BuildContext context) => child;
}

/// Kept for caller compatibility; Apple Books canvas remains plain.
class ArchiveBackdrop extends StatelessWidget {
  const ArchiveBackdrop({super.key, this.filmColor = ArchiveDesign.milk});
  final Color filmColor;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
