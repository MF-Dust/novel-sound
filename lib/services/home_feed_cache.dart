import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:hive_ce_flutter/hive_flutter.dart';

import '../models/home_cell.dart';
import '../models/media_item.dart';
import '../src/rust/storage_audio_dto.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';

/// The last rendered page set of one home tab, as previously stored.
class HomeFeedSnapshot {
  final List<MediaItem> items;

  /// The page's block structure (see [HomeCell]), when the rendered page had
  /// one. Without it a cold start seeds only [items], the home page can only
  /// draw that flat grid, and flips to the block layout a second later when
  /// the network answers. Empty for older records written before cells were
  /// cached.
  final List<HomeCell> cells;

  final bool hasMore;
  final DateTime savedAt;

  const HomeFeedSnapshot({
    required this.items,
    this.cells = const [],
    required this.hasMore,
    required this.savedAt,
  });
}

/// On-disk cache of the home tabs' last rendered feeds.
///
/// Cold start and first visits of a tab render the stored snapshot immediately
/// while the network refresh runs; a failed refresh keeps the snapshot visible
/// instead of an empty error page. This is display state only — pagination
/// cursors are never restored, so every refresh starts at page one.
class HomeFeedCache {
  HomeFeedCache({HiveInterface? hive}) : _hive = hive ?? Hive;

  static final HomeFeedCache instance = HomeFeedCache();
  static const _boxName = 'home_feed_cache_v1';
  static const _table = 'ui_caches';
  static const _keyPrefix = 'home_feed:';

  /// Bumped when a stored card classification is no longer trustworthy.
  ///
  /// Older builds could rewrite a book recommendation card to another kind;
  /// keeping that snapshot would render the wrong card type before the
  /// refreshed feed arrives.
  // Removing a home tab also changes the meaning of cached tab indices.
  static const _recordVersion = 3;

  /// Version of the stream-cell layout written since appended pages moved to
  /// a single trailing block. Existing v2 records have no marker: their flat
  /// `items` list is still in chronological order, so loading can discard only
  /// the affected cells and keep that data.
  static const _streamLayoutVersion = 1;

  /// Snapshots older than this are not restored. The bound stops a long-absent
  /// user from being shown an ancient feed while the network spins.
  static const ttl = Duration(days: 3);

  /// Upper bound on stored cards per tab. The feed itself can page far beyond
  /// this; the cache only exists to make a restart feel instant.
  static const maxItems = 120;

  /// Set once Hive has a directory (app bootstrap). Widget tests that never
  /// call Hive.initFlutter() leave this false, so nothing touches a box that
  /// cannot be opened yet.
  static bool hiveReady = false;

  final HiveInterface _hive;
  final Map<int, Map<String, dynamic>> _memCache =
      <int, Map<String, dynamic>>{};
  bool _nativeReady = false;
  Box<dynamic>? _box;
  Future<Box<dynamic>>? _opening;

  Future<Box<dynamic>> _ensureBox() async {
    final box = _box;
    if (box != null) return box;
    try {
      return _box = await (_opening ??= EncryptedHive.openBox(_hive, _boxName));
    } on Object {
      _opening = null;
      rethrow;
    }
  }

  /// Migrates legacy Hive data and hydrates the in-memory cache (or opens the
  /// Hive fallback box when the native store is unavailable) ahead of the first
  /// [load]. Called (and awaited) from app bootstrap; a failure leaves [load]
  /// returning null and the feed simply starts cold. Memoized state is reset
  /// first, so a caller that closed storage (tests do) reopens cleanly.
  Future<void> warmUp() async {
    _box = null;
    _opening = null;
    _nativeReady = false;
    _memCache.clear();
    await RustStorageBridge.ensureInitialized();
    if (RustStorageBridge.isReady) {
      await RustStorageBridge.ensureStoreMigrated(
        _boxName,
        _collectLegacyEntries,
        table: _table,
      );
      await _hydrateFromNative();
      _nativeReady = true;
      return;
    }
    if (!hiveReady) return;
    try {
      await _ensureBox();
    } catch (_) {
      _box = null;
    }
  }

