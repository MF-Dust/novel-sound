import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/value_guards.dart';
import '../src/rust/storage_audio_dto.dart';
import 'app_log.dart';
import 'encrypted_hive.dart';
import 'reader_bookmark_store.dart';
import 'reader_underline_store.dart';
import 'rust_storage_bridge.dart';

part 'history_trim.dart';
part 'library_read_time.dart';

/// Rebuilds the physical Hive key from a portable content ID.
///
/// 小说保留历史键；听书与漫画保留 kind 作用域。
String historyStorageKeyFor(String contentId, String kind) {
  if (kind == 'audio' || kind == 'manga') return '$kind:$contentId';
  return contentId;
}

abstract interface class ReaderStore {
  Future<Map<String, dynamic>?> historyEntry(String id);

  Future<void> addHistory(Map<String, dynamic> entry);

  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  });

  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  });
}

/// Captures the clear boundary before a history wrapper waits for older saves.
/// History and statistics have separate generations because clearing history
/// intentionally leaves reading time intact.
/// See .agents/notes/implemented/bug-fix/2026-09-16-cross-review-boundaries.md.
class ReadingDataWriteGuard {
  static final _generations = Expando<_ReadingDataGeneration>(
    'reading data clear generations',
  );

  static _ReadingDataGeneration _forStore(ReaderStore store) =>
      _generations[store] ??= _ReadingDataGeneration();

  /// Scoped media writes share the underlying store's clear boundary.
  static void shareScope(ReaderStore scope, ReaderStore store) {
    _generations[scope] = _forStore(store);
  }

  ReadingDataWriteGuard(ReaderStore store) : this._(_forStore(store));

  ReadingDataWriteGuard._(this._generation)
    : _history = _generation.history,
      _readTime = _generation.readTime;

  final _ReadingDataGeneration _generation;
  final int _history;
  final int _readTime;

  bool get canWriteHistory => _history == _generation.history;
  bool get canWriteReadTime => _readTime == _generation.readTime;
}

class _ReadingDataGeneration {
  int history = 0;
  int readTime = 0;
}

class LibraryStore implements ReaderStore {
  LibraryStore._();
  static final LibraryStore instance = LibraryStore._();

  static const _histBoxName = 'history';
  static const _readTimeBoxName = 'read_time';
  static const _histTable = 'history';
  static const _readTimeTable = 'read_time';
  static const _mediaMigrationKey = 'history_typed_media_migration_v1';
  static const _lastReadTimeSweepKey = 'read_time_sweep_day_v1';

  /// Most recent day buckets kept per read-time identity. Older days are
  /// dropped, so a long-lived install cannot grow without bound.
  static const int readTimeRetentionDays = 730;

  /// Upper bound on retained read-time identities, evicted least-recently
  /// touched first.
  static const int maxReadTimeIdentities = 5000;

  Box<dynamic>? _histBox;
  Box<dynamic>? _readTimeBox;
  ValueListenable<Box<dynamic>>? _histBoxListenable;
  ValueListenable<Box<dynamic>>? _readTimeBoxListenable;
  bool _nativeReady = false;
  final Map<String, Map<String, dynamic>> _historyCache =
      <String, Map<String, dynamic>>{};
  final Map<String, Map<String, dynamic>> _readTimeCache =
      <String, Map<String, dynamic>>{};
  final ValueNotifier<int> _historyRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> _readTimeRevision = ValueNotifier<int>(0);
  Future<void>? _initializing;
  int _generation = 0;
  Future<void> _writes = Future<void>.value();

  /// Non-imported history records, or null when a bulk write left the count
  /// unknown and the next trim check must recount. Imported records are
  /// exempt from the 50-entry trim, so the box length alone cannot tell
  /// whether local history is over the trim threshold.
  int? _localHistoryCount;

  // A missing record in a configured device profile becomes a cloud deletion.
  bool keepHistoryForSync = false;

  Future<void> _serialize(Future<void> Function() action) {
    final write = _writes.then<void>((_) => action());
    // Return a failure to its caller without poisoning subsequent mutations.
    _writes = write.catchError((Object _) {});
    return write;
  }

  /// 与 [_serialize] 同一条队列，但把结果返回给调用方（删除要报条数）。
  Future<T> _serializeResult<T>(Future<T> Function() action) {
    final write = _writes.then<T>((_) => action());
    _writes = write.then<void>((_) {}).catchError((Object _) {});
    return write;
  }

  /// Revision-backed notifications for retained tabs. Visible pages update
  /// after writes; hidden pages defer their snapshots until the next visit.
  bool _initialized = false;
  bool get isInitialized =>
      _nativeReady ||
      (_initialized &&
          _histBox?.isOpen == true &&
          _readTimeBox?.isOpen == true &&
          EncryptedHive.isBoxOpen(Hive, _histBoxName) &&
          EncryptedHive.isBoxOpen(Hive, _readTimeBoxName));
  ValueListenable<int> get historyListenable => _historyRevision;
  ValueListenable<int> get readTimeListenable => _readTimeRevision;

  void _onHistBoxChanged() => _historyRevision.value++;
  void _onReadTimeBoxChanged() => _readTimeRevision.value++;

  void _attachHiveListeners(Box<dynamic> histBox, Box<dynamic> readTimeBox) {
    _detachHiveListeners();
    _histBoxListenable = histBox.listenable()..addListener(_onHistBoxChanged);
    _readTimeBoxListenable = readTimeBox.listenable()
      ..addListener(_onReadTimeBoxChanged);
  }

  void _detachHiveListeners() {
    _histBoxListenable?.removeListener(_onHistBoxChanged);
    _histBoxListenable = null;
    _readTimeBoxListenable?.removeListener(_onReadTimeBoxChanged);
    _readTimeBoxListenable = null;
  }

  Iterable<dynamic> get _rawHistoryKeys =>
      _nativeReady ? _historyCache.keys : _histBox!.keys;
  int get _rawHistoryLength =>
      _nativeReady ? _historyCache.length : _histBox!.length;
  Object? _rawHistoryGet(Object? key) =>
      _nativeReady ? _historyCache[key] : _histBox!.get(key);
  bool _rawHistoryContainsKey(Object? key) =>
      _nativeReady ? _historyCache.containsKey(key) : _histBox!.containsKey(key);

