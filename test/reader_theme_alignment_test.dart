import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/eink_reading.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _resetGlobals() {
  einkModeNotifier.value = false;
  oledModeNotifier.value = false;
  themeModeNotifier.value = ThemeMode.light;
}

void main() {
  setUp(() {
    _resetGlobals();
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(_resetGlobals);

  group('theme style and appearance labels', () {
    test('every style maps back to itself in both appearances', () {
      for (final style in ReaderThemeStyle.values) {
        expect(style.preset(false).style, style, reason: 'light $style');
        expect(style.preset(true).style, style, reason: 'dark $style');
      }
    });

    test('theme style labels', () {
      expect(ReaderThemeStyle.values.map((s) => s.label).toList(), [
        '原始',
        '安静',
        '纸张',
        '粗体',
        '平静',
        '专注',
      ]);
    });

    test('appearance mode labels', () {
      expect(ReaderAppearanceMode.values.map((m) => m.label).toList(), [
        '自动',
        '浅色',
        '深色',
      ]);
    });
  });

  group('six themes resolve to their spec §2.2 surfaces', () {
    test('light backgrounds', () {
      expect(
        ReaderThemeStyle.original.preset(false).backgroundColor,
        Colors.white,
      );
      // 比官方估算值 #EBEBEB 深一档：与白纸和「专注」并排要能分辨。
      expect(
        ReaderThemeStyle.quiet.preset(false).backgroundColor,
        const Color(0xFFE3E5E8),
      );
      expect(
        ReaderThemeStyle.paper.preset(false).backgroundColor,
        const Color(0xFFF7F1E4),
      );
      expect(
        ReaderThemeStyle.paper.preset(false).textColor,
        const Color(0xFF4A3320),
      );
      expect(ReaderThemeStyle.bold.preset(false).backgroundColor, Colors.white);
      expect(
        ReaderThemeStyle.calm.preset(false).backgroundColor,
        const Color(0xFFEFE9DC),
      );
      expect(
        ReaderThemeStyle.focus.preset(false).backgroundColor,
        const Color(0xFFFFFCF5),
      );
    });

    test('dark backgrounds', () {
      expect(
        ReaderThemeStyle.original.preset(true).backgroundColor,
        Colors.black,
      );
      expect(
        ReaderThemeStyle.quiet.preset(true).backgroundColor,
        const Color(0xFF48484A),
      );
      expect(
        ReaderThemeStyle.paper.preset(true).backgroundColor,
        const Color(0xFF24211D),
      );
      expect(
        ReaderThemeStyle.paper.preset(true).textColor,
        const Color(0xFFD9D2C5),
      );
      expect(ReaderThemeStyle.bold.preset(true).backgroundColor, Colors.black);
      expect(
        ReaderThemeStyle.calm.preset(true).backgroundColor,
        const Color(0xFF2B2823),
      );
      expect(
        ReaderThemeStyle.focus.preset(true).backgroundColor,
        const Color(0xFF18181A),
      );
    });

    test('e-ink keeps black on white regardless of style', () {
      expect(ReaderThemePreset.eink.backgroundColor, Colors.white);
      expect(ReaderThemePreset.eink.textColor, Colors.black);
      expect(ReaderThemePreset.eink.accentColor, Colors.black);
      expect(ReaderThemePreset.eink.style, ReaderThemeStyle.original);
    });
  });

  group('reader accent contrast', () {
    test('every preset draws a 3:1 accent on its page', () {
      for (final preset in ReaderThemePreset.values) {
        expect(
          contrastRatio(preset.accentColor, preset.backgroundColor),
          greaterThanOrEqualTo(2.99),
          reason: '$preset',
        );
      }
    });

    test('accent text clears 4.5:1 on the panel it lands on', () {
      for (final preset in ReaderThemePreset.values) {
        expect(
          contrastRatio(preset.accentTextColor, preset.panelColor),
          greaterThanOrEqualTo(4.49),
          reason: '$preset',
        );
      }
    });

    test('the raw cyan would have failed, so the fitting is load-bearing', () {
      expect(
        contrastRatio(
          const Color(0xFF009DDC),
          ReaderThemePreset.eyeCare.backgroundColor,
        ),
        lessThan(3),
      );
      expect(
        contrastRatio(
          const Color(0xFF009DDC),
          ReaderThemePreset.parchment.backgroundColor,
        ),
        lessThan(3),
      );
    });

    test('quiet sits far enough from white and from focus', () {
      final quiet = ReaderThemePreset.quiet.backgroundColor.computeLuminance();
      final paper = ReaderThemePreset.light.backgroundColor.computeLuminance();
      final focus = ReaderThemePreset.mistBlue.backgroundColor
          .computeLuminance();
      expect(paper - quiet, greaterThan(0.04));
      expect(paper - focus, greaterThan(0.001));
      expect((quiet - focus).abs(), greaterThan(0.04));
    });
  });

  group('AEAnnotationThemeLegacy highlight matrix', () {
    // Rows: yellow / green / blue / pink / purple. Columns: white, sepia,
    // gray, night — spec §3.
    const matrix = <ReaderHighlightStyle, List<int>>{
      ReaderHighlightStyle.yellow: [
        0xFFFCDC3F,
        0xFFF7D83E,
        0xFFB39D4D,
        0xFF82611A,
      ],
      ReaderHighlightStyle.green: [
        0xFF99DC82,
        0xFF95D67F,
        0xFF7CB36A,
        0xFF3D6621,
      ],
      ReaderHighlightStyle.blue: [
        0xFF95B9FF,
        0xFF93B7FC,
        0xFF7DD6FF,
        0xFF335191,
      ],
      ReaderHighlightStyle.pink: [
        0xFFFF9BB4,
        0xFFF796AF,
        0xFFD17F94,
        0xFF7A3D58,
      ],
      ReaderHighlightStyle.purple: [
        0xFFC5AFFB,
        0xFFC0ABF5,
        0xFFA08ECC,
        0xFF5E4582,
      ],
    };
    const columns = [
      ReaderThemePreset.light,
      ReaderThemePreset.parchment,
      ReaderThemePreset.quietDark,
      ReaderThemePreset.dark,
    ];

    test('white, sepia, gray and night columns', () {
      for (final entry in matrix.entries) {
        for (var column = 0; column < columns.length; column++) {
          expect(
            AppleBooksHighlightColors.resolve(entry.key, columns[column]),
            Color(entry.value[column]),
            reason: '${entry.key} column $column',
          );
        }
      }
    });

    test('underline is red and e-ink collapses to black', () {
      for (final preset in columns) {
        expect(
          AppleBooksHighlightColors.resolve(
            ReaderHighlightStyle.underline,
            preset,
          ),
          const Color(0xFFFF0000),
        );
      }
      expect(
        AppleBooksHighlightColors.resolve(
          ReaderHighlightStyle.yellow,
          ReaderThemePreset.eink,
        ),
        Colors.black,
      );
    });

    test('a custom background picks the column by luminance', () {
      const dark = Color(0xFF101010);
      const light = Color(0xFFFAFAFA);
      expect(
        AppleBooksHighlightColors.resolve(
          ReaderHighlightStyle.yellow,
          ReaderThemePreset.light,
          customBackground: dark,
        ),
        const Color(0xFF82611A),
      );
      expect(
        AppleBooksHighlightColors.resolve(
          ReaderHighlightStyle.yellow,
          ReaderThemePreset.dark,
          customBackground: light,
        ),
        const Color(0xFFFCDC3F),
      );
    });
  });

  group('legacy reader_theme_preset migration', () {
    Future<ReaderPreferences> loadLegacy(Object? raw) async {
      SharedPreferences.setMockInitialValues(
        raw == null ? {} : {'reader_theme_preset': raw},
      );
      return ReaderPreferences.load();
    }

    test('eyeCare maps to calm and light', () async {
      final prefs = await loadLegacy('eyeCare');
      expect(prefs.themeStyle, ReaderThemeStyle.calm);
      expect(prefs.appearanceMode, ReaderAppearanceMode.light);
    });

    test('parchment maps to paper and light', () async {
      final prefs = await loadLegacy('parchment');
      expect(prefs.themeStyle, ReaderThemeStyle.paper);
      expect(prefs.appearanceMode, ReaderAppearanceMode.light);
    });

    test('mistBlue maps to focus and light', () async {
      final prefs = await loadLegacy('mistBlue');
      expect(prefs.themeStyle, ReaderThemeStyle.focus);
      expect(prefs.appearanceMode, ReaderAppearanceMode.light);
    });

    test('dark maps to original and dark', () async {
      final prefs = await loadLegacy('dark');
      expect(prefs.themeStyle, ReaderThemeStyle.original);
      expect(prefs.appearanceMode, ReaderAppearanceMode.dark);
    });

    test('light maps to original and light', () async {
      final prefs = await loadLegacy('light');
      expect(prefs.themeStyle, ReaderThemeStyle.original);
      expect(prefs.appearanceMode, ReaderAppearanceMode.light);
    });

    test('missing key maps to original and auto', () async {
      final prefs = await loadLegacy(null);
      expect(prefs.themeStyle, ReaderThemeStyle.original);
      expect(prefs.appearanceMode, ReaderAppearanceMode.auto);
    });
  });

  group('customBackgroundColor persistence', () {
    test('survives a save then load round trip', () async {
      const color = 0xFFF7F1E4;
      await const ReaderPreferences(customBackgroundColor: color).save();
      final loaded = await ReaderPreferences.load();
      expect(loaded.customBackgroundColor, color);
    });

    test('alpha is normalised to opaque on save', () async {
      await const ReaderPreferences(customBackgroundColor: 0x00112233).save();
      final loaded = await ReaderPreferences.load();
      expect(loaded.customBackgroundColor, 0xFF112233);
    });
  });

  group('selectTheme', () {
    test('bold from defaults sets fontWeight 600', () {
      final next = const ReaderPreferences().selectTheme(ReaderThemeStyle.bold);
      expect(next.themeStyle, ReaderThemeStyle.bold);
      expect(next.fontWeight, 600);
    });

    test(
      'a user-customised fontWeight is preserved when switching to bold',
      () {
        final next = const ReaderPreferences(
          fontWeight: 500,
        ).selectTheme(ReaderThemeStyle.bold);
        expect(next.themeStyle, ReaderThemeStyle.bold);
        expect(next.fontWeight, 500);
      },
    );

    test('calm raises horizontalPadding to 24 only from the default 20', () {
      final fromDefault = const ReaderPreferences().selectTheme(
        ReaderThemeStyle.calm,
      );
      expect(fromDefault.horizontalPadding, 24);

      final customised = const ReaderPreferences(
        horizontalPadding: 30,
      ).selectTheme(ReaderThemeStyle.calm);
      expect(customised.horizontalPadding, 30);
    });

    test('selecting the same theme returns an identical object', () {
      const prefs = ReaderPreferences(themeStyle: ReaderThemeStyle.paper);
      expect(
        identical(prefs.selectTheme(ReaderThemeStyle.paper), prefs),
        isTrue,
      );
    });

    test('selecting any theme clears customBackgroundColor', () {
      const custom = ReaderPreferences(
        themeStyle: ReaderThemeStyle.paper,
        customBackgroundColor: 0xFF112233,
      );
      final same = custom.selectTheme(ReaderThemeStyle.paper);
      expect(same.customBackgroundColor, isNull);
      expect(same.themeStyle, ReaderThemeStyle.paper);

      final other = custom.selectTheme(ReaderThemeStyle.calm);
      expect(other.customBackgroundColor, isNull);
      expect(other.themeStyle, ReaderThemeStyle.calm);
    });
  });

  group('customBackgroundColor chrome contrast', () {
    test('effectiveIsDark and chrome colours adapt to dark and light custom bg', () {
      const darkCustom = ReaderPreferences(
        themeStyle: ReaderThemeStyle.original,
        appearanceMode: ReaderAppearanceMode.light,
        customBackgroundColor: 0xFF111111,
      );
      expect(darkCustom.effectiveIsDark, isTrue);
      expect(darkCustom.effectiveTextColor, Colors.white);
      expect(
        contrastRatio(
          darkCustom.effectiveMutedTextColor,
          darkCustom.effectiveBackgroundColor,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrastRatio(
          darkCustom.effectiveAccentTextColor,
          darkCustom.effectiveBackgroundColor,
        ),
        greaterThanOrEqualTo(4.5),
      );

      const lightCustom = ReaderPreferences(
        themeStyle: ReaderThemeStyle.original,
        appearanceMode: ReaderAppearanceMode.dark,
        customBackgroundColor: 0xFFF3E4C2,
      );
      expect(lightCustom.effectiveIsDark, isFalse);
      expect(lightCustom.effectiveTextColor, Colors.black);
    });

    test('narrationHighlightPresets contains no retired orange', () {
      expect(
        ReaderPreferences.narrationHighlightPresets,
        isNot(contains(0x47FA6725)),
      );
    });
  });

  group('ReaderHighlightStyle.parse', () {
    test('each name round-trips', () {
      for (final style in ReaderHighlightStyle.values) {
        expect(ReaderHighlightStyle.parse(style.name), style);
      }
    });

    test('null and unknown names fall back to underline', () {
      expect(ReaderHighlightStyle.parse(null), ReaderHighlightStyle.underline);
      expect(
        ReaderHighlightStyle.parse('bogus'),
        ReaderHighlightStyle.underline,
      );
    });
  });

  group('font curves', () {
    final curves = {
      'sans': AppleBooksZhFontCurves.sans,
      'song': AppleBooksZhFontCurves.song,
      'kai': AppleBooksZhFontCurves.kai,
      'round': AppleBooksZhFontCurves.round,
    };

    for (final entry in curves.entries) {
      test('${entry.key} has 15 strictly increasing sizes from 13 to 44', () {
        final sizes = entry.value.map((p) => p.$1).toList();
        expect(sizes, hasLength(15));
        expect(sizes.first, 13);
        expect(sizes.last, 44);
        for (var i = 1; i < sizes.length; i++) {
          expect(sizes[i], greaterThan(sizes[i - 1]), reason: 'index $i');
        }
      });
    }

    test('snapFontSize returns a member of fontSizes', () {
      for (final size in [0.0, 13.0, 17.3, 24.0, 30.6, 44.0, 99.0]) {
        final snapped = ReaderPreferences.snapFontSize(size);
        expect(ReaderPreferences.fontSizes, contains(snapped), reason: '$size');
      }
    });

    test('forFont picks the matching curve', () {
      expect(
        AppleBooksZhFontCurves.forFont('Kaiti SC'),
        AppleBooksZhFontCurves.kai,
      );
      expect(
        AppleBooksZhFontCurves.forFont('Home Serif'),
        AppleBooksZhFontCurves.song,
      );
      expect(AppleBooksZhFontCurves.forFont(''), AppleBooksZhFontCurves.sans);
    });
  });

  group('e-ink page turn', () {
    test('e-ink degrades every page turn style to none', () {
      for (final style in ReaderPageTurnStyle.values) {
        expect(
          einkEffectiveTurnStyle(
            eink: true,
            instantSwipeTurn: false,
            pageTurnStyle: style,
          ),
          ReaderPageTurnStyle.none,
          reason: '$style',
        );
      }
    });

    test('non e-ink keeps fastFade and other styles unchanged', () {
      expect(
        einkEffectiveTurnStyle(
          eink: false,
          instantSwipeTurn: false,
          pageTurnStyle: ReaderPageTurnStyle.fastFade,
        ),
        ReaderPageTurnStyle.fastFade,
      );
      for (final style in ReaderPageTurnStyle.values) {
        expect(
          einkEffectiveTurnStyle(
            eink: false,
            instantSwipeTurn: false,
            pageTurnStyle: style,
          ),
          style,
        );
      }
    });
  });
}
