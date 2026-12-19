import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  final List<List<StoreTableBatchDto>> multiBatches =
      <List<StoreTableBatchDto>>[];
  final List<String> clearedTables = <String>[];
  final List<(String table, String key)> puts = <(String, String)>[];
  final List<(String table, String key)> deletes = <(String, String)>[];

  bool failPut = false;
  bool failDelete = false;
  bool failBatch = false;
  bool failMultiBatch = false;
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
    RustStorageBridge.applyMultiBatchNative =
        ({required List<StoreTableBatchDto> ops}) async {
          if (failMultiBatch) throw StateError('multi batch failed');
          multiBatches.add(ops);
          for (final op in ops) {
            final target = tableOf(op.table);
            if (op.clearFirst) target.clear();
            for (final key in op.deletes) {
              target.remove(key);
            }
            for (final entry in op.puts) {
              target[entry.key] = Uint8List.fromList(entry.value);
            }
          }
        };
  }
}

String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const histTable = 'history';
  const readTimeTable = 'read_time';
  late _FakeKv kv;
  late LibraryStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    kv = _FakeKv()..install();
    store = LibraryStore.instance..resetForTest();
    ReaderUnderlineStore.hiveReady = false;
    ReaderBookmarkStore.hiveReady = false;
  });

  tearDown(() {
    store.resetForTest();
    RustStorageBridge.resetForTest();
  });

  test(
    'init runs separate migrations, normalizes legacy boxes, retries unreadable box, and skips corrupt entries',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final dir = await Directory.systemTemp.createTemp('library-native-mig-');
      Hive.init(dir.path);
      addTearDown(() async {
        debugDefaultTargetPlatformOverride = null;
        await Hive.close();
        await dir.delete(recursive: true);
      });

      final encReadTimeFile = File(
        '${dir.path}${Platform.pathSeparator}'
        '${EncryptedHive.encryptedBoxName('read_time')}.hive',
      );
      await encReadTimeFile.writeAsBytes(const [1, 2, 3, 4]);

      final legacyHist = await Hive.openBox<dynamic>('history');
      await legacyHist.put(123, {
        'title': '整数键历史',
        'kind': 'book',
        'time': 500,
        'extra': double.nan,
      });
      await legacyHist.put('non_map', 'ignored');
      await legacyHist.close();

      await expectLater(store.init(), throwsA(isA<StateError>()));
      expect(store.isInitialized, isFalse);
      expect(kv.migrated, contains('history'));
      expect(kv.migrated, isNot(contains('read_time')));
      expect(kv.commits, hasLength(1));
      expect(kv.commits.single.$1, 'history');
      expect(kv.commits.single.$2, histTable);
      expect(kv.commits.single.$3, hasLength(1));
      expect(kv.commits.single.$3.single.key, '123');
      final migratedHist =
          jsonDecode(utf8.decode(kv.commits.single.$3.single.value))
              as Map<String, dynamic>;
      expect(migratedHist['title'], '整数键历史');
      expect(migratedHist.containsKey('extra'), isFalse);

      await encReadTimeFile.delete();
      final legacyTimes = await Hive.openBox<dynamic>('read_time');
      final day = _dayKey(DateTime(2026, 1, 2));
      await legacyTimes.put(42, {
        1: 60,
        '1': 90,
        '2026-1-1': 30,
        day: double.nan,
        'inf': double.infinity,
        'negInf': double.negativeInfinity,
        'strNan': 'NaN',
        '_new_media_time_v1': {
          2: 15,
          '2': 25,
          'bad': double.nan,
          'badStr': 'NaN',
        },
      });
      await legacyTimes.put('skip_me', false);
      await legacyTimes.close();

      // Seed corrupt entries directly in native tables to confirm skipping.
      kv.tableOf(histTable)['corrupt_utf8'] = Uint8List.fromList([0xff, 0xfe]);
      kv.tableOf(histTable)['corrupt_json'] = Uint8List.fromList(
        utf8.encode('{bad'),
      );
      kv.seedJson(histTable, 'not_a_map', [1, 2, 3]);
      kv.tableOf(readTimeTable)['corrupt_utf8'] = Uint8List.fromList([0xff]);
      kv.seedJson(readTimeTable, 'not_a_map', 'str');

      await store.init();
      expect(store.isInitialized, isTrue);
      expect(ReaderUnderlineStore.hiveReady, isTrue);
      expect(ReaderBookmarkStore.hiveReady, isTrue);
      expect(await Hive.boxExists('history'), isTrue);
      expect(EncryptedHive.isBoxOpen(Hive, 'history'), isFalse);
      expect(EncryptedHive.isBoxOpen(Hive, 'read_time'), isFalse);
      expect(kv.migrated, containsAll(['history', 'read_time']));
      expect(kv.commits, hasLength(2));
      expect(kv.commits[1].$1, 'read_time');
      expect(kv.commits[1].$2, readTimeTable);

      final migratedTime = kv.decodeEntry(readTimeTable, '42');
      expect(migratedTime['1'], 90);
      expect(migratedTime['2026-1-1'], 30);
      expect(migratedTime.containsKey(day), isFalse);
      expect(migratedTime.containsKey('inf'), isFalse);
      expect(migratedTime.containsKey('negInf'), isFalse);
      expect(migratedTime['strNan'], 'NaN');
      final nested = migratedTime['_new_media_time_v1'] as Map<String, dynamic>;
      expect(nested['2'], 25);
      expect(nested.containsKey('bad'), isFalse);
      expect(nested['badStr'], 'NaN');

      expect(store.historySnapshot().map((e) => e['id']), ['123']);
      expect(store.readTimeSnapshot()['42'], {'1': 90.0, '2026-1-1': 30.0});

      final listCallsBefore = kv.listPrefixCalls;
      await store.init();
      expect(kv.listPrefixCalls, listCallsBefore);
    },
  );

  test(
    'init coalesces concurrent calls and runs SP backfill plus typed history migration on native storage',
    () async {
      final date = DateTime(2026, 2, 1);
      final day = _dayKey(date);
      kv.migrated.addAll(['history', 'read_time']);
      SharedPreferences.setMockInitialValues({
        'hist': jsonEncode([
          {'id': 'sp_new', 'title': '新', 'kind': 'book', 'time': 200},
          {'id': 'sp_old', 'title': '旧', 'kind': 'book', 'time': 100},
          {'id': 'sp_audio', 'title': '旧音频', 'kind': 'audio', 'time': 150},
          {'id': 'existing', 'title': '不应覆盖', 'kind': 'book', 'time': 10},
        ]),
        'read_time_map': jsonEncode({
          'sp_audio': {day: 120},
          'book_1': {day: 60},
        }),
      });
      kv.seedJson(histTable, 'existing', {
        'id': 'existing',
        'title': '保留本地',
        'kind': 'book',
        'time': 999,
      });
      kv.seedJson(readTimeTable, 'book_1', {
        day: 90,
        '_new_media_time_v1': {day: 30},
      });

      final listStarted = Completer<void>();
      final releaseList = Completer<void>();
      final origList = RustStorageBridge.listPrefixNative;
      var firstList = true;
      RustStorageBridge.listPrefixNative =
          ({required String table, required String prefix}) async {
            if (firstList) {
              firstList = false;
              listStarted.complete();
              await releaseList.future;
            }
            return origList(table: table, prefix: prefix);
          };

      final f1 = store.init();
      await listStarted.future;
      final f2 = store.init();
      releaseList.complete();
      await Future.wait([f1, f2]);

      expect(kv.listPrefixCalls, 2);
      final sp = await SharedPreferences.getInstance();
      expect(sp.containsKey('hist'), isFalse);
      expect(sp.containsKey('read_time_map'), isFalse);
      expect(sp.getBool('history_typed_media_migration_v1'), isTrue);

      final existing = await store.historyEntry('existing');
      expect(existing?['title'], '保留本地');
      expect(await store.historyEntry('audio:sp_audio'), isNotNull);
      expect(kv.multiBatches, isNotEmpty);
      final preservationOps = kv.multiBatches.first;
      expect(
        preservationOps.map((o) => o.table),
        orderedEquals([histTable, readTimeTable]),
      );
      expect(store.readTimeSnapshot()['audio:sp_audio'], {day: 120.0});
      // book_1 had 90s (30s new + 60s old); SP backfill of 60s must not double count.
      expect(store.readTimeSnapshot()['book_1'], {day: 90.0});
    },
  );

  test(
    'sync snapshots are non-aliasing and CRUD, merge, sync, and trim persist via KV',
    () async {
      kv.migrated.addAll(['history', 'read_time']);
      await store.init();

      final date = DateTime(2026, 3, 1);
      final day = _dayKey(date);
      final input = <String, dynamic>{
        'id': 'b1',
        'title': '原书',
        'kind': 'book',
        'time': 100,
        'nested': {
          'tags': ['玄幻'],
        },
      };
      await store.addHistory(input);
      (input['nested'] as Map)['tags'] = ['被污染'];
      final snap1 = store.historySnapshot();
      expect((snap1.single['nested'] as Map)['tags'], orderedEquals(['玄幻']));
      snap1.single['title'] = '改写快照';
      ((snap1.single['nested'] as Map)['tags'] as List).add('外改');
      final snap2 = store.historySnapshot();
      expect(snap2.single['title'], '原书');
      expect((snap2.single['nested'] as Map)['tags'], orderedEquals(['玄幻']));

      await store.updateProgress(
        'b1',
        5,
        0.5,
        chapterId: 'c5',
        position: 12,
        maxScroll: 100,
      );
      final updated = await store.historyEntry('b1');
      expect(updated?['episode'], 5);
      expect(updated?['progress'], 0.5);
      expect(updated?['chapterId'], 'c5');

      await store.addHistory({
        'id': 'local_1',
        'title': '本地',
        'kind': 'book',
        'time': 200,
      });
      await store.addHistory({
        'id': 'b2',
        'title': '待删',
        'kind': 'book',
        'time': 300,
      });

      expect(await store.removeHistoryEntry('b2', 'book'), isTrue);
      expect(await store.removeHistoryEntry('b2', 'book'), isFalse);
      expect(
        await store.removeHistoryEntries([
          (contentId: 'b1', kind: 'book'),
          (contentId: 'missing', kind: 'book'),
        ]),
        1,
      );
      expect(store.historySnapshot().map((e) => e['id']), ['local_1']);

      final merged = await store.mergeBackup(
        history: [
          {'id': 'b3', 'title': '备份3', 'kind': 'book', 'time': 10},
          {'id': 'b3', 'title': '重复3', 'kind': 'book', 'time': 20},
          {'id': 'local_1', 'title': '不覆盖', 'kind': 'book', 'time': 999},
        ],
      );
      expect(merged, 1);

      final changed = await store.mergeFanqie([
        {
          'id': 'b3',
          'bookId': 'b3',
          'kind': 'book',
          'title': '番茄新标题',
          'chapterId': 'ch1',
          'time': 500,
          'fanqieImported': true,
        },
        {
          'id': 'b3',
          'bookId': 'b3',
          'kind': 'book',
          'author': '番茄作者',
          'time': 500,
          'fanqieImported': true,
        },
      ]);
      expect(changed, 2);
      final b3 = await store.historyEntry('b3');
      expect(b3?['title'], '番茄新标题');
      expect(b3?['author'], '番茄作者');
      expect(b3?['fanqieImported'], isTrue);

      final rejected = await store.applySyncedRecords(
        history: const [],
        acceptsCurrent: (_) => false,
      );
      expect(rejected, isFalse);

      final accepted = await store.applySyncedRecords(
        history: [
          {'id': 's1', 'title': '云1', 'kind': 'book', 'time': 400},
          {'id': 's1', 'title': '云音频', 'kind': 'audio', 'time': 410},
        ],
        acceptsCurrent: (current) => current.length == 2,
      );
      expect(accepted, isTrue);
      expect(
        store.historySnapshot().map((e) => e['id']),
        unorderedEquals(['local_1', 's1', 'audio:s1']),
      );

      await store.accumulateReadTime('s1', 'book', 120, at: date);
      await store.accumulateReadTime('audio:s1', 'audio', 180, at: date);
      final timeSnap = store.readTimeSnapshot();
      timeSnap['s1']![day] = 9999;
      expect(store.readMinutesOn(date), 5);
      expect(store.readTimeSummary().listeningSeconds, 180);
      expect(store.readTimeKindSnapshot()['audio:s1'], 'audio');

      // Trim local history strictly once local count crosses 100, back down to 50.
      var localCount = store
          .historySnapshot()
          .where((e) => e['fanqieImported'] != true)
          .length;
      final neededForTrim = 101 - localCount;
      for (var i = 0; i < neededForTrim; i++) {
        await store.addHistory({
          'id': 'trim_$i',
          'title': '书$i',
          'kind': 'book',
          'time': 1000 + i,
        });
      }
      final afterTrim = store
          .historySnapshot()
          .where((e) => e['fanqieImported'] != true)
          .toList();
      expect(afterTrim.length, 50);
      expect(afterTrim.any((e) => e['id'] == 'local_1'), isFalse);
      expect(afterTrim.first['id'], 'trim_${neededForTrim - 1}');
    },
  );

  test(
    'maintainReadTime prunes stale days and empty rows via native batches',
    () async {
      kv.migrated.addAll(['history', 'read_time']);
      final overWindow = <String, dynamic>{
        for (var i = 0; i <= LibraryStore.readTimeRetentionDays + 2; i++)
          _dayKey(DateTime.utc(2024, 1, 1).add(Duration(days: i))): 60.0,
      };
      kv.seedJson(readTimeTable, 'old_book', overWindow);
      kv.seedJson(readTimeTable, 'empty_row', {'_media_kind_v1': 'book'});
      await store.init();
      kv.batches.clear();

      await store.maintainReadTime();

      expect(kv.batches, isNotEmpty);
      expect(kv.tableOf(readTimeTable).containsKey('empty_row'), isFalse);
      final kept = kv.decodeEntry(readTimeTable, 'old_book');
      expect(kept.length, LibraryStore.readTimeRetentionDays);
      expect(kept.containsKey('2024-1-1'), isFalse);
    },
  );

  test(
    'clearHistory and clearReadingData bump write guards and clear atomically via applyMultiBatch',
    () async {
      kv.migrated.addAll(['history', 'read_time']);
      await store.init();
      final date = DateTime(2026, 4, 1);
      await store.addHistory({
        'id': 'h1',
        'title': '书1',
        'kind': 'book',
        'time': 1,
      });
      await store.accumulateReadTime('h1', 'book', 120, at: date);

      final guardBeforeHistory = ReadingDataWriteGuard(store);
      final clearHistoryFuture = store.clearHistory();
      expect(guardBeforeHistory.canWriteHistory, isFalse);
      expect(guardBeforeHistory.canWriteReadTime, isTrue);
      await clearHistoryFuture;
      expect(kv.clearedTables, [histTable]);
      expect(store.historySnapshot(), isEmpty);
      expect(store.readMinutesOn(date), 2);

      await store.addHistory({
        'id': 'h2',
        'title': '书2',
        'kind': 'book',
        'time': 2,
      });
      kv.multiBatches.clear();
      final guardBeforeAll = ReadingDataWriteGuard(store);
      final clearAllFuture = store.clearReadingData();
      expect(guardBeforeAll.canWriteHistory, isFalse);
      expect(guardBeforeAll.canWriteReadTime, isFalse);
      await clearAllFuture;

      expect(kv.multiBatches, hasLength(1));
      final ops = kv.multiBatches.single;
      expect(ops.map((o) => o.table), orderedEquals([histTable, readTimeTable]));
      expect(ops.every((o) => o.clearFirst), isTrue);
      expect(store.historySnapshot(), isEmpty);
      expect(store.readTimeSnapshot(), isEmpty);
    },
  );

  test(
    'failed native writes roll back safely without mutating caches or revisions',
    () async {
      kv.migrated.addAll(['history', 'read_time']);
      await store.init();
      final date = DateTime(2026, 5, 1);
      await store.addHistory({
        'id': '1',
        'title': '旧书',
        'kind': 'audio',
        'time': 10,
      });
      await store.accumulateReadTime('1', 'audio', 120, at: date);

      final histRev = store.historyListenable.value;
      final timeRev = store.readTimeListenable.value;
      final histKeysBefore = Set<String>.of(kv.tableOf(histTable).keys);
      final timeKeysBefore = Set<String>.of(kv.tableOf(readTimeTable).keys);

      kv.failPut = true;
      await expectLater(
        store.addHistory({'id': '2', 'title': '失败', 'kind': 'book', 'time': 20}),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        store.accumulateReadTime('1', 'audio', 60, at: date),
        throwsA(isA<StateError>()),
      );
      kv.failPut = false;

      kv.failBatch = true;
      await expectLater(
        store.mergeBackup(
          history: [
            {'id': '3', 'title': '备份', 'kind': 'book', 'time': 30},
          ],
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        store.mergeFanqie([
          {
            'id': '4',
            'bookId': '4',
            'title': '番茄',
            'kind': 'book',
            'time': 40,
          },
        ]),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        store.applySyncedRecords(
          history: [
            {'id': '5', 'title': '云端', 'kind': 'book', 'time': 50},
          ],
          acceptsCurrent: (_) => true,
        ),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        store.removeHistoryEntry('1', 'audio'),
        throwsA(isA<StateError>()),
      );
      kv.failBatch = false;

      kv.failClear = true;
      await expectLater(store.clearHistory(), throwsA(isA<StateError>()));
      kv.failClear = false;

      kv.failMultiBatch = true;
      await expectLater(store.clearReadingData(), throwsA(isA<StateError>()));
      // Cross-table legacy preservation must also roll back atomically.
      await expectLater(
        store.accumulateReadTime('1', 'book', 60, at: date),
        throwsA(isA<StateError>()),
      );
      kv.failMultiBatch = false;

      expect(store.historyListenable.value, histRev);
      expect(store.readTimeListenable.value, timeRev);
      expect(kv.tableOf(histTable).keys, unorderedEquals(histKeysBefore));
      expect(kv.tableOf(readTimeTable).keys, unorderedEquals(timeKeysBefore));
      expect(store.historySnapshot().map((e) => e['id']), ['1']);
      expect(store.readMinutesOn(date), 2);
    },
  );
}
