import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../services/heif_image_decoder.dart';
import '../services/poster_cache.dart';

/// Reads the image bytes for [url], preferring the valid cached file and
/// falling back to a stale one when the network is unavailable.
typedef HeifBytesLoader = Future<Uint8List> Function(String url);

/// Turns HEIF bytes into PNG. Production uses the native bridge; tests inject
/// their own.
typedef HeifPngDecoder =
    Future<Uint8List> Function(Uint8List bytes, int width, int height);

/// What the HEIF path needs from a cache: the bytes already on disk, or a
/// fetch when there are none.
abstract class HeifCache {
  /// Bytes of an existing file, valid or expired; null when there is none.
  Future<Uint8List?> readCached(String url);

  /// Fetches through the network and returns the stored bytes.
  Future<Uint8List> fetchAndRead(String url);
}

/// The production cache: [PosterCache], so the HEIF path shares the store,
/// cache keys and byte budget with every other image.
class PosterCacheHeifCache implements HeifCache {
  const PosterCacheHeifCache([this._manager]);

  final BaseCacheManager? _manager;

  BaseCacheManager get _cache => _manager ?? PosterCache.instance;

  @override
  Future<Uint8List?> readCached(String url) async {
    final info = await _cache.getFileFromCache(url);
    if (info == null) return null;
    try {
      return await info.file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List> fetchAndRead(String url) async {
    final file = await _cache.getSingleFile(url);
    return await file.readAsBytes();
  }
}

/// The production loader.
///
/// A file already on disk wins, even when its `validTill` has passed. The CDN
/// signs image URLs with a short expiry, so a stale copy is usually the exact
/// bitmap the page needs; asking the network first would stall behind a fresh
/// signature and, offline, never resolve at all.
Future<Uint8List> loadCachedImageBytes(
  String url, {
  HeifCache cache = const PosterCacheHeifCache(),
}) async {
  final cached = await cache.readCached(url);
  if (cached != null) return cached;
  return cache.fetchAndRead(url);
}

/// Returns a [PosterCache]-backed [ImageProvider] for [url], routing `.heic`/
/// `.heif` images through [HeifNetworkImageProvider] on platforms whose Skia
/// codecs lack HEIC support (Linux and Windows).
ImageProvider<Object> cachedNetworkImageProvider(
  String url, {
  int? maxWidth,
  int? maxHeight,
}) {
  if (shouldUseHeifBridge(url)) {
    return HeifNetworkImageProvider(
      url,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
  }
  return CachedNetworkImageProvider(
    url,
    cacheManager: PosterCache.instance,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );
}

/// Network image provider for HEIC payloads Flutter cannot decode natively on
/// desktop platforms. Shares [PosterCache], cache keys, stale-cache replay and
/// decode caps of [CachedNetworkImageProvider].
@immutable
class HeifNetworkImageProvider
    extends ImageProvider<HeifNetworkImageProvider> {
  const HeifNetworkImageProvider(
    this.url, {
    this.scale = 1.0,
    this.maxWidth,
    this.maxHeight,
    this.loader,
    this.decoder,
  });

  final String url;
  final double scale;
  final int? maxWidth;
  final int? maxHeight;

  /// Test seam; production reads through [loadCachedImageBytes].
  final HeifBytesLoader? loader;

  /// Test seam; production uses [HeifImageDecoder.decodePng].
  final HeifPngDecoder? decoder;

  @override
  Future<HeifNetworkImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    HeifNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key, decode),
    scale: key.scale,
    debugLabel: key.url,
    informationCollector: () => [
      DiagnosticsProperty<String>('Image provider', key.url),
    ],
  );

  Future<ui.Codec> _loadCodec(
    HeifNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await (key.loader ?? loadCachedImageBytes)(key.url);

    if (!looksLikeHeif(bytes)) {
      // A `.heic` name is not a promise: the CDN can answer with JPEG/PNG/WebP.
      return _decodeWithEngine(bytes, decode, key);
    }

    final width = key.maxWidth ?? 2048;
    final height = key.maxHeight ?? 4096;
    final png = key.decoder != null
        ? await key.decoder!(bytes, width, height)
        : await HeifImageDecoder.decodePng(
            bytes,
            maxWidth: width,
            maxHeight: height,
          );
    return _decodeWithEngine(png, decode, key);
  }

  /// The engine's own decoder, with the same resize caps as [ResizeImage].
  Future<ui.Codec> _decodeWithEngine(
    Uint8List bytes,
    ImageDecoderCallback decode,
    HeifNetworkImageProvider key,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final targetWidth = key.maxWidth;
    final targetHeight = key.maxHeight;
    if (targetWidth == null && targetHeight == null) {
      return decode(buffer);
    }
    return decode(
      buffer,
      getTargetSize: key._fitTo(targetWidth ?? 2048, targetHeight ?? 4096),
    );
  }

  ui.TargetImageSize Function(int, int) _fitTo(int maxWidth, int maxHeight) =>
      (int intrinsicWidth, int intrinsicHeight) {
        if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
          return ui.TargetImageSize(width: maxWidth, height: maxHeight);
        }
        final factor = math.min(
          maxWidth / intrinsicWidth,
          maxHeight / intrinsicHeight,
        );
        if (factor >= 1) {
          return ui.TargetImageSize(
            width: intrinsicWidth,
            height: intrinsicHeight,
          );
        }
        return ui.TargetImageSize(
          width: math.max(1, (intrinsicWidth * factor).round()),
          height: math.max(1, (intrinsicHeight * factor).round()),
        );
      };

  @override
  bool operator ==(Object other) =>
      other is HeifNetworkImageProvider &&
      other.url == url &&
      other.scale == scale &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight &&
      other.loader == loader &&
      other.decoder == decoder;

  @override
  int get hashCode => Object.hash(url, scale, maxWidth, maxHeight, loader, decoder);
}