  Iterable<dynamic> get _rawReadTimeKeys =>
      _nativeReady ? _readTimeCache.keys : _readTimeBox!.keys;
  Iterable<dynamic> get _rawReadTimeValues =>
      _nativeReady ? _readTimeCache.values : _readTimeBox!.values;
  int get _rawReadTimeLength =>
      _nativeReady ? _readTimeCache.length : _readTimeBox!.length;
  Object? _rawReadTimeGet(Object? key) =>
      _nativeReady ? _readTimeCache[key] : _readTimeBox!.get(key);

  @visibleForTesting
  void resetForTest() {
    _generation++;
    _initializing = null;
    _writes = Future<void>.value();
    _localHistoryCount = null;
    _nativeReady = false;
    _initialized = false;
    _detachHiveListeners();
    _histBox = null;
    _readTimeBox = null;
    _historyCache.clear();
    _readTimeCache.clear();
    _historyRevision.value = 0;
    _readTimeRevision.value = 0;
    keepHistoryForSync = false;
  }

  Future<void> init() {
    if (isInitialized) return Future<void>.value();
    return _initializing ??= _initImpl().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _initImpl() async {
    final generation = _generation;
    _detachHiveListeners();
    _nativeReady = false;
    _initialized = false;
    _writes = Future<void>.value();
    _localHistoryCount = null;
    await RustStorageBridge.ensureInitialized();
    if (generation != _generation) return;
    if (RustStorageBridge.isReady) {
      await RustStorageBridge.ensureStoreMigrated(
        _histBoxName,
        () => _collectLegacyBoxEntries(_histBoxName, isReadTime: false),
        table: _histTable,
      );
      if (generation != _generation) return;
      await RustStorageBridge.ensureStoreMigrated(
        _readTimeBoxName,
        () => _collectLegacyBoxEntries(_readTimeBoxName, isReadTime: true),
        table: _readTimeTable,
      );
      if (generation != _generation) return;
      final hydrated = await Future.wait([
        RustStorageBridge.listPrefix(table: _histTable, prefix: ''),
        RustStorageBridge.listPrefix(table: _readTimeTable, prefix: ''),
      ]);
      if (generation != _generation) return;
      final historyCache = <String, Map<String, dynamic>>{};
      for (final entry in hydrated[0]) {
        final decoded = _decodeNativeEntry(_histTable, entry.key, entry.value);
        if (decoded != null) historyCache[entry.key] = decoded;
      }
      final readTimeCache = <String, Map<String, dynamic>>{};
      for (final entry in hydrated[1]) {
        final decoded = _decodeNativeEntry(
          _readTimeTable,
          entry.key,
          entry.value,
        );
        if (decoded != null) readTimeCache[entry.key] = decoded;
      }
      final sp = await SharedPreferences.getInstance();
      if (generation != _generation) return;
      _histBox = null;
      _readTimeBox = null;
      _historyCache
        ..clear()
        ..addAll(historyCache);
      _readTimeCache
        ..clear()
        ..addAll(readTimeCache);
      _nativeReady = true;
      _initialized = true;
      ReaderUnderlineStore.hiveReady = true;
      ReaderBookmarkStore.hiveReady = true;
      await _runPostOpenMigrations(sp, generation);
      if (generation != _generation) return;
      _historyRevision.value++;
      _readTimeRevision.value++;
      return;
    }

    final boxes = await Future.wait([
      EncryptedHive.openBox<dynamic>(Hive, _histBoxName),
      EncryptedHive.openBox<dynamic>(Hive, _readTimeBoxName),
    ]);
    if (generation != _generation) return;
    _histBox = boxes[0];
    _readTimeBox = boxes[1];
    _attachHiveListeners(boxes[0], boxes[1]);
    // Hive has a directory now, so optional boxes may be opened too.
    ReaderUnderlineStore.hiveReady = true;
    ReaderBookmarkStore.hiveReady = true;
    final sp = await SharedPreferences.getInstance();
    if (generation != _generation) return;
    await _runPostOpenMigrations(sp, generation);
    if (generation != _generation) return;
    _initialized = true;
    _historyRevision.value++;
    _readTimeRevision.value++;
  }

  Future<void> _runPostOpenMigrations(
    SharedPreferences sp,
    int generation,
  ) async {
    // A delayed legacy preference migration may supply additional history or
    // read-time records even after a previous typed migration completed.
    final hadLegacyData =
        sp.containsKey('hist') || sp.containsKey('read_time_map');
    if (hadLegacyData) {
      await sp.remove(_mediaMigrationKey);
      if (generation != _generation) return;
    }
    await _migrateFromSp(sp, generation);
    if (generation != _generation) return;
    if (hadLegacyData || sp.getBool(_mediaMigrationKey) != true) {
      if (await _migrateTypedHistory(generation)) {
        if (generation != _generation) return;
        if (!_nativeReady) {
          await _histBox!.flush();
          await _readTimeBox!.flush();
        }
        await sp.setBool(_mediaMigrationKey, true);
      }
    }
  }

  static Future<List<StoreKvEntryDto>> _collectLegacyBoxEntries(
    String boxName, {
    required bool isReadTime,
  }) async {
    final encName = EncryptedHive.encryptedBoxName(boxName);
    final alreadyOpen = EncryptedHive.isBoxOpen(Hive, boxName);
    if (!alreadyOpen &&
        !await Hive.boxExists(encName) &&
        !await Hive.boxExists(boxName)) {
      return const <StoreKvEntryDto>[];
    }
    // An existing legacy box that cannot be opened/read must throw so
    // `ensureStoreMigrated` does not record an empty migration marker.
    final box = alreadyOpen
        ? EncryptedHive.box<dynamic>(Hive, boxName)
        : await EncryptedHive.openBox<dynamic>(Hive, boxName);
    try {
      final entries = <StoreKvEntryDto>[];
      for (final key in box.keys) {
        final raw = box.get(key);
        if (raw is! Map) continue;
        final normalized = isReadTime
            ? _normalizeReadTimeMapForJson(raw)
            : _normalizeHistoryMapForJson(raw);
        try {
          entries.add(_encodeEntry(key.toString(), normalized));
        } catch (error, stack) {
          AppLog.w(
            'library',
            '迁移 $boxName 记录失败，已跳过无法编码的条目',
            error: error,
            stack: stack,
          );
        }
      }
      return entries;
    } finally {
      if (!alreadyOpen && box.isOpen) {
        await box.close();
      }
    }
  }

  static Map<String, dynamic> _normalizeHistoryMapForJson(
    Map<dynamic, dynamic> raw,
  ) {
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      if (entry.key is! String) continue;
      final value = entry.value;
      if (value is double && !value.isFinite) continue;
      result[entry.key as String] = _normalizeJsonValue(
        value,
        dropNonFiniteDoubles: true,
      );
    }
    return result;
  }

