import 'package:material_ui/material_ui.dart';

import '../home/home_design.dart';

/// The one accent fill the detail page uses for primary actions:
/// high-contrast Apple Books black CTA in light mode, white CTA in dark mode,
/// and solid black in e-ink.
Color detailAccentFill(HomePalette palette) => palette.ctaFill;

/// Text/icon colour that sits on [detailAccentFill].
Color detailOnAccent(HomePalette palette) => palette.ctaOnFill;

/// Mockup star gold (`--m-star`), which e-ink replaces with ink.
Color detailStarColor(HomePalette palette) =>
    palette.eink ? palette.ink : const Color(0xFFF2A93B);

/// Tabular figures for the score, ID and progress (`font-variant-numeric`).
/// No font family is set: the detail page keeps the app's own font.
const List<FontFeature> detailNumericFeatures = [FontFeature.tabularFigures()];

/// Rank pill fill (`--m-cur`): the current-chapter tint, black/white on e-ink.
Color detailRankFill(HomePalette palette) {
  if (palette.eink) return palette.surface;
  return palette.dark ? const Color(0xFF2C221C) : const Color(0xFFFFF1E8);
}

/// Progress track fill (`--m-soft`).
Color detailProgressTrack(HomePalette palette) => palette.soft;

/// Progress bar fill: brand accent, solid black on e-ink.
Color detailProgressFill(HomePalette palette) =>
    palette.eink ? palette.ink : HomePalette.accent;

/// Primary action: high-contrast Apple Books pill CTA.
ButtonStyle detailPrimaryButtonStyle(
  HomePalette palette, {
  Size minimumSize = const Size(110, 46),
}) => FilledButton.styleFrom(
  backgroundColor: detailAccentFill(palette),
  foregroundColor: detailOnAccent(palette),
  disabledBackgroundColor: palette.soft,
  disabledForegroundColor: palette.muted,
  elevation: 0,
  minimumSize: minimumSize,
  visualDensity: VisualDensity.standard,
  shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(999)),
);

/// Secondary action: soft pill on light/dark, 1px hairline outline on e-ink.
ButtonStyle detailOutlineButtonStyle(
  HomePalette palette, {
  Size minimumSize = const Size(110, 46),
}) => OutlinedButton.styleFrom(
  backgroundColor: palette.eink ? palette.surface : palette.soft,
  foregroundColor: palette.ink,
  disabledForegroundColor: palette.muted,
  elevation: 0,
  side: palette.eink ? BorderSide(color: palette.ink) : BorderSide.none,
  minimumSize: minimumSize,
  visualDensity: VisualDensity.standard,
  shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(999)),
);
