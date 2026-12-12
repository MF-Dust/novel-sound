import 'dart:ui' show PlatformDispatcher;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Persisted theme-mode preference key: 'theme_mode' = 'light'|'dark'|'system'.
/// 墨水屏是第四种外观，单独存 [einkModeKey]。
const themeModeKey = 'theme_mode';

/// Global theme-mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the new mode.
final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(
  ThemeMode.system,
);

/// Persisted e-ink mode key: 'eink_mode' = bool.
/// #15/#9：墨水屏模式（设置 → 外观 → 主题模式的第四项）。开启时全应用
/// 纯黑白、无毛玻璃、无过渡动画，避免墨水屏量化灰阶 / 残影。切回其它
/// 主题即恢复。
const einkModeKey = 'eink_mode';

/// Global e-ink mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the e-ink theme.
final ValueNotifier<bool> einkModeNotifier = ValueNotifier(false);

/// Persisted OLED pure-black key: 'oled_mode' = bool.
/// OLED 模式：大面积底色用纯黑省电；卡片 / 弹层等交互表面保持近黑 + 描边，
/// 避免纯黑把文字、图标和纯黑海报一起吞掉。只在深色外观下生效（跟随系统
/// 时看系统亮度），与墨水屏互斥。
const oledModeKey = 'oled_mode';

/// Global OLED mode notifier; the settings page writes it, MaterialApp
/// rebuilds with the pure-black palette.
final ValueNotifier<bool> oledModeNotifier = ValueNotifier(false);

