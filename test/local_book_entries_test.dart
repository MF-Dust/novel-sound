import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/book_open_preferences.dart';
import 'package:fqapp/services/imported_book_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/library_stats_fixture.dart';
import 'support/rust_test_init.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;

  setUpAll(() async {
    await initRustForTest();
    supportDir = await Directory.systemTemp.createTemp('fqapp-local-books-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? supportDir.path
              : null,
        );
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (supportDir.existsSync()) {
      await supportDir.delete(recursive: true);
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'reader_scroll_chapter_mode': 'replace',
      'shelfLayout': 'list',
    });
  });

  void disableHiveDecorationsForReader() {
    // ReaderPage's underline store opens its own encrypted box; these tests
    // only need the shelf/history boxes, so keep that optional box dormant.
    ReaderUnderlineStore.hiveReady = false;
  }

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int attempts = 120,
  }) async {
    for (var i = 0; i < attempts && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  MediaItem createLocalBook(String marker) {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final suffix = marker.codeUnits
        .fold<int>(0, (hash, unit) => (hash * 31 + unit) & 0x7fffffff)
        .toRadixString(16);
    final id = 'local_${stamp}_$suffix';
    final dir = Directory('${supportDir.path}/imported_books/$id')
      ..createSync(recursive: true);
    File('${dir.path}/book.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'title': '$marker 本地测试书',
        'author': '本地作者',
        'format': 'txt',
        'addedAt': DateTime.now().millisecondsSinceEpoch,
        'chapters': [
          {'id': 'chapter-1', 'title': '第一章 开始', 'file': 'chapter_0001.txt'},
          {'id': 'chapter-2', 'title': '第二章 继续', 'file': 'chapter_0002.txt'},
        ],
      }),
    );
    File(
      '${dir.path}/chapter_0001.txt',
    ).writeAsStringSync('第一章 开始\n$marker 本地正文内容。\n\n${'补充正文。' * 20}');
    File(
      '${dir.path}/chapter_0002.txt',
    ).writeAsStringSync('第二章 继续\n更多$marker 正文。');
    return MediaItem(
      id: id,
      title: '$marker 本地测试书',
      cover: '',
      author: '本地作者',
      badge: '本地',
      ep: '2',
      kind: 'book',
    );
  }

  Future<void> addLocalHistory(MediaItem item) =>
      LibraryStore.instance.addHistory({
        'id': item.id,
        'contentId': item.id,
        'bookId': item.id,
        'kind': 'book',
        'title': item.title,
        'author': item.author,
        'ep': item.ep,
        'chapterId': 'chapter-1',
        'episode': 0,
        'progress': 0.25,
        'time': DateTime.now().millisecondsSinceEpoch,
      });

  testWidgets('openBookDetail enters local books without a detail page', (
    tester,
  ) async {
    await tester.runAsync(() => openTestLibrary());
    disableHiveDecorationsForReader();
    final item = createLocalBook('direct');
    // Resolve the store root under real async before the reader loads it, so
    // later tests do not await a root future started inside fake async.
    await tester.runAsync(() => ImportedBookStore.instance.book(item.id));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                ElevatedButton(
                  key: const ValueKey('open-discover'),
                  onPressed: () => openBookDetail(context, item),
                  child: const Text('发现入口'),
                ),
                ElevatedButton(
                  key: const ValueKey('open-shelf'),
                  onPressed: () =>
                      openBookDetail(context, item, entry: BookOpenEntry.shelf),
                  child: const Text('书架入口'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    for (final key in ['open-discover', 'open-shelf']) {
      await tester.tap(find.byKey(ValueKey(key)));
      await waitFor(tester, find.byType(ReaderPage));
      await waitFor(tester, find.byKey(const ValueKey('reader-page-surface')));
      final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
      expect(reader.bookId, item.id);
      expect(reader.localOnly, isTrue);
      expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
      Navigator.of(tester.element(find.byType(ReaderPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('removing a local book keeps files and its history readable', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'shelfLayout': 'list'});
    final item = createLocalBook('shelf');
    await tester.runAsync(() async {
      await openTestShelf();
      disableHiveDecorationsForReader();
      await addLocalHistory(item);
      await ShelfStore.instance.add(item);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          connectivity: () async => (online: false, metered: false),
        ),
      ),
    );
    final rowFinder = find.byKey(ValueKey('shelf-book-book:${item.id}'));
    await waitFor(tester, rowFinder);
    await tester.pumpAndSettle();
    expect(rowFinder, findsOneWidget);

    await tester.longPress(rowFinder);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('shelf-remove-action')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var i = 0; i < 60 && ShelfStore.instance.records().isNotEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(ShelfStore.instance.records(), isEmpty);

    // The imported files stay on disk so saved history is not a dead entry.
    final kept = await tester.runAsync(
      () => ImportedBookStore.instance.book(item.id),
    );
    expect(kept, isNotNull);
    expect(kept!.chapters, isNotEmpty);
    final stored = await tester.runAsync(
      () => ImportedBookStore.instance.chapterText(
        item.id,
        kept.chapters.first.itemId,
      ),
    );
    expect(stored, contains('shelf 本地正文内容'));

    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('library-tabs')),
        matching: find.text('浏览历史'),
      ),
    );
    await tester.pumpAndSettle();
    final historyRow = find.byKey(ValueKey('shelf-book-book:${item.id}'));
    expect(historyRow, findsOneWidget);
    await tester.tap(historyRow);
    await waitFor(tester, find.byType(ReaderPage));
    await waitFor(tester, find.byKey(const ValueKey('reader-page-surface')));
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.bookId, item.id);
    expect(reader.localOnly, isTrue);
    expect(find.byType(DetailPage, skipOffstage: false), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
