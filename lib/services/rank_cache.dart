import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:hive_ce_flutter/hive_flutter.dart';

import '../models/rank.dart';
import '../src/rust/storage_audio_dto.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';

/// The rank catalogue as previously stored.
class RankCatalogSnapshot {
  final RankCatalog catalog;
  final DateTime savedAt;

  const RankCatalogSnapshot({required this.catalog, required this.savedAt});
}

/// One board's first page as previously stored.
class RankBoardSnapshot {
  final RankBoard board;
  final DateTime savedAt;

  const RankBoardSnapshot({required this.board, required this.savedAt});
}

/// On-disk cache of the rank catalogue and every board's first page.
///
/// Mirrors the upstream rank aggregator's discipline: a successful result
/// is served from cache for [freshTtl] without touching the network, a stale
/// snapshot renders immediately while the refresh runs, and a failed refresh
/// keeps the cached list instead of an error page. Only first pages are
/// stored — a restored board pages from the network like any other.
class RankCache {
  RankCache({HiveInterface? hive}) : _hive = hive ?? Hive;

  static final RankCache instance = RankCache();
  static const _boxName = 'rank_cache_v1';
  static const _table = 'ui_caches';
  static const _keyPrefix = 'rank:';

  /// A snapshot younger than this is served without a network round trip.
  static const freshTtl = Duration(minutes: 5);

  static bool isFresh(DateTime savedAt) {
    final age = DateTime.now().difference(savedAt);
    return !age.isNegative && age < freshTtl;
  }

  /// A snapshot older than this is not restored at all; between [freshTtl]
  /// and here the cached list renders while the refresh runs.
  static const staleTtl = Duration(hours: 24);

  /// Upper bound on stored board snapshots. One key is written per
  /// (rank, algo, category) combination ever visited, so without a cap the box
  /// grows for the lifetime of the install. Writes keep the newest
  /// [maxBoards]; dropped boards are simply refetched on the next visit.
  static const maxBoards = 64;

  /// Set once Hive has a directory (app bootstrap). Widget tests that never
  /// call Hive.initFlutter() leave this false, so nothing touches a box that
  /// cannot be opened yet.
  static bool hiveReady = false;

  final HiveInterface _hive;
  Box<dynamic>? _box;
  Future<Box<dynamic>>? _opening;
  bool _nativeReady = false;
  Future<void>? _nativeWarming;
  final Map<String, Map<String, dynamic>> _memCache =
      <String, Map<String, dynamic>>{};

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

  /// Open on first visit, sharing concurrent opens and retrying a closed box.
  Future<void> warmUp() async {
    await RustStorageBridge.ensureInitialized();
    if (RustStorageBridge.isReady) {
      if (_nativeReady) return;
      final inflight = _nativeWarming;
      if (inflight != null) return inflight;
      late final Future<void> future;
      future =
          _warmUpNative(
            isCurrent: () => identical(_nativeWarming, future),
          ).whenComplete(() {
            if (identical(_nativeWarming, future)) {
              _nativeWarming = null;
            }
          });
      _nativeWarming = future;
      return future;
    }
    if (!hiveReady || _box?.isOpen == true) return;
    if (_box != null) {
      _box = null;
      _opening = null;
    }
    try {
      await _ensureBox();
    } catch (_) {
      _box = null;
    }
  }

  Future<void> _warmUpNative({required bool Function() isCurrent}) async {
    await RustStorageBridge.ensureStoreMigrated(
      _boxName,
      _collectLegacyEntries,
      table: _table,
    );
    final entries = await RustStorageBridge.listPrefix(
      table: _table,
      prefix: _keyPrefix,
    );
    final hydrated = <String, Map<String, dynamic>>{};
    for (final entry in entries) {
      if (!entry.key.startsWith(_keyPrefix)) continue;
      final key = entry.key.substring(_keyPrefix.length);
      if (key.isEmpty) continue;
      final decoded = _decodeEntry(entry.value);
      if (decoded != null) hydrated[key] = decoded;
    }
    if (!isCurrent()) return;
    _memCache
      ..clear()
      ..addAll(hydrated);
    _nativeReady = true;
  }

  Future<List<StoreKvEntryDto>> _collectLegacyEntries() async {
    if (!hiveReady) return const <StoreKvEntryDto>[];
    final encName = EncryptedHive.encryptedBoxName(_boxName);
    if (!await _hive.boxExists(encName) && !await _hive.boxExists(_boxName)) {
      return const <StoreKvEntryDto>[];
    }
    // An unopenable/unreadable legacy box throws and aborts the migration:
    // committing an empty batch would record the store as migrated and drop
    // cached entries for good.
    final wasOpen = _box?.isOpen == true;
    final box = await _ensureBox();
    try {
      final entries = <StoreKvEntryDto>[];
      for (final key in box.keys.toList(growable: false)) {
        final raw = box.get(key);
        if (raw is! Map) continue;
        final jsonSafe = _toJsonSafe(raw);
        final Uint8List encoded;
        try {
          encoded = Uint8List.fromList(utf8.encode(jsonEncode(jsonSafe)));
        } on JsonUnsupportedObjectError {
          continue;
        }
        entries.add(StoreKvEntryDto(key: '$_keyPrefix$key', value: encoded));
      }
      return entries;
    } finally {
      if (!wasOpen) {
        final opened = _box;
        _box = null;
        _opening = null;
        try {
          await opened?.close();
        } catch (_) {}
      }
    }
  }

