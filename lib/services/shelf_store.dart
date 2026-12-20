import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../models/value_guards.dart';
import '../src/rust/storage_audio_dto.dart';
import 'app_log.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';

/// One 加入书架 record.
class ShelfRecord {
  final MediaItem item;
  final DateTime addedAt;
  final int? manualOrder;
  final bool? finishedOverride;

  const ShelfRecord({
    required this.item,
    required this.addedAt,
    this.manualOrder,
    this.finishedOverride,
  });
}

/// The device-local 加入书架 collection.
///
/// The official client keeps this on the account: the shelf's 书架 tab lists
/// the favourites that sync across devices, and the detail page reaches it through
/// 追剧. The backend has no favourites endpoint and this app has no login, so the
/// shelf is a Hive box next to the reading history instead. Records carry the
/// same fields the history does, so one set of cards renders both.
///
/// Note: 官方把「加入书架 / 追剧」存在账号上，这里退化为本地集合；理由与被否掉的
/// 方案见 .agents/notes/implemented/feature/2026-09-20-official-bookshelf.md
class ShelfStore {
  ShelfStore._();

  static final ShelfStore instance = ShelfStore._();

  static const boxName = 'shelf';
  static const String _table = 'shelf_records';

  Box<dynamic>? _box;
  bool _nativeReady = false;
  final Map<String, Map<String, dynamic>> _cache =
      <String, Map<String, dynamic>>{};
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);
  Future<void>? _initializing;
  Future<void> _writes = Future<void>.value();
  int _generation = 0;

  /// Bumps on every write; the shelf page rebuilds from it.
  ValueListenable<int> get listenable => _revision;

  /// 书架写入的回调。由 `main.dart` 接到番茄账号的推送（对齐官方：书架就是
  /// 账号上的东西，加一本就上行一次）。
  ///
  /// 用回调而不是直接调 `FanqieAccountService`：`shelf_store` 是被上十处引用的
  /// 底层存储，让它反过来依赖账号服务会把「本地书架能独立工作」这个前提拆掉，
  /// 也会在测试里拉进整个网络栈。
  ///
  /// `added` 与 `removed` 是本次变动的番茄来源书 id（本地导入书不在内）。
  static void Function(List<String> added, List<String> removed)?
  onRemoteChange;

  bool get isReady => _nativeReady || _box?.isOpen == true;

  /// The box, but only while it is usable. A closed box (Hive.close() between
  /// test cases, a failed reopen) reads as "no local shelf" instead of throwing
  /// out of every card on the page.
  Box<dynamic>? get _openBox {
    if (_nativeReady) return null;
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  @visibleForTesting
  void resetForTest() {
    _generation++;
    _initializing = null;
    _writes = Future<void>.value();
    _nativeReady = false;
    _box = null;
    _cache.clear();
    _revision.value = 0;
  }

  /// The stable key of one shelf entry.
  static String keyFor(String kind, String id) =>
      ShelfIdentity.storageKeyFor(kind, id);

  static String keyOf(MediaItem item) => ShelfIdentity.storageKeyOf(item);

  /// The identity without the `shelf_v1:` storage prefix.
  static String contentKeyOf(MediaItem item) =>
      ShelfIdentity.contentKeyOf(item);

  Future<void> init() {
    if (isReady) return Future<void>.value();
    return _initializing ??= _initImpl().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _initImpl() async {
    final generation = _generation;
    if (await RustStorageBridge.ensureInitialized()) {
      await RustStorageBridge.ensureStoreMigrated(
        boxName,
        _collectLegacyEntries,
        table: _table,
      );
      final entries = await RustStorageBridge.listPrefix(
        table: _table,
        prefix: '',
      );
      if (generation != _generation) return;
      final hydrated = <String, Map<String, dynamic>>{};
      for (final entry in entries) {
        final decoded = _decodeNativeEntry(entry.value);
        if (decoded != null) {
          hydrated[entry.key] = decoded;
        }
      }
      _cache
        ..clear()
        ..addAll(hydrated);
      _box = null;
      _nativeReady = true;
      _revision.value++;
      return;
    }
    final box = await EncryptedHive.openBox<dynamic>(Hive, boxName);
    if (generation != _generation) return;
    _box = box;
    _revision.value++;
  }

  static Future<List<StoreKvEntryDto>> _collectLegacyEntries() async {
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
        final normalized = _toJsonMap(raw);
        if (normalized == null) continue;
        try {
          entries.add(_encodeEntry(key.toString(), normalized));
        } catch (error, stack) {
          AppLog.w('shelf', '迁移书架记录失败，已跳过无法编码的条目', error: error, stack: stack);
        }
      }
      return entries;
    } finally {
      if (!alreadyOpen && box.isOpen) {
        await box.close();
      }
    }
  }

  static Map<String, dynamic>? _decodeNativeEntry(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (error, stack) {
      AppLog.w('shelf', '读取书架记录失败，已跳过损坏条目', error: error, stack: stack);
    }
    return null;
  }

  static Map<String, dynamic>? _toJsonMap(Map<dynamic, dynamic> raw) {
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) return null;
      result[key] = _toJsonValue(entry.value);
    }
    return result;
  }

  static dynamic _toJsonValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _toJsonValue(entry.value),
      };
    }
    if (value is List) {
      return [for (final item in value) _toJsonValue(item)];
    }
    return value;
  }

  static Uint8List _encodeRecord(Map<String, dynamic> record) =>
      Uint8List.fromList(utf8.encode(jsonEncode(record)));

  static StoreKvEntryDto _encodeEntry(
    String key,
    Map<String, dynamic> record,
  ) => StoreKvEntryDto(key: key, value: _encodeRecord(record));

  static Future<void> _applyBatch({
    Map<String, Map<String, dynamic>> puts = const {},
    List<String> deletes = const [],
  }) => RustStorageBridge.applyBatch(
    table: _table,
    puts: [
      for (final entry in puts.entries) _encodeEntry(entry.key, entry.value),
    ],
    deletes: deletes,
  );

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final work = _writes.catchError((Object _) {}).then((_) => action());
    _writes = work.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return work;
  }

  Map<dynamic, dynamic>? _rawGet(String key) {
    if (_nativeReady) return _cache[key];
    final value = _openBox?.get(key);
    return value is Map ? value : null;
  }

  bool contains(String kind, String id) {
    final key = keyFor(kind, id);
    if (_nativeReady) return _cache.containsKey(key);
    return _openBox?.get(key) is Map;
  }

  bool containsItem(MediaItem item) {
    final key = keyOf(item);
    if (_nativeReady) return _cache.containsKey(key);
    return _openBox?.get(key) is Map;
  }

  /// Newest first. Callers that need the official ordering (置顶 → 最近阅读)
  /// sort further; this is only the storage order.
  List<ShelfRecord> records() {
    final Iterable<dynamic> values;
    if (_nativeReady) {
      values = _cache.values;
    } else {
      final box = _openBox;
      if (box == null) return const [];
      values = box.keys.map(box.get);
    }
    final records = <ShelfRecord>[];
    for (final raw in values) {
      if (raw is! Map) continue;
      final item = _itemFrom(raw);
      if (item == null) continue;
      records.add(
        ShelfRecord(
          item: item,
          addedAt: _addedAt(raw),
          manualOrder: raw['manualOrder'] is int ? raw['manualOrder'] : null,
          finishedOverride: raw['finishedOverride'] is bool
              ? raw['finishedOverride']
              : null,
        ),
      );
    }
    records.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return records;
  }

  /// Adds the item, or removes it when it is already on the shelf.
  /// Returns true when the item is on the shelf afterwards.
  Future<bool> toggle(MediaItem item) async {
    if (_nativeReady) {
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return false;
        final key = keyOf(item);
        if (_cache.containsKey(key)) {
          await RustStorageBridge.deleteKv(table: _table, key: key);
          if (generation != _generation || !_nativeReady) return false;
          _cache.remove(key);
          _revision.value++;
          _notifyRemote(const [], [item]);
          return false;
        }
        final next = _recordOf(item, DateTime.now());
        await RustStorageBridge.putKv(
          table: _table,
          key: key,
          value: _encodeRecord(next),
        );
        if (generation != _generation || !_nativeReady) return false;
        _cache[key] = next;
        _revision.value++;
        _notifyRemote([item], const []);
        return true;
      });
    }
    final box = _openBox;
    if (box == null) return false;
    final key = keyOf(item);
    if (box.get(key) is Map) {
      await box.delete(key);
      _revision.value++;
      _notifyRemote(const [], [item]);
      return false;
    }
    await box.put(key, _recordOf(item, DateTime.now()));
    _revision.value++;
    _notifyRemote([item], const []);
    return true;
  }

  Future<void> add(MediaItem item) async {
    if (_nativeReady) {
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return;
        final key = keyOf(item);
        final next = _recordOf(item, DateTime.now());
        await RustStorageBridge.putKv(
          table: _table,
          key: key,
          value: _encodeRecord(next),
        );
        if (generation != _generation || !_nativeReady) return;
        _cache[key] = next;
        _revision.value++;
        _notifyRemote([item], const []);
      });
    }
    final box = _openBox;
    if (box == null) return;
    await box.put(keyOf(item), _recordOf(item, DateTime.now()));
    _revision.value++;
    _notifyRemote([item], const []);
  }

  Future<void> removeKeys(Iterable<String> keys) async {
    if (_nativeReady) {
      final known = keys.toSet();
      if (known.isEmpty) return;
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return;
        final deletes = <String>[
          for (final key in known)
            if (_cache.containsKey(key)) key,
        ];
        if (deletes.isEmpty) return;
        // 先把要删的记录取出来：推送需要 id，删除后就取不到了。
        final removed = <MediaItem>[
          for (final key in deletes)
            if (_cache[key] case final raw?) ?_itemFrom(raw),
        ];
        await _applyBatch(deletes: deletes);
        if (generation != _generation || !_nativeReady) return;
        for (final key in deletes) {
          _cache.remove(key);
        }
        _revision.value++;
        _notifyRemote(const [], removed);
      });
    }
    final box = _openBox;
    if (box == null) return;
    final known = keys.toSet();
    if (known.isEmpty) return;
    // 先把要删的记录取出来：推送需要 id，删除后就取不到了。
    final removed = <MediaItem>[
      for (final key in known)
        if (box.get(key) case final Map<dynamic, dynamic> raw) ?_itemFrom(raw),
    ];
    await box.deleteAll(known.where(box.containsKey));
    _revision.value++;
    _notifyRemote(const [], removed);
  }

  /// 把一次书架变动交给上行的推送（见 [onRemoteChange]）。
  ///
  /// 只报纯数字 id 的书：本地导入书在番茄没有记录，推过去只会 404。
  /// 推送失败不能影响本地写入，所以这里不 await 也不抛。
  static void _notifyRemote(List<MediaItem> added, List<MediaItem> removed) {
    final notify = onRemoteChange;
    if (notify == null) return;
    List<String> ids(List<MediaItem> items) => [
      for (final item in items)
        if (!item.id.startsWith('local_') && isAsciiDigits(item.id)) item.id,
    ];
    final addIds = ids(added);
    final removeIds = ids(removed);
    if (addIds.isEmpty && removeIds.isEmpty) return;
    notify(addIds, removeIds);
  }

  /// 撤销「移出书架」：把记录按**原 addedAt** 写回（`_recordOf` 含 addedAt
  /// 字段，schema 不变）。页面在移出前把选中的 [ShelfRecord] 暂存在内存
  /// 闭包里，SnackBar 撤销时调这里恢复。
  ///
  /// 仅内存级：进程死亡即失效，诚实不做伪恢复。
  Future<void> restoreAll(Iterable<ShelfRecord> records) async {
    if (_nativeReady) {
      final restored = records.toList(growable: false);
      if (restored.isEmpty) return;
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return;
        final updates = <String, Map<String, dynamic>>{};
        for (final record in restored) {
          final key = keyOf(record.item);
          updates[key] = _recordOf(
            record.item,
            record.addedAt,
            record,
            updates[key] ?? _cache[key],
          );
        }
        await _applyBatch(puts: updates);
        if (generation != _generation || !_nativeReady) return;
        _cache.addAll(updates);
        _revision.value++;
        _notifyRemote([for (final record in restored) record.item], const []);
      });
    }
    final box = _openBox;
    if (box == null) return;
    final restored = records.toList(growable: false);
    var wrote = false;
    for (final record in restored) {
      await box.put(
        keyOf(record.item),
        _recordOf(record.item, record.addedAt, record),
      );
      wrote = true;
    }
    if (wrote) {
      _revision.value++;
      _notifyRemote([for (final record in restored) record.item], const []);
    }
  }

  Future<void> clear() async {
    if (_nativeReady) {
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return;
        await RustStorageBridge.clearTable(table: _table);
        if (generation != _generation || !_nativeReady) return;
        _cache.clear();
        _revision.value++;
      });
    }
    final box = _openBox;
    if (box == null) return;
    await box.clear();
    _revision.value++;
  }

  /// The check and putAll are synchronous up to the first await, so another
  /// shelf action cannot slip between the check and Hive's in-memory update.
  Future<int> mergeBackup(Iterable<ShelfRecord> records) async {
    if (_nativeReady) {
      final snapshot = records.toList(growable: false);
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        final missing = <String, Map<String, dynamic>>{};
        for (final record in snapshot) {
          final key = keyOf(record.item);
          if (_cache.containsKey(key)) continue;
          missing[key] = _recordOf(record.item, record.addedAt, record);
        }
        if (missing.isEmpty) return 0;
        await _applyBatch(puts: missing);
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        _cache.addAll(missing);
        _revision.value++;
        return missing.length;
      });
    }
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final missing = {
      for (final record in records)
        if (box.get(keyOf(record.item)) is! Map)
          keyOf(record.item): _recordOf(record.item, record.addedAt, record),
    };
    if (missing.isEmpty) {
      // A retry after a failed flush must still retry durable persistence.
      await box.flush();
      return 0;
    }
    try {
      await box.putAll(missing);
      await box.flush();
    } finally {
      // A failed disk write can still have changed part of the visible box.
      _revision.value++;
    }
    return missing.length;
  }

  /// Reuses the same shelf keys and card model. Enrich existing cards while
  /// preserving the user's local shelf ordering and collection membership.
  Future<int> mergeFanqie(Iterable<ShelfRecord> records) async {
    if (_nativeReady) {
      final snapshot = records.toList(growable: false);
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        final updates = <String, Map<String, dynamic>>{};
        var changed = 0;
        for (final record in snapshot) {
          final key = keyOf(record.item);
          final old = updates[key] ?? _cache[key];
          final next = _recordOf(record.item, record.addedAt, record, old);
          if (old != null) {
            next['addedAt'] = old['addedAt'];
            for (final field in ['title', 'cover', 'author', 'badge', 'ep']) {
              if (next[field] == '' && old[field] is String) {
                next[field] = old[field];
              }
            }
          }
          updates[key] = next;
          changed++;
        }
        if (updates.isNotEmpty) {
          await _applyBatch(puts: updates);
          if (generation != _generation || !_nativeReady) {
            throw StateError('书架尚未初始化');
          }
          _cache.addAll(updates);
          _revision.value++;
        }
        return changed;
      });
    }
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    var changed = 0;
    try {
      for (final record in records) {
        final key = keyOf(record.item);
        final old = box.get(key);
        final next = _recordOf(record.item, record.addedAt, record);
        if (old is Map) {
          next['addedAt'] = old['addedAt'];
          for (final field in ['title', 'cover', 'author', 'badge', 'ep']) {
            if (next[field] == '' && old[field] is String) {
              next[field] = old[field];
            }
          }
        }
        await box.put(key, next);
        changed++;
      }
      await box.flush();
    } finally {
      _revision.value++;
    }
    return changed;
  }

  /// Removes entries by storage key without notifying `onRemoteChange` (so a
  /// pulled cloud deletion never echoes back upstream). Never removes `local_`
  /// books.
  Future<int> removeKeysSilently(Iterable<String> storageKeys) async {
    if (_nativeReady) {
      final keys = storageKeys.toSet();
      if (keys.isEmpty) return 0;
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return 0;
        final deletes = <String>[];
        for (final key in keys) {
          final existing = _cache[key];
          if (existing == null) continue;
          final id = existing['id']?.toString() ?? '';
          if (id.isEmpty || id.startsWith('local_')) continue;
          deletes.add(key);
        }
        if (deletes.isEmpty) return 0;
        await _applyBatch(deletes: deletes);
        if (generation != _generation || !_nativeReady) return 0;
        for (final key in deletes) {
          _cache.remove(key);
        }
        _revision.value++;
        return deletes.length;
      });
    }
    final box = _openBox;
    if (box == null) return 0;
    final deletes = <String, dynamic>{};
    for (final key in storageKeys) {
      final existing = box.get(key);
      if (existing is! Map) continue;
      final id = existing['id']?.toString() ?? '';
      if (id.isEmpty || id.startsWith('local_')) continue;
      deletes[key] = null;
    }
    if (deletes.isEmpty) return 0;
    await box.putAll(deletes);
    await box.flush();
    _revision.value++;
    return deletes.length;
  }

  /// Backfills missing title/cover/author on an existing shelf record (for
  /// example, books imported without detail metadata) without overwriting
  /// already-populated real values.
  Future<bool> backfillMetadata(
    MediaItem item, {
    String? title,
    String? cover,
    String? author,
  }) async {
    Map<String, dynamic>? applyTo(Map<String, dynamic> old) {
      final next = Map<String, dynamic>.from(old);
      var changed = false;

      void maybeFill(String field, String? incoming) {
        final value = incoming?.trim() ?? '';
        if (value.isEmpty || (field == 'title' && value == '未知作品')) return;
        final current = next[field]?.toString().trim() ?? '';
        final missing =
            current.isEmpty || (field == 'title' && current == '未知作品');
        if (!missing) return;
        next[field] = value;
        changed = true;
      }

      maybeFill('title', title);
      maybeFill('cover', cover);
      maybeFill('author', author);
      return changed ? next : null;
    }

    final key = keyOf(item);
    if (_nativeReady) {
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) return false;
        final old = _cache[key];
        if (old == null) return false;
        final next = applyTo(old);
        if (next == null) return false;
        await _applyBatch(puts: {key: next});
        if (generation != _generation || !_nativeReady) return false;
        _cache[key] = next;
        _revision.value++;
        return true;
      });
    }
    final box = _openBox;
    if (box == null) return false;
    final old = box.get(key);
    if (old is! Map) return false;
    final next = applyTo(Map<String, dynamic>.from(old));
    if (next == null) return false;
    await box.put(key, next);
    _revision.value++;
    return true;
  }

  /// One in-memory Hive batch: a user toggle after this starts wins naturally.
  /// Null placeholders hide removed entries without an await/delete race.
  Future<bool> applySyncedRecords({
    required List<ShelfRecord> incoming,
    required bool Function(List<ShelfRecord>) acceptsCurrent,
  }) async {
    if (_nativeReady) {
      final incomingCopy = List<ShelfRecord>.of(incoming, growable: false);
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        final current = records();
        if (!acceptsCurrent(current)) return false;
        final puts = <String, Map<String, dynamic>>{
          for (final record in incomingCopy)
            keyOf(record.item): _recordOf(record.item, record.addedAt, record),
        };
        final deletes = <String>[];
        for (final record in current) {
          if (record.item.id.startsWith('local_')) continue;
          final key = keyOf(record.item);
          if (!puts.containsKey(key)) {
            deletes.add(key);
          }
        }
        if (puts.isNotEmpty || deletes.isNotEmpty) {
          await _applyBatch(puts: puts, deletes: deletes);
          if (generation != _generation || !_nativeReady) {
            throw StateError('书架尚未初始化');
          }
          for (final key in deletes) {
            _cache.remove(key);
          }
          _cache.addAll(puts);
          _revision.value++;
        }
        return true;
      });
    }
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final current = records();
    if (!acceptsCurrent(current)) return false;
    final writes = <String, dynamic>{
      for (final record in incoming)
        keyOf(record.item): _recordOf(record.item, record.addedAt, record),
    };
    for (final record in current) {
      if (record.item.id.startsWith('local_')) continue;
      writes.putIfAbsent(keyOf(record.item), () => null);
    }
    await box.putAll(writes);
    await box.flush();
    _revision.value++;
    return true;
  }

  Future<void> setFinished(MediaItem item, bool value) => _patch({
    keyOf(item): {'finishedOverride': value},
  });

  Future<void> saveOrder(List<MediaItem> items) => _patch({
    for (var i = 0; i < items.length; i++) keyOf(items[i]): {'manualOrder': i},
  });

  // Local presentation only: never emit a remote membership change.
  Future<void> _patch(Map<String, Map<String, dynamic>> changes) async {
    if (_nativeReady) {
      final changesCopy = <String, Map<String, dynamic>>{
        for (final entry in changes.entries)
          entry.key: Map<String, dynamic>.from(entry.value),
      };
      final generation = _generation;
      return _enqueue(() async {
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        final updates = <String, Map<String, dynamic>>{};
        for (final entry in changesCopy.entries) {
          final current = _cache[entry.key];
          if (current == null) throw StateError('书架已变化，请重试');
          if (entry.value.entries.any(
            (field) => current[field.key] != field.value,
          )) {
            updates[entry.key] = {...current, ...entry.value};
          }
        }
        if (updates.isEmpty) return;
        await _applyBatch(puts: updates);
        if (generation != _generation || !_nativeReady) {
          throw StateError('书架尚未初始化');
        }
        _cache.addAll(updates);
        _revision.value++;
      });
    }
    final box = _openBox;
    if (box == null) throw StateError('书架尚未初始化');
    final updates = <String, dynamic>{};
    for (final entry in changes.entries) {
      final current = box.get(entry.key);
      if (current is! Map) throw StateError('书架已变化，请重试');
      if (entry.value.entries.any(
        (field) => current[field.key] != field.value,
      )) {
        updates[entry.key] = {...current, ...entry.value};
      }
    }
    if (updates.isEmpty) return;
    await box.putAll(updates);
    _revision.value++;
  }

  Map<String, dynamic> _recordOf(
    MediaItem item,
    DateTime addedAt, [
    ShelfRecord? snapshot,
    Map<dynamic, dynamic>? existingOverride,
  ]) {
    final existing = existingOverride ?? _rawGet(keyOf(item));
    return {
      'manualOrder': ?snapshot?.manualOrder,
      'finishedOverride': ?snapshot?.finishedOverride,
      if (existing is Map)
        for (final key in ['manualOrder', 'finishedOverride'])
          if (existing.containsKey(key)) key: existing[key],
      'id': item.id,
      'kind': item.kind,
      'title': item.title,
      'cover': item.cover,
      'author': item.author,
      'badge': item.badge,
      'ep': item.ep,
      if (item.intro.isNotEmpty) 'intro': item.intro,
      if (item.categories.isNotEmpty)
        'categories': List<String>.of(item.categories),
      if (item.creationStatus >= 0) 'creationStatus': item.creationStatus,
      if (item.wordNumber > 0) 'wordNumber': item.wordNumber,
      'addedAt': addedAt.millisecondsSinceEpoch,
    };
  }

  static DateTime _addedAt(Map<dynamic, dynamic> raw) {
    final value = raw['addedAt'];
    // The backup contract uses epoch 0 for an unknown collection time.
    const maxMilliseconds = kMaxJsDateMs;
    return value is num &&
            value.isFinite &&
            value >= 0 &&
            value <= maxMilliseconds
        ? DateTime.fromMillisecondsSinceEpoch(value.toInt())
        : DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// A broken record must not take the whole shelf down with it: unknown shapes
  /// are skipped, which is the same rule the history list follows.
  static MediaItem? _itemFrom(Map<dynamic, dynamic> raw) {
    final id = raw['id']?.toString() ?? '';
    final title = raw['title']?.toString() ?? '';
    if (id.isEmpty && title.isEmpty) return null;
    return MediaItem(
      id: id,
      title: title.isEmpty ? '未知作品' : title,
      cover: raw['cover']?.toString() ?? '',
      author: raw['author']?.toString() ?? '',
      badge: raw['badge']?.toString() ?? '',
      ep: raw['ep']?.toString() ?? '',
      kind: raw['kind']?.toString() ?? 'book',
      intro: raw['intro']?.toString() ?? '',
      categories: [
        if (raw['categories'] is List)
          for (final value in raw['categories'] as List)
            if (value is String && value.isNotEmpty) value,
      ],
      creationStatus: raw['creationStatus'] is num
          ? (raw['creationStatus'] as num).toInt()
          : -1,
      wordNumber: raw['wordNumber'] is num
          ? (raw['wordNumber'] as num).toInt()
          : 0,
    );
  }
}
