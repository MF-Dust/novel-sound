import 'package:material_ui/material_ui.dart';

import '../../services/app_theme.dart';
import '../../services/reader_preferences.dart';
export '../../services/apple_books_zh_font_curves.dart';

/// 阅读页右下角两颗动作钮（看 / 听）的直径。
///
/// 取听书胶囊里那圈圆形封面的尺寸（`AudioFloatingPlayer._width/_height`
/// 里的 42dp），两颗钮原先照官方资源按 56dp 摆，比胶囊里的图书封面大出
/// 三分之一，压在正文上也显得重。缩到 42 后与胶囊同高，两处并排时视线
/// 不再被按钮抢走；「看」展开成提示条时的宽高也按这个比例一起缩。
const double kReaderActionSize = 42;

extension ReaderThemeColors on ReaderThemePreset {
  /// Whether the user's appearance toggle is in dark mode (`dark`/`quietDark`/…).
  bool get isDark => index.isOdd;

  /// Whether the resolved reading surface is dark (`BookEPUB.BookThemeEntity.hasDarkBackground`).
  /// In macOS 27.3 Books 9.0, Quiet Light (`#4A4A4D`) has a dark background even
  /// when the appearance toggle is light, so reader chrome and panels must adapt.
  bool get hasDarkBackground => isDark || this == ReaderThemePreset.quiet;

  String get label => style.label;

  Color get backgroundColor => switch (this) {
    ReaderThemePreset.dark ||
    ReaderThemePreset.quietDark ||
    ReaderThemePreset.boldDark => Colors.black,
    ReaderThemePreset.quiet => const Color(0xFF4A4A4D),
    ReaderThemePreset.parchment => const Color(0xFFEEEDED),
    ReaderThemePreset.paperDark => const Color(0xFF1C1C1E),
    ReaderThemePreset.eyeCare => const Color(0xFFF1E2C9),
    ReaderThemePreset.calmDark => const Color(0xFF423B30),
    ReaderThemePreset.mistBlue => const Color(0xFFFFFCF4),
    ReaderThemePreset.focusDark => const Color(0xFF18160C),
    _ => isDark ? Colors.black : Colors.white,
  };

  Color get textColor => switch (this) {
    // 86% alpha on #4A4A4D = 6.00:1 (raised from 60% / 3.87:1 for WCAG AA).
    ReaderThemePreset.quiet => const Color(0xDCEBEBF5),
    // #A1A1A6 on #000000 = 8.16:1.
    ReaderThemePreset.quietDark => const Color(0xFFA1A1A6),
    ReaderThemePreset.parchment => const Color(0xFF201C1C),
    ReaderThemePreset.paperDark => const Color(0xFFF2F2F0),
    ReaderThemePreset.bold => const Color(0xFF1C1C1E),
    ReaderThemePreset.boldDark => const Color(0xFFEFEFF2),
    ReaderThemePreset.eyeCare => const Color(0xFF372D24),
    ReaderThemePreset.calmDark => const Color(0xFFF9ECDB),
    ReaderThemePreset.mistBlue => const Color(0xFF141200),
    ReaderThemePreset.focusDark => const Color(0xFFFFF9EB),
    _ => isDark ? Colors.white : Colors.black,
  };

  /// Accent for **graphics** (progress track, handles, dots, the goal ring).
  /// Fitted to 3:1 against the page: the raw cyan reaches 3.06:1 on white but
  /// falls below 3:1 on Paper (`#EEEDED`), Calm (`#F1E2C9`), and Quiet (`#4A4A4D`).
  Color get accentColor => contrastSafe(
    hasDarkBackground ? AppTheme.accentDarkText : AppTheme.accent,
    backgroundColor,
    minRatio: 3,
  );

  /// Accent for **text** (`4.5:1`) on a chip, a link or a caption: fitted
  /// against the panel the label actually sits on, not the page behind it.
  Color get accentTextColor => contrastSafe(
    contrastSafe(
      hasDarkBackground ? AppTheme.accentDarkText : AppTheme.accentStrong,
      backgroundColor,
    ),
    panelColor,
  );

