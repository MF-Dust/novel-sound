import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _FakeKv {
  final Map<String, Map<String, Uint8List>> tables =
      <String, Map<String, Uint8List>>{};
  final Set<String> migrated = <String>{};
  final List<String> probes = <String>[];
  final List<(String storeName, String table, List<StoreKvEntryDto> entries)>
  commits = <(String, String, List<StoreKvEntryDto>)>[];
  final List<List<StoreTableBatchDto>> multiBatches =
      <List<StoreTableBatchDto>>[];
  final List<(String table, String key)> puts = <(String, String)>[];
  final List<(String table, String prefix)> listPrefixes = <(String, String)>[];
  final List<(String table, String key)> gets = <(String, String)>[];

  bool failPut = false;
  bool failMultiBatch = false;

  Map<String, Uint8List> tableOf(String table) =>
      tables.putIfAbsent(table, () => <String, Uint8List>{});

  void seedJson(String table, String key, Object? value) {
    tableOf(table)[key] = Uint8List.fromList(utf8.encode(jsonEncode(value)));
  }

  Map<String, dynamic> decodeJson(String table, String key) =>
      jsonDecode(utf8.decode(tableOf(table)[key]!)) as Map<String, dynamic>;

  String decodeString(String table, String key) =>
      utf8.decode(tableOf(table)[key]!);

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
          listPrefixes.add((table, prefix));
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
          gets.add((table, key));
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
    RustStorageBridge.applyMultiBatchNative =
        ({required List<StoreTableBatchDto> ops}) async {
          if (failMultiBatch) throw StateError('multi batch failed');
          multiBatches.add(List<StoreTableBatchDto>.of(ops));
          for (final op in ops) {
            final target = tableOf(op.table);
            if (op.clearFirst) {
              target.clear();
            } else {
              for (final key in op.deletes) {
                target.remove(key);
              }
            }
            for (final entry in op.puts) {
              target[entry.key] = Uint8List.fromList(entry.value);
            }
          }
        };
  }
}

CachedAudioBook _book(
  String bookId, {
  String toneId = 't1',
  String title = '测试书',
  String cover = 'https://example.invalid/cover.png',
  List<Chapter>? chapters,
}) => CachedAudioBook(
  bookId: bookId,
  title: title,
  cover: cover,
  toneId: toneId,
  chapters:
      chapters ??
      [
        Chapter(itemId: 'c1', title: '第一章', volumeName: ''),
        Chapter(itemId: 'c2', title: '第二章', volumeName: ''),
      ],
);

