import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _BatchCall {
  _BatchCall(this.table, this.puts, this.deletes);

  final String table;
  final List<StoreKvEntryDto> puts;
  final List<String> deletes;
}

class _FakeKv {
  final Map<String, Map<String, Uint8List>> tables =
      <String, Map<String, Uint8List>>{};
  final Set<String> migrated = <String>{};
  final List<String> probes = <String>[];
  final List<(String storeName, String table, List<StoreKvEntryDto> entries)>
  commits = <(String, String, List<StoreKvEntryDto>)>[];
  final List<_BatchCall> batches = <_BatchCall>[];
  final List<String> clearedTables = <String>[];
  final List<(String table, String key)> puts = <(String, String)>[];
  final List<(String table, String key)> deletes = <(String, String)>[];

  bool failPut = false;
  bool failDelete = false;
  bool failBatch = false;
  bool failClear = false;
  int listPrefixCalls = 0;

  Map<String, Uint8List> tableOf(String table) =>
      tables.putIfAbsent(table, () => <String, Uint8List>{});

  void seedJson(String table, String key, Object? value) {
    tableOf(table)[key] = Uint8List.fromList(utf8.encode(jsonEncode(value)));
  }

  Map<String, dynamic> decodeEntry(String table, String key) =>
      jsonDecode(utf8.decode(tableOf(table)[key]!)) as Map<String, dynamic>;

  void install() {
    RustStorageBridge.resetForTest();
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async {
      probes.add(storeName);
      return migrated.contains(storeName);
    };
    RustStorageBridge.commitMigrationNative =
        ({
          required String storeName,
          required String table,
          required List<StoreKvEntryDto> entries,
        }) async {
          commits.add((storeName, table, entries));
          final target = tableOf(table);
          for (final entry in entries) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
          migrated.add(storeName);
          return entries.length;
        };
    RustStorageBridge.listPrefixNative =
        ({required String table, required String prefix}) async {
          listPrefixCalls++;
          final rows = tableOf(table);
          return [
            for (final entry in rows.entries)
              if (entry.key.startsWith(prefix))
                StoreKvEntryDto(
                  key: entry.key,
                  value: Uint8List.fromList(entry.value),
                ),
          ];
        };
    RustStorageBridge.getKvNative =
        ({required String table, required String key}) async {
          final bytes = tableOf(table)[key];
          return bytes == null ? null : Uint8List.fromList(bytes);
        };
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          if (failPut) throw StateError('put failed');
          puts.add((table, key));
          tableOf(table)[key] = Uint8List.fromList(value);
        };
    RustStorageBridge.deleteKvNative =
        ({required String table, required String key}) async {
          if (failDelete) throw StateError('delete failed');
          deletes.add((table, key));
          return tableOf(table).remove(key) != null;
        };
    RustStorageBridge.applyBatchNative =
        ({
          required String table,
          required List<StoreKvEntryDto> puts,
          required List<String> deletes,
        }) async {
          if (failBatch) throw StateError('batch failed');
          batches.add(_BatchCall(table, puts, deletes));
          final target = tableOf(table);
          for (final key in deletes) {
            target.remove(key);
          }
          for (final entry in puts) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
        };
    RustStorageBridge.clearTableNative = ({required String table}) async {
      if (failClear) throw StateError('clear failed');
      clearedTables.add(table);
      tableOf(table).clear();
    };
  }
}

