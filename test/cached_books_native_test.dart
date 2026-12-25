import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/api.dart' as rust;
import 'package:hive_ce/hive.dart';

import 'support/rust_test_init.dart';

void main() {
  late Directory dir;

  setUpAll(() async {
    await initRustForTest();
    dir = Directory.systemTemp.createTempSync('cached_books');
    Hive.init(dir.path);
    await rust.initEncryptedStoreNative(
      dbPath: '${dir.path}/store.redb',
      key: Uint8List(32),
      allowQuarantine: false,
    );
    RustStorageBridge.debugReadyOverride = true;
  });

  tearDownAll(() async {
    RustStorageBridge.resetForTest();
    await Hive.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows keeps the open database locked until the process exits.
    }
  });

  test('book list carries header and counts without the directory', () async {
    final store = ChapterCacheStore();
    Future<void> write(String book) =>
        store.write(bookId: book, chapterId: 'c1', title: '第一章', text: '正文');
    await store.saveBook(
      CachedBook(
        id: 'b1',
        title: '书名',
        cover: 'cover',
        chapters: [
          for (final id in ['c1', 'c2', 'c3'])
            Chapter(itemId: id, title: id, volumeName: ''),
        ],
      ),
    );
    await write('b1');
    await write('b2');

    final books = {for (final book in await store.books()) book.id: book};
    expect(books.keys, unorderedEquals(['b1', 'b2']));
    expect(books['b1']!.title, '书名');
    expect(books['b1']!.cover, 'cover');
    expect(books['b1']!.directoryCount, 3);
    expect(books['b1']!.stats.chapterCount, 1);
    // No saved directory: named by id and sized by its cached chapters.
    expect(books['b2']!.title, 'b2');
    expect(books['b2']!.directoryCount, 1);

    final opened = await store.cachedBook('b1');
    expect(opened!.chapters, hasLength(3));
  });
}
