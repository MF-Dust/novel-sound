import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/pages/multi_device_sync_page.dart';
import 'package:fqapp/pages/my_notes_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/services/reading_goal_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';

class _FakeBookmarks extends ReaderBookmarkStore {
  List<ReaderBookmark> records = [];

  @override
  Future<List<ReaderBookmark>> loadAll({
    bool failWhenUnavailable = true,
  }) async {
    final sorted = List<ReaderBookmark>.of(records)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return sorted;
  }

  @override
  Future<void> remove(String key) async {
    records.removeWhere((e) => e.key == key);
    changes.value++;
  }
}

class _FakeUnderlines extends ReaderUnderlineStore {
  List<ReaderUnderline> paragraphs = [];
  List<ReaderRangeUnderline> ranges = [];

  @override
  Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> ranges})
  >
  loadAll({bool failWhenUnavailable = true}) async {
    final p = List<ReaderUnderline>.of(paragraphs)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final r = List<ReaderRangeUnderline>.of(ranges)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return (paragraphs: p, ranges: r);
  }

  @override
  Future<void> remove(String key) async {
    paragraphs.removeWhere((e) => e.key == key);
    ranges.removeWhere((e) => e.key == key);
    changes.value++;
  }
}

class _RouteObserver extends NavigatorObserver {
  Route<dynamic>? lastRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastRoute = route;
  }
}

