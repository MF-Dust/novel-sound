// Source pairs from dev/apple_books_design_spec.md §4.1. Interpolate by
// position, not size: the original line heights deliberately aren't monotone.
abstract final class AppleBooksZhFontCurves {
  static const _sans = <(double, double)>[
    (0.96, 1.65),
    (1.05, 1.61),
    (1.20, 1.64),
    (1.37, 1.68),
    (1.53, 1.72),
    (1.65, 1.78),
    (1.75, 1.66),
    (1.95, 1.69),
    (2.05, 1.67),
    (2.31, 1.67),
    (2.55, 1.58),
    (2.96, 1.61),
    (3.55, 1.61),
    (5.20, 1.51),
    (6.20, 1.42),
  ];
  static const _kai = <(double, double)>[
    (1.18, 1.39),
    (1.25, 1.47),
    (1.35, 1.43),
    (1.45, 1.39),
    (1.55, 1.36),
    (1.65, 1.34),
    (1.80, 1.31),
    (1.96, 1.34),
    (2.15, 1.35),
    (2.47, 1.35),
    (2.65, 1.30),
    (2.80, 1.42),
    (3.06, 1.44),
    (3.55, 1.52),
    (5.21, 1.58),
    (6.20, 1.73),
  ];
  static const _round = <(double, double)>[
    (0.96, 1.58),
    (1.05, 1.61),
    (1.20, 1.64),
    (1.37, 1.68),
    (1.53, 1.72),
    (1.75, 1.66),
    (1.95, 1.69),
    (2.05, 1.67),
    (2.31, 1.67),
    (2.55, 1.58),
    (2.96, 1.61),
    (3.55, 1.61),
    (5.20, 1.51),
    (6.20, 1.42),
  ];
  static final sans = _fit(_sans);
  static final song = _fit([(0.96, 1.67), ..._sans.skip(1)]);
  static final kai = _fit(_kai);
  static final round = _fit(_round);
  static List<(double, double)> forFont(String family) {
    final lower = family.toLowerCase();
    if (lower.contains('楷') || lower.contains('kaiti')) return kai;
    if (lower.contains('圆') || lower.contains('yuanti')) return round;
    if (lower.contains('宋') ||
        lower.contains('songti') ||
        lower.contains('serif')) {
      return song;
    }
    return sans;
  }

  static List<(double, double)> _fit(List<(double, double)> raw) {
    final points = List.generate(15, (i) {
      final x = i * (raw.length - 1) / 14;
      final a = raw[x.floor()], b = raw[x.ceil()];
      final t = x - x.floor();
      return (a.$1 + (b.$1 - a.$1) * t, a.$2 + (b.$2 - a.$2) * t);
    });
    var last = 12.0;
    return List.unmodifiable(
      List.generate(15, (i) {
        final first = i < 7 ? 0 : 7, end = first + 7;
        final ratio =
            (points[i].$1 - points[first].$1) /
            (points[end].$1 - points[first].$1);
        final size = first == 0 ? 13 + 11 * ratio : 24 + 20 * ratio;
        last = size.roundToDouble().clamp(
          last + 1,
          (end == 7 ? 24.0 : 44.0) - (end - i),
        );
        return (last, points[i].$2);
      }),
    );
  }
}
