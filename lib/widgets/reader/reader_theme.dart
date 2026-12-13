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
  bool get isDark => index.isOdd;
  bool get isEink => this == ReaderThemePreset.eink;
  bool get isOled => isDark && oledActive();
  String get label => isEink ? '墨水屏' : style.label;

  // Modern variants are design estimates where noted in spec §2.2.
  Color get backgroundColor => isOled
      ? Colors.black
      : switch (this) {
          ReaderThemePreset.dark || ReaderThemePreset.boldDark => Colors.black,
          // 官方「安静」是柔和低眩光灰。原来的 #EBEBEB 与「专注」#FFFCF5、
          // 白纸只差 3% 亮度，并排读不出区别；压深一档才配得上「六套主题」。
          ReaderThemePreset.quiet => const Color(0xffe3e5e8),
          ReaderThemePreset.quietDark => const Color(0xff48484a),
          ReaderThemePreset.parchment => const Color(0xfff7f1e4),
          ReaderThemePreset.paperDark => const Color(0xff24211d),
          ReaderThemePreset.eyeCare => const Color(0xffefe9dc),
          ReaderThemePreset.calmDark => const Color(0xff2b2823),
          ReaderThemePreset.mistBlue => const Color(0xfffffcf5),
          ReaderThemePreset.focusDark => const Color(0xff18181a),
          _ => Colors.white,
        };
  Color get textColor => switch (this) {
    ReaderThemePreset.quietDark => const Color(0xc4ffffff),
    ReaderThemePreset.parchment => const Color(0xff4a3320),
    ReaderThemePreset.paperDark => const Color(0xffd9d2c5),
    _ => isDark ? Colors.white : Colors.black,
  };

  /// Accent for **graphics** (progress track, handles, dots, the goal ring).
  /// Fitted to 3:1 against the page: the raw cyan reaches 3.06:1 on white but
  /// only 2.53:1 on the calm paper and 2.04:1 on the gray night page.
  Color get accentColor => isEink
      ? Colors.black
      : contrastSafe(
          isDark ? AppTheme.accentDark : AppTheme.accent,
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
        isDark ? AppTheme.accentDark : AppTheme.accentStrong,
        backgroundColor,
      ),
      panelColor,
    );
  }

  Color get mutedTextColor {
    if (isEink) return Colors.black;
    // 纯黑底上 60% 的前景色只剩 #7E7E7E，12sp 提示字偏灰；OLED 用固定值。
    if (isOled) return const Color(0xFF9E9A94);
    return textColor.withValues(alpha: 0.6);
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
    accentColor.withValues(alpha: isDark ? 0.18 : 0.12),
    backgroundColor,
  );

  Color get panelColor {
    if (isEink) return Colors.white;
    // OLED：纯黑页面上的浮层必须比底色亮一档，否则面板边界消失。
    if (isOled) return const Color(0xFF121214);
    return Color.alphaBlend(
      isDark ? const Color(0x0DFFFFFF) : const Color(0x99FFFFFF),
      backgroundColor,
    );
  }

  Color get fieldColor {
    if (isEink) return Colors.white;
    if (isOled) return const Color(0xFF141417);
    return Color.alphaBlend(
      textColor.withValues(alpha: isDark ? 0.06 : 0.035),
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
            brightness: isDark ? Brightness.dark : Brightness.light,
          ).copyWith(
            primary: accentColor,
            onPrimary: isDark ? backgroundColor : Colors.white,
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

abstract final class AppleBooksHighlightColors {
  static const _matrix = <List<Color>>[
    [
      Color(0xFFFCDC3F),
      Color(0xFFF7D83E),
      Color(0xFFB39D4D),
      Color(0xFF82611A),
    ],
    [
      Color(0xFF99DC82),
      Color(0xFF95D67F),
      Color(0xFF7CB36A),
      Color(0xFF3D6621),
    ],
    [
      Color(0xFF95B9FF),
      Color(0xFF93B7FC),
      Color(0xFF7DD6FF),
      Color(0xFF335191),
    ],
    [
      Color(0xFFFF9BB4),
      Color(0xFFF796AF),
      Color(0xFFD17F94),
      Color(0xFF7A3D58),
    ],
    [
      Color(0xFFC5AFFB),
      Color(0xFFC0ABF5),
      Color(0xFFA08ECC),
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
        ? 3
        : customBackground != null
        ? (customBackground.computeLuminance() > 0.179 ? 0 : 3)
        : switch (preset) {
            ReaderThemePreset.parchment || ReaderThemePreset.eyeCare => 1,
            ReaderThemePreset.quietDark => 2,
            _ => preset.isDark ? 3 : 0,
          };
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
      : themePreset.isDark;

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