/// 当前外观实际是不是深色：墨水屏恒为浅色（纯黑白），跟随系统时取系统亮度。
/// [systemBrightness] 供设置页传入 `MediaQuery.platformBrightnessOf(context)`，
/// 这样系统切换深浅色时页面会跟着重建；其余调用方省略即可。
bool isDarkAppearance({Brightness? systemBrightness}) {
  if (einkModeNotifier.value) return false;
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

/// OLED 纯黑当前是否生效：开关打开并且外观确实处于深色。深色以外的外观
/// 忽略该开关，阅读页 / 首页色板都按它取纯黑白板。
bool oledActive({Brightness? systemBrightness}) =>
    oledModeNotifier.value &&
    isDarkAppearance(systemBrightness: systemBrightness);

/// No page transition: e-ink screens ghost on every animated frame, so
/// route changes must swap instantly instead of sliding / fading.
class _NoPageTransitionBuilder extends PageTransitionsBuilder {
  const _NoPageTransitionBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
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

/// Unified design system and theme factory for fqapp.
class AppTheme {
  static const Color accent = Color(0xFFE85D04);
  static const Color accentStrong = Color(0xFFC44D00);
  static const Color accentDark = Color(0xFFFF8A3D);
  static const Color deleteRed = Color(0xFFFF3B30);

  /// Pure black-on-white theme for e-ink (#15/#9). No tonal / seed palette,
  /// no grey scale except black-on-white, no ripple, no page transition.
  /// Dark mode is intentionally not honoured here: inverted e-ink pages
  /// ghost badly and the issue asks for #FFFFFF surface / #000000 text.
  static ThemeData _createEinkTheme() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: Colors.black,
      onPrimary: Colors.white,
      primaryContainer: Colors.white,
      onPrimaryContainer: Colors.black,
      secondary: Colors.black,
      onSecondary: Colors.white,
      secondaryContainer: Colors.white,
      onSecondaryContainer: Colors.black,
      tertiary: Colors.black,
      onTertiary: Colors.white,
      surface: Colors.white,
      onSurface: Colors.black,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Colors.white,
      surfaceContainer: Colors.white,
      surfaceContainerHigh: Colors.white,
      surfaceContainerHighest: Colors.white,
      onSurfaceVariant: Colors.black,
      outline: Colors.black,
      outlineVariant: Colors.black,
      error: Colors.black,
      onError: Colors.white,
      errorContainer: Colors.white,
      onErrorContainer: Colors.black,
    );
    return _buildTheme(
      scheme: scheme,
      canvas: Colors.white,
      surface: Colors.white,
      ink: Colors.black,
      muted: Colors.black,
      line: Colors.black,
      snackBarBackground: Colors.black,
      eink: true,
    );
  }

  static ThemeData createTheme(
    Brightness brightness, {
    bool einkMode = false,
    bool oledMode = false,
  }) {
    if (einkMode) return _createEinkTheme();
    final isDark = brightness == Brightness.dark;
    // OLED 纯黑只在深色下成立；浅色模式忽略该开关。
    final oled = oledMode && isDark;
    final primary = isDark ? accentDark : accent;
    final canvas = oled ? Colors.black : (isDark ? Colors.black : Colors.white);
    final surface = oled
        ? const Color(0xFF121214)
        : (isDark ? const Color(0xFF1C1C1E) : Colors.white);
    final surfaceContainerLow = oled
        ? const Color(0xFF0C0C0E)
        : (isDark ? const Color(0xFF1C1C1E) : const Color(0xFFF5F5F7));
    final surfaceContainer = oled
        ? const Color(0xFF1C1C1F)
        : (isDark ? const Color(0xFF2C2C2E) : const Color(0xFFF2F2F7));
    final surfaceContainerHigh = oled
        ? const Color(0xFF242428)
        : (isDark ? const Color(0xFF3A3A3C) : const Color(0xFFE5E5EA));
    final ink = isDark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E);
    final muted = isDark ? const Color(0xFF98989D) : const Color(0xFF6E6E73);
    final line = oled
        ? const Color(0xFF2C2C2E)
        : (isDark ? const Color(0x2E545458) : const Color(0x1F3C3C43));

    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      primaryContainer: isDark
          ? const Color(0xFF3D220D)
          : const Color(0xFFFFEDE0),
      onPrimaryContainer: isDark
          ? const Color(0xFFFFD8BD)
          : const Color(0xFF421800),
      secondary: isDark ? const Color(0xFFFFA366) : const Color(0xFFC44D00),
      onSecondary: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      secondaryContainer: isDark
          ? const Color(0xFF352214)
          : const Color(0xFFFFEFE6),
      onSecondaryContainer: isDark
          ? const Color(0xFFFFDFC7)
          : const Color(0xFF3B1500),
      tertiary: isDark ? const Color(0xFF64D2FF) : const Color(0xFF007AFF),
      onTertiary: isDark ? const Color(0xFF1C1C1E) : Colors.white,
      surface: surface,
      onSurface: ink,
      surfaceContainerLowest: oled
          ? Colors.black
          : (isDark ? Colors.black : Colors.white),
      surfaceContainerLow: surfaceContainerLow,
      surfaceContainer: surfaceContainer,
      surfaceContainerHigh: surfaceContainerHigh,
      surfaceContainerHighest: oled
          ? const Color(0xFF2C2C2E)
          : (isDark ? const Color(0xFF48484A) : const Color(0xFFD1D1D6)),
      onSurfaceVariant: muted,
      outline: oled
          ? const Color(0xFF636366)
          : (isDark ? const Color(0xFF636366) : const Color(0xFF8E8E93)),
      // 描边比卡片底色亮一档：纯黑画布上仍能看出卡片 / 弹层边界。
      outlineVariant: oled ? const Color(0xFF2C2C2E) : line,
      error: isDark ? const Color(0xFFFF453A) : deleteRed,
      onError: Colors.white,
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

  /// 所有外观共用的一套 widget 主题配方：调用方只给色板（[scheme] 与
  /// canvas / surface / ink / muted / line），卡片、弹层、列表、弹窗、SnackBar
  /// 的形状与描边都在这里定义一次。墨水屏只额外关掉水波纹与页面转场
  /// （[eink]），其余靠色板取到纯黑白。
  static ThemeData _buildTheme({
    required ColorScheme scheme,
    required Color canvas,
    required Color surface,
    required Color ink,
    required Color muted,
    required Color line,
    required Color snackBarBackground,
    bool eink = false,
  }) {
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      brightness: scheme.brightness,
      scaffoldBackgroundColor: canvas,
      canvasColor: canvas,
      // 墨水屏每帧重绘都留残影：水波纹和转场动画一律关掉。
      splashFactory: eink ? NoSplash.splashFactory : null,
      splashColor: eink ? Colors.transparent : null,
      highlightColor: eink ? Colors.transparent : null,
      hoverColor: eink ? Colors.transparent : null,
      focusColor: eink ? Colors.transparent : null,
      pageTransitionsTheme: eink
          ? const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: _NoPageTransitionBuilder(),
                TargetPlatform.iOS: _NoPageTransitionBuilder(),
                TargetPlatform.macOS: _NoPageTransitionBuilder(),
                TargetPlatform.windows: _NoPageTransitionBuilder(),
                TargetPlatform.linux: _NoPageTransitionBuilder(),
                TargetPlatform.fuchsia: _NoPageTransitionBuilder(),
              },
            )
          : const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: CupertinoPageTransitionsBuilder(),
                TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
                TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
              },
            ),
      cupertinoOverrideTheme: eink
          ? null
          : CupertinoThemeData(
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
          fontSize: 17,
          fontWeight: FontWeight.w600,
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
          side: BorderSide(color: line, width: eink ? 1.0 : 0.5),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: line, width: eink ? 1.0 : 0.5),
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
        shape: RoundedSuperellipseBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
          side: eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
        dragHandleColor: line,
        dragHandleSize: const Size(36, 4),
      ),
      dividerTheme: DividerThemeData(
        color: line,
        thickness: eink ? 1.0 : 0.5,
        space: 1,
      ),
      // `PopupMenuButton` reads its shape from here, so the popup menus take
      // the same fill, hairline and corner radius as the cards around them.
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: line, width: eink ? 1.0 : 0.5),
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
      ),
    );
  }
}
