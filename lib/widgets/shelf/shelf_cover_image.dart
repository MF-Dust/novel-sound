import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../models/media_item.dart';
import '../../services/app_theme.dart';
import '../../services/poster_cache.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_archive.dart' show einkCoverFilter, homeSerifStyle;
import '../wenku/wenku_theme.dart' show WenkuTheme;

/// The cover pipeline shared by the archive carousel and the shelf tiles.
/// It keeps fqapp's single poster cache, file/svg local covers and the e-ink
/// grayscale treatment.
///
/// Upstream `NovelCover` loads through `LegacyCover`/`LocalBookMedia`
/// (`W/lib/app_ui.dart:1531-1748`). Those are a second cache; fqapp maps the
/// remote path to `PosterCache` and the local path to direct file reads.

bool isRemoteCover(String value) {
  final lower = value.toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/// Decoded pixel width for a logical [width], matching the upstream cap.
int shelfCoverDecodeWidth(double width, double devicePixelRatio) {
  final raw = (width * devicePixelRatio).ceil().clamp(1, 1536);
  return (((raw + 63) ~/ 64) * 64).clamp(64, 1536);
}

/// The [ImageProvider] used for remote and raster file covers.
///
/// SVG covers cannot be decoded by `Image`; [ShelfCoverImage] renders those
/// with `SvgPicture.file`.
///
/// Throws [ArgumentError] when [url] is empty or names an `.svg`: callers that
/// handle arbitrary covers must use [ShelfCoverImage] (which branches first),
/// or check [isRemoteCover]/the extension themselves. Never call this for a
/// blank placeholder.
ImageProvider<Object> shelfCoverImageProvider(
  String url,
  double width,
  double devicePixelRatio,
) {
  final value = url.trim();
  final decodeWidth = shelfCoverDecodeWidth(width, devicePixelRatio);
  if (isRemoteCover(value)) {
    // 与 [ShelfCoverImage] 的 CachedNetworkImage(memCacheWidth) 保持同一个
    // provider 形状：磁盘缓存键只看 URL，内存缓存键才会带上解码宽度。
    // 直接用 `maxWidth:` 会改掉磁盘键，预热写进去的文件显示时再下一遍。
    return ResizeImage.resizeIfNeeded(
      decodeWidth,
      null,
      CachedNetworkImageProvider(value, cacheManager: PosterCache.instance),
    );
  }
  if (value.isEmpty || _isSvgPath(value)) {
    throw ArgumentError.value(
      url,
      'url',
      'No image provider for an empty or SVG cover',
    );
  }
  return ResizeImage.resizeIfNeeded(decodeWidth, null, FileImage(File(value)));
}

/// Warms the poster for [url] at the same resolution the face will use.
/// Local covers and SVGs are skipped: there is no cache entry to warm.
Future<void> precacheShelfCover(
  BuildContext context,
  String url,
  double width, {
  double? devicePixelRatio,
}) async {
  final value = url.trim();
  if (!isRemoteCover(value)) return;
  final ratio = devicePixelRatio ?? MediaQuery.devicePixelRatioOf(context);
  try {
    await precacheImage(
      shelfCoverImageProvider(value, width, ratio),
      context,
      onError: (_, _) {},
    );
  } catch (_) {
    // The visible face keeps its normal error/retry path.
  }
}

File? _coverFile(String value) {
  final path = value.toLowerCase().startsWith('file://')
      ? Uri.tryParse(value)?.toFilePath() ?? ''
      : value;
  return path.isEmpty ? null : File(path);
}

bool _isSvgPath(String value) {
  final path = value.toLowerCase().startsWith('file://')
      ? Uri.tryParse(value)?.path ?? value
      : value;
  return path.toLowerCase().endsWith('.svg');
}

const List<Color> _appleBooksCoverPalettes = [
  Color(0xFF1F3552), // muted navy
  Color(0xFF5D232E), // burgundy
  Color(0xFF284B3C), // forest sage
  Color(0xFF7D3F2A), // warm terracotta
  Color(0xFF333942), // slate charcoal
  Color(0xFF2F2D59), // indigo
];

/// Apple Books editorial fallback face for books without a usable cover.
///
/// Deterministically selects one of 6 muted editorial cover palettes from
/// `item.title.hashCode`, with a subtle spine crease and `homeSerifStyle` title.
/// In e-ink mode it renders as a white card with a 1px black border and black text.
class ShelfCoverFallback extends StatelessWidget {
  const ShelfCoverFallback({
    super.key,
    required this.item,
    required this.width,
    required this.height,
  });
  final MediaItem item;
  final double width, height;

  static const Key coverKey = Key('shelf-cover-fallback');

  @override
  Widget build(BuildContext context) {
    final title = item.title.trim();
    final author = item.author.trim();
    final eink = einkModeNotifier.value || WenkuTheme.isEinkOf(context);
    final paletteColor =
        _appleBooksCoverPalettes[(item.title.hashCode & 0x7fffffff) %
            _appleBooksCoverPalettes.length];
    final fg = eink ? Colors.black : Colors.white;
    final authorColor = eink
        ? Colors.black
        : Colors.white.withValues(alpha: .78);

    return SizedBox(
      key: coverKey,
      width: width,
      height: height,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: eink
            ? ShapeDecoration(
                shape: AppleBooksShape.superellipse(
                  AppleBooksShape.coverRadius,
                  side: const BorderSide(color: Colors.black, width: 1),
                ),
              )
            : const BoxDecoration(),
        child: AppleBooksClip(
          radius: AppleBooksShape.coverRadius,
          child: ColoredBox(
            color: eink ? Colors.white : paletteColor,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (!eink)
                  Positioned(
                    left: (width * 0.085).clamp(4.0, 9.0),
                    top: 0,
                    bottom: 0,
                    width: 1,
                    child: ColoredBox(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    width * .14,
                    width * .11,
                    width * .11,
                    width * .11,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        title.isEmpty ? '未命名作品' : title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textScaler: TextScaler.noScaling,
                        style: homeSerifStyle(
                          size: width * .15,
                          color: fg,
                          weight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                      if (author.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            color: authorColor,
                            fontSize: width * .085,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Renders one shelf cover: remote posters through [PosterCache], local
/// raster files, SVG files, the e-ink grayscale filter and a caller-provided
/// fallback.
class ShelfCoverImage extends StatelessWidget {
  const ShelfCoverImage({
    super.key,
    required this.item,
    required this.width,
    required this.height,
    this.fallback,
    this.fit = BoxFit.cover,
    this.radius = 0,
    this.decodeWidth,
  });
  final MediaItem item;
  final double width, height;
  final Widget? fallback;
  final BoxFit fit;
  final double radius;
  final int? decodeWidth;

  @override
  Widget build(BuildContext context) {
    final placeholder = fallback ?? _fallback();
    final value = item.cover.trim();
    final decode =
        decodeWidth ??
        shelfCoverDecodeWidth(width, MediaQuery.devicePixelRatioOf(context));
    final Widget art;
    if (value.isEmpty) {
      art = placeholder;
    } else if (isRemoteCover(value)) {
      art = CachedNetworkImage(
        cacheManager: PosterCache.instance,
        imageUrl: value,
        fit: fit,
        memCacheWidth: decode,
        fadeInDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 120),
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      );
    } else {
      final file = _coverFile(value);
      if (file == null) {
        art = placeholder;
      } else if (_isSvgPath(value)) {
        art = SvgPicture.file(
          file,
          fit: fit,
          placeholderBuilder: (_) => placeholder,
        );
      } else {
        art = Image.file(
          file,
          fit: fit,
          cacheWidth: decode,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => placeholder,
        );
      }
    }
    final eink = einkModeNotifier.value || WenkuTheme.isEinkOf(context);
    Widget result = SizedBox(width: width, height: height, child: art);
    if (eink) {
      result = ColorFiltered(colorFilter: einkCoverFilter, child: result);
    }
    if (radius > 0) {
      result = AppleBooksClip(radius: radius, child: result);
      if (eink) {
        result = DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: AppleBooksShape.superellipse(
              radius,
              side: const BorderSide(color: Colors.black, width: 1),
            ),
          ),
          child: result,
        );
      }
    }
    return result;
  }

  Widget _fallback() =>
      ShelfCoverFallback(item: item, width: width, height: height);
}
