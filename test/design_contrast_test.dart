import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:material_ui/material_ui.dart';

Color _effective(Color fg, Color bg) =>
    fg.a < 1 ? Color.alphaBlend(fg, bg) : fg;

void main() {
  group('WCAG AA contrast guard (>= 4.5:1)', () {
    test('AppleBooksPalette text tokens pass on canvas, surface, grouped', () {
      for (final dark in [false, true]) {
        final palette = AppleBooksPalette(dark);
        for (final surface in [
          palette.canvas,
          palette.groupedCanvas,
          palette.sidebar,
          palette.surface,
          palette.secondarySurface,
        ]) {
          expect(
            contrastRatio(_effective(palette.ink, surface), surface),
            greaterThanOrEqualTo(4.5),
            reason: 'ink dark=$dark on $surface',
          );
          expect(
            contrastRatio(_effective(palette.secondaryInk, surface), surface),
            greaterThanOrEqualTo(4.5),
            reason: 'secondaryInk dark=$dark on $surface',
          );
          expect(
            contrastRatio(_effective(palette.tertiaryInk, surface), surface),
            greaterThanOrEqualTo(4.5),
            reason: 'tertiaryInk dark=$dark on $surface',
          );
          expect(
            contrastRatio(_effective(palette.accentText, surface), surface),
            greaterThanOrEqualTo(4.5),
            reason: 'accentText dark=$dark on $surface',
          );
        }
        expect(
          contrastRatio(
            _effective(palette.searchFieldPlaceholder, palette.searchField),
            palette.searchField,
          ),
          greaterThanOrEqualTo(4.5),
          reason: 'searchFieldPlaceholder dark=$dark',
        );
      }
    });

    test('AppTheme ColorScheme error/secondary pairs clear 4.5:1', () {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        final scheme = AppTheme.createTheme(brightness).colorScheme;
        expect(
          contrastRatio(scheme.onError, scheme.error),
          greaterThanOrEqualTo(4.5),
          reason: 'onError on error ($brightness)',
        );
        expect(
          contrastRatio(scheme.onSecondary, scheme.secondary),
          greaterThanOrEqualTo(4.5),
          reason: 'onSecondary on secondary ($brightness)',
        );
        expect(
          contrastRatio(scheme.onSurfaceVariant, scheme.surfaceContainerHigh),
          greaterThanOrEqualTo(4.5),
          reason: 'onSurfaceVariant on surfaceContainerHigh ($brightness)',
        );
      }
    });

    test('ReaderThemePreset text and mutedText clear 4.5:1 on background', () {
      for (final preset in ReaderThemePreset.values) {
        final bg = preset.backgroundColor;
        expect(
          contrastRatio(_effective(preset.textColor, bg), bg),
          greaterThanOrEqualTo(4.5),
          reason: '$preset textColor',
        );
        expect(
          contrastRatio(_effective(preset.mutedTextColor, bg), bg),
          greaterThanOrEqualTo(4.5),
          reason: '$preset mutedTextColor',
        );
      }
    });
  });
}