  Color get mutedTextColor => switch (this) {
    // 72% on #4A4A4D = 4.78:1; 55% on #000000 = 5.42:1.
    ReaderThemePreset.quiet => const Color(0xB8EBEBF5),
    ReaderThemePreset.quietDark => const Color(0x8CEBEBF5),
    // 54% on #1C1C1E = 5.32:1.
    ReaderThemePreset.paperDark => textColor.withValues(alpha: 0.54),
    // 72% on #F1E2C9 = 4.81:1.
    ReaderThemePreset.eyeCare => textColor.withValues(alpha: 0.72),
    // 65% on #EEEDED = 4.94:1.
    ReaderThemePreset.parchment => textColor.withValues(alpha: 0.65),
    _ => textColor.withValues(alpha: 0.62),
  };

  Color get selectionAccentColor => accentColor;
  Color get selectionWashColor => accentColor.withValues(alpha: 0.16);
  Color get selectionHandleColor => accentColor;
  Color get selectionUnderlineColor => const Color(0xffff0000);

  /// 朗读句高亮底色（默认值）：取**当前背景加深**，而不是固定暖黄。
  Color get narrationHighlightColor =>
      Color.alphaBlend(textColor.withValues(alpha: 0.10), backgroundColor);

  /// Dialogue uses a quiet theme accent, separate from the playback color.
  Color get dialogueHighlightColor => Color.alphaBlend(
    accentColor.withValues(alpha: hasDarkBackground ? 0.18 : 0.12),
    backgroundColor,
  );

  Color get panelColor => Color.alphaBlend(
    hasDarkBackground ? const Color(0x0DFFFFFF) : const Color(0x99FFFFFF),
    backgroundColor,
  );

  Color get fieldColor => Color.alphaBlend(
    textColor.withValues(alpha: hasDarkBackground ? 0.06 : 0.035),
    panelColor,
  );

  Color get borderColor => textColor.withValues(alpha: 0.09);

  /// 排版面板表面 = 阅读页背景本身。
  Color get sheetColor => backgroundColor;

  static final Map<ReaderThemePreset, (ThemeData, ThemeData)> _themeCache = {};

  ThemeData theme(ThemeData base) {
    final cached = _themeCache[this];
    if (cached != null && identical(cached.$1, base)) return cached.$2;
    final built = _buildTheme(base);
    _themeCache[this] = (base, built);
    return built;
  }

