import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/download_resume_store.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

void main() {
  const storeName = 'download_resume_v1';
  const tableName = 'download_resume_journal';

  DownloadResumeEntry sampleEntry({
    String itemId = 'item_1',
    String toneId = 'tone_1',
    DownloadResumeStage stage = DownloadResumeStage.ready,
  }) {
    final key = DownloadKey(DownloadKind.audio, itemId, toneId);
    return DownloadResumeEntry(
      key,
      stage,
      identity: DownloadIdentity(
        containerId: 'book_1',
        keyHex: '00112233445566778899aabbccddeeff',
        rendition: 'audio',
        height: 0,
        qualityHeight: 0,
        total: 1024,
        requestedDigest: 'a' * 64,
        effectiveDigest: 'b' * 64,
      ),
      record: const DownloadRecord(
        title: '第一章',
        index: 0,
        cachedAt: 1700000000000,
        durationMs: 60000,
      ),
      finalOwned:
          stage == DownloadResumeStage.ready ||
          stage == DownloadResumeStage.promoted,
    );
  }

  late Directory tempDir;
  late Map<String, Map<String, Uint8List>> kv;
  late Set<String> migrated;
  late List<String> migrationProbes;
  late List<({String storeName, String table, List<StoreKvEntryDto> entries})>
  migrationCommits;
  late List<({String table, String key})> getCalls;
  late List<({String table, String key, Uint8List value})> putCalls;
  late List<({String table, String key})> deleteCalls;
  late DownloadResumeStore store;

  Map<String, Uint8List> bucket(String table) =>
      kv.putIfAbsent(table, () => <String, Uint8List>{});

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('download-resume-native-');
    Hive.init(tempDir.path);
    kv = <String, Map<String, Uint8List>>{};
    migrated = <String>{};
    migrationProbes = <String>[];
    migrationCommits =
        <({String storeName, String table, List<StoreKvEntryDto> entries})>[];
    getCalls = <({String table, String key})>[];
    putCalls = <({String table, String key, Uint8List value})>[];
    deleteCalls = <({String table, String key})>[];
    store = DownloadResumeStore();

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
          migrationCommits.add((
            storeName: storeName,
            table: table,
            entries: entries,
          ));
          final target = bucket(table);
          for (final entry in entries) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
          migrated.add(storeName);
          return entries.length;
        };
    RustStorageBridge.getKvNative =
        ({required String table, required String key}) async {
          getCalls.add((table: table, key: key));
          final bytes = bucket(table)[key];
          return bytes == null ? null : Uint8List.fromList(bytes);
        };
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          final bytes = Uint8List.fromList(value);
          bucket(table)[key] = bytes;
          putCalls.add((table: table, key: key, value: bytes));
        };
    RustStorageBridge.deleteKvNative =
        ({required String table, required String key}) async {
          deleteCalls.add((table: table, key: key));
          return bucket(table).remove(key) != null;
        };
  });

  tearDown(() async {
    store.resetForTest();
    RustStorageBridge.resetForTest();
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('writes, reads, and removes entries in download_resume_journal', () async {
    final entry = sampleEntry();
    final key = entry.key;

    await store.write(entry);

    expect(migrationProbes, [storeName]);
    expect(migrationCommits, hasLength(1));
    expect(migrationCommits.single.storeName, storeName);
    expect(migrationCommits.single.table, tableName);
    expect(migrationCommits.single.entries, isEmpty);
    expect(putCalls, hasLength(1));
    expect(putCalls.single.table, tableName);
    expect(putCalls.single.key, key.storageKey);
    expect(
      jsonDecode(utf8.decode(putCalls.single.value)),
      equals(entry.toMap()),
    );

    final loaded = await store.read(key);
    expect(loaded, isNotNull);
    expect(loaded!.toMap(), equals(entry.toMap()));
    expect(getCalls, [(table: tableName, key: key.storageKey)]);

    final reloaded = DownloadResumeStore();
    expect((await reloaded.read(key))!.toMap(), equals(entry.toMap()));
    expect(migrationProbes, [storeName]);

    await store.remove(key);
    expect(deleteCalls, [(table: tableName, key: key.storageKey)]);
    expect(await store.read(key), isNull);
    expect(
      await store.read(DownloadKey(DownloadKind.audio, 'missing', 'tone_1')),
      isNull,
    );
  });

  test(
    'returns null for corrupt UTF-8, invalid JSON, non-map JSON, and bad schema',
    () async {
      migrated.add(storeName);
      final k1 = DownloadKey(DownloadKind.audio, 'bad_utf8', 't1');
      final k2 = DownloadKey(DownloadKind.audio, 'bad_json', 't1');
      final k3 = DownloadKey(DownloadKind.audio, 'non_map', 't1');
      final k4 = DownloadKey(DownloadKind.audio, 'bad_schema', 't1');

      bucket(tableName)
        ..[k1.storageKey] = Uint8List.fromList([0xFF, 0xFE])
        ..[k2.storageKey] = Uint8List.fromList(utf8.encode('{not-json'))
        ..[k3.storageKey] = Uint8List.fromList(utf8.encode('[1,2,3]'))
        ..[k4.storageKey] = Uint8List.fromList(
          utf8.encode(jsonEncode({'version': 99})),
        );

      expect(await store.read(k1), isNull);
      expect(await store.read(k2), isNull);
      expect(await store.read(k3), isNull);
      expect(await store.read(k4), isNull);
    },
  );

  test(
    'migrates legacy Hive map entries, skips corrupt entries, and closes box',
    () async {
      final entry = sampleEntry();
      final legacy = await Hive.openBox<dynamic>(storeName);
      await legacy.putAll({
        entry.key.storageKey: entry.toMap(),
        'audio:nested|1': {
          1: 'one',
          'ratio': double.infinity,
          'nested': {2: double.nan},
        },
        'audio:bad_obj|1': {'when': DateTime.utc(2026)},
        'noise_string': 'ignored',
      });
      await legacy.close();

      final recovered = await store.read(entry.key);

      expect(Hive.isBoxOpen(storeName), isFalse);
      expect(migrationCommits, hasLength(1));
      expect(migrationCommits.single.storeName, storeName);
      expect(migrationCommits.single.table, tableName);
      expect(
        migrationCommits.single.entries.map((e) => e.key),
        unorderedEquals([entry.key.storageKey, 'audio:nested|1']),
      );
      expect(recovered, isNotNull);
      expect(recovered!.toMap(), equals(entry.toMap()));
      expect(
        jsonDecode(utf8.decode(bucket(tableName)['audio:nested|1']!)),
        equals({
          '1': 'one',
          'ratio': null,
          'nested': {'2': null},
        }),
      );
    },
  );

  test('keeps an already-open legacy Hive box open after migration', () async {
    final entry = sampleEntry(itemId: 'open_item', toneId: 'open_tone');
    final legacy = await Hive.openBox<dynamic>(storeName);
    await legacy.put(entry.key.storageKey, entry.toMap());

    final recovered = await store.read(entry.key);

    expect(Hive.isBoxOpen(storeName), isTrue);
    expect(migrationCommits, hasLength(1));
    expect(recovered, isNotNull);
    expect(recovered!.toMap(), equals(entry.toMap()));
  });

  test(
    'throws on unreadable legacy Hive box and keeps migration retryable',
    () async {
      final entry = sampleEntry(itemId: 'retry_item', toneId: 'retry_tone');
      final encFile = File(
        '${tempDir.path}${Platform.pathSeparator}${storeName}_enc.hive',
      )..createSync();

      await expectLater(store.read(entry.key), throwsA(isA<StateError>()));
      expect(migrationProbes, [storeName]);
      expect(migrationCommits, isEmpty);

      await expectLater(store.read(entry.key), throwsA(isA<StateError>()));
      expect(migrationProbes, [storeName, storeName]);
      expect(migrationCommits, isEmpty);

      encFile.deleteSync();
      final legacy = await Hive.openBox<dynamic>(storeName);
      await legacy.put(entry.key.storageKey, entry.toMap());
      await legacy.close();

      final recovered = await store.read(entry.key);
      expect(migrationCommits, hasLength(1));
      expect(recovered, isNotNull);
      expect(recovered!.toMap(), equals(entry.toMap()));
    },
  );

  test('memory() stays isolated from native storage', () async {
    final entry = sampleEntry(itemId: 'mem_item', toneId: 'mem_tone');
    final memory = DownloadResumeStore.memory();

    await memory.write(entry);
    final loaded = await memory.read(entry.key);
    expect(loaded, isNotNull);
    expect(loaded!.toMap(), equals(entry.toMap()));
    expect(migrationProbes, isEmpty);
    expect(migrationCommits, isEmpty);
    expect(getCalls, isEmpty);
    expect(putCalls, isEmpty);
    expect(deleteCalls, isEmpty);

    await memory.remove(entry.key);
    expect(await memory.read(entry.key), isNull);
    expect(deleteCalls, isEmpty);

    expect(await store.read(entry.key), isNull);
  });
}
