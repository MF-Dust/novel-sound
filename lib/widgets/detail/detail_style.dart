import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';

/// The one accent fill the detail page uses for primary actions:
/// high-contrast Apple Books black CTA in light mode, white CTA in dark mode,
/// and solid black in e-ink.
Color detailAccentFill(AppleBooksPalette palette) => palette.ctaFill;

/// Text/icon colour that sits on [detailAccentFill].
Color detailOnAccent(AppleBooksPalette palette) => palette.ctaOnFill;

/// Mockup star gold (`--m-star`), which e-ink replaces with ink.
Color detailStarColor(AppleBooksPalette palette) =>
    false ? palette.ink : const Color(0xFFF2A93B);

/// Tabular figures for the score, ID and progress (`font-variant-numeric`).
/// No font family is set: the detail page keeps the app's own font.
const List<FontFeature> detailNumericFeatures = [FontFeature.tabularFigures()];

/// Rank pill fill (`--m-cur`): neutral soft surface, black/white on e-ink.
Color detailRankFill(AppleBooksPalette palette) {
  if (false) return palette.surface;
  return palette.secondarySurface;
}

/// Progress track fill (`--m-soft`).
Color detailProgressTrack(AppleBooksPalette palette) => palette.secondarySurface;

/// Progress bar fill: contrast-fitted Apple Books cyan, solid black on e-ink.
Color detailProgressFill(AppleBooksPalette palette) => palette.accentGraphic;

/// Primary action: high-contrast Apple Books pill CTA.
ButtonStyle detailPrimaryButtonStyle(
  AppleBooksPalette palette, {
  Size minimumSize = const Size(110, 50),
}) => FilledButton.styleFrom(
  backgroundColor: detailAccentFill(palette),
  foregroundColor: detailOnAccent(palette),
  disabledBackgroundColor: palette.secondarySurface,
  disabledForegroundColor: palette.secondaryInk,
  elevation: 0,
  minimumSize: minimumSize,
  visualDensity: VisualDensity.standard,
  shape: const StadiumBorder(),
);

/// Secondary action: outlined pill, 1dp on e-ink.
ButtonStyle detailOutlineButtonStyle(
  AppleBooksPalette palette, {
  Size minimumSize = const Size(110, 50),
}) => OutlinedButton.styleFrom(
  backgroundColor: false ? palette.surface : palette.secondarySurface,
  foregroundColor: palette.ink,
  disabledForegroundColor: palette.secondaryInk,
  elevation: 0,
  side: BorderSide(color: palette.ctaFill, width: false ? 1 : 2),
  minimumSize: minimumSize,
  visualDensity: VisualDensity.standard,
  shape: const StadiumBorder(),
);