  ThemeData _buildTheme(ThemeData base) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: hasDarkBackground ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: accentColor,
          onPrimary: hasDarkBackground ? backgroundColor : Colors.white,
          surface: panelColor,
          onSurface: textColor,
          onSurfaceVariant: mutedTextColor,
        );
    return base.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: backgroundColor,
      // Chip 的半透明选中色绘在默认 Material 画布上，底色也须跟随阅读预设。
      canvasColor: backgroundColor,
      textTheme: base.textTheme.apply(
        bodyColor: textColor,
        displayColor: textColor,
      ),
      // Note: AppTheme fixes ListTile text colours explicitly; changing only
      // colorScheme leaves light-app/dark-reader chapter titles dark on dark.
      // See .agents/notes/implemented/bug-fix/2026-10-15-reader-directory-theme.md.
      listTileTheme: base.listTileTheme.copyWith(
        textColor: textColor,
        iconColor: mutedTextColor,
        selectedColor: accentColor,
        titleTextStyle: (base.listTileTheme.titleTextStyle ?? const TextStyle())
            .copyWith(color: textColor),
        subtitleTextStyle:
            (base.listTileTheme.subtitleTextStyle ?? const TextStyle())
                .copyWith(color: mutedTextColor),
      ),
      iconTheme: base.iconTheme.copyWith(color: mutedTextColor),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        fillColor: fieldColor,
        hintStyle: TextStyle(color: mutedTextColor),
        prefixIconColor: mutedTextColor,
        suffixIconColor: mutedTextColor,
      ),
      // 阅读明暗独立于软件主题，chip 子主题中的具体色值也须跟随阅读预设。
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: fieldColor,
        // ChoiceChip（笔记筛选 / 搜索排序）选中背景读 secondarySelectedColor，
        // FilterChip 选中读 selectedColor，两个字段都要覆盖。
        selectedColor: accentColor.withValues(alpha: 0.12),
        secondarySelectedColor: accentColor.withValues(alpha: 0.12),
        labelStyle: (base.chipTheme.labelStyle ?? const TextStyle()).copyWith(
          color: textColor,
        ),
      ),
      // 与 chipTheme 同一类泄漏：base 的 dialog / card / popup 子主题在构造时
      // 就按软件明暗解析好了具体色值，copyWith 只换 colorScheme 不会重算它们，
      // 深色软件 + 浅色阅读时弹出的对话框标题 / 卡片 / 菜单仍会漏出深色。这里
      // 一并补全，让阅读弹层配色自成一套。SnackBar 反过来保持跟随软件（深色
      // 吐司在白底阅读上才看得见），故意不覆盖。
      dialogTheme: base.dialogTheme.copyWith(
        backgroundColor: sheetColor,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: (base.dialogTheme.titleTextStyle ?? const TextStyle())
            .copyWith(color: textColor),
        contentTextStyle:
            (base.dialogTheme.contentTextStyle ?? const TextStyle()).copyWith(
              color: mutedTextColor,
            ),
      ),
      cardTheme: base.cardTheme.copyWith(
        color: panelColor,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: base.popupMenuTheme.copyWith(
        color: panelColor,
        surfaceTintColor: Colors.transparent,
      ),
      // Divider 优先读 dividerTheme.color，只设 dividerColor 会被它盖住。
      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 0.6,
        space: 1,
      ),
      dividerColor: borderColor,
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: accentColor,
        inactiveTrackColor: borderColor,
        thumbColor: accentColor,
        overlayColor: accentColor.withValues(alpha: 0.12),
        trackHeight: 3,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: panelColor,
        surfaceTintColor: Colors.transparent,
        dragHandleColor: mutedTextColor.withValues(alpha: 0.3),
      ),
    );
  }
}

/// Exact 12-theme highlight palette from macOS 27.3 (26C62) Books.app v9.0
/// `BookCore.AEAnnotationThemeDescriptionsProvider` (columns 0..11 match
/// [ReaderThemePreset.index] for the 6×2 modern themes; columns 12..13 keep
/// the legacy `white`/`night` fallback for custom backgrounds).
abstract final class AppleBooksHighlightColors {
  static const double pickerAlpha = 0.92;
  static const Color noteSidebarText = Color(0xFF56819C);
  static const Color noteStrikethrough = Color(0xFFD90B00);
  static const Color noteBorder = Color(0x1A000000);

  static const int _legacyWhiteColumn = 12;
  static const int _legacyNightColumn = 13;

