import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _Commit {
  _Commit(this.storeName, this.table, this.entries);

  final String storeName;
  final String table;
  final List<StoreKvEntryDto> entries;
}

MediaItem _book(String id) => MediaItem(
  id: id,
  title: 'Book $id',
  cover: '',
  author: 'Author',
  badge: '',
  ep: '',
  kind: 'book',
);

void main() {
  final store = ShelfGroupStore.instance;
  final kv = <String, Map<String, Uint8List>>{};
  final migrated = <String>{};
  final probes = <String>[];
  final commits = <_Commit>[];
  late Directory dir;

  Map<String, dynamic> readNativeDoc() {
    final bytes = kv[ShelfGroupStore.tableName]?[ShelfGroupStore.documentKey];
    expect(bytes, isNotNull);
    return jsonDecode(utf8.decode(bytes!)) as Map<String, dynamic>;
  }

  void seedNativeDoc(Map<String, dynamic> doc) {
    kv.putIfAbsent(ShelfGroupStore.tableName, () => {})[ShelfGroupStore
            .documentKey] =
        Uint8List.fromList(utf8.encode(jsonEncode(doc)));
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fqapp-shelf-group-native-');
    Hive.init(dir.path);
    kv.clear();
    migrated.clear();
    probes.clear();
    commits.clear();
    store.resetForTest();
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
          commits.add(_Commit(storeName, table, entries));
          final bucket = kv.putIfAbsent(table, () => {});
          for (final entry in entries) {
            bucket[entry.key] = Uint8List.fromList(entry.value);
          }
          migrated.add(storeName);
          return entries.length;
        };
    RustStorageBridge.getKvNative =
        ({required String table, required String key}) async => kv[table]?[key];
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          kv.putIfAbsent(table, () => {})[key] = Uint8List.fromList(value);
        };
  });

  tearDown(() async {
    store.resetForTest();
    RustStorageBridge.resetForTest();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('hydrates organization document from native shelf_groups table', () async {
    migrated.add(ShelfGroupStore.boxName);
    seedNativeDoc({
      'version': 1,
      'groups': {
        'g1-abc': {'name': 'Favorites', 'at': 10, 'deleted': false},
        'g2-old': {'name': 'Removed', 'at': 11, 'deleted': true},
      },
      'assignments': {
        'book:101': {'group': 'g1-abc', 'at': 12},
        'book:102': {'group': 'g2-old', 'at': 13},
      },
    });
    final startRevision = store.listenable.value;

    await store.init();

    expect(store.isReady, isTrue);
    expect(store.groups, {'g1-abc': 'Favorites'});
    expect(store.groupOf(_book('101')), 'g1-abc');
    expect(store.groupOf(_book('102')), ShelfGroupStore.unfiled);
    expect(store.nameOf('g1-abc'), 'Favorites');
    expect(store.resolveCategory('g1-abc'), 'g1-abc');
    expect(store.resolveCategory('g2-old'), ShelfGroupStore.all);
    expect(store.listenable.value, startRevision + 1);
    expect(commits, isEmpty);
  });

  test(
    'persists add, rename, assign, unassign, remove, and mergeBackup to native KV',
    () async {
      await store.init();
      expect(store.isReady, isTrue);
      expect(commits, hasLength(1));
      expect(commits.single.storeName, ShelfGroupStore.boxName);
      expect(commits.single.table, ShelfGroupStore.tableName);
      expect(commits.single.entries, isEmpty);

      final startRevision = store.listenable.value;
      final addedId = await store.addGroup('Read Later');
      expect(store.groups, {addedId: 'Read Later'});
      expect(store.listenable.value, startRevision + 1);
      expect(
        ((readNativeDoc()['groups'] as Map<String, dynamic>)[addedId]
            as Map<String, dynamic>)['name'],
        'Read Later',
      );

      await store.renameGroup(addedId, 'Queue');
      expect(store.groups, {addedId: 'Queue'});
      expect(
        ((readNativeDoc()['groups'] as Map<String, dynamic>)[addedId]
            as Map<String, dynamic>)['name'],
        'Queue',
      );

      final bookA = _book('1');
      final bookB = _book('2');
      await store.assignMany([bookA, bookB], addedId);
      expect(store.groupOf(bookA), addedId);
      expect(store.groupOf(bookB), addedId);
      expect(
        ((readNativeDoc()['assignments'] as Map<String, dynamic>)['book:1']
            as Map<String, dynamic>)['group'],
        addedId,
      );

      await store.unassignMany([bookB]);
      expect(store.groupOf(bookB), ShelfGroupStore.unfiled);
      expect(
        ((readNativeDoc()['assignments'] as Map<String, dynamic>)['book:2']
            as Map<String, dynamic>)['group'],
        ShelfGroupStore.unfiled,
      );

      // Same-name group remaps onto the local id; local-book keys are skipped;
      // existing assignments win.
      final merged = await store.mergeBackup({
        'version': 1,
        'groups': {
          'g1-remotesame': {'name': 'Queue', 'at': 100, 'deleted': false},
          'g2-remotenew': {'name': 'Archive', 'at': 101, 'deleted': false},
          'g3-remotedel': {'name': 'Ghost', 'at': 102, 'deleted': true},
        },
        'assignments': {
          'book:1': {'group': 'g2-remotenew', 'at': 103},
          'book:3': {'group': 'g1-remotesame', 'at': 104},
          'book:4': {'group': 'g2-remotenew', 'at': 105},
          'book:local_123_abcd': {'group': 'g2-remotenew', 'at': 106},
        },
      });
      expect(merged, (groups: 1, assignments: 2));
      expect(store.groupOf(bookA), addedId);
      expect(store.groupOfKey('book:3'), addedId);
      expect(store.groupOfKey('book:4'), 'g2-remotenew');
      expect(store.groupOfKey('book:local_123_abcd'), ShelfGroupStore.unfiled);
      expect(store.groups['g2-remotenew'], 'Archive');
      expect(store.groups.containsKey('g3-remotedel'), isFalse);

      // No-op mergeBackup succeeds without requiring a Hive box flush.
      final docBeforeNoop = utf8.decode(
        kv[ShelfGroupStore.tableName]![ShelfGroupStore.documentKey]!,
      );
      final revBeforeNoop = store.listenable.value;
      final noop = await store.mergeBackup({
        'version': 1,
        'groups': {
          'g2-remotenew': {'name': 'Archive', 'at': 101, 'deleted': false},
        },
        'assignments': {
          'book:4': {'group': 'g2-remotenew', 'at': 105},
        },
      });
      expect(noop, (groups: 0, assignments: 0));
      expect(store.listenable.value, revBeforeNoop);
      expect(
        utf8.decode(
          kv[ShelfGroupStore.tableName]![ShelfGroupStore.documentKey]!,
        ),
        docBeforeNoop,
      );

      await store.removeAssignments(['book:4']);
      expect(
        (readNativeDoc()['assignments'] as Map<String, dynamic>).containsKey(
          'book:4',
        ),
        isFalse,
      );

      await store.removeGroup(addedId);
      expect(store.groups.containsKey(addedId), isFalse);
      expect(store.groupOf(bookA), ShelfGroupStore.unfiled);
      expect(
        ((readNativeDoc()['groups'] as Map<String, dynamic>)[addedId]
            as Map<String, dynamic>)['deleted'],
        isTrue,
      );
    },
  );

  test(
    'quarantines corrupt JSON document in native KV and starts empty',
    () async {
      migrated.add(ShelfGroupStore.boxName);
      final corruptBytes = Uint8List.fromList(utf8.encode('{not-json'));
      kv.putIfAbsent(ShelfGroupStore.tableName, () => {})[ShelfGroupStore
              .documentKey] =
          corruptBytes;

      await store.init();

      expect(store.isReady, isTrue);
      expect(store.groups, isEmpty);
      final bucket = kv[ShelfGroupStore.tableName]!;
      final corruptKeys = bucket.keys
          .where((key) => key.startsWith('${ShelfGroupStore.documentKey}.corrupt-'))
          .toList();
      expect(corruptKeys, hasLength(1));
      expect(bucket[corruptKeys.single], corruptBytes);
    },
  );

  test(
    'migrates legacy Hive organization and string corrupt backups, then closes box',
    () async {
      final legacy = await Hive.openBox<dynamic>(ShelfGroupStore.boxName);
      await legacy.put(ShelfGroupStore.documentKey, {
        'version': 1,
        'groups': {
          'g1-leg': {'name': 'Legacy', 'at': 5, 'deleted': false},
        },
        'assignments': {
          'book:7': {'group': 'g1-leg', 'at': 6},
        },
      });
      await legacy.put('${ShelfGroupStore.documentKey}.corrupt-99', '{bad');
      await legacy.put('${ShelfGroupStore.documentKey}.corrupt-num', 42);
      await legacy.put('unrelated_key', 'ignored');
      await legacy.close();

      await store.init();

      expect(store.isReady, isTrue);
      expect(Hive.isBoxOpen(ShelfGroupStore.boxName), isFalse);
      expect(store.groups, {'g1-leg': 'Legacy'});
      expect(store.groupOfKey('book:7'), 'g1-leg');
      expect(commits, hasLength(1));
      expect(commits.single.storeName, ShelfGroupStore.boxName);
      expect(commits.single.table, ShelfGroupStore.tableName);
      final keys = commits.single.entries.map((entry) => entry.key).toSet();
      expect(keys, {
        ShelfGroupStore.documentKey,
        '${ShelfGroupStore.documentKey}.corrupt-99',
      });
      expect(
        utf8.decode(
          kv[ShelfGroupStore.tableName]!['${ShelfGroupStore.documentKey}.corrupt-99']!,
        ),
        '{bad',
      );
    },
  );

  test(
    'leaves migration unmigrated and retries after legacy box collection throws',
    () async {
      final unreadable = File(
        '${dir.path}${Platform.pathSeparator}${ShelfGroupStore.boxName}_enc.hive',
      )..createSync();

      await expectLater(store.init(), throwsA(isA<StateError>()));
      expect(store.isReady, isFalse);
      expect(commits, isEmpty);
      expect(probes, [ShelfGroupStore.boxName]);

      // Replace the unreadable encrypted file with a readable legacy box and
      // confirm the next init retries migration and hydrates the data.
      unreadable.deleteSync();
      final legacy = await Hive.openBox<dynamic>(ShelfGroupStore.boxName);
      await legacy.put(
        ShelfGroupStore.documentKey,
        jsonEncode({
          'version': 1,
          'groups': {
            'g1-retry': {'name': 'Recovered', 'at': 20, 'deleted': false},
          },
          'assignments': <String, dynamic>{},
        }),
      );
      await legacy.close();

      await store.init();

      expect(store.isReady, isTrue);
      expect(store.groups, {'g1-retry': 'Recovered'});
      expect(probes, [ShelfGroupStore.boxName, ShelfGroupStore.boxName]);
      expect(commits, hasLength(1));
      expect(Hive.isBoxOpen(ShelfGroupStore.boxName), isFalse);
    },
  );

  test(
    'failed native write leaves in-memory state unchanged and does not poison queue',
    () async {
      await store.init();
      var failNext = true;
      RustStorageBridge.putKvNative =
          ({
            required String table,
            required String key,
            required List<int> value,
          }) async {
            if (failNext) {
              failNext = false;
              throw StateError('disk full');
            }
            kv.putIfAbsent(table, () => {})[key] = Uint8List.fromList(value);
          };

      final beforeRev = store.listenable.value;
      await expectLater(
        store.addGroup('Broken'),
        throwsA(isA<StateError>()),
      );
      expect(store.groups, isEmpty);
      expect(store.listenable.value, beforeRev);

      final id = await store.addGroup('Working');
      expect(store.groups, {id: 'Working'});
      expect(store.listenable.value, beforeRev + 1);
      expect(
        ((readNativeDoc()['groups'] as Map<String, dynamic>)[id]
            as Map<String, dynamic>)['name'],
        'Working',
      );
    },
  );
}
