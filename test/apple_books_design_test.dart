import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/home/home_design.dart';
import 'package:fqapp/widgets/wenku/book_collection_layout.dart';
import 'package:material_ui/material_ui.dart';

void _resetGlobals() {
  einkModeNotifier.value = false;
  oledModeNotifier.value = false;
  themeModeNotifier.value = ThemeMode.light;
}

void main() {
  setUp(_resetGlobals);
  tearDown(_resetGlobals);

  group('AppleBooksPalette colours', () {
    test('brandKey and brandCharcoal flip between light and dark', () {
      const light = AppleBooksPalette(false);
      const dark = AppleBooksPalette(true);
      expect(light.brandKey, const Color(0xFF000000));
      expect(dark.brandKey, const Color(0xFFFFFFFF));
      expect(light.brandCharcoal, const Color(0xFF262626));
      expect(dark.brandCharcoal, const Color(0xFFFFFFFF));
    });

    test('booksCyan is the light/dark accent and black on e-ink', () {
      expect(const AppleBooksPalette(false).booksCyan, const Color(0xFF009DDC));
      expect(const AppleBooksPalette(true).booksCyan, const Color(0xFF2E7CB8));
      expect(
        const AppleBooksPalette(false, eink: true).booksCyan,
        Colors.black,
      );
      expect(const AppleBooksPalette(true, eink: true).booksCyan, Colors.black);
    });

    test('semantic colours match spec 1.2 for light and dark', () {
      const light = AppleBooksPalette(false);
      const dark = AppleBooksPalette(true);
      expect(light.booksRed, const Color(0xFFC83C3C));
      expect(dark.booksRed, const Color(0xFF943434));
      expect(light.booksOrange, const Color(0xFFFF9500));
      expect(dark.booksOrange, const Color(0xFFB35D12));
      expect(light.booksGreen, const Color(0xFF369462));
      expect(dark.booksGreen, const Color(0xFF286346));
      expect(light.booksBlue, const Color(0xFF07478E));
      expect(dark.booksBlue, const Color(0xFF1D4675));
      expect(light.booksPurple, const Color(0xFF545494));
      expect(dark.booksPurple, const Color(0xFF3F3F6E));
      expect(light.booksMagenta, const Color(0xFFEF274C));
      expect(dark.booksMagenta, const Color(0xFFC93C4D));
    });

    test('all six semantic colours collapse to black on e-ink', () {
      for (final dark in [false, true]) {
        final palette = AppleBooksPalette(dark, eink: true);
        for (final color in [
          palette.booksRed,
          palette.booksOrange,
          palette.booksGreen,
          palette.booksBlue,
          palette.booksPurple,
          palette.booksMagenta,
        ]) {
          expect(color, Colors.black, reason: 'dark=$dark');
        }
      }
    });

    test('ctaFill / ctaOnFill pairs', () {
      // Light: black fill with white label. Dark: white fill with black label.
      const light = AppleBooksPalette(false);
      const dark = AppleBooksPalette(true);
      expect(light.ctaFill, const Color(0xFF000000));
      expect(light.ctaOnFill, const Color(0xFFFFFFFF));
      expect(dark.ctaFill, const Color(0xFFFFFFFF));
      expect(dark.ctaOnFill, const Color(0xFF000000));
      // E-ink is always black on white.
      const eink = AppleBooksPalette(true, eink: true);
      expect(eink.ctaFill, Colors.black);
      expect(eink.ctaOnFill, Colors.white);
    });

    test('OLED canvas is pure black in dark mode', () {
      expect(
        const AppleBooksPalette(true, oled: true).canvas,
        const Color(0xFF000000),
      );
      expect(const AppleBooksPalette(true).canvas, const Color(0xFF000000));
      expect(const AppleBooksPalette(false).canvas, const Color(0xFFFFFFFF));
    });
  });

  group('accent contrast', () {
    test('contrastRatio matches the WCAG definition', () {
      expect(contrastRatio(Colors.white, Colors.black), closeTo(21, 0.01));
      expect(contrastRatio(Colors.white, Colors.white), closeTo(1, 0.001));
      // The raw cyan is the reason this helper exists.
      expect(
        contrastRatio(const Color(0xFF009DDC), Colors.white),
        closeTo(3.06, 0.02),
      );
    });

    test('contrastSafe leaves a passing colour alone', () {
      const ink = Color(0xFF1C1C1E);
      expect(contrastSafe(ink, Colors.white), ink);
      expect(contrastSafe(Colors.white, Colors.black), Colors.white);
    });

    test('contrastSafe walks the colour until it clears the floor', () {
      const cyan = Color(0xFF009DDC);
      for (final background in const [
        Color(0xFFFFFFFF),
        Color(0xFFF2F2F7),
        Color(0xFFF7F1E4),
        Color(0xFFEFE9DC),
        Color(0xFF000000),
        Color(0xFF1C1C1E),
      ]) {
        for (final ratio in const [3.0, 4.5]) {
          final fitted = contrastSafe(cyan, background, minRatio: ratio);
          expect(
            contrastRatio(fitted, background),
            greaterThanOrEqualTo(ratio - 0.01),
            reason: 'cyan on $background at $ratio',
          );
        }
      }
    });

    test('accentText clears 4.5:1 on every palette surface', () {
      for (final dark in [false, true]) {
        for (final oled in [false, true]) {
          final palette = AppleBooksPalette(dark, oled: oled);
          for (final surface in [
            palette.canvas,
            palette.groupedCanvas,
            palette.surface,
            palette.secondarySurface,
          ]) {
            expect(
              contrastRatio(palette.accentText, surface),
              greaterThanOrEqualTo(4.49),
              reason: 'dark=$dark oled=$oled on $surface',
            );
          }
        }
      }
    });

    test('accentGraphic clears 3:1 and stops short of text contrast', () {
      const palette = AppleBooksPalette(false);
      expect(
        contrastRatio(palette.accentGraphic, palette.groupedCanvas),
        greaterThanOrEqualTo(2.99),
      );
      // Still recognisably the Apple cyan, not a near-black ink.
      expect(palette.accentGraphic, isNot(Colors.black));
    });

    test('filled accent pills keep their label readable', () {
      // 排行榜前三名是「青底 + 白字」的 26sp 药丸：26pt 粗体只要 3:1，
      // 但底色必须取自拟合过的 accentGraphic，而不是原始青蓝。
      const light = AppleBooksPalette(false);
      expect(
        contrastRatio(Colors.white, light.accentGraphic),
        greaterThanOrEqualTo(3),
      );
      const dark = AppleBooksPalette(true);
      expect(
        contrastRatio(const Color(0xFF1C1C1E), dark.accentGraphic),
        greaterThanOrEqualTo(3),
      );
    });

    test('e-ink keeps black accents and skips the fitting', () {
      const eink = AppleBooksPalette(false, eink: true);
      expect(eink.accentText, Colors.black);
      expect(eink.accentGraphic, Colors.black);
    });
  });

  group('aspect ratios', () {
    test('book covers are 1 / 1.56 and audiobooks are square', () {
      expect(kAppleBooksBookAspectRatio, 1 / 1.56);
      expect(kAppleBooksAudiobookAspectRatio, 1.0);
      expect(BookCollectionLayout.gridCoverAspectRatio, 1 / 1.56);
    });
  });

  group('BookCollectionLayout grid', () {
    test('gridColumnsFor breakpoints', () {
      expect(BookCollectionLayout.gridColumnsFor(320), 2);
      expect(BookCollectionLayout.gridColumnsFor(499), 2);
      expect(BookCollectionLayout.gridColumnsFor(500), 3);
      expect(BookCollectionLayout.gridColumnsFor(699), 3);
      expect(BookCollectionLayout.gridColumnsFor(700), 4);
      expect(BookCollectionLayout.gridColumnsFor(999), 4);
      expect(BookCollectionLayout.gridColumnsFor(1000), 5);
      expect(BookCollectionLayout.gridColumnsFor(1199), 5);
      expect(BookCollectionLayout.gridColumnsFor(1200), 6);
      expect(BookCollectionLayout.gridColumnsFor(1600), 6);
    });

    test('gridGapFor is 16 below 500 and 24 from 500', () {
      expect(BookCollectionLayout.gridGapFor(499), 16);
      expect(BookCollectionLayout.gridGapFor(500), 24);
    });
  });

  group('AppleBooksTypography', () {
    test('nav bar title', () {
      const style = AppleBooksTypography.navBarTitle;
      expect(style.fontSize, 18);
      expect(style.fontWeight, FontWeight.w700);
      expect(style.fontFamily, 'Home Serif');
    });

    test('section header', () {
      const style = AppleBooksTypography.sectionHeader;
      expect(style.fontSize, 22);
      expect(style.fontWeight, FontWeight.w700);
      expect(style.fontFamily, 'Home Serif');
    });

    test('small section header', () {
      const style = AppleBooksTypography.smallSectionHeader;
      expect(style.fontSize, 17);
      expect(style.fontWeight, FontWeight.w600);
    });

    test('chart number uses tabular figures', () {
      const style = AppleBooksTypography.chartNumber;
      expect(style.fontSize, 26);
      expect(style.fontWeight, FontWeight.w600);
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
    });

    test('goal hero number is 56 narrow and 72 wide', () {
      expect(AppleBooksTypography.goalHeroNumber(narrow: true).fontSize, 56);
      expect(AppleBooksTypography.goalHeroNumber(narrow: false).fontSize, 72);
    });

    testWidgets('largeTitle is 34 on mobile and 32 on desktop platforms', (
      tester,
    ) async {
      late BuildContext context;

      Future<double?> sizeFor(TargetPlatform platform) async {
        await tester.pumpWidget(
          Theme(
            data: ThemeData(platform: platform),
            child: Builder(
              builder: (ctx) {
                context = ctx;
                return const SizedBox();
              },
            ),
          ),
        );
        return AppleBooksTypography.largeTitle(context).fontSize;
      }

      expect(await sizeFor(TargetPlatform.iOS), 34);
      expect(await sizeFor(TargetPlatform.android), 34);
      expect(await sizeFor(TargetPlatform.macOS), 32);
      expect(await sizeFor(TargetPlatform.linux), 32);
      expect(await sizeFor(TargetPlatform.windows), 32);
    });
  });

  group('AppleBooksMotion', () {
    test('pressed scales', () {
      expect(AppleBooksMotion.coverPressedScale, 0.95);
      expect(AppleBooksMotion.buttonPressedScale, 0.98);
    });

    test('default spring', () {
      expect(AppleBooksMotion.defaultSpring.stiffness, 300);
      expect(AppleBooksMotion.defaultSpring.damping, 30);
    });

    test('HomePressable defaults to the button pressed scale', () {
      final pressable = HomePressable(onTap: () {}, child: const SizedBox());
      expect(pressable.pressedScale, 0.98);
      expect(pressable.pressedScale, AppleBooksMotion.buttonPressedScale);
    });
  });
}