  static const _matrix = <List<Color>>[
    // yellow
    [
      Color(0xFFFFDC00), // original-light
      Color(0xFF886000), // original-dark
      Color(0xFF855E27), // quiet-light
      Color(0xFF6E5416), // quiet-dark
      Color(0xFFFFDC4C), // paper-light
      Color(0xFF886614), // paper-dark
      Color(0xFFFFDC00), // bold-light
      Color(0xFF886000), // bold-dark
      Color(0xFFFFCE41), // calm-light
      Color(0xFF9C762A), // calm-dark
      Color(0xFFFFCB21), // focus-light
      Color(0xFF917628), // focus-dark
      Color(0xFFFCDC3F), // legacy white
      Color(0xFF82611A), // legacy night
    ],
    // green
    [
      Color(0xFF83DF76),
      Color(0xFF2D6810),
      Color(0xFF3A8831),
      Color(0xFF345C20),
      Color(0xFF9FE285),
      Color(0xFF37681F),
      Color(0xFF50E66A),
      Color(0xFF2D6810),
      Color(0xFF94DD97),
      Color(0xFF4E7D37),
      Color(0xFF8CCF7C),
      Color(0xFF416824),
      Color(0xFF99DC82),
      Color(0xFF3D6621),
    ],
    // blue
    [
      Color(0xFF8DB9FF),
      Color(0xFF2C5096),
      Color(0xFF4571BE),
      Color(0xFF425A87),
      Color(0xFFA0C7FF),
      Color(0xFF395996),
      Color(0xFF5CAAFF),
      Color(0xFF2C5096),
      Color(0xFF9DD1FF),
      Color(0xFF506CA3),
      Color(0xFF9AC5FC),
      Color(0xFF446696),
      Color(0xFF95B9FF),
      Color(0xFF335191),
    ],
    // pink
    [
      Color(0xFFFF94B4),
      Color(0xFF833859),
      Color(0xFFAF4661),
      Color(0xFF734056),
      Color(0xFFFFB0C8),
      Color(0xFF83425E),
      Color(0xFFFF83A8),
      Color(0xFF833859),
      Color(0xFFF5AAD7),
      Color(0xFF8C576E),
      Color(0xFFFC9DB5),
      Color(0xFF7D4C5D),
      Color(0xFFFF9BB4),
      Color(0xFF7A3D58),
    ],
    // purple
    [
      Color(0xFFCAACFF),
      Color(0xFF634286),
      Color(0xFF7254AC),
      Color(0xFF644E7A),
      Color(0xFFD0BEFF),
      Color(0xFF6A4F86),
      Color(0xFFB893FB),
      Color(0xFF634286),
      Color(0xFFCCBCFD),
      Color(0xFF7E6896),
      Color(0xFFD1B3FC),
      Color(0xFF735987),
      Color(0xFFC5AFFB),
      Color(0xFF5E4582),
    ],
  ];

  static Color resolve(
    ReaderHighlightStyle style,
    ReaderThemePreset preset, {
    Color? customBackground,
  }) {
    if (style == ReaderHighlightStyle.underline) return const Color(0xffff0000);
    final column = customBackground != null
        ? (customBackground.computeLuminance() > 0.179
              ? _legacyWhiteColumn
              : _legacyNightColumn)
        : preset.index;
    return _matrix[style.index][column];
  }
}

extension ReaderPreferencesThemeColors on ReaderPreferences {
  bool get _hasCustomBackground => customBackgroundColor != null;

  Color get effectiveBackgroundColor => _hasCustomBackground
      ? Color(customBackgroundColor!)
      : themePreset.backgroundColor;

  bool get effectiveIsDark => _hasCustomBackground
      ? effectiveBackgroundColor.computeLuminance() <= 0.179
      : themePreset.hasDarkBackground;

  Color get effectiveTextColor {
    if (!_hasCustomBackground) return themePreset.textColor;
    return effectiveIsDark ? Colors.white : Colors.black;
  }

  Color get effectiveMutedTextColor => _hasCustomBackground
      ? effectiveTextColor.withValues(alpha: 0.6)
      : themePreset.mutedTextColor;

  Color get effectiveAccentColor {
    if (!_hasCustomBackground) return themePreset.accentColor;
    return contrastSafe(
      effectiveIsDark ? AppTheme.accentDarkText : AppTheme.accent,
      effectiveBackgroundColor,
      minRatio: 3,
    );
  }

  Color get effectiveAccentTextColor {
    if (!_hasCustomBackground) return themePreset.accentTextColor;
    return contrastSafe(
      effectiveIsDark ? AppTheme.accentDarkText : AppTheme.accentStrong,
      effectiveBackgroundColor,
    );
  }
}