  Object? _toJsonSafe(Object? value) {
    if (value == null || value is bool || value is String || value is int) {
      return value;
    }
    if (value is double) return value.isFinite ? value : null;
    if (value is List) {
      return [for (final item in value) _toJsonSafe(item)];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          '${entry.key}': _toJsonSafe(entry.value),
      };
    }
    return value;
  }

  Map<String, dynamic>? _decodeEntry(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Ignore corrupt payloads so valid sibling entries still hydrate.
    }
    return null;
  }

  RankCatalogSnapshot? loadCatalog() => _read('catalog', (raw) {
    final catalog = RankCatalog.fromJson(raw);
    return catalog == null
        ? null
        : RankCatalogSnapshot(catalog: catalog, savedAt: _savedAt(raw));
  });

  RankBoardSnapshot? loadBoard({
    required String rankId,
    required int algo,
    required int categoryId,
  }) => _read('$rankId|$algo|$categoryId', (raw) {
    final board = RankBoard.fromJson(raw);
    return board.isEmpty
        ? null
        : RankBoardSnapshot(board: board, savedAt: _savedAt(raw));
  });

  /// Best-effort writes. A failed cache write must never surface to the page.
  Future<void> saveCatalog(RankCatalog catalog) async {
    if ((!hiveReady && !RustStorageBridge.isReady) || catalog.isEmpty) return;
    await _write('catalog', catalog.toJson());
  }

  Future<void> saveBoard({
    required String rankId,
    required int algo,
    required int categoryId,
    required RankBoard board,
  }) async {
    if ((!hiveReady && !RustStorageBridge.isReady) || board.isEmpty) return;
    await _write('$rankId|$algo|$categoryId', board.toJson());
  }

  Future<void> _write(String key, Map<String, dynamic> payload) async {
    try {
      final record = <String, dynamic>{
        ...payload,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
      };
      if (RustStorageBridge.isReady) {
        if (!_nativeReady) await warmUp();
        if (!_nativeReady) return;
        await RustStorageBridge.putKv(
          table: _table,
          key: '$_keyPrefix$key',
          value: Uint8List.fromList(utf8.encode(jsonEncode(record))),
        );
        _memCache[key] = record;
        await _pruneNative(keep: key);
        return;
      }
      if (!hiveReady) return;
      final box = await _ensureBox();
      await box.put(key, record);
      await _prune(box, keep: key);
    } catch (_) {
      // The next successful load overwrites this entry anyway.
    }
  }

  Future<void> _pruneNative({required String keep}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final doomed = <String>[];
    final boards = <({String key, DateTime savedAt})>[];
    for (final entry in _memCache.entries) {
      final key = entry.key;
      if (key == keep) continue;
      final raw = entry.value;
      if (!_validTimestamp(raw, now)) {
        doomed.add(key);
      } else if (key != 'catalog') {
        boards.add((key: key, savedAt: _savedAt(raw)));
      }
    }
    final capacity = keep == 'catalog' ? maxBoards : maxBoards - 1;
    if (boards.length > capacity) {
      boards.sort((a, b) => a.savedAt.compareTo(b.savedAt));
      doomed.addAll(boards.take(boards.length - capacity).map((b) => b.key));
    }
    if (doomed.isEmpty) return;
    await RustStorageBridge.applyBatch(
      table: _table,
      puts: const <StoreKvEntryDto>[],
      deletes: [for (final key in doomed) '$_keyPrefix$key'],
    );
    for (final key in doomed) {
      _memCache.remove(key);
    }
  }

  /// Drops rows the read path no longer accepts and caps the board keys.
  ///
  /// Reads silently ignore snapshots older than [staleTtl], so deleting them
  /// here cannot change what a load returns; the cap only bounds the box as
  /// the user browses more rank/category combinations.
  Future<void> _prune(Box<dynamic> box, {required String keep}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final expired = <dynamic>[];
    final boards = <({dynamic key, DateTime savedAt})>[];
    for (final key in box.keys.toList(growable: false)) {
      if (key == keep) continue;
      final raw = box.get(key);
      if (raw is! Map || !_validTimestamp(raw, now)) {
        expired.add(key);
      } else if (key != 'catalog') {
        boards.add((key: key, savedAt: _savedAt(raw)));
      }
    }
    final capacity = keep == 'catalog' ? maxBoards : maxBoards - 1;
    if (boards.length > capacity) {
      boards.sort((a, b) => a.savedAt.compareTo(b.savedAt));
      expired.addAll(boards.take(boards.length - capacity).map((b) => b.key));
    }
    if (expired.isNotEmpty) await box.deleteAll(expired);
  }

  bool _validTimestamp(Map<dynamic, dynamic> raw, int now) {
    final savedAt = raw['savedAt'];
    return savedAt is int &&
        savedAt <= now &&
        savedAt >= now - staleTtl.inMilliseconds;
  }

  T? _read<T>(String key, T? Function(Map<String, dynamic> raw) parse) {
    final Object? raw;
    if (_nativeReady) {
      raw = _memCache[key];
    } else {
      final box = _box;
      if (box == null || !box.isOpen) return null;
      try {
        raw = box.get(key);
      } catch (_) {
        return null;
      }
    }
    if (raw is! Map) return null;
    if (!_validTimestamp(raw, DateTime.now().millisecondsSinceEpoch)) {
      return null;
    }
    try {
      return parse(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  DateTime _savedAt(Map<dynamic, dynamic> raw) =>
      DateTime.fromMillisecondsSinceEpoch(raw['savedAt'] as int);

  /// Test seam: clears in-memory state and closes the memoized Hive box so
  /// later operations reload fresh storage.
  Future<void> close() async {
    final box = _box;
    _box = null;
    _opening = null;
    _nativeReady = false;
    _nativeWarming = null;
    _memCache.clear();
    try {
      await box?.close();
    } catch (_) {}
  }
}