void main() {
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ReadingGoalPreferences.instance.resetForTest();
    directory = await Directory.systemTemp.createTemp('fqapp-mine-features-');
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
  });

  tearDown(() async {
    await Hive.close();
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  });

  test('ReadingGoalPreferences loads, clamps, and persists', () async {
    final prefs = ReadingGoalPreferences.instance;
    await prefs.load();
    expect(prefs.value, ReadingGoalPreferences.defaultMinutes);

    await prefs.setGoalMinutes(45);
    expect(prefs.value, 45);

    prefs.resetForTest();
    await prefs.load();
    expect(prefs.value, 45);

    await prefs.setGoalMinutes(9999);
    expect(prefs.value, ReadingGoalPreferences.maxMinutes);

    await prefs.setGoalMinutes(0);
    expect(prefs.value, 0);
  });

  test(
    'ReaderBookmarkStore and ReaderUnderlineStore loadAll across books',
    () async {
      final bookmarkStore = ReaderBookmarkStore(hive: Hive);
      final underlineStore = ReaderUnderlineStore(hive: Hive);
      ReaderBookmarkStore.hiveReady = true;
      ReaderUnderlineStore.hiveReady = true;

      await bookmarkStore.add(
        const ReaderBookmark(
          bookId: 'book-a',
          chapterId: 'c1',
          title: '第一章',
          text: '书签摘录甲',
          sourceOffset: 10,
          createdAt: 1000,
        ),
      );
      await bookmarkStore.add(
        const ReaderBookmark(
          bookId: 'book-b',
          chapterId: 'c2',
          title: '第二章',
          text: '书签摘录乙',
          sourceOffset: 20,
          createdAt: 3000,
        ),
      );
      await underlineStore.add(
        const ReaderUnderline(
          bookId: 'book-a',
          chapterId: 'c1',
          blockIndex: 1,
          text: '段落划线甲',
          createdAt: 2000,
        ),
      );
      await underlineStore.addRange(
        const ReaderRangeUnderline(
          bookId: 'book-b',
          chapterId: 'c2',
          start: 5,
          end: 15,
          text: '选文划线乙',
          createdAt: 4000,
        ),
      );

      final allBookmarks = await bookmarkStore.loadAll();
      expect(allBookmarks.map((e) => e.bookId), ['book-b', 'book-a']);

      final allUnderlines = await underlineStore.loadAll();
      expect(allUnderlines.paragraphs.single.text, '段落划线甲');
      expect(allUnderlines.ranges.single.text, '选文划线乙');
    },
  );

  testWidgets(
    'Archive MinePage shows live identity metrics, recent reading, goal picker, and sync/notes entries',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          MediaItem(
            id: 'shelf-1',
            title: '藏书一号',
            cover: '',
            author: '作者甲',
            badge: '',
            ep: '',
            kind: 'book',
          ),
        );
        for (var i = 0; i < 4; i++) {
          await LibraryStore.instance.addHistory({
            'id': 'recent-$i',
            'title': '最近作品$i',
            'kind': 'book',
            'episode': i,
            'time': 1000 + i * 1000,
          });
        }
        await LibraryStore.instance.accumulateReadTime(
          'recent-3',
          'book',
          900, // 15 minutes
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: const MinePage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('本地阅读档案 · 小说与听书'), findsOneWidget);
      expect(find.textContaining('短剧'), findsNothing);
      expect(find.byKey(const ValueKey('mine-identity-today')), findsOneWidget);
      expect(find.byKey(const ValueKey('mine-identity-shelf')), findsOneWidget);
      expect(find.text('1本'), findsOneWidget);
      expect(find.text('今日目标 15 / 30 分钟'), findsOneWidget);

      // Recent reading shows top 3 and opens sheet for all 4.
      expect(find.byKey(const ValueKey('mine-recent-reading')), findsOneWidget);
      expect(find.text('最近作品3'), findsWidgets);
      expect(find.text('最近作品0'), findsNothing);

      final showAll = find.byKey(const ValueKey('mine-recent-show-all'));
      await tester.scrollUntilVisible(showAll, 200);
      await tester.ensureVisible(showAll);
      await tester.tap(showAll);
      await tester.pumpAndSettle();
      expect(find.text('最近阅读 (4)'), findsOneWidget);
      expect(find.text('最近作品0'), findsWidgets);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // Goal sheet adjusts daily reading target.
      final goalStrip = find.byKey(const ValueKey('archive-mine-goal-strip'));
      await tester.scrollUntilVisible(goalStrip, -200);
      await tester.ensureVisible(goalStrip);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 120));
      await tester.pumpAndSettle();
      await tester.tap(goalStrip);
      await tester.pumpAndSettle();
      expect(find.text('每日阅读目标'), findsOneWidget);

      final customInput = find.byKey(
        const ValueKey('reading-goal-custom-input'),
      );
      await tester.ensureVisible(customInput);
      await tester.enterText(customInput, '2');
      final applyBtn = find.byKey(const ValueKey('reading-goal-custom-apply'));
      await tester.ensureVisible(applyBtn);
      await tester.tap(applyBtn);
      await tester.pump();
      expect(find.textContaining('请输入 5 到'), findsOneWidget);

      final preset15 = find.byKey(const ValueKey('reading-goal-preset-15'));
      await tester.ensureVisible(preset15);
      await tester.tap(preset15);
      await tester.pumpAndSettle();
      expect(find.text('已达成今日目标（15 分钟）'), findsOneWidget);

      // New entries: 多端同步 and 书签与划线.
      final syncEntry = find.byKey(const ValueKey('mine-sync'));
      await tester.scrollUntilVisible(syncEntry, 200);
      expect(syncEntry, findsOneWidget);
      expect(find.byKey(const ValueKey('mine-notes')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Archive MineEntries navigates to MultiDeviceSyncPage and MyNotesPage',
    (tester) async {
      final observer = _RouteObserver();
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        MaterialApp(navigatorObservers: [observer], home: const MinePage()),
      );
      await tester.pumpAndSettle();

      final syncEntry = find.byKey(const ValueKey('mine-sync'));
      await tester.scrollUntilVisible(syncEntry, 120);
      await tester.ensureVisible(syncEntry);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: syncEntry, matching: find.text('多端同步')),
      );
      await tester.pump();
      final ctx = tester.element(find.byType(MinePage));
      expect(
        (observer.lastRoute! as MaterialPageRoute).builder(ctx),
        isA<MultiDeviceSyncPage>(),
      );

      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(MultiDeviceSyncPage))).pop();
      await tester.pumpAndSettle();

      final notesEntry = find.byKey(const ValueKey('mine-notes'));
      await tester.scrollUntilVisible(notesEntry, 120);
      await tester.ensureVisible(notesEntry);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: notesEntry, matching: find.text('书签与划线')),
      );
      await tester.pump();
      expect(
        (observer.lastRoute! as MaterialPageRoute).builder(ctx),
        isA<MyNotesPage>(),
      );
    },
  );

  testWidgets(
    'Classic MinePage shows updated copy, goal strip, and new entries',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.createTheme(
            Brightness.light,
            style: AppThemeStyle.classic,
          ),
          home: const MinePage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('读书、听书、看漫的时长都会记在这里'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('classic-mine-goal-strip')),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('classic-mine-notes')),
        200,
      );
      expect(find.byKey(const ValueKey('classic-mine-sync')), findsOneWidget);
      expect(find.byKey(const ValueKey('classic-mine-notes')), findsOneWidget);
    },
  );

  testWidgets(
    'MyNotesPage filters, searches, copies, opens, and deletes notes',
    (tester) async {
      final bookmarks = _FakeBookmarks()
        ..records = [
          const ReaderBookmark(
            bookId: 'b1',
            chapterId: 'c1',
            title: '第一章 风起',
            text: '书签摘录内容',
            sourceOffset: 12,
            createdAt: 2000,
          ),
        ];
      final underlines = _FakeUnderlines()
        ..paragraphs = [
          const ReaderUnderline(
            bookId: 'b2',
            chapterId: 'c9',
            blockIndex: 4,
            text: '段落划线佳句',
            createdAt: 3000,
          ),
        ]
        ..ranges = [
          const ReaderRangeUnderline(
            bookId: 'b1',
            chapterId: 'c2',
            start: 1,
            end: 8,
            text: '选文划线片段',
            createdAt: 1000,
          ),
        ];

      await tester.runAsync(() async {
        await ShelfStore.instance.add(
          MediaItem(
            id: 'b1',
            title: '山海经笔记',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
        );
        await ShelfStore.instance.add(
          MediaItem(
            id: 'b2',
            title: '长安十二时辰',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'book',
          ),
        );
      });

      final clipboardLog = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardLog.add('${(call.arguments as Map)['text']}');
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final observer = _RouteObserver();
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [observer],
          home: MyNotesPage(
            bookmarkStore: bookmarks,
            underlineStore: underlines,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('共 3 条 · 书签 1 · 划线 2'), findsOneWidget);
      expect(find.text('山海经笔记'), findsNWidgets(2));
      expect(find.text('长安十二时辰'), findsOneWidget);

      // Filter to bookmarks only.
      await tester.tap(find.byKey(const ValueKey('my-notes-filter-bookmarks')));
      await tester.pumpAndSettle();
      expect(find.text('书签摘录内容'), findsOneWidget);
      expect(find.text('段落划线佳句'), findsNothing);

      // Filter to underlines and search.
      await tester.tap(
        find.byKey(const ValueKey('my-notes-filter-underlines')),
      );
      await tester.pumpAndSettle();
      expect(find.text('段落划线佳句'), findsOneWidget);
      expect(find.text('选文划线片段'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('my-notes-search')),
        '长安',
      );
      await tester.pumpAndSettle();
      expect(find.text('段落划线佳句'), findsOneWidget);
      expect(find.text('选文划线片段'), findsNothing);

      // Copy note text.
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(clipboardLog, ['段落划线佳句']);

      // Delete note with confirmation.
      await tester.tap(find.byTooltip('删除笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(underlines.paragraphs, isEmpty);
      expect(find.text('没有匹配的记录'), findsOneWidget);

      // Clear search & switch to all, open remaining book.
      await tester.tap(find.byTooltip('清空搜索'));
      await tester.tap(find.byKey(const ValueKey('my-notes-filter-all')));
      await tester.pumpAndSettle();
      final openBtn = find.text('打开书籍').first;
      final ctx = tester.element(find.byType(MyNotesPage));
      await tester.tap(openBtn);
      await tester.pump();
      final page =
          (observer.lastRoute! as MaterialPageRoute).builder(ctx) as DetailPage;
      expect(page.item.id, 'b1');
    },
  );
}