  Future<List<StoreKvEntryDto>> _collectLegacyEntries() async {
    if (!hiveReady) return const <StoreKvEntryDto>[];
    final encName = EncryptedHive.encryptedBoxName(_boxName);
    if (!await _hive.boxExists(encName) && !await _hive.boxExists(_boxName)) {
      return const <StoreKvEntryDto>[];
    }
    // An unopenable legacy box throws out of [_ensureBox] and aborts the
    // migration: committing an empty batch would record the store as migrated
    // and drop cached feeds for good. Leaving the marker unset keeps the next
    // warmUp retryable.
    final box = await _ensureBox();
    if (!box.isOpen) {
      _box = null;
      _opening = null;
      throw StateError('首页缓存旧存储已关闭');
    }
    try {
      final entries = <StoreKvEntryDto>[];
      for (final rawKey in box.keys) {
        if (rawKey is! String) continue;
        final tabIndex = int.tryParse(rawKey);
        if (tabIndex == null || '$tabIndex' != rawKey) continue;
        final raw = box.get(rawKey);
        if (raw is! Map) continue;
        try {
          final jsonSafe = _toJsonSafeMap(raw);
          final encoded = Uint8List.fromList(utf8.encode(jsonEncode(jsonSafe)));
          entries.add(
            StoreKvEntryDto(key: '$_keyPrefix$rawKey', value: encoded),
          );
        } catch (_) {
          // Skip a single entry that cannot be serialized to JSON.
        }
      }
      return entries;
    } finally {
      _box = null;
      _opening = null;
      try {
        await box.close();
      } catch (_) {}
    }
  }

  static Map<String, dynamic> _toJsonSafeMap(
    Map<dynamic, dynamic> raw, [
    Set<Object>? seen,
  ]) {
    final active = seen ?? Set<Object>.identity();
    if (!active.add(raw)) {
      throw const FormatException('cyclic map');
    }
    try {
      final out = <String, dynamic>{};
      for (final entry in raw.entries) {
        final key = entry.key;
        if (key is! String) {
          throw const FormatException('non-string map key');
        }
        out[key] = _toJsonSafeValue(entry.value, active);
      }
      return out;
    } finally {
      active.remove(raw);
    }
  }

  static Object? _toJsonSafeValue(Object? value, Set<Object> seen) {
    if (value == null || value is bool || value is String) return value;
    if (value is num) {
      if (!value.isFinite) {
        throw const FormatException('non-finite number');
      }
      return value;
    }
    if (value is Map) return _toJsonSafeMap(value, seen);
    if (value is List) {
      if (!seen.add(value)) {
        throw const FormatException('cyclic list');
      }
      try {
        return [for (final item in value) _toJsonSafeValue(item, seen)];
      } finally {
        seen.remove(value);
      }
    }
    throw FormatException('unsupported JSON value: ${value.runtimeType}');
  }

