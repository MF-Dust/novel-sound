import 'dart:io' as io;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';

/// The app's single image cache.
///
/// Covers, posters and avatars all share one budgeted store
/// instead of `DefaultCacheManager`'s defaults (200 objects / 30 days):
/// 2000 entries, 30 days, and a 256 MiB byte budget that a maintenance sweep
/// enforces by deleting the least recently modified files. A swept file leaves
/// its database entry behind; the manager notices the missing file on the next
/// read and re-downloads, so the sweep needs no database surgery.
class PosterCache extends CacheManager with ImageCacheManager {
  /// Where [Config]'s default `IOFileSystem` puts the files. Must mirror the
  /// cache key below: the sweep walks this directory directly.
  static const cacheKey = 'fqapp_images_v1';

  /// How long an unused image stays cached.
  static const stalePeriod = Duration(days: 30);

  /// Entry budget, mirroring the reference implementation's 2000 posters.
  static const maxEntries = 2000;

  /// Byte budget for the whole store.
  static const maxBytes = 256 << 20;

  static final PosterCache instance = PosterCache._();

  PosterCache._()
    : super(
        Config(
          cacheKey,
          stalePeriod: stalePeriod,
          maxNrOfCacheObjects: maxEntries,
        ),
      );

  /// Deletes the oldest files under the cache directory until it fits
  /// [limit]. Returns the number of files removed. Best-effort: an
  /// unremovable file stops the sweep.
  ///
  /// Call this once per launch; the store grows between launches.
  Future<int> enforceBudget({int limit = maxBytes}) async {
    if (kIsWeb) return 0;
    io.Directory root;
    try {
      final temporary = await getTemporaryDirectory();
      root = _join(temporary, cacheKey);
    } catch (_) {
      return 0;
    }
    return enforceImageCacheBudget(root: root, limit: limit);
  }
}

/// The sweep proper, delegated to Rust (`fqapi-storage::cache_sweep`).
Future<int> enforceImageCacheBudget({
  required io.Directory root,
  required int limit,
}) async {
  if (!RustLib.instance.initialized) return 0;
  final removed = await rust.enforceImageCacheBudgetNative(
    rootDir: root.path,
    limitBytes: BigInt.from(limit < 0 ? 0 : limit),
  );
  return removed.toInt();
}

io.Directory _join(io.Directory base, String key) {
  final separator = io.Platform.pathSeparator;
  final parent = base.path.endsWith(separator)
      ? base.path.substring(0, base.path.length - separator.length)
      : base.path;
  return io.Directory('$parent$separator$key');
}