MediaItem _item(
  String id, {
  String kind = 'book',
  String title = '作品',
  String cover = '',
  String author = '',
  String badge = '',
  String ep = '',
  String intro = '',
  List<String> categories = const [],
  int creationStatus = -1,
  int wordNumber = 0,
}) => MediaItem(
  id: id,
  kind: kind,
  title: title,
  cover: cover,
  author: author,
  badge: badge,
  ep: ep,
  intro: intro,
  categories: categories,
  creationStatus: creationStatus,
  wordNumber: wordNumber,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const table = 'shelf_records';
  late _FakeKv kv;
  late ShelfStore store;
  late List<(List<String> added, List<String> removed)> remoteEvents;

  setUp(() {
    kv = _FakeKv()..install();
    store = ShelfStore.instance..resetForTest();
    remoteEvents = <(List<String>, List<String>)>[];
    ShelfStore.onRemoteChange = (added, removed) {
      remoteEvents.add((added, removed));
    };
  });

  tearDown(() {
    ShelfStore.onRemoteChange = null;
    store.resetForTest();
    RustStorageBridge.resetForTest();
  });

  test('init hydrates valid entries and skips corrupt payloads', () async {
    final dir = await Directory.systemTemp.createTemp('shelf-native-init-');
    Hive.init(dir.path);
    addTearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    kv.seedJson(table, ShelfStore.keyFor('book', '101'), {
      'id': '101',
      'kind': 'book',
      'title': '旧书',
      'cover': 'c1',
      'author': '甲',
      'badge': '热',
      'ep': '10章',
      'intro': '简介',
      'categories': ['玄幻', '热血'],
      'creationStatus': 1,
      'wordNumber': 50000,
      'addedAt': 1000,
      'manualOrder': 2,
      'finishedOverride': true,
    });
    kv.seedJson(table, ShelfStore.keyFor('audio', '202'), {
      'id': '202',
      'kind': 'audio',
      'title': '新剧',
      'addedAt': 2000,
    });
    kv.tableOf(table)['corrupt_utf8'] = Uint8List.fromList([0xff, 0xfe]);
    kv.tableOf(table)['corrupt_json'] = Uint8List.fromList(
      utf8.encode('{not-json'),
    );
    kv.seedJson(table, 'not_a_map', [1, 2, 3]);
    kv.seedJson(table, 'missing_identity', <String, dynamic>{});

    await store.init();

    expect(store.isReady, isTrue);
    expect(kv.probes, ['shelf']);
    expect(kv.commits, hasLength(1));
    expect(kv.commits.single.$1, 'shelf');
    expect(kv.commits.single.$2, table);
    expect(kv.listPrefixCalls, 1);

    expect(store.contains('book', '101'), isTrue);
    expect(store.containsItem(_item('202', kind: 'audio')), isTrue);
    expect(store.contains('book', '999'), isFalse);

    final loaded = store.records();
    expect(loaded, hasLength(2));
    expect(loaded[0].item.id, '202');
    expect(loaded[0].item.kind, 'audio');
    expect(loaded[0].addedAt.millisecondsSinceEpoch, 2000);
    expect(loaded[1].item.id, '101');
    expect(loaded[1].item.intro, '简介');
    expect(loaded[1].item.categories, ['玄幻', '热血']);
    expect(loaded[1].item.creationStatus, 1);
    expect(loaded[1].item.wordNumber, 50000);
    expect(loaded[1].manualOrder, 2);
    expect(loaded[1].finishedOverride, isTrue);

    final revAfterInit = store.listenable.value;
    await store.init();
    expect(kv.listPrefixCalls, 1);
    expect(store.listenable.value, revAfterInit);
  });

  test('add and toggle persist via KV seams and serialize writes', () async {
    kv.migrated.add('shelf');
    await store.init();

    final book = _item('123', title: '番茄书');
    final local = _item('local_1', title: '本地书');
    final key = ShelfStore.keyOf(book);

    await store.add(book);
    expect(store.containsItem(book), isTrue);
    expect(kv.puts, [(table, key)]);
    expect(kv.decodeEntry(table, key)['title'], '番茄书');
    expect(remoteEvents, hasLength(1));
    expect(remoteEvents.single.$1, ['123']);
    expect(remoteEvents.single.$2, isEmpty);

    await store.add(local);
    expect(store.containsItem(local), isTrue);
    expect(remoteEvents, hasLength(1));

    expect(await store.toggle(book), isFalse);
    expect(store.containsItem(book), isFalse);
    expect(kv.deletes, [(table, key)]);
    expect(remoteEvents.last.$1, isEmpty);
    expect(remoteEvents.last.$2, ['123']);

    final firstPutStarted = Completer<void>();
    final releaseFirstPut = Completer<void>();
    final originalPut = RustStorageBridge.putKvNative;
    var putCalls = 0;
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          putCalls++;
          if (putCalls == 1) {
            firstPutStarted.complete();
            await releaseFirstPut.future;
          }
          await originalPut(table: table, key: key, value: value);
        };

    final addFuture = store.add(book);
    await firstPutStarted.future;
    final toggleFuture = store.toggle(book);
    expect(store.containsItem(book), isFalse);
    expect(kv.deletes, hasLength(1));

    releaseFirstPut.complete();
    final afterToggle = await toggleFuture;
    await addFuture;

    expect(afterToggle, isFalse);
    expect(store.containsItem(book), isFalse);
    expect(kv.deletes, hasLength(2));
  });

  test('removeKeys, restoreAll, and clear commit atomically', () async {
    kv.migrated.add('shelf');
    await store.init();

    final a = _item('11', title: '甲');
    final b = _item('local_2', title: '乙');
    await store.add(a);
    await store.add(b);
    await store.setFinished(a, true);
    await store.saveOrder([b, a]);

    final saved = store.records();
    kv.batches.clear();
    remoteEvents.clear();

    final revBeforeNoop = store.listenable.value;
    await store.removeKeys([ShelfStore.keyFor('book', 'missing')]);
    expect(kv.batches, isEmpty);
    expect(store.listenable.value, revBeforeNoop);
    expect(remoteEvents, isEmpty);

    await store.removeKeys([
      ShelfStore.keyOf(a),
      ShelfStore.keyOf(b),
      ShelfStore.keyFor('book', 'missing'),
    ]);
    expect(kv.batches, hasLength(1));
    expect(kv.batches.single.puts, isEmpty);
    expect(kv.batches.single.deletes, unorderedEquals([
      ShelfStore.keyOf(a),
      ShelfStore.keyOf(b),
    ]));
    expect(store.records(), isEmpty);
    expect(remoteEvents, hasLength(1));
    expect(remoteEvents.single.$1, isEmpty);
    expect(remoteEvents.single.$2, ['11']);

    kv.batches.clear();
    remoteEvents.clear();
    await store.restoreAll(saved);
    expect(kv.batches, hasLength(1));
    expect(kv.batches.single.deletes, isEmpty);
    expect(kv.batches.single.puts, hasLength(2));
    expect(remoteEvents, hasLength(1));
    expect(remoteEvents.single.$1, ['11']);
    expect(remoteEvents.single.$2, isEmpty);

    final restoredA = store.records().firstWhere((r) => r.item.id == '11');
    final savedA = saved.firstWhere((r) => r.item.id == '11');
    expect(restoredA.addedAt, savedA.addedAt);
    expect(restoredA.manualOrder, 1);
    expect(restoredA.finishedOverride, isTrue);

    await store.clear();
    expect(kv.clearedTables, [table]);
    expect(store.records(), isEmpty);
    expect(kv.tableOf(table), isEmpty);
  });

  test('mergeBackup, mergeFanqie, and removeKeysSilently preserve rules', () async {
    kv.migrated.add('shelf');
    await store.init();

    final localExisting = _item('1', title: '本地标题', author: '');
    final localBook = _item('local_9', title: '本地导入');
    await store.add(localExisting);
    await store.add(localBook);
    await store.saveOrder([localExisting, localBook]);
    final originalAddedAt = store
        .records()
        .firstWhere((r) => r.item.id == '1')
        .addedAt;
    kv.batches.clear();

    final merged = await store.mergeBackup([
      ShelfRecord(
        item: _item('1', title: '备份标题'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(9999),
      ),
      ShelfRecord(
        item: _item('2', title: '新书'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(5000),
      ),
    ]);
    expect(merged, 1);
    expect(kv.batches, hasLength(1));
    expect(kv.batches.single.puts.map((e) => e.key), [
      ShelfStore.keyFor('book', '2'),
    ]);
    expect(
      store.records().firstWhere((r) => r.item.id == '1').item.title,
      '本地标题',
    );
    expect(
      await store.mergeBackup([
        ShelfRecord(
          item: _item('1', title: '忽略'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(1),
        ),
      ]),
      0,
    );
    expect(kv.batches, hasLength(1));

    kv.batches.clear();
    final fanqieCount = await store.mergeFanqie([
      ShelfRecord(
        item: _item('1', title: '', author: '新作者'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(99999),
      ),
      ShelfRecord(
        item: _item('3', title: '番茄新书'),
        addedAt: DateTime.fromMillisecondsSinceEpoch(6000),
      ),
    ]);
    expect(fanqieCount, 2);
    expect(kv.batches, hasLength(1));
    final enriched = store.records().firstWhere((r) => r.item.id == '1');
    expect(enriched.addedAt, originalAddedAt);
    expect(enriched.item.title, '本地标题');
    expect(enriched.item.author, '新作者');
    expect(enriched.manualOrder, 0);

    kv.batches.clear();
    remoteEvents.clear();
    final removedCount = await store.removeKeysSilently([
      ShelfStore.keyFor('book', '2'),
      ShelfStore.keyFor('book', 'local_9'),
      ShelfStore.keyFor('book', 'missing'),
    ]);
    expect(removedCount, 1);
    expect(kv.batches.single.deletes, [ShelfStore.keyFor('book', '2')]);
    expect(store.contains('book', '2'), isFalse);
    expect(store.contains('book', 'local_9'), isTrue);
    expect(remoteEvents, isEmpty);
  });

  test('applySyncedRecords preserves local books and checks predicate', () async {
    kv.migrated.add('shelf');
    await store.init();

    await store.add(_item('1', title: '保留'));
    await store.add(_item('2', title: '删除'));
    await store.add(_item('local_7', title: '本地'));
    await store.setFinished(_item('1'), true);
    await store.saveOrder([_item('1')]);
    kv.batches.clear();

    final rejected = await store.applySyncedRecords(
      incoming: const [],
      acceptsCurrent: (_) => false,
    );
    expect(rejected, isFalse);
    expect(kv.batches, isEmpty);

    remoteEvents.clear();
    final accepted = await store.applySyncedRecords(
      incoming: [
        ShelfRecord(
          item: _item('1', title: '云端更新'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(7000),
        ),
        ShelfRecord(
          item: _item('3', title: '云端新增'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(8000),
        ),
      ],
      acceptsCurrent: (current) => current.length == 3,
    );
    expect(accepted, isTrue);
    expect(kv.batches, hasLength(1));
    expect(kv.batches.single.deletes, [ShelfStore.keyFor('book', '2')]);
    expect(
      kv.batches.single.puts.map((e) => e.key),
      unorderedEquals([
        ShelfStore.keyFor('book', '1'),
        ShelfStore.keyFor('book', '3'),
      ]),
    );
    expect(store.contains('book', '2'), isFalse);
    expect(store.contains('book', 'local_7'), isTrue);
    final updatedOne = store.records().firstWhere((r) => r.item.id == '1');
    expect(updatedOne.item.title, '云端更新');
    expect(updatedOne.finishedOverride, isTrue);
    expect(updatedOne.manualOrder, 0);
    expect(remoteEvents, isEmpty);
  });

  test('setFinished and saveOrder patch atomically and recover from errors', () async {
    kv.migrated.add('shelf');
    await store.init();

    final one = _item('1', title: '一');
    final two = _item('2', title: '二');
    await store.add(one);
    await store.add(two);
    kv.batches.clear();
    remoteEvents.clear();

    await store.setFinished(one, true);
    expect(kv.batches, hasLength(1));
    expect(
      kv.decodeEntry(table, ShelfStore.keyOf(one))['finishedOverride'],
      isTrue,
    );
    expect(remoteEvents, isEmpty);

    final revAfterPatch = store.listenable.value;
    await store.setFinished(one, true);
    expect(kv.batches, hasLength(1));
    expect(store.listenable.value, revAfterPatch);

    await store.saveOrder([two, one]);
    expect(kv.batches, hasLength(2));
    expect(kv.decodeEntry(table, ShelfStore.keyOf(two))['manualOrder'], 0);
    expect(kv.decodeEntry(table, ShelfStore.keyOf(one))['manualOrder'], 1);

    await expectLater(
      store.setFinished(_item('404'), true),
      throwsA(isA<StateError>()),
    );
    await store.add(_item('3', title: '三'));
    expect(store.contains('book', '3'), isTrue);
  });

  test('failed native writes keep cache, revision, and queue uncorrupted', () async {
    kv.migrated.add('shelf');
    await store.init();

    final one = _item('1', title: '甲');
    final two = _item('2', title: '乙');
    await store.add(one);
    await store.add(two);

    final revSnapshot = store.listenable.value;
    final idsSnapshot = store.records().map((r) => r.item.id).toSet();
    final tableSnapshot = Map<String, Uint8List>.of(kv.tableOf(table));
    remoteEvents.clear();

    kv.failBatch = true;
    await expectLater(
      store.removeKeys([ShelfStore.keyOf(one)]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.restoreAll([
        ShelfRecord(
          item: _item('3', title: '丙'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(3000),
        ),
      ]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.mergeBackup([
        ShelfRecord(
          item: _item('4', title: '丁'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(4000),
        ),
      ]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.mergeFanqie([
        ShelfRecord(
          item: _item('1', title: '改写'),
          addedAt: DateTime.fromMillisecondsSinceEpoch(5000),
        ),
      ]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.removeKeysSilently([ShelfStore.keyOf(one)]),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.applySyncedRecords(
        incoming: [
          ShelfRecord(
            item: _item('9', title: '新'),
            addedAt: DateTime.fromMillisecondsSinceEpoch(9000),
          ),
        ],
        acceptsCurrent: (_) => true,
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.setFinished(one, true),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.saveOrder([two, one]),
      throwsA(isA<StateError>()),
    );
    kv.failBatch = false;

    kv.failPut = true;
    await expectLater(store.add(_item('5')), throwsA(isA<StateError>()));
    await expectLater(store.toggle(_item('6')), throwsA(isA<StateError>()));
    kv.failPut = false;

    kv.failDelete = true;
    await expectLater(store.toggle(one), throwsA(isA<StateError>()));
    kv.failDelete = false;

    kv.failClear = true;
    await expectLater(store.clear(), throwsA(isA<StateError>()));
    kv.failClear = false;

    expect(store.listenable.value, revSnapshot);
    expect(store.records().map((r) => r.item.id).toSet(), idsSnapshot);
    expect(kv.tableOf(table).keys, unorderedEquals(tableSnapshot.keys));
    expect(remoteEvents, isEmpty);

    await store.setFinished(one, true);
    expect(
      store.records().firstWhere((r) => r.item.id == '1').finishedOverride,
      isTrue,
    );
  });

  test('migration throws when legacy box cannot be opened and retries cleanly', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final dir = await Directory.systemTemp.createTemp('shelf-native-migrate-');
    Hive.init(dir.path);
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    final encFile = File(
      '${dir.path}${Platform.pathSeparator}'
      '${EncryptedHive.encryptedBoxName(ShelfStore.boxName)}.hive',
    );
    await encFile.writeAsBytes(const [1, 2, 3, 4]);

    await expectLater(store.init(), throwsA(isA<StateError>()));
    expect(store.isReady, isFalse);
    expect(kv.commits, isEmpty);

    await encFile.delete();
    final legacy = await Hive.openBox<dynamic>(ShelfStore.boxName);
    final key = ShelfStore.keyFor('book', '777');
    await legacy.put(key, {
      'id': '777',
      'kind': 'book',
      'title': '迁移书',
      'addedAt': 123456,
      'manualOrder': 1,
      'finishedOverride': false,
      'categories': ['科幻'],
    });
    await legacy.put('non_map', 'ignored');

    await store.init();
    expect(store.isReady, isTrue);
    expect(kv.commits, hasLength(1));
    expect(kv.commits.single.$1, 'shelf');
    expect(kv.commits.single.$2, table);
    expect(kv.commits.single.$3, hasLength(1));
    expect(kv.commits.single.$3.single.key, key);
    final migratedJson =
        jsonDecode(utf8.decode(kv.commits.single.$3.single.value))
            as Map<String, dynamic>;
    expect(migratedJson['id'], '777');
    expect(migratedJson['addedAt'], 123456);
    expect(migratedJson['manualOrder'], 1);
    expect(migratedJson['finishedOverride'], isFalse);
    expect(migratedJson['categories'], ['科幻']);

    final record = store.records().single;
    expect(record.item.id, '777');
    expect(record.item.title, '迁移书');
    expect(record.addedAt.millisecondsSinceEpoch, 123456);
    expect(record.manualOrder, 1);
    expect(record.finishedOverride, isFalse);
  });
}
