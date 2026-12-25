import 'dart:ui' show PlatformDispatcher;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Persisted theme-mode preference key: 'theme_mode' = 'light'|'dark'|'system'.
const themeModeKey = 'theme_mode';

/// Global theme-mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the new mode.
final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(
  ThemeMode.system,
);

/// Whether the active appearance resolves to dark mode.
bool isDarkAppearance({Brightness? systemBrightness}) {
  switch (themeModeNotifier.value) {
    case ThemeMode.light:
      return false;
    case ThemeMode.dark:
      return true;
    case ThemeMode.system:
      return (systemBrightness ??
              PlatformDispatcher.instance.platformBrightness) ==
          Brightness.dark;
  }
}

/// WCAG 2.x contrast ratio between two opaque colours, 1..21.
///
/// Text up to 17 pt needs 4.5:1 and larger or bold text needs 3:1; icons,
/// dividers and other non-text affordances need 3:1. Apple's own accent
/// (`#009DDC`) only reaches 3.06:1 on white and 2.74:1 on a grouped surface, so
/// every accent that carries meaning has to be fitted against the surface it
/// lands on instead of used raw.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  return la > lb ? (la + 0.05) / (lb + 0.05) : (lb + 0.05) / (la + 0.05);
}

final _contrastFits = <(int, int, int), Color>{};

/// Fits [foreground] against [background] until it clears [minRatio].
///
/// A reader can pick any custom page colour, so a fixed "text accent" cannot be
/// right on every background: the colour is walked toward black on light
/// surfaces and toward white on dark ones until it passes. A colour that
/// already passes is returned untouched, so Apple's own values survive wherever
/// they were readable. Memoised because sliders re-run it every frame.
Color contrastSafe(
  Color foreground,
  Color background, {
  double minRatio = 4.5,
}) {
  if (foreground.a < 1) {
    foreground = Color.alphaBlend(foreground, background);
  }
  if (contrastRatio(foreground, background) >= minRatio) return foreground;
  final key = (
    foreground.toARGB32(),
    background.toARGB32(),
    (minRatio * 100).round(),
  );
  final cached = _contrastFits[key];
  if (cached != null) return cached;
  final target = background.computeLuminance() > 0.18
      ? Colors.black
      : Colors.white;
  var low = 0.0, high = 1.0;
  var best = target;
  for (var i = 0; i < 14; i++) {
    final mid = (low + high) / 2;
    final candidate = Color.lerp(foreground, target, mid)!;
    if (contrastRatio(candidate, background) >= minRatio) {
      best = candidate;
      high = mid;
    } else {
      low = mid;
    }
  }
  _contrastFits[key] = best;
  return best;
}

ThemeMode themeModeFromName(String? name) {
  switch (name) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    default:
      return ThemeMode.system;
  }
}

/// Unified Apple Books design system and theme factory for fqapp.
class AppTheme {
  static const Color accent = Color(0xFF009DDC);

  /// Accent as **text**: 6.80:1 on white and 6.09:1 on `#F2F2F7`, so it survives
  /// the grouped surfaces the raw cyan (3.06:1 / 2.74:1) fails on.
  static const Color accentStrong = Color(0xFF00618C);

  /// Dark-mode accent for **filled** surfaces carrying white labels (5.22:1).
  static const Color accentDark = Color(0xFF2A71A8);

  /// Dark-mode accent for **text** on `#1C1C1E` (6.51:1) and `#2C2C2E` (5.33:1).
  static const Color accentDarkText = Color(0xFF58A6E8);

  /// Accessible red for destructive text and white-label buttons (5.38:1).
  static const Color deleteRed = Color(0xFFD70015);

  /// Dark-mode destructive text color (6.03:1 on `#1C1C1E`).
  static const Color deleteRedDark = Color(0xFFFF6961);

