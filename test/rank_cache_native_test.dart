import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/rank.dart';
import 'package:fqapp/services/rank_cache.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _BatchCall {
  _BatchCall(this.table, this.puts, this.deletes);

  final String table;
  final List<StoreKvEntryDto> puts;
  final List<String> deletes;
}

class _CommitCall {
  _CommitCall(this.storeName, this.table, this.entries);

  final String storeName;
  final String table;
  final List<StoreKvEntryDto> entries;
}

class _PutCall {
  _PutCall(this.table, this.key, this.value);

  final String table;
  final String key;
  final Uint8List value;
}

Uint8List _encodeJson(Object value) =>
    Uint8List.fromList(utf8.encode(jsonEncode(value)));

void main() {
  const table = 'ui_caches';
  const prefix = 'rank:';
  const catalog = RankCatalog(
    rankId: 'r',
    tabs: [RankTab(name: '榜单', algo: 0)],
    categories: [RankCategory(name: '全部', id: 0)],
  );
  const board = RankBoard(
    hasMore: true,
    entries: [RankEntry(position: 1, id: 'book-1', title: '书名')],
  );

  late Map<String, Map<String, Uint8List>> kv;
  late Set<String> migrated;
  late List<String> migrationProbes;
  late List<_CommitCall> migrationCommits;
  late List<_PutCall> puts;
  late List<_BatchCall> batches;
  late List<({String table, String prefix})> listCalls;
  late RankCache cache;
  Directory? tempDir;

  Map<String, Uint8List> bucket(String name) =>
      kv.putIfAbsent(name, () => <String, Uint8List>{});

  setUp(() {
    kv = <String, Map<String, Uint8List>>{};
    migrated = <String>{};
    migrationProbes = <String>[];
    migrationCommits = <_CommitCall>[];
    puts = <_PutCall>[];
    batches = <_BatchCall>[];
    listCalls = <({String table, String prefix})>[];
    tempDir = null;
    cache = RankCache();

    RustStorageBridge.resetForTest();
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async {
      migrationProbes.add(storeName);
      return migrated.contains(storeName);
    };
    RustStorageBridge.commitMigrationNative =
        ({
          required String storeName,
          required String table,
          required List<StoreKvEntryDto> entries,
        }) async {
          migrationCommits.add(_CommitCall(storeName, table, entries));
          final target = bucket(table);
          for (final entry in entries) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
          migrated.add(storeName);
          return entries.length;
        };
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          final bytes = Uint8List.fromList(value);
          bucket(table)[key] = bytes;
          puts.add(_PutCall(table, key, bytes));
        };
    RustStorageBridge.deleteKvNative =
        ({required String table, required String key}) async {
          return bucket(table).remove(key) != null;
        };
    RustStorageBridge.listPrefixNative =
        ({required String table, required String prefix}) async {
          listCalls.add((table: table, prefix: prefix));
          final target = bucket(table);
          return [
            for (final entry in target.entries)
              if (entry.key.startsWith(prefix))
                StoreKvEntryDto(
                  key: entry.key,
                  value: Uint8List.fromList(entry.value),
                ),
          ];
        };
    RustStorageBridge.applyBatchNative =
        ({
          required String table,
          required List<StoreKvEntryDto> puts,
          required List<String> deletes,
        }) async {
          batches.add(_BatchCall(table, puts, deletes));
          final target = bucket(table);
          for (final entry in puts) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
          for (final key in deletes) {
            target.remove(key);
          }
        };
  });

  tearDown(() async {
    await cache.close();
    RankCache.hiveReady = false;
    RustStorageBridge.resetForTest();
    final dir = tempDir;
    if (dir != null) {
      await Hive.close();
      await dir.delete(recursive: true);
    }
  });

  test(
    'hydrates rank: prefix entries and serves synchronous loads',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      migrated.add('rank_cache_v1');
      bucket(table)
        ..['${prefix}catalog'] = _encodeJson({
          ...catalog.toJson(),
          'savedAt': now,
        })
        ..['${prefix}r1|2|3'] = _encodeJson({...board.toJson(), 'savedAt': now})
        ..['other:entry'] = _encodeJson({'savedAt': now});

      await Future.wait([cache.warmUp(), cache.warmUp()]);

      expect(listCalls, [(table: table, prefix: prefix)]);
      final loadedCatalog = cache.loadCatalog();
      expect(loadedCatalog, isNotNull);
      expect(loadedCatalog!.catalog.rankId, 'r');
      expect(RankCache.isFresh(loadedCatalog.savedAt), isTrue);

      final loadedBoard = cache.loadBoard(rankId: 'r1', algo: 2, categoryId: 3);
      expect(loadedBoard, isNotNull);
      expect(loadedBoard!.board.entries.single.id, 'book-1');
      expect(loadedBoard.board.hasMore, isTrue);
      expect(cache.loadBoard(rankId: 'missing', algo: 0, categoryId: 0), isNull);
    },
  );

  test(
    'saveCatalog and saveBoard write rank: keys and update mem cache',
    () async {
      await cache.warmUp();
      expect(migrationCommits, hasLength(1));
      expect(migrationCommits.single.storeName, 'rank_cache_v1');
      expect(migrationCommits.single.table, table);
      expect(migrationCommits.single.entries, isEmpty);

      await cache.saveCatalog(RankCatalog.empty);
      await cache.saveBoard(
        rankId: 'r',
        algo: 1,
        categoryId: 0,
        board: RankBoard.empty,
      );
      expect(puts, isEmpty);

      await cache.saveCatalog(catalog);
      await cache.saveBoard(
        rankId: 'r',
        algo: 1,
        categoryId: 0,
        board: board,
      );

      expect(puts.map((call) => (call.table, call.key)), [
        (table, '${prefix}catalog'),
        (table, '${prefix}r|1|0'),
      ]);
      expect(cache.loadCatalog()!.catalog.rankId, 'r');
      expect(
        cache.loadBoard(rankId: 'r', algo: 1, categoryId: 0)!.board.entries,
        hasLength(1),
      );

      final reloaded = RankCache();
      await reloaded.warmUp();
      expect(reloaded.loadCatalog()!.catalog.tabs.single.name, '榜单');
      expect(
        reloaded
            .loadBoard(rankId: 'r', algo: 1, categoryId: 0)!
            .board
            .entries
            .single
            .title,
        '书名',
      );
      await reloaded.close();
    },
  );

  test(
    'rejects expired, future, and invalid timestamps and prunes expired keys',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      migrated.add('rank_cache_v1');
      bucket(table)
        ..['${prefix}catalog'] = _encodeJson({
          ...catalog.toJson(),
          'savedAt': now - RankCache.staleTtl.inMilliseconds - 1000,
        })
        ..['${prefix}future|0|0'] = _encodeJson({
          ...board.toJson(),
          'savedAt': now + 60000,
        })
        ..['${prefix}badts|0|0'] = _encodeJson({
          ...board.toJson(),
          'savedAt': 'bad',
        })
        ..['${prefix}stale|0|0'] = _encodeJson({
          ...board.toJson(),
          'savedAt': now - RankCache.freshTtl.inMilliseconds,
        });

      await cache.warmUp();

      expect(cache.loadCatalog(), isNull);
      expect(cache.loadBoard(rankId: 'future', algo: 0, categoryId: 0), isNull);
      expect(cache.loadBoard(rankId: 'badts', algo: 0, categoryId: 0), isNull);
      final stale = cache.loadBoard(rankId: 'stale', algo: 0, categoryId: 0);
      expect(stale, isNotNull);
      expect(RankCache.isFresh(stale!.savedAt), isFalse);

      await cache.saveCatalog(catalog);

      expect(batches, hasLength(1));
      expect(batches.single.table, table);
      expect(batches.single.puts, isEmpty);
      expect(
        batches.single.deletes,
        unorderedEquals(['${prefix}future|0|0', '${prefix}badts|0|0']),
      );
      expect(bucket(table).containsKey('${prefix}future|0|0'), isFalse);
      expect(bucket(table).containsKey('${prefix}badts|0|0'), isFalse);
      expect(bucket(table).containsKey('${prefix}stale|0|0'), isTrue);
      expect(RankCache.isFresh(cache.loadCatalog()!.savedAt), isTrue);
    },
  );

  test(
    'prunes overflow beyond 64 boards atomically via applyBatchNative',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      migrated.add('rank_cache_v1');
      final store = bucket(table);
      for (var i = 0; i < RankCache.maxBoards; i++) {
        store['${prefix}r|$i|0'] = _encodeJson({
          ...board.toJson(),
          'savedAt': now - i * 1000,
        });
      }
      store['${prefix}old|0|0'] = _encodeJson({
        ...board.toJson(),
        'savedAt': now - RankCache.staleTtl.inMilliseconds - 1000,
      });

      await cache.warmUp();
      await cache.saveCatalog(catalog);

      expect(batches, hasLength(1));
      expect(batches.single.table, table);
      expect(batches.single.puts, isEmpty);
      expect(batches.single.deletes, ['${prefix}old|0|0']);
      expect(
        store.keys.where((k) => k.startsWith(prefix)),
        hasLength(RankCache.maxBoards + 1),
      );

      batches.clear();
      await cache.saveBoard(
        rankId: 'r',
        algo: 100,
        categoryId: 0,
        board: board,
      );

      expect(batches, hasLength(1));
      expect(batches.single.table, table);
      expect(batches.single.puts, isEmpty);
      expect(batches.single.deletes, ['${prefix}r|${RankCache.maxBoards - 1}|0']);
      expect(
        cache.loadBoard(
          rankId: 'r',
          algo: RankCache.maxBoards - 1,
          categoryId: 0,
        ),
        isNull,
      );
      expect(
        cache.loadBoard(rankId: 'r', algo: 100, categoryId: 0),
        isNotNull,
      );
      expect(cache.loadCatalog(), isNotNull);
      expect(
        store.keys.where((k) => k.startsWith(prefix)),
        hasLength(RankCache.maxBoards + 1),
      );
    },
  );

  test(
    'ignores corrupt UTF-8, invalid JSON, and non-map payloads on hydration',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      migrated.add('rank_cache_v1');
      bucket(table)
        ..['${prefix}catalog'] = Uint8List.fromList([0xFF, 0xFE])
        ..['${prefix}r|0|0'] = Uint8List.fromList(utf8.encode('{not-json'))
        ..['${prefix}r|1|0'] = _encodeJson([1, 2, 3])
        ..['${prefix}r|2|0'] = _encodeJson({...board.toJson(), 'savedAt': now});

      await cache.warmUp();

      expect(cache.loadCatalog(), isNull);
      expect(cache.loadBoard(rankId: 'r', algo: 0, categoryId: 0), isNull);
      expect(cache.loadBoard(rankId: 'r', algo: 1, categoryId: 0), isNull);
      expect(
        cache.loadBoard(rankId: 'r', algo: 2, categoryId: 0)!.board.entries,
        hasLength(1),
      );
    },
  );

  test('migrates readable legacy Hive entries with rank: prefix', () async {
    tempDir = await Directory.systemTemp.createTemp('rank-cache-native-');
    Hive.init(tempDir!.path);
    RankCache.hiveReady = true;

    final now = DateTime.now().millisecondsSinceEpoch;
    final legacy = await Hive.openBox<dynamic>('rank_cache_v1');
    await legacy.putAll({
      'catalog': {...catalog.toJson(), 'savedAt': now},
      'r|0|0': {...board.toJson(), 'savedAt': now},
      'noise': 'ignored',
    });
    await legacy.close();

    await cache.warmUp();

    expect(migrationCommits, hasLength(1));
    final commit = migrationCommits.single;
    expect(commit.storeName, 'rank_cache_v1');
    expect(commit.table, table);
    expect(
      commit.entries.map((e) => e.key),
      unorderedEquals(['${prefix}catalog', '${prefix}r|0|0']),
    );
    expect(Hive.isBoxOpen('rank_cache_v1'), isFalse);
    expect(cache.loadCatalog()!.catalog.rankId, 'r');
    expect(
      cache.loadBoard(rankId: 'r', algo: 0, categoryId: 0)!.board.entries,
      hasLength(1),
    );
  });

  test(
    'unreadable legacy Hive box throws and keeps migration retryable',
    () async {
      tempDir = await Directory.systemTemp.createTemp('rank-cache-unreadable-');
      Hive.init(tempDir!.path);
      RankCache.hiveReady = true;
      final encFile = File(
        '${tempDir!.path}${Platform.pathSeparator}rank_cache_v1_enc.hive',
      )..createSync();

      await expectLater(cache.warmUp(), throwsA(isA<StateError>()));
      expect(migrationProbes, ['rank_cache_v1']);
      expect(migrationCommits, isEmpty);
      expect(cache.loadCatalog(), isNull);

      await expectLater(cache.warmUp(), throwsA(isA<StateError>()));
      expect(migrationProbes, ['rank_cache_v1', 'rank_cache_v1']);
      expect(migrationCommits, isEmpty);

      encFile.deleteSync();
      await cache.warmUp();
      expect(migrationCommits, hasLength(1));
      expect(migrationCommits.single.storeName, 'rank_cache_v1');
      expect(migrationCommits.single.table, table);
      expect(migrationCommits.single.entries, isEmpty);

      await cache.saveCatalog(catalog);
      expect(cache.loadCatalog(), isNotNull);
    },
  );

  test('close clears native readiness and in-memory cache', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    migrated.add('rank_cache_v1');
    bucket(table)['${prefix}catalog'] = _encodeJson({
      ...catalog.toJson(),
      'savedAt': now,
    });

    await cache.warmUp();
    expect(cache.loadCatalog(), isNotNull);

    await cache.close();
    expect(cache.loadCatalog(), isNull);

    await cache.warmUp();
    expect(cache.loadCatalog(), isNotNull);
    expect(listCalls, hasLength(2));
  });
}