CachedAudioChapter _chapter({
  required String bookId,
  required String itemId,
  required String toneId,
  required String filePath,
  String title = '第一章',
  int index = 0,
  String keyHex = 'aabbccdd',
  int bytes = 128,
  int cachedAt = 1000,
  int? durationMs = 60000,
}) => CachedAudioChapter(
  bookId: bookId,
  itemId: itemId,
  toneId: toneId,
  title: title,
  index: index,
  keyHex: keyHex,
  bytes: bytes,
  filePath: filePath,
  cachedAt: cachedAt,
  durationMs: durationMs,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storeName = 'audio_download_v1';
  const booksTable = 'audio_download_books';
  const chaptersTable = 'audio_download_chapters';
  const keysTable = 'audio_download_keys';

  late Directory tempDir;
  late _FakeKv kv;
  late HiveAudioDownloadStore store;

  Future<String> writeOwnedFile(String name, int size) async {
    final root = await store.directory();
    final file = File('${root.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(Uint8List(size));
    return file.path;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('audio-dl-native-');
    Hive.init(tempDir.path);
    kv = _FakeKv()..install();
    store = HiveAudioDownloadStore(directoryResolver: () async => tempDir)
      ..resetForTest();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    store.resetForTest();
    RustStorageBridge.resetForTest();
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('warmUp hydrates valid chapters and skips corrupt entries', () async {
    kv.seedJson(chaptersTable, 'chapter:c1|t1', {
      'bookId': 'b1',
      'itemId': 'c1',
      'toneId': 't1',
      'title': 'C1',
      'index': 0,
      'bytes': 120,
      'filePath': '/tmp/c1.m4a',
      'cachedAt': 10,
    });
    kv.seedJson(chaptersTable, 'chapter:c2|t2', {
      'bookId': 'b2',
      'itemId': 'c2',
      'toneId': 't2',
      'title': 'C2',
      'index': 1,
      'bytes': 230,
      'filePath': '/tmp/c2.m4a',
      'cachedAt': 20,
    });
    kv.tableOf(chaptersTable)['chapter:bad-utf8|t1'] = Uint8List.fromList([
      0xff,
      0xfe,
    ]);
    kv.tableOf(chaptersTable)['chapter:bad-json|t1'] = Uint8List.fromList(
      utf8.encode('{broken'),
    );
    kv.seedJson(chaptersTable, 'chapter:not-map|t1', [1, 2, 3]);
    kv.seedJson(chaptersTable, 'chapter:missing-path|t1', {
      'bookId': 'b1',
      'itemId': 'missing-path',
      'toneId': 't1',
      'bytes': 999,
    });
    kv.seedJson(chaptersTable, 'other:ignored', {
      'bookId': 'b9',
      'itemId': 'x9',
      'toneId': 't9',
      'bytes': 500,
      'filePath': '/tmp/x9.m4a',
    });

    expect(store.isReady, isFalse);
    await store.warmUp();

    expect(store.isReady, isTrue);
    expect(kv.probes, [storeName]);
    expect(kv.commits, hasLength(1));
    expect(kv.commits.single.$1, storeName);
    expect(kv.commits.single.$2, booksTable);
    expect(kv.commits.single.$3, isEmpty);
    expect(kv.listPrefixes, [(chaptersTable, 'chapter:')]);

    kv.gets.clear();
    expect(await store.isDownloaded('c1', toneId: 't1'), isTrue);
    expect(await store.isDownloaded('c2', toneId: 't2'), isTrue);
    expect(await store.isDownloaded('bad-utf8', toneId: 't1'), isFalse);
    expect(await store.isDownloaded('missing-path', toneId: 't1'), isFalse);
    expect(await store.downloadedIds('b1', toneId: 't1'), {'c1'});
    expect(await store.downloadedIds('b2', toneId: 't2'), {'c2'});
    expect(await store.totalBytes(), 350);
    expect(kv.gets, isEmpty);

    await store.warmUp();
    expect(kv.listPrefixes, hasLength(1));
  });

  test('ensureBook and saveChapter split chapter and key across tables', () async {
    kv.migrated.add(storeName);
    await store.warmUp();

    final book = _book('b1', toneId: 't1');
    await store.ensureBook(book);
    expect(kv.puts, [(booksTable, 'book:b1|t1')]);
    expect(kv.decodeJson(booksTable, 'book:b1|t1')['title'], '测试书');
    expect(store.changes.latest?.kind, AudioDownloadChangeKind.bookEnsured);

    final f1 = await writeOwnedFile('b1_c1_t1.m4a', 100);
    final f2 = await writeOwnedFile('b1_c2_t1.m4a', 250);
    await store.saveChapter(
      _chapter(
        bookId: 'b1',
        itemId: 'c1',
        toneId: 't1',
        filePath: f1,
        bytes: 100,
        keyHex: 'deadbeef',
      ),
    );
    await store.saveChapter(
      _chapter(
        bookId: 'b1',
        itemId: 'c2',
        toneId: 't1',
        filePath: f2,
        index: 1,
        bytes: 250,
        keyHex: '',
        durationMs: null,
      ),
    );

    expect(kv.multiBatches, hasLength(2));
    expect(
      kv.multiBatches.first.map((op) => op.table),
      unorderedEquals([keysTable, chaptersTable]),
    );
    final storedChapter = kv.decodeJson(chaptersTable, 'chapter:c1|t1');
    expect(storedChapter.containsKey('keyHex'), isFalse);
    expect(storedChapter['bytes'], 100);
    expect(kv.decodeString(keysTable, 'key:c1|t1'), 'deadbeef');
    expect(kv.decodeString(keysTable, 'key:c2|t1'), '');
    expect(store.changes.latest?.kind, AudioDownloadChangeKind.chapterSaved);

    final loaded = await store.chapter('c1', toneId: 't1');
    expect(loaded, isNotNull);
    expect(loaded!.keyHex, 'deadbeef');
    expect(loaded.filePath, f1);
    expect(loaded.durationMs, 60000);

    final plain = await store.chapter('c2', toneId: 't1');
    expect(plain, isNotNull);
    expect(plain!.keyHex, '');
    expect(plain.durationMs, isNull);

    kv.gets.clear();
    expect(await store.isDownloaded('c1', toneId: 't1'), isTrue);
    expect(await store.downloadedIds('b1', toneId: 't1'), {'c1', 'c2'});
    expect(await store.totalBytes(), 350);
    expect(kv.gets, isEmpty);

    // Overwriting an existing chapter replaces its byte total cleanly.
    final f1Updated = await writeOwnedFile('b1_c1_t1.m4a', 175);
    await store.saveChapter(
      _chapter(
        bookId: 'b1',
        itemId: 'c1',
        toneId: 't1',
        filePath: f1Updated,
        bytes: 175,
        keyHex: 'cafebabe',
      ),
    );
    expect(await store.totalBytes(), 425);
    expect(await store.downloadedIds('b1', toneId: 't1'), {'c1', 'c2'});
    expect((await store.chapter('c1', toneId: 't1'))!.keyHex, 'cafebabe');
  });

  test('removeChapter deletes book atomically only on the last chapter', () async {
    kv.migrated.add(storeName);
    await store.warmUp();

    final f1 = await writeOwnedFile('b1_c1_t1.m4a', 100);
    final f2 = await writeOwnedFile('b1_c2_t1.m4a', 200);
    final f3 = await writeOwnedFile('b1_c1_t2.m4a', 300);

    await store.ensureBook(_book('b1', toneId: 't1'));
    await store.ensureBook(_book('b1', toneId: 't2'));
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c1', toneId: 't1', filePath: f1, bytes: 100),
    );
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c2', toneId: 't1', filePath: f2, bytes: 200),
    );
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c1', toneId: 't2', filePath: f3, bytes: 300),
    );
    kv.multiBatches.clear();

    await store.removeChapter('c1', toneId: 't1');
    expect(kv.multiBatches, hasLength(1));
    expect(
      kv.multiBatches.single.map((op) => op.table),
      unorderedEquals([chaptersTable, keysTable]),
    );
    expect(kv.tableOf(booksTable).containsKey('book:b1|t1'), isTrue);
    expect(kv.tableOf(chaptersTable).containsKey('chapter:c1|t1'), isFalse);
    expect(kv.tableOf(keysTable).containsKey('key:c1|t1'), isFalse);
    expect(File(f1).existsSync(), isFalse);
    expect(await store.totalBytes(), 500);
    expect(await store.downloadedIds('b1', toneId: 't1'), {'c2'});
    expect(store.changes.latest?.kind, AudioDownloadChangeKind.chapterRemoved);
    expect(store.changes.latest?.bookId, 'b1');

    kv.multiBatches.clear();
    await store.removeChapter('c2', toneId: 't1');
    expect(kv.multiBatches, hasLength(1));
    expect(
      kv.multiBatches.single.map((op) => op.table),
      unorderedEquals([chaptersTable, keysTable, booksTable]),
    );
    expect(kv.tableOf(booksTable).containsKey('book:b1|t1'), isFalse);
    expect(kv.tableOf(chaptersTable).containsKey('chapter:c2|t1'), isFalse);
    expect(kv.tableOf(keysTable).containsKey('key:c2|t1'), isFalse);
    expect(File(f2).existsSync(), isFalse);
    // Other tone of the same book stays intact.
    expect(kv.tableOf(booksTable).containsKey('book:b1|t2'), isTrue);
    expect(kv.tableOf(chaptersTable).containsKey('chapter:c1|t2'), isTrue);
    expect(kv.tableOf(keysTable).containsKey('key:c1|t2'), isTrue);
    expect(File(f3).existsSync(), isTrue);
    expect(await store.downloadedIds('b1', toneId: 't1'), isEmpty);
    expect(await store.totalBytes(), 300);
  });

  test('removeBook atomically deletes book, chapters, and keys for one tone', () async {
    kv.migrated.add(storeName);
    await store.warmUp();

    final f1 = await writeOwnedFile('b1_c1_t1.m4a', 110);
    final f2 = await writeOwnedFile('b1_c2_t1.m4a', 220);
    final f3 = await writeOwnedFile('b1_c1_t2.m4a', 330);
    final f4 = await writeOwnedFile('b2_c9_t1.m4a', 440);

    await store.ensureBook(_book('b1', toneId: 't1'));
    await store.ensureBook(_book('b1', toneId: 't2'));
    await store.ensureBook(_book('b2', toneId: 't1'));
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c1', toneId: 't1', filePath: f1, bytes: 110),
    );
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c2', toneId: 't1', filePath: f2, bytes: 220),
    );
    await store.saveChapter(
      _chapter(bookId: 'b1', itemId: 'c1', toneId: 't2', filePath: f3, bytes: 330),
    );
    await store.saveChapter(
      _chapter(bookId: 'b2', itemId: 'c9', toneId: 't1', filePath: f4, bytes: 440),
    );
    kv.multiBatches.clear();

    await store.removeBook('b1', toneId: 't1');
    expect(kv.multiBatches, hasLength(1));
    final opsByTable = {for (final op in kv.multiBatches.single) op.table: op};
    expect(opsByTable[booksTable]!.deletes, ['book:b1|t1']);
    expect(
      opsByTable[chaptersTable]!.deletes,
      unorderedEquals(['chapter:c1|t1', 'chapter:c2|t1']),
    );
    expect(
      opsByTable[keysTable]!.deletes,
      unorderedEquals(['key:c1|t1', 'key:c2|t1']),
    );
    expect(File(f1).existsSync(), isFalse);
    expect(File(f2).existsSync(), isFalse);
    expect(File(f3).existsSync(), isTrue);
    expect(File(f4).existsSync(), isTrue);
    expect(await store.downloadedIds('b1', toneId: 't1'), isEmpty);
    expect(await store.downloadedIds('b1', toneId: 't2'), {'c1'});
    expect(await store.downloadedIds('b2', toneId: 't1'), {'c9'});
    expect(await store.totalBytes(), 770);
    expect(store.changes.latest?.kind, AudioDownloadChangeKind.bookRemoved);
  });

  test('failed writes leave tables, files, index, and changes unchanged', () async {
    kv.migrated.add(storeName);
    await store.warmUp();

    final f1 = await writeOwnedFile('b1_c1_t1.m4a', 150);
    final f2 = await writeOwnedFile('b1_c2_t1.m4a', 250);
    await store.ensureBook(_book('b1', toneId: 't1'));
    await store.saveChapter(
      _chapter(
        bookId: 'b1',
        itemId: 'c1',
        toneId: 't1',
        filePath: f1,
        bytes: 150,
        keyHex: '1122',
      ),
    );
    final changeCount = store.changes.value;
    final booksSnapshot = Map<String, Uint8List>.of(kv.tableOf(booksTable));
    final chaptersSnapshot = Map<String, Uint8List>.of(
      kv.tableOf(chaptersTable),
    );
    final keysSnapshot = Map<String, Uint8List>.of(kv.tableOf(keysTable));

    kv.failPut = true;
    await expectLater(
      store.ensureBook(_book('b2', toneId: 't1')),
      throwsA(isA<StateError>()),
    );
    kv.failPut = false;

    kv.failMultiBatch = true;
    await expectLater(
      store.saveChapter(
        _chapter(
          bookId: 'b1',
          itemId: 'c2',
          toneId: 't1',
          filePath: f2,
          bytes: 250,
          keyHex: '3344',
        ),
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.saveChapter(
        _chapter(
          bookId: 'b1',
          itemId: 'c1',
          toneId: 't1',
          filePath: f1,
          bytes: 999,
          keyHex: '5566',
        ),
      ),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.removeChapter('c1', toneId: 't1'),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      store.removeBook('b1', toneId: 't1'),
      throwsA(isA<StateError>()),
    );
    kv.failMultiBatch = false;

    expect(store.changes.value, changeCount);
    expect(kv.tableOf(booksTable).keys, unorderedEquals(booksSnapshot.keys));
    expect(
      kv.tableOf(chaptersTable).keys,
      unorderedEquals(chaptersSnapshot.keys),
    );
    expect(kv.tableOf(keysTable).keys, unorderedEquals(keysSnapshot.keys));
    expect(kv.decodeJson(chaptersTable, 'chapter:c1|t1')['bytes'], 150);
    expect(kv.decodeString(keysTable, 'key:c1|t1'), '1122');
    expect(File(f1).existsSync(), isTrue);
    expect(await store.totalBytes(), 150);
    expect(await store.isDownloaded('c1', toneId: 't1'), isTrue);
    expect(await store.isDownloaded('c2', toneId: 't1'), isFalse);

    // Queue recovers cleanly after errors.
    await store.saveChapter(
      _chapter(
        bookId: 'b1',
        itemId: 'c2',
        toneId: 't1',
        filePath: f2,
        bytes: 250,
        keyHex: '3344',
      ),
    );
    expect(await store.totalBytes(), 400);
    expect(store.changes.value, changeCount + 1);
  });

  test('migrates legacy Hive box into all three tables in one atomic batch', () async {
    final legacy = await Hive.openBox<dynamic>(storeName);
    await legacy.put('book:b1|t1', {
      'bookId': 'b1',
      'title': '旧音频书',
      'cover': 'cover-1',
      'toneId': 't1',
      'chapters': [
        {'itemId': 'c1', 'title': '第一章'},
      ],
      'cachedAt': 100,
    });
    await legacy.put('chapter:c1|t1', {
      'bookId': 'b1',
      'itemId': 'c1',
      'toneId': 't1',
      'title': '第一章',
      'index': 0,
      'bytes': 512,
      'filePath': '/tmp/legacy-c1.m4a',
      'cachedAt': 200,
      'keyHex': 'should-be-stripped',
    });
    await legacy.put('key:c1|t1', 'abcdef');
    await legacy.put('key:c2|t1', '');
    await legacy.put('book:ignored', 'not-a-map');
    await legacy.put(42, 'non-string-key');

    await store.warmUp();

    expect(store.isReady, isTrue);
    expect(kv.multiBatches, hasLength(1));
    expect(
      kv.multiBatches.single.map((op) => op.table),
      unorderedEquals([booksTable, chaptersTable, keysTable]),
    );
    expect(kv.commits, hasLength(1));
    expect(kv.commits.single.$1, storeName);
    expect(kv.commits.single.$2, booksTable);
    expect(kv.decodeJson(booksTable, 'book:b1|t1')['title'], '旧音频书');
    final migratedChapter = kv.decodeJson(chaptersTable, 'chapter:c1|t1');
    expect(migratedChapter.containsKey('keyHex'), isFalse);
    expect(migratedChapter['bytes'], 512);
    expect(kv.decodeString(keysTable, 'key:c1|t1'), 'abcdef');
    expect(kv.decodeString(keysTable, 'key:c2|t1'), '');

    expect(await store.downloadedIds('b1', toneId: 't1'), {'c1'});
    expect(await store.totalBytes(), 512);
    final chapter = await store.chapter('c1', toneId: 't1');
    expect(chapter, isNotNull);
    expect(chapter!.keyHex, 'abcdef');
  });

  test('migration throws when legacy box is unreadable and retries cleanly', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final encFile = File(
      '${tempDir.path}${Platform.pathSeparator}'
      '${EncryptedHive.encryptedBoxName(storeName)}.hive',
    );
    await encFile.writeAsBytes(const [1, 2, 3, 4]);

    await expectLater(store.warmUp(), throwsA(isA<StateError>()));
    expect(store.isReady, isFalse);
    expect(kv.commits, isEmpty);
    expect(kv.multiBatches, isEmpty);

    await encFile.delete();
    final legacy = await Hive.openBox<dynamic>(storeName);
    await legacy.put('book:b9|t1', {
      'bookId': 'b9',
      'title': '重试迁移书',
      'cover': '',
      'toneId': 't1',
      'chapters': [
        {'itemId': 'c9', 'title': '第九章'},
      ],
    });
    await legacy.put('chapter:c9|t1', {
      'bookId': 'b9',
      'itemId': 'c9',
      'toneId': 't1',
      'title': '第九章',
      'index': 0,
      'bytes': 64,
      'filePath': '/tmp/retry-c9.m4a',
      'cachedAt': 300,
    });
    await legacy.put('key:c9|t1', '99aa');

    await store.warmUp();
    expect(store.isReady, isTrue);
    expect(kv.commits, hasLength(1));
    expect(kv.multiBatches, hasLength(1));
    expect(await store.totalBytes(), 64);
    expect((await store.chapter('c9', toneId: 't1'))!.keyHex, '99aa');
  });
}