  static Map<String, dynamic> _normalizeReadTimeMapForJson(
    Map<dynamic, dynamic> raw,
  ) {
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is double && !value.isFinite) continue;
      result[entry.key.toString()] = _normalizeJsonValue(
        value,
        dropNonFiniteDoubles: true,
      );
    }
    return result;
  }

  static dynamic _normalizeJsonValue(
    dynamic value, {
    required bool dropNonFiniteDoubles,
  }) {
    if (value is Map) {
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        final child = entry.value;
        if (dropNonFiniteDoubles && child is double && !child.isFinite) {
          continue;
        }
        result[entry.key.toString()] = _normalizeJsonValue(
          child,
          dropNonFiniteDoubles: dropNonFiniteDoubles,
        );
      }
      return result;
    }
    if (value is List) {
      return [
        for (final item in value)
          if (!(dropNonFiniteDoubles && item is double && !item.isFinite))
            _normalizeJsonValue(
              item,
              dropNonFiniteDoubles: dropNonFiniteDoubles,
            ),
      ];
    }
    return value;
  }

  static Map<String, dynamic>? _decodeNativeEntry(
    String table,
    String key,
    Uint8List bytes,
  ) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (error, stack) {
      AppLog.w(
        'library',
        '读取 $table 记录($key)失败，已跳过损坏条目',
        error: error,
        stack: stack,
      );
    }
    return null;
  }

  static dynamic _cloneJsonValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _cloneJsonValue(entry.value),
      };
    }
    if (value is List) {
      return [for (final item in value) _cloneJsonValue(item)];
    }
    return value;
  }

  static Map<String, dynamic> _cloneJsonMap(Map<dynamic, dynamic> raw) => {
    for (final entry in raw.entries)
      entry.key.toString(): _cloneJsonValue(entry.value),
  };

  static Uint8List _encodeRecord(Map<String, dynamic> record) =>
      Uint8List.fromList(utf8.encode(jsonEncode(record)));

  static StoreKvEntryDto _encodeEntry(
    String key,
    Map<String, dynamic> record,
  ) => StoreKvEntryDto(key: key, value: _encodeRecord(record));

  Future<bool> _putHistoryNative(
    String key,
    Map<String, dynamic> record,
    int generation,
  ) async {
    if (generation != _generation || !_nativeReady) return false;
    final stored = _cloneJsonMap(record);
    final bytes = _encodeRecord(stored);
    await RustStorageBridge.putKv(table: _histTable, key: key, value: bytes);
    if (generation != _generation || !_nativeReady) return false;
    _historyCache[key] = stored;
    _historyRevision.value++;
    return true;
  }

  Future<bool> _applyHistoryBatchNative({
    Map<String, Map<String, dynamic>> puts = const {},
    List<String> deletes = const [],
    required int generation,
  }) async {
    if (generation != _generation || !_nativeReady) return false;
    if (puts.isEmpty && deletes.isEmpty) return true;
    final clonedPuts = <String, Map<String, dynamic>>{
      for (final entry in puts.entries) entry.key: _cloneJsonMap(entry.value),
    };
    final encodedPuts = [
      for (final entry in clonedPuts.entries)
        _encodeEntry(entry.key, entry.value),
    ];
    await RustStorageBridge.applyBatch(
      table: _histTable,
      puts: encodedPuts,
      deletes: deletes,
    );
    if (generation != _generation || !_nativeReady) return false;
    for (final key in deletes) {
      _historyCache.remove(key);
    }
    _historyCache.addAll(clonedPuts);
    _historyRevision.value++;
    return true;
  }

  Future<bool> _putReadTimeNative(
    String key,
    Map<String, dynamic> record,
    int generation,
  ) async {
    if (generation != _generation || !_nativeReady) return false;
    final stored = _cloneJsonMap(record);
    final bytes = _encodeRecord(stored);
    await RustStorageBridge.putKv(
      table: _readTimeTable,
      key: key,
      value: bytes,
    );
    if (generation != _generation || !_nativeReady) return false;
    _readTimeCache[key] = stored;
    _readTimeRevision.value++;
    return true;
  }

  Future<bool> _applyReadTimeBatchNative({
    Map<String, Map<String, dynamic>> puts = const {},
    List<String> deletes = const [],
    required int generation,
  }) async {
    if (generation != _generation || !_nativeReady) return false;
    if (puts.isEmpty && deletes.isEmpty) return true;
    final clonedPuts = <String, Map<String, dynamic>>{
      for (final entry in puts.entries) entry.key: _cloneJsonMap(entry.value),
    };
    final encodedPuts = [
      for (final entry in clonedPuts.entries)
        _encodeEntry(entry.key, entry.value),
    ];
    await RustStorageBridge.applyBatch(
      table: _readTimeTable,
      puts: encodedPuts,
      deletes: deletes,
    );
    if (generation != _generation || !_nativeReady) return false;
    for (final key in deletes) {
      _readTimeCache.remove(key);
    }
    _readTimeCache.addAll(clonedPuts);
    _readTimeRevision.value++;
    return true;
  }

  Future<bool> _migrateTypedHistory(int generation) async {
    // Copy typed legacy media before a novel can reuse its original key.
    // The originals remain available if a write fails or migration is retried.
    var complete = true;
    for (final key in _rawHistoryKeys.toList()) {
      if (generation != _generation) return false;
      final record = _historyRecord(_rawHistoryGet(key), id: key.toString());
      if (record == null) continue;
      try {
        await _preserveLegacyMedia(record);
      } catch (_) {
        // Saving that media or replacing its key retries the preservation.
        complete = false;
      }
    }
    return complete;
  }

  /// Prunes older records after startup, allowing user writes between chunks.
  Future<void> maintainReadTime() async {
    if (!isInitialized) return;
    final generation = _generation;
    final sp = await SharedPreferences.getInstance();
    if (generation != _generation || !isInitialized) return;
    final day = DateTime.now().toIso8601String().substring(0, 10);
    if (sp.getString(_lastReadTimeSweepKey) == day) return;
    final keys = _rawReadTimeKeys.toList(growable: false);
    const chunkSize = 32;
    for (var start = 0; start < keys.length; start += chunkSize) {
      await Future<void>.delayed(Duration.zero);
      if (generation != _generation || !isInitialized) return;
      await _serialize(
        () => _pruneReadTimeChunk(keys.skip(start).take(chunkSize)),
      );
    }
    if (generation != _generation || !isInitialized) return;
    await _serialize(_trimReadTimeIdentities);
    if (generation != _generation || !isInitialized) return;
    await sp.setString(_lastReadTimeSweepKey, day);
  }

  Future<void> _migrateFromSp(SharedPreferences sp, int generation) async {
    // Retry incomplete migrations without overwriting newer records.
    final history = sp.get('hist');
    if (history is String) {
      try {
        final decoded = jsonDecode(history);
        if (decoded is List) {
          if (_nativeReady) {
            final puts = <String, Map<String, dynamic>>{};
            for (final item in decoded.reversed) {
              final map = _historyRecord(item);
              if (map == null) continue;
              final id = map['id'] as String;
              if (!_historyCache.containsKey(id) && !puts.containsKey(id)) {
                puts[id] = map;
              }
            }
            if (puts.isNotEmpty) {
              final committed = await _applyHistoryBatchNative(
                puts: puts,
                generation: generation,
              );
              if (!committed) return;
              _localHistoryCount = null;
            }
            if (generation != _generation || !_nativeReady) return;
            await sp.remove('hist');
          } else {
            for (final item in decoded.reversed) {
              final map = _historyRecord(item);
              if (map == null) continue;
              final id = map['id'] as String;
              if (!_histBox!.containsKey(id)) await _histBox!.put(id, map);
            }
            await sp.remove('hist');
          }
        }
      } catch (_) {
        // Keep the raw string until all valid records have been written.
      }
    }

    if (generation != _generation) return;
    final readTime = sp.get('read_time_map');
    if (readTime is String) {
      try {
        final decoded = jsonDecode(readTime);
        if (decoded is Map) {
          if (_nativeReady) {
            final puts = <String, Map<String, dynamic>>{};
            for (final entry in decoded.entries) {
              final id = entry.key.toString();
              if (id.isEmpty) continue;
              final days = _readTimeRecord(entry.value);
              if (days.isEmpty) continue;
              final current = _readTimeStorage(puts[id] ?? _readTimeCache[id]);
              final savedDays = _readTimeRecord(current);
              final newDays = _newReadTime(current);
              for (final day in days.entries) {
                final newSeconds = newDays[day.key] ?? 0;
                final oldSeconds = (savedDays[day.key] ?? 0) - newSeconds;
                if (day.value > oldSeconds) {
                  // A retry may backfill old seconds on a day that already has
                  // new reading time. Keep both without importing the old twice.
                  current[day.key] = day.value + newSeconds;
                }
              }
              current[_touchedKey] = DateTime.now().millisecondsSinceEpoch;
              _pruneRecordDays(current);
              puts[id] = current;
            }
            if (puts.isNotEmpty) {
              final committed = await _applyReadTimeBatchNative(
                puts: puts,
                generation: generation,
              );
              if (!committed) return;
            }
            await _trimReadTimeIdentities();
            if (generation != _generation || !_nativeReady) return;
            await sp.remove('read_time_map');
          } else {
            for (final entry in decoded.entries) {
              final id = entry.key.toString();
              if (id.isEmpty) continue;
              final days = _readTimeRecord(entry.value);
              if (days.isEmpty) continue;
              final current = _readTimeStorage(_readTimeBox!.get(id));
              final savedDays = _readTimeRecord(current);
              final newDays = _newReadTime(current);
              for (final day in days.entries) {
                final newSeconds = newDays[day.key] ?? 0;
                final oldSeconds = (savedDays[day.key] ?? 0) - newSeconds;
                if (day.value > oldSeconds) {
                  // A retry may backfill old seconds on a day that already has
                  // new reading time. Keep both without importing the old twice.
                  current[day.key] = day.value + newSeconds;
                }
              }
              current[_touchedKey] = DateTime.now().millisecondsSinceEpoch;
              _pruneRecordDays(current);
              await _readTimeBox!.put(id, current);
            }
            await _trimReadTimeIdentities();
            await sp.remove('read_time_map');
          }
        }
      } catch (_) {
        // A later launch can finish a partially written migration.
      }
    }
  }

  List<Map<String, dynamic>> historySnapshot() {
    if (!isInitialized) return const [];
    final byIdentity = <(String, String), Map<String, dynamic>>{};
    for (final key in _rawHistoryKeys) {
      final record = _historyRecord(_rawHistoryGet(key), id: key.toString());
      if (record == null) continue;
      final identity = _historyIdentity(record);
      final previous = byIdentity[identity];
      final scoped = record['contentId'] != null;
      final previousScoped = previous?['contentId'] != null;
      final time = (record['time'] as num?) ?? 0;
      final previousTime = (previous?['time'] as num?) ?? 0;
      if (previous == null ||
          (scoped && !previousScoped) ||
          (scoped == previousScoped && time > previousTime)) {
        byIdentity[identity] = record;
      }
    }
    final values = byIdentity.values.toList();
    // Sort by time descending (newest first)
    values.sort((a, b) {
      final ta = (a['time'] as num?)?.toInt() ?? 0;
      final tb = (b['time'] as num?)?.toInt() ?? 0;
      return tb.compareTo(ta);
    });
    return values;
  }

  Future<List<Map<String, dynamic>>> history() async => historySnapshot();

  /// Sync applies only if the caller's captured local data is still current.
  /// The normal write queue prevents a playback save interleaving this batch.
  Future<bool> applySyncedRecords({
    required List<Map<String, dynamic>> history,
    required bool Function(List<Map<String, dynamic>>) acceptsCurrent,
  }) {
    final isNative = _nativeReady;
    final generation = _generation;
    return _serializeResult(() async {
      if (isNative && (generation != _generation || !_nativeReady)) {
        throw StateError('历史尚未初始化');
      }
      if (!acceptsCurrent(historySnapshot())) return false;
      final oldKeys = <dynamic>[];
      for (final key in _rawHistoryKeys) {
        final record = _historyRecord(_rawHistoryGet(key), id: key.toString());
        if (record != null) {
          final (_, contentId) = _historyIdentity(record);
          if (!contentId.startsWith('local_')) {
            oldKeys.add(key);
          }
        }
      }
      final writes = <String, Map<String, dynamic>>{};
      // Reserve novel identities first; colliding media keep a scoped key.
      final ordered = [...history]
        ..sort(
          (a, b) => (a['kind'] == 'book' ? 0 : 1).compareTo(
            b['kind'] == 'book' ? 0 : 1,
          ),
        );
      for (final entry in ordered) {
        final kind = entry['kind'] as String, id = entry['id'] as String;
        var key = kind == 'audio' || kind == 'manga' ? '$kind:$id' : id;
        if (writes.containsKey(key)) key = '$kind:$id';
        writes[key] = {...entry, 'id': key, if (key != id) 'contentId': id};
      }
      if (_nativeReady) {
        final deletes = [
          for (final key in oldKeys)
            if (!writes.containsKey(key)) key.toString(),
        ];
        if (writes.isNotEmpty || deletes.isNotEmpty) {
          final committed = await _applyHistoryBatchNative(
            puts: writes,
            deletes: deletes,
            generation: generation,
          );
          if (!committed) throw StateError('历史尚未初始化');
          _localHistoryCount = null;
        }
        return true;
      }
      _localHistoryCount = null;
      if (writes.isNotEmpty) await _histBox!.putAll(writes);
      await _histBox!.deleteAll(oldKeys.where((k) => !writes.containsKey(k)));
      await _histBox!.flush();
      return true;
    });
  }

  /// Queue the snapshot behind saves already submitted to the store.
  Future<List<Map<String, dynamic>>> backupSnapshot() =>
      _serializeResult(() async => historySnapshot());

  /// Imports validated content IDs, keeping every existing local record.
  /// Do not call addHistory here: its normal retention sweep would delete
  /// local entries midway through restoring a larger backup.
  Future<int> mergeBackup({
    required List<Map<String, dynamic>> history,
  }) {
    final guard = ReadingDataWriteGuard(this);
    final isNative = _nativeReady;
    final generation = _generation;
    return _serializeResult(() async {
      if (isNative && (generation != _generation || !_nativeReady)) {
        throw StateError('历史尚未初始化');
      }
      if (!guard.canWriteHistory) throw StateError('历史已清理，请重新导入');
      final identities = historySnapshot().map(_historyIdentity).toSet();
      var addedHistory = 0;
      if (_nativeReady) {
        final puts = <String, Map<String, dynamic>>{};
        for (final entry in history) {
          final kind = entry['kind'] as String;
          final contentId = (entry['contentId'] ?? entry['id']).toString();
          final identity = (kind, contentId);
          final key = historyStorageKeyFor(contentId, kind);
          if (identities.contains(identity) ||
              _historyCache.containsKey(key) ||
              puts.containsKey(key)) {
            continue;
          }
          puts[key] = {
            ...entry,
            'id': key,
            if (key != contentId) 'contentId': contentId,
          };
          identities.add(identity);
          addedHistory++;
        }
        if (puts.isNotEmpty) {
          final committed = await _applyHistoryBatchNative(
            puts: puts,
            generation: generation,
          );
          if (!committed) throw StateError('历史尚未初始化');
          _localHistoryCount = null;
        }
        return addedHistory;
      }
      for (final entry in history) {
        final kind = entry['kind'] as String;
        final contentId = (entry['contentId'] ?? entry['id']).toString();
        final identity = (kind, contentId);
        final key = historyStorageKeyFor(contentId, kind);
        // A bare book key may also be occupied by another kind. Do not
        // overwrite it or invoke legacy statistics migration during restore.
        if (identities.contains(identity) || _histBox!.containsKey(key)) {
          continue;
        }
        await _histBox!.put(key, {
          ...entry,
          'id': key,
          if (key != contentId) 'contentId': contentId,
        });
        identities.add(identity);
        addedHistory++;
      }
      _localHistoryCount = null;
      await _histBox!.flush();
      return addedHistory;
    });
  }

  /// Import only novels. Older history-only imports receive missing metadata
  /// and chapter IDs; a newer local reading position always wins.
  Future<int> mergeFanqie(List<Map<String, dynamic>> records) {
    final guard = ReadingDataWriteGuard(this);
    final isNative = _nativeReady;
    final generation = _generation;
    return _serializeResult(() async {
      if (isNative && (generation != _generation || !_nativeReady)) {
        throw StateError('历史尚未初始化');
      }
      if (!guard.canWriteHistory) throw StateError('历史已清理，请重新导入');
      var changed = 0;
      final puts = _nativeReady ? <String, Map<String, dynamic>>{} : null;
      for (final incoming in records) {
        final id = incoming['id'] as String;
        final previous = _historyRecord(
          puts != null ? (puts[id] ?? _historyCache[id]) : _histBox!.get(id),
          id: id,
        );
        if (previous != null && previous['kind'] != 'book') continue;
        final next = <String, dynamic>{...?previous};
        final hasPosition =
            previous?['chapterId'] != null ||
            previous?['episode'] != null ||
            previous?['positionVersion'] != null;
        final newerLocal =
            hasPosition &&
            ((previous?['time'] as num?) ?? 0) >= (incoming['time'] as int);
        for (final entry in incoming.entries) {
          if (const ['title', 'cover', 'author', 'ep'].contains(entry.key)) {
            if (entry.key == 'ep' && newerLocal) continue;
            if (entry.value is String && (entry.value as String).isNotEmpty) {
              next[entry.key] = entry.value;
            }
          } else if (!newerLocal ||
              const [
                'id',
                'bookId',
                'kind',
                'fanqieImported',
              ].contains(entry.key)) {
            next[entry.key] = entry.value;
          }
        }
        if (!newerLocal && incoming['chapterId'] != null) {
          // Official paragraph offsets have different semantics from local
          // rendered offsets. Resume at the imported chapter's beginning.
          for (final field in [
            'position',
            'maxScroll',
            'textOffset',
            'positionVersion',
          ]) {
            next.remove(field);
          }
        }
        final clean = _historyRecord(next, id: id);
        if (clean == null) continue;
        if (puts != null) {
          puts[id] = clean;
        } else {
          await _histBox!.put(id, clean);
        }
        changed++;
      }
      if (puts != null) {
        if (puts.isNotEmpty) {
          final committed = await _applyHistoryBatchNative(
            puts: puts,
            generation: generation,
          );
          if (!committed) throw StateError('历史尚未初始化');
          _localHistoryCount = null;
        }
        return changed;
      }
      _localHistoryCount = null;
      await _histBox!.flush();
      return changed;
    });
  }

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async {
    if (_nativeReady) return _historyRecord(_historyCache[id], id: id);
    final box = _histBox;
    if (box == null || !box.isOpen) return null;
    return _historyRecord(box.get(id), id: id);
  }

  @override
  Future<void> addHistory(Map<String, dynamic> entry) {
    final isNative = _nativeReady;
    final generation = _generation;
    return _serialize(() async {
      if (isNative && (generation != _generation || !_nativeReady)) return;
      await _addHistoryInWrite(entry, generation);
    });
  }

  /// Bound for imported history. Imported records are kept until the user
  /// deletes them, but without a cap a 10k-record import would leave the
  /// history box unbounded. The import service already refuses more than
  /// 10000 history records, so this cap never deletes a legitimate import;
  /// it only bounds what can accumulate through restores or direct writes.
  static const _importedHistoryCap = 10000;

  Future<void> _addHistoryInWrite(
    Map<String, dynamic> entry,
    int generation,
  ) async {
    final record = _historyRecord(entry);
    if (record == null) return;
    final id = record['id'] as String;

    final originalId = record['contentId']?.toString() ?? id;
    final previous = _historyRecord(
      _rawHistoryGet(originalId),
      id: originalId,
    );
    if (previous != null &&
        (record['contentId'] != null || previous['kind'] != record['kind'])) {
      await _preserveLegacyMediaInWrite(previous);
      if (_nativeReady && generation != _generation) return;
    }

    final existing = _rawHistoryGet(id);
    if (existing is Map && existing['fanqieImported'] == true) {
      record['fanqieImported'] = true;
    }
    if (_nativeReady) {
      final committed = await _putHistoryNative(id, record, generation);
      if (!committed) return;
    } else {
      await _histBox!.put(id, record);
    }
    _noteHistoryWrite(existing, record);
    if (!keepHistoryForSync) await _trimHistory(id, record);
  }

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) {
    final isNative = _nativeReady;
    final generation = _generation;
    return _serialize(() async {
      if (isNative && (generation != _generation || !_nativeReady)) return;
      final map = _historyRecord(_rawHistoryGet(id), id: id);
      // Partial novel updates cannot establish their kind after a failed insert.
      // Scoped media first copies its legacy record, then updates the scoped key.
      if (map != null && _legacyMediaKey(map) == null) {
        map['episode'] = episode;
        map['progress'] = progress;
        if (chapterId != null) map['chapterId'] = chapterId;
        if (position != null) map['position'] = position;
        if (maxScroll != null) map['maxScroll'] = maxScroll;
        map['time'] = DateTime.now().millisecondsSinceEpoch;
        final sanitized = _historyRecord(map);
        if (sanitized == null) return;
        if (_nativeReady) {
          await _putHistoryNative(id, sanitized, generation);
        } else {
          await _histBox!.put(id, sanitized);
        }
      }
    });
  }

  /// 删除单条观看记录（最近页的编辑/删除，官方 `w0.I0()` 调删除接口后
  /// 本地也要去掉）。返回是否真的删掉了一条。
  ///
  /// 只按 **contentId/kind** 精确匹配，不碰其它记录——工单要求
  /// 「保护未选中的历史记录」。
  Future<bool> removeHistoryEntry(String contentId, String kind) async {
    if (contentId.isEmpty) return false;
    final isNative = _nativeReady;
    final generation = _generation;
    return _serializeResult(() async {
      if (isNative && (generation != _generation || !_nativeReady)) {
        return false;
      }
      final keys = <dynamic>[];
      for (final key in _rawHistoryKeys) {
        final record = _historyRecord(_rawHistoryGet(key), id: key.toString());
        if (record == null) continue;
        if (_historyIdentity(record) == (kind, contentId)) {
          keys.add(key);
        }
      }
      if (keys.isEmpty) return false;
      if (_nativeReady) {
        final committed = await _applyHistoryBatchNative(
          deletes: [for (final key in keys) key.toString()],
          generation: generation,
        );
        if (!committed) return false;
        _localHistoryCount = null;
        return true;
      }
      await _histBox!.deleteAll(keys);
      _localHistoryCount = null;
      return true;
    });
  }

  /// 批量删除（编辑模式的「删除」）。返回删除条数。
  Future<int> removeHistoryEntries(
    Iterable<({String contentId, String kind})> targets,
  ) async {
    final wanted = targets
        .where((target) => target.contentId.isNotEmpty)
        .map((target) => (target.kind, target.contentId))
        .toSet();
    if (wanted.isEmpty) return 0;
    final isNative = _nativeReady;
    final generation = _generation;
    return _serializeResult(() async {
      if (isNative && (generation != _generation || !_nativeReady)) return 0;
      final keys = <dynamic>[];
      for (final key in _rawHistoryKeys) {
        final record = _historyRecord(_rawHistoryGet(key), id: key.toString());
        if (record == null) continue;
        if (wanted.contains(_historyIdentity(record))) keys.add(key);
      }
      if (keys.isEmpty) return 0;
      if (_nativeReady) {
        final committed = await _applyHistoryBatchNative(
          deletes: [for (final key in keys) key.toString()],
          generation: generation,
        );
        if (!committed) return 0;
        _localHistoryCount = null;
        return keys.length;
      }
      await _histBox!.deleteAll(keys);
      _localHistoryCount = null;
      return keys.length;
    });
  }

  Future<void> clearHistory() {
    // Invalidate delayed wrapper saves synchronously, before they can enqueue.
    ReadingDataWriteGuard._forStore(this).history++;
    final isNative = _nativeReady;
    final storeGen = _generation;
    return _serialize(() async {
      if (isNative && (storeGen != _generation || !_nativeReady)) return;
      final preferences = await SharedPreferences.getInstance();
      await _removeLegacySource(preferences, 'hist');
      if (_nativeReady) {
        if (storeGen != _generation) return;
        await RustStorageBridge.clearTable(table: _histTable);
        if (storeGen != _generation || !_nativeReady) return;
        _historyCache.clear();
        _localHistoryCount = null;
        _historyRevision.value++;
        return;
      }
      await _histBox!.clear();
      _localHistoryCount = null;
    });
  }

  /// Removes saved history together with the per-day reading/playback time
  /// shown on the statistics page.
  Future<void> clearReadingData() {
    final generation = ReadingDataWriteGuard._forStore(this);
    generation.history++;
    generation.readTime++;
    final isNative = _nativeReady;
    final storeGen = _generation;
    // One queue keeps newer statistics behind the clear as well as history.
    // Legacy preservation can touch both boxes, so separate queues can cycle.
    return _serialize(() async {
      if (isNative && (storeGen != _generation || !_nativeReady)) return;
      final preferences = await SharedPreferences.getInstance();
      await _removeLegacySource(preferences, 'hist');
      await _removeLegacySource(preferences, 'read_time_map');
      if (_nativeReady) {
        if (storeGen != _generation) return;
        await RustStorageBridge.applyMultiBatch(
          ops: const [
            StoreTableBatchDto(
              table: _histTable,
              puts: <StoreKvEntryDto>[],
              deletes: <String>[],
              clearFirst: true,
            ),
            StoreTableBatchDto(
              table: _readTimeTable,
              puts: <StoreKvEntryDto>[],
              deletes: <String>[],
              clearFirst: true,
            ),
          ],
        );
        if (storeGen != _generation || !_nativeReady) return;
        _historyCache.clear();
        _readTimeCache.clear();
        _localHistoryCount = null;
        _historyRevision.value++;
        _readTimeRevision.value++;
        return;
      }
      await _histBox!.clear();
      _localHistoryCount = null;
      await _readTimeBox!.clear();
    });
  }

  // Note: Clear retained migration sources before Hive so a restart cannot
  // resurrect deleted data; see
  // .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md.
  Future<void> _removeLegacySource(
    SharedPreferences preferences,
    String key,
  ) async {
    // remove() updates the preferences cache even if its platform write fails.
    // Always retry the disk deletion; containsKey() is not proof it succeeded.
    if (!await preferences.remove(key)) {
      throw StateError('无法清除旧阅读数据，请重试');
    }
  }

  /// The shelf only needs one day. For migrated or over-window data use the
  /// full normalization path, including legacy allocations and retention.
  int readMinutesOn(DateTime date) {
    if (!isInitialized) return 0;
    final day = formatReadingDayKey(date);
    var seconds = 0.0;
    for (final key in _rawReadTimeKeys) {
      final raw = _rawReadTimeGet(key);
      if (raw is! Map) continue;
      if (key is! String ||
          raw.length > readTimeRetentionDays ||
          _hasAllocation(raw)) {
        return _normalizedMinutesOn(day);
      }
      final value = _finiteNumber(raw[day]);
      if (value != null && value > 0) seconds += value.toDouble();
    }
    if (_legacyHistoryRecords.isNotEmpty) return _normalizedMinutesOn(day);
    return seconds ~/ 60;
  }

  int _normalizedMinutesOn(String day) {
    var seconds = 0.0;
    for (final days in readTimeSnapshot().values) {
      seconds += days[day] ?? 0;
    }
    return seconds ~/ 60;
  }

  /// Reduce ordinary rows directly. Cross-record allocations and retention
  /// must be resolved before summing, so use the canonical snapshot there.
  ReadTimeSummary readTimeSummary() {
    final summary = ReadTimeSummary._({});
    if (!isInitialized) return summary;
    ReadTimeSummary normalized() => ReadTimeSummary.fromSnapshot(
      readTimeSnapshot(),
      readTimeKindSnapshot(),
    );
    if (_legacyHistoryRecords.isNotEmpty) return normalized();
    for (final key in _rawReadTimeKeys) {
      final raw = _rawReadTimeGet(key);
      if (raw is! Map) continue;
      if (key is! String ||
          raw.length > readTimeRetentionDays ||
          _hasAllocation(raw) ||
          !summary._addStored(key, raw)) {
        return normalized();
      }
    }
    return summary;
  }

  Map<String, Map<String, double>> readTimeSnapshot() {
    if (!isInitialized) return const {};
    final out = <String, Map<String, double>>{};
    var hasAllocations = false;
    for (final key in _rawReadTimeKeys) {
      final raw = _rawReadTimeGet(key);
      if (raw is Map && _hasAllocation(raw)) hasAllocations = true;
      final days = _readTimeRecord(raw);
      if (days.isNotEmpty) out[key.toString()] = days;
    }

    if (hasAllocations) {
      // A saved baseline assigns old seconds to their media without deleting
      // the original data. Future novel seconds at the original ID remain its
      // own time, and retrying migration never adds the baseline twice.
      for (final key in _rawReadTimeKeys) {
        final allocation = _legacyTimeAllocation(_rawReadTimeGet(key));
        if (allocation == null) continue;
        _addDays(
          out,
          key.toString(),
          _visibleLegacyDays(_rawReadTimeGet(key)),
        );
      }
      for (final entry in _allocationBaselines().entries) {
        final sourceId = entry.key;
        // The source may have been evicted and then recreated for a novel. Only
        // its old component can belong to an allocation; fresh seconds survive.
        final oldDays = _readTimeRecord(_rawReadTimeGet(sourceId));
        _subtractDays(oldDays, _newReadTime(_rawReadTimeGet(sourceId)));
        final deductible = <String, double>{
          for (final day in entry.value.entries)
            if ((oldDays[day.key] ?? 0) > 0)
              day.key: day.value.clamp(0, oldDays[day.key]!).toDouble(),
        };
        _subtractDays(out[sourceId], deductible);
        if (out[sourceId]?.isEmpty ?? false) out.remove(sourceId);
      }
    }

    // Records written by an older version can exist before init's migration
    // or before their first save. Normalize their statistics immediately.
    for (final (id, target) in _legacyHistoryRecords) {
      final remaining = out[id];
      if (remaining == null) continue;
      final days = Map<String, double>.from(remaining);
      _subtractDays(days, _newReadTime(_rawReadTimeGet(id)));
      _addDays(out, target, days);
      _subtractDays(remaining, days);
      if (remaining.isEmpty) out.remove(id);
    }
    // A migrated identity can merge an allocation with its own days; cap the
    // user-visible window so every identity reports at most the retention.
    out.updateAll((_, days) => _keepNewestDays(days));
    return out;
  }

  Future<Map<String, Map<String, double>>> readTimeMap() async =>
      readTimeSnapshot();

  /// The media kind recorded with each read-time identity, when known. Used by
  /// statistics to open read-time-only rows with the right content type.
  Map<String, String> readTimeKindSnapshot() {
    if (!isInitialized) return const {};
    final out = <String, String>{};
    for (final key in _rawReadTimeKeys) {
      final raw = _rawReadTimeGet(key);
      final kind = raw is Map ? raw[_kindKey] : null;
      if (kind is String && kind.trim().isNotEmpty) {
        out[key.toString()] = kind.trim();
      }
    }
    return out;
  }

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) {
    if (!seconds.isFinite || seconds <= 0 || bookId.isEmpty) {
      return Future<void>.value();
    }
    final day = formatReadingDayKey(at ?? DateTime.now());
    final isNative = _nativeReady;
    final generation = _generation;
    return _serialize(() async {
      if (isNative && (generation != _generation || !_nativeReady)) return;
      final history = _historyRecord(_rawHistoryGet(bookId), id: bookId);
      final legacy = history != null && _legacyMediaKey(history) != null;
      final newTime = !legacy || history['kind'] != kind;
      if (legacy && newTime) {
        // This callback already owns the queue. Preserve directly so a failed
        // history insert cannot make new novel seconds part of the old media.
        await _preserveLegacyMediaInWrite(history);
        if (_nativeReady && generation != _generation) return;
      }
      // Storage already gives us independent, sanitized day maps.
      final perBook = _readTimeStorage(_rawReadTimeGet(bookId));
      perBook[day] = (perBook[day] as double? ?? 0) + seconds;
      final kindLabel = kind.trim();
      if (kindLabel.isNotEmpty) perBook[_kindKey] = kindLabel;
      if (newTime) {
        final stored = perBook[_newTimeKey];
        final newDays = stored is Map<String, double>
            ? stored
            : <String, double>{};
        newDays[day] = (newDays[day] ?? 0) + seconds;
        // Persist the counter and its classification atomically.
        perBook[_newTimeKey] = newDays;
      }
      perBook[_touchedKey] = (at ?? DateTime.now()).millisecondsSinceEpoch;
      _pruneRecordDays(perBook);
      if (_nativeReady) {
        final committed = await _putReadTimeNative(bookId, perBook, generation);
        if (!committed) return;
      } else {
        await _readTimeBox!.put(bookId, perBook);
      }
      await _trimReadTimeIdentities();
    });
  }

  static (String, String) _historyIdentity(Map<String, dynamic> record) =>
      (record['kind']?.toString() ?? 'book',
        (record['contentId'] ?? record['id']).toString());

  static num _historyTime(Map<String, dynamic> record) =>
      (record['time'] as num?) ?? 0;

  static Map<String, dynamic>? _historyRecord(dynamic raw, {String? id}) {
    if (raw is! Map) return null;
    final record = <String, dynamic>{
      for (final entry in raw.entries)
        if (entry.key is String)
          entry.key as String: _cloneJsonValue(entry.value),
    };
    final recordId = id ?? record['id']?.toString();
    if (recordId == null || recordId.isEmpty) return null;
    record['id'] = recordId;
    for (final key in [
      'time',
      'episode',
      'position',
      'maxScroll',
      'progress',
    ]) {
      final number = _finiteNumber(record[key]);
      if (number == null || number < 0) {
        record.remove(key);
      } else if (key == 'time') {
        // DateTime cannot represent timestamps beyond this range.
        record[key] = number <= kMaxJsDateMs ? number.toInt() : 0;
      } else if (key == 'episode') {
        record[key] = number.toInt();
      } else {
        record[key] = key == 'progress'
            ? number.clamp(0, 1).toDouble()
            : number.toDouble();
      }
    }
    return record;
  }
}
