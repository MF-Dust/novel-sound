import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../apple_books/apple_books_design.dart';

/// Five stars filled to [stars] (halves supported), used by review tiles.
///
/// Lucide strokes, not the Material star font, so every icon on the detail
/// page shares one family; e-ink keeps the same shapes with palette tokens.
class DetailStarRow extends StatelessWidget {
  final double stars;
  final double size;

  const DetailStarRow({super.key, required this.stars, this.size = 11});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final filled = false ? palette.ink : AppleBooksPalette.accentLight;
    final empty = false ? palette.surface : palette.separator;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 1; index <= 5; index++)
          Builder(
            builder: (context) {
              final full = stars >= index;
              final half = !full && stars >= index - 0.5;
              return Icon(
                half ? LucideIcons.star_half : LucideIcons.star,
                size: size,
                color: full || half ? filled : empty,
              );
            },
          ),
      ],
    );
  }
}