  Future<void> _hydrateFromNative() async {
    final rows = await RustStorageBridge.listPrefix(
      table: _table,
      prefix: _keyPrefix,
    );
    final hydrated = <int, Map<String, dynamic>>{};
    for (final row in rows) {
      if (!row.key.startsWith(_keyPrefix)) continue;
      final suffix = row.key.substring(_keyPrefix.length);
      final tabIndex = int.tryParse(suffix);
      if (tabIndex == null || '$tabIndex' != suffix) continue;
      try {
        final decoded = jsonDecode(utf8.decode(row.value));
        if (decoded is Map) {
          hydrated[tabIndex] = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // Ignore a single unreadable or invalid JSON entry.
      }
    }
    _memCache
      ..clear()
      ..addAll(hydrated);
  }

  HomeFeedSnapshot? load(int tabIndex) {
    if (RustStorageBridge.isReady) {
      if (!_nativeReady) return null;
      final raw = _memCache[tabIndex];
      if (raw == null) return null;
      return _decodeSnapshot(raw);
    }
    final box = _box;
    if (box == null || !box.isOpen) return null;
    final Object? raw;
    try {
      raw = box.get('$tabIndex');
    } catch (_) {
      return null;
    }
    if (raw is! Map) return null;
    return _decodeSnapshot(raw);
  }

  HomeFeedSnapshot? _decodeSnapshot(Map<dynamic, dynamic> raw) {
    if (raw['v'] != _recordVersion) return null;
    final savedAt = raw['savedAt'];
    if (savedAt is! int) return null;
    final age = DateTime.now().millisecondsSinceEpoch - savedAt;
    if (age < 0 || age > ttl.inMilliseconds) return null;
    final itemsRaw = raw['items'];
    if (itemsRaw is! List) return null;
    final items = <MediaItem>[];
    for (final entry in itemsRaw) {
      if (entry is Map) {
        try {
          final item = MediaItemJson.fromJson(Map<String, dynamic>.from(entry));
          if (item != null && item.kind != 'manga') items.add(item);
        } catch (_) {
          // One unreadable card is skipped; the rest still render.
        }
      }
    }
    if (items.isEmpty) return null;
    // Records written before cells were cached have no `cells` key; they
    // restore with an empty list and the feed falls back to the flat items,
    // exactly as it did before cells were stored.
    final cells = <HomeCell>[];
    final cellsRaw = raw['cells'];
    if (cellsRaw is List) {
      for (final entry in cellsRaw) {
        if (entry is Map) {
          try {
            cells.add(HomeCell.fromMap(Map<String, dynamic>.from(entry)));
          } catch (_) {
            // One unreadable block is skipped; the rest still render.
          }
        }
      }
    }
    if (raw['streamLayout'] != _streamLayoutVersion &&
        cells.any(_hasStreamCell)) {
      cells.clear();
    }
    return HomeFeedSnapshot(
      items: items,
      cells: cells,
      hasMore: raw['hasMore'] != false,
      savedAt: DateTime.fromMillisecondsSinceEpoch(savedAt),
    );
  }

  Map<String, dynamic> _buildRecord(
    List<MediaItem> items, {
    required bool hasMore,
    required List<HomeCell> cells,
  }) => {
    'v': _recordVersion,
    'savedAt': DateTime.now().millisecondsSinceEpoch,
    'hasMore': hasMore,
    'items': items.take(maxItems).map((item) => item.toJson()).toList(),
    // The block structure rides along so a cold start renders the block
    // layout on the first frame instead of the legacy flat grid. Written
    // only when present: a record without blocks stays readable by the
    // previous format.
    if (cells.isNotEmpty) ...{
      'cells': _boundedCellMaps(cells),
      'streamLayout': _streamLayoutVersion,
    },
  };

  /// Best-effort write. A failed cache write must never surface to the feed.
  Future<void> save(
    int tabIndex,
    List<MediaItem> items, {
    required bool hasMore,
    List<HomeCell> cells = const [],
  }) async {
    if (items.isEmpty) return;
    if (RustStorageBridge.isReady) {
      final record = _buildRecord(items, hasMore: hasMore, cells: cells);
      try {
        final encoded = Uint8List.fromList(utf8.encode(jsonEncode(record)));
        await RustStorageBridge.putKv(
          table: _table,
          key: '$_keyPrefix$tabIndex',
          value: encoded,
        );
        _memCache[tabIndex] = record;
        _nativeReady = true;
      } catch (_) {
        // The next successful load overwrites this entry anyway.
      }
      return;
    }
    if (!hiveReady) return;
    try {
      final box = await _ensureBox();
      await box.put(
        '$tabIndex',
        _buildRecord(items, hasMore: hasMore, cells: cells),
      );
    } catch (_) {
      // The next successful load overwrites this entry anyway.
    }
  }

  static bool _hasStreamCell(HomeCell cell) =>
      cell.showType == kHomeCellMixedFeedShowType ||
      cell.showType == kHomeCellDoubleRowFeedShowType ||
      cell.children.any(_hasStreamCell);

  /// Serializes [cells] under the same card budget the flat [items] list gets.
  ///
  /// Every appended page lands in the stream block, so without a budget the
  /// tree written on each snapshot grows for as long as the user keeps
  /// scrolling. Block payloads (style, extra, url, name) are kept even after
  /// the budget is spent so section headers still render; only cards are
  /// dropped, and at most [maxItems] top-level blocks are written.
  List<Map<String, dynamic>> _boundedCellMaps(List<HomeCell> cells) {
    var remaining = maxItems;
    List<HomeCell> trim(List<HomeCell> input) {
      final out = <HomeCell>[];
      for (final cell in input.take(maxItems)) {
        final items = <MediaItem>[];
        for (final item in cell.items) {
          if (remaining <= 0) break;
          remaining--;
          items.add(item);
        }
        out.add(
          HomeCell(
            showType: cell.showType,
            name: cell.name,
            id: cell.id,
            style: cell.style,
            items: items,
            children: trim(cell.children),
            url: cell.url,
            extra: cell.extra,
          ),
        );
      }
      return out;
    }

    return [for (final cell in trim(cells)) cell.toMap()];
  }

  /// Test seam: clears the native memory cache and closes the memoized Hive box
  /// so a later warmUp or save reloads fresh storage.
  Future<void> close() async {
    _nativeReady = false;
    _memCache.clear();
    final box = _box;
    _box = null;
    _opening = null;
    try {
      await box?.close();
    } catch (_) {}
  }
}