  static ThemeData createTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final primary = isDark ? Colors.white : Colors.black;
    final canvas = isDark ? Colors.black : Colors.white;
    final surface = isDark ? const Color(0xFF1C1C1E) : Colors.white;
    final surfaceContainerLow = isDark
        ? const Color(0xFF1C1C1E)
        : const Color(0xFFF5F5F7);
    final surfaceContainer = isDark
        ? const Color(0xFF2C2C2E)
        : const Color(0xFFF2F2F7);
    final surfaceContainerHigh = isDark
        ? const Color(0xFF3A3A3C)
        : const Color(0xFFE5E5EA);
    final ink = isDark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E);
    // Light #626267: 6.07:1 on #FFFFFF, 5.44:1 on #F2F2F7, 4.83:1 on #E5E5EA.
    // Dark #AEAEB2: 7.69:1 on #1C1C1E, 6.30:1 on #2C2C2E, 5.13:1 on #3A3A3C.
    final muted = isDark ? const Color(0xFFAEAEB2) : const Color(0xFF626267);
    final line = isDark ? const Color(0x2E545458) : const Color(0x1F3C3C43);

    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: isDark ? Colors.black : Colors.white,
      primaryContainer: surfaceContainer,
      onPrimaryContainer: ink,
      secondary: isDark ? accentDark : accent,
      onSecondary: isDark ? Colors.white : Colors.black,
      secondaryContainer: isDark
          ? const Color(0xff10324d)
          : const Color(0xffdcf4ff),
      onSecondaryContainer: ink,
      tertiary: isDark ? const Color(0xFF64D2FF) : const Color(0xFF0062CE),
      onTertiary: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      surface: surface,
      onSurface: ink,
      surfaceContainerLowest: isDark ? Colors.black : Colors.white,
      surfaceContainerLow: surfaceContainerLow,
      surfaceContainer: surfaceContainer,
      surfaceContainerHigh: surfaceContainerHigh,
      surfaceContainerHighest: isDark
          ? const Color(0xFF48484A)
          : const Color(0xFFD1D1D6),
      onSurfaceVariant: muted,
      outline: isDark ? const Color(0xFF636366) : const Color(0xFF6B6B70),
      outlineVariant: line,
      error: isDark ? deleteRedDark : deleteRed,
      onError: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      errorContainer: isDark
          ? const Color(0xFF4D1412)
          : const Color(0xFFFFE5E3),
      onErrorContainer: isDark
          ? const Color(0xFFFFD9D6)
          : const Color(0xFF410002),
    );

    return _buildTheme(
      scheme: scheme,
      canvas: canvas,
      surface: surface,
      ink: ink,
      muted: muted,
      line: line,
      snackBarBackground: isDark
          ? const Color(0xFF2C2C2E)
          : const Color(0xFF1C1C1E),
    );
  }

  static ThemeData _buildTheme({
    required ColorScheme scheme,
    required Color canvas,
    required Color surface,
    required Color ink,
    required Color muted,
    required Color line,
    required Color snackBarBackground,
  }) {
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      brightness: scheme.brightness,
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
          TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
        },
      ),
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: scheme.brightness,
        primaryColor: scheme.primary,
        primaryContrastingColor: scheme.onPrimary,
        scaffoldBackgroundColor: canvas,
        barBackgroundColor: surface,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: canvas,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        centerTitle: true,
        titleTextStyle: TextStyle(
          fontFamily: 'Home Serif',
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: ink,
          letterSpacing: -0.2,
        ),
        iconTheme: IconThemeData(size: 22, color: ink),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: line, width: 0.5),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: line, width: 0.5),
        ),
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        contentTextStyle: TextStyle(fontSize: 14, color: muted, height: 1.4),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        modalBackgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
        ),
        dragHandleColor: line,
        dragHandleSize: const Size(36, 4),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 0.5, space: 1),
      // `PopupMenuButton` reads its shape from here, so the popup menus take
      // the same fill, hairline and corner radius as the cards around them.
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: line, width: 0.5),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
        dense: false,
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: ink,
        ),
        subtitleTextStyle: TextStyle(fontSize: 12.5, color: muted),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        backgroundColor: snackBarBackground,
        contentTextStyle: const TextStyle(fontSize: 13, color: Colors.white),
        closeIconColor: Colors.white,
      ),
    );
  }
}
