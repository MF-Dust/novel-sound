import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _Commit {
  _Commit(this.storeName, this.table, this.entries);

  final String storeName;
  final String table;
  final List<StoreKvEntryDto> entries;
}

/// Legacy Hive → Rust migration through the real stores and boxes, with only
/// the two FRB migration calls faked (the native library is not loaded here).
void main() {
  final commits = <_Commit>[];
  final probes = <String>[];
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fqapp-reader-migration-');
    Hive.init(dir.path);
    commits.clear();
    probes.clear();
    RustStorageBridge.resetForTest();
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async {
      probes.add(storeName);
      return false;
    };
    RustStorageBridge.commitMigrationNative =
        ({
          required String storeName,
          required String table,
          required List<StoreKvEntryDto> entries,
        }) async {
          commits.add(_Commit(storeName, table, entries));
          return entries.length;
        };
    ReaderUnderlineStore.hiveReady = true;
    ReaderBookmarkStore.hiveReady = true;
  });

  tearDown(() async {
    ReaderUnderlineStore.hiveReady = false;
    ReaderBookmarkStore.hiveReady = false;
    RustStorageBridge.resetForTest();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('chapter cache migration marks chapter_cache_meta, not meta', () async {
    await ChapterCacheStore().warmUp();

    expect(commits, hasLength(1));
    expect(commits.single.storeName, 'chapter_cache_v1');
    expect(commits.single.table, 'chapter_cache_meta');
    expect(commits.single.entries, isEmpty);
  });

  test('readable legacy underlines migrate into reader_underlines', () async {
    final legacy = await Hive.openBox<dynamic>('reader_underlines_v1');
    final paragraph = ReaderUnderline(
      bookId: 'b1',
      chapterId: 'c1',
      paraIndex: 7,
      blockIndex: 2,
      text: '原文段落',
      createdAt: 42,
    );
    await legacy.put(paragraph.key, paragraph.toMap());
    final range = ReaderRangeUnderline(
      bookId: 'b1',
      chapterId: 'c1',
      start: 5,
      end: 9,
      text: '选段',
      createdAt: 43,
    );
    await legacy.put(range.key, range.toMap());

    await ReaderUnderlineStore.instance.warmUp();

    expect(commits, hasLength(1));
    final commit = commits.single;
    expect(commit.storeName, 'reader_underlines_v1');
    expect(commit.table, 'reader_underlines');
    expect(commit.entries, hasLength(2));

    final paragraphEntry = commit.entries.firstWhere(
      (entry) => entry.key == 'b1\x00c1\x00p\x007',
    );
    expect(jsonDecode(utf8.decode(paragraphEntry.value)), {
      'book_id': 'b1',
      'chapter_id': 'c1',
      'kind': 'p',
      'para_index': 7,
      'block_index': 2,
      'start': 0,
      'end': 0,
      'text': '原文段落',
      'created_at': 42,
      'style': 'underline',
    });

    final rangeKey =
        'b1\x00c1\x00r\x00${'5'.padLeft(10, '0')}\x00${'9'.padLeft(10, '0')}';
    final rangeEntry = commit.entries.firstWhere(
      (entry) => entry.key == rangeKey,
    );
    expect(jsonDecode(utf8.decode(rangeEntry.value)), {
      'book_id': 'b1',
      'chapter_id': 'c1',
      'kind': 'r',
      'para_index': null,
      'block_index': 0,
      'start': 5,
      'end': 9,
      'text': '选段',
      'created_at': 43,
      'style': 'underline',
    });
  });

  test('an unreadable legacy underline box is not marked migrated', () async {
    // An encrypted box on disk without a usable key: the legacy marks exist but
    // cannot be read right now.
    File(
      '${dir.path}${Platform.pathSeparator}reader_underlines_v1_enc.hive',
    ).createSync();

    await expectLater(
      ReaderUnderlineStore.instance.warmUp(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('无法打开'),
        ),
      ),
    );
    expect(commits, isEmpty);
    expect(probes, ['reader_underlines_v1']);

    // The next call retries instead of treating the store as migrated.
    await expectLater(
      ReaderUnderlineStore.instance.warmUp(),
      throwsA(isA<StateError>()),
    );
    expect(probes, ['reader_underlines_v1', 'reader_underlines_v1']);
    expect(commits, isEmpty);
  });

  test('readable legacy bookmarks migrate into reader_bookmarks', () async {
    final legacy = await Hive.openBox<dynamic>('reader_bookmarks_v1');
    final bookmark = ReaderBookmark(
      bookId: 'b1',
      chapterId: 'c1',
      title: '第一章',
      text: '书签位置',
      sourceOffset: 120,
      createdAt: 7,
    );
    await legacy.put(bookmark.key, bookmark.toMap());

    await ReaderBookmarkStore.instance.warmUp();

    expect(commits, hasLength(1));
    final commit = commits.single;
    expect(commit.storeName, 'reader_bookmarks_v1');
    expect(commit.table, 'reader_bookmarks');
    expect(commit.entries.single.key, 'b1\x00c1\x00${'120'.padLeft(10, '0')}');
    expect(jsonDecode(utf8.decode(commit.entries.single.value)), {
      'book_id': 'b1',
      'chapter_id': 'c1',
      'title': '第一章',
      'text': '书签位置',
      'source_offset': 120,
      'created_at': 7,
    });
  });

  test('an unreadable legacy bookmark box is not marked migrated', () async {
    File(
      '${dir.path}${Platform.pathSeparator}reader_bookmarks_v1_enc.hive',
    ).createSync();

    await expectLater(
      ReaderBookmarkStore.instance.warmUp(),
      throwsA(isA<StateError>()),
    );
    expect(commits, isEmpty);
    expect(probes, ['reader_bookmarks_v1']);

    await expectLater(
      ReaderBookmarkStore.instance.warmUp(),
      throwsA(isA<StateError>()),
    );
    expect(probes, ['reader_bookmarks_v1', 'reader_bookmarks_v1']);
    expect(commits, isEmpty);
  });
}
