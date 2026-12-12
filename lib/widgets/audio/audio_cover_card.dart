import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/audio_page_theme.dart';
import '../../services/poster_cache.dart';
import '../apple_books/apple_books_design.dart';

/// Apple Books audiobook cover frame: native G2 `ClipRSuperellipse` (`radius: 14`),
/// generous two-layer physical book shadow, `0.5dp` hairline (`1px` black on e-ink),
/// and refined left-edge spine crease.
class AudioCoverImage extends StatelessWidget {
  final String url;
  final double radius;
  final bool elevated;
  final bool showSpineCrease;
  final BoxFit fit;

  const AudioCoverImage({
    super.key,
    required this.url,
    this.radius = 14.0,
    this.elevated = true,
    this.showSpineCrease = true,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;

    final placeholder = ColoredBox(
      color: eink ? Colors.white : theme.card,
      child: Center(
        child: Icon(
          LucideIcons.book_open,
          color: eink ? Colors.black : theme.muted,
          size: 30,
        ),
      ),
    );

    final Widget artwork = url.isEmpty
        ? placeholder
        : ColoredBox(
            color: eink ? Colors.white : theme.card,
            child: CachedNetworkImage(
              cacheManager: PosterCache.instance,
              imageUrl: url,
              fit: fit,
              memCacheWidth: 640,
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              placeholder: (context, _) =>
                  ColoredBox(color: eink ? Colors.white : theme.card),
              errorWidget: (context, _, _) => placeholder,
            ),
          );

    final inner = Stack(
      fit: StackFit.passthrough,
      children: [
        artwork,
        if (!eink && showSpineCrease)
          const Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 4,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0x38000000),
                      Color(0x4DFFFFFF),
                      Color(0x18000000),
                      Color(0x00000000),
                    ],
                    stops: [0.0, 0.35, 0.7, 1.0],
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    final borderSide = eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);

    final framed = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(radius, side: borderSide),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: inner,
      ),
    );

    if (eink || !elevated) return framed;

    final shadows = palette.dark
        ? const [
            BoxShadow(
              color: Color(0x52000000),
              offset: Offset(0, 4),
              blurRadius: 10,
            ),
            BoxShadow(
              color: Color(0x66000000),
              offset: Offset(0, 14),
              blurRadius: 28,
              spreadRadius: -4,
            ),
          ]
        : const [
            BoxShadow(
              color: Color(0x1F000000),
              offset: Offset(0, 3),
              blurRadius: 8,
            ),
            BoxShadow(
              color: Color(0x2E000000),
              offset: Offset(0, 14),
              blurRadius: 28,
              spreadRadius: -4,
            ),
          ];

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(radius),
        shadows: shadows,
      ),
      child: framed,
    );
  }
}
