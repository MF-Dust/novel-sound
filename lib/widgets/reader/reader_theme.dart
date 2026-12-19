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

  bool get isEink => this == ReaderThemePreset.eink;
  bool get isOled => isDark && oledActive();
  String get label => isEink ? '墨水屏' : style.label;

  // Verified against macOS 27.3 (26C62) Books.app v9.0 `BookEPUB.BookThemeEntity` (spec §2.2).
  Color get backgroundColor => isOled
      ? Colors.black
      : switch (this) {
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
          _ => Colors.white,
        };

  Color get textColor => switch (this) {
    ReaderThemePreset.quiet => const Color(0x99EBEBF5),
    ReaderThemePreset.quietDark => const Color(0xFF8D8D93),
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
  Color get accentColor => isEink
      ? Colors.black
      : contrastSafe(
          hasDarkBackground ? AppTheme.accentDark : AppTheme.accent,
          backgroundColor,
          minRatio: 3,
        );

  /// Accent for **text** (`4.5:1`) on a chip, a link or a caption: fitted
  /// against the panel the label actually sits on, not the page behind it.
  Color get accentTextColor {
    if (isEink) return Colors.black;
    // Light papers start from the app's text accent (6:1 or better on every
    // one of them); a dark page or a custom background walks it until it fits.
    return contrastSafe(
      contrastSafe(
        hasDarkBackground ? AppTheme.accentDark : AppTheme.accentStrong,
        backgroundColor,
      ),
      panelColor,
    );
  }

  Color get mutedTextColor {
    if (isEink) return Colors.black;
    // 纯黑底上 60% 的前景色只剩 #7E7E7E，12sp 提示字偏灰；OLED 用固定值。
    if (isOled) return const Color(0xFF9E9A94);
    // macOS 27.3 `BookThemeEntity.secondaryLabelColor`: 47% on Quiet & Paper Dark, 60% elsewhere.
    return switch (this) {
      ReaderThemePreset.quiet ||
      ReaderThemePreset.quietDark => const Color(0x78EBEBF5),
      ReaderThemePreset.paperDark => textColor.withValues(alpha: 0.47),
      _ => textColor.withValues(alpha: 0.60),
    };
  }

  Color get selectionAccentColor => accentColor;
  Color get selectionWashColor =>
      isEink ? Colors.transparent : accentColor.withValues(alpha: 0.16);
  Color get selectionHandleColor => accentColor;
  Color get selectionUnderlineColor =>
      isEink ? Colors.black : const Color(0xffff0000);

  /// 朗读句高亮底色（默认值）：取**当前背景加深**，而不是固定暖黄。
  ///
  /// 浅色纸面用正文色压 10% 混进背景，得到同色系里深一档的底；夜间主题的
  /// 正文色是浅色，混出来自然是「提亮」，白字仍读得清。墨水屏保留淡黑灰，
  /// 避免彩色底把残影放大。
  ///
  /// 用户可在「设置 → 听书 → 高亮颜色」里覆盖（见
  /// [ReaderPreferences.narrationHighlightColor]）。
  Color get narrationHighlightColor => isEink
      ? Colors.black.withValues(alpha: 0.10)
      : Color.alphaBlend(textColor.withValues(alpha: 0.10), backgroundColor);

  /// Dialogue uses a quiet theme accent, separate from the playback color.
  Color get dialogueHighlightColor => Color.alphaBlend(
    accentColor.withValues(alpha: hasDarkBackground ? 0.18 : 0.12),
    backgroundColor,
  );

  Color get panelColor {
    if (isEink) return Colors.white;
    // OLED：纯黑页面上的浮层必须比底色亮一档，否则面板边界消失。
    if (isOled) return const Color(0xFF121214);
    return Color.alphaBlend(
      hasDarkBackground ? const Color(0x0DFFFFFF) : const Color(0x99FFFFFF),
      backgroundColor,
    );
  }

  Color get fieldColor {
    if (isEink) return Colors.white;
    if (isOled) return const Color(0xFF141417);
    return Color.alphaBlend(
      textColor.withValues(alpha: hasDarkBackground ? 0.06 : 0.035),
      panelColor,
    );
  }

  Color get borderColor {
    if (isEink) return Colors.black;
    if (isOled) return const Color(0xFF2C2C2E);
    return textColor.withValues(alpha: 0.09);
  }

  /// 排版面板表面 = 阅读页背景本身(官方 bottombar/t.java 直接把面板根
  /// View 设为 readerConfig.getBackgroundColor(),面板与页面同色);chip/
  /// 控件底色另走 fieldColor(官方是白色 5% 叠加,x4 色表)。
  /// OLED 例外：页面是 #000000 时面板也铺黑就分不清边界了，改取近黑档，
  /// 与 theme() 的 bottomSheetTheme 保持一致。
  Color get sheetColor => isOled ? panelColor : backgroundColor;

  /// Built themes per preset, keyed by the base theme's identity. `fromSeed`
  /// runs a full HCT palette build and `textTheme.apply` copies ~90 text
  /// styles, and the reader calls this on every setState (selection drags,
  /// sliders re-run it per frame) — rebuilding identical instances each time
  /// is pure waste. The app's base theme is a constant instance between hot
  /// reloads, so an identity check recomputes only when it actually changes.
  static final Map<(ReaderThemePreset, bool), (ThemeData, ThemeData)>
  _themeCache = {};

  ThemeData theme(ThemeData base) {
    // OLED 开关会改变色板，缓存键必须带上它，否则关灯后仍拿旧主题。
    final key = (this, isOled);
    final cached = _themeCache[key];
    if (cached != null && identical(cached.$1, base)) return cached.$2;
    final built = _buildTheme(base);
    _themeCache[key] = (base, built);
    return built;
  }

  ThemeData _buildTheme(ThemeData base) {
    // 墨水屏不走 fromSeed：HCT 色调推导会产生大量灰阶，在墨水屏上被量化
    // 成抖动/残影。直接给纯黑白 ColorScheme。
    final scheme = isEink
        ? const ColorScheme(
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
          )
        : ColorScheme.fromSeed(
            seedColor: accentColor,
            brightness: hasDarkBackground ? Brightness.dark : Brightness.light,
          ).copyWith(
            primary: accentColor,
            onPrimary: hasDarkBackground ? backgroundColor : Colors.white,
            surface: panelColor,
            onSurface: textColor,
            onSurfaceVariant: mutedTextColor,
            // OLED：种子推导出的棕灰在纯黑上会发亮；表面层次换成与全局
            // OLED 色板一致的近黑档，弹层 / 插图占位不再冒出一块暖灰。
            surfaceContainerLowest: isOled ? Colors.black : null,
            surfaceContainerLow: isOled ? const Color(0xFF121214) : null,
            surfaceContainer: isOled ? const Color(0xFF121214) : null,
            surfaceContainerHigh: isOled ? const Color(0xFF17171A) : null,
            surfaceContainerHighest: isOled ? const Color(0xFF1F1F23) : null,
            outlineVariant: isOled ? const Color(0xFF2C2C2E) : null,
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
    if (preset.isEink) return Colors.black;
    if (style == ReaderHighlightStyle.underline) return const Color(0xffff0000);
    final column = preset.isOled
        ? ReaderThemePreset.dark.index
        : customBackground != null
        ? (customBackground.computeLuminance() > 0.179
              ? _legacyWhiteColumn
              : _legacyNightColumn)
        : preset.index;
    return _matrix[style.index][column];
  }
}

extension ReaderPreferencesThemeColors on ReaderPreferences {
  bool get _hasCustomBackground =>
      customBackgroundColor != null &&
      !themePreset.isEink &&
      !themePreset.isOled;

  Color get effectiveBackgroundColor =>
      _hasCustomBackground ? Color(customBackgroundColor!) : themePreset.backgroundColor;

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
      effectiveIsDark ? AppTheme.accentDark : AppTheme.accent,
      effectiveBackgroundColor,
      minRatio: 3,
    );
  }

  Color get effectiveAccentTextColor {
    if (!_hasCustomBackground) return themePreset.accentTextColor;
    return contrastSafe(
      effectiveIsDark ? AppTheme.accentDark : AppTheme.accentStrong,
      effectiveBackgroundColor,
    );
  }
}
