import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_directory_index.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/lazy_indexed_stack.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:fqapp/widgets/reader/reader_text_selection.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/wenku/archive_shelf.dart';
import 'package:fqapp/widgets/wenku/src/archive_shelf_entry.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

MediaItem _testBook(int i) => MediaItem(
  id: '${2000 + i}',
  title: '测试书$i',
  cover: '',
  author: '作者$i',
  badge: '',
  ep: '',
  kind: 'book',
  source: 'fanqie',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ChapterDirectoryIndex matches string contains semantics accurately', () {
    for (var n = 1; n <= 1200; n++) {
      final s = '$n';
      for (final needle in const ['0', '5', '05', '10', '99', '105', '1200']) {
        expect(
          ChapterDirectoryIndex.containsAsciiDigits(n, needle),
          s.contains(needle),
          reason: 'mismatch for n=$n, needle=$needle',
        );
      }
    }

    final chapters = [
      for (var i = 0; i < 60; i++)
        Chapter(
          itemId: 'c_$i',
          title: '第${i + 1}章 风起',
          volumeName: i < 30 ? '第一卷' : '第二卷',
        ),
    ];
    final index = ChapterDirectoryIndex.of(chapters)..ensureVolumeMeta();
    expect(index.grouped, isTrue);
    List<int> exact(String query) => index.filter(
      query: query,
      matchExactOrdinalOnly: true,
      reversed: true,
    );
    expect(exact('012'), [11]);
    expect(exact('60'), [59]);
    expect(exact('0'), isEmpty);
    expect(exact('61'), isEmpty);
    final unknown = ChapterDirectoryIndex.of([
      Chapter(itemId: 'a', title: '1', volumeName: '', hasKnownIndex: false),
    ]);
    expect(unknown.filter(query: '1', matchExactOrdinalOnly: true), isEmpty);
    expect(index.volumeCounts['第一卷'], 30);
    expect(index.volumeCounts['第二卷'], 30);

    final filtered = index.filter(
      query: '05',
      reversed: true,
      includeVolume: true,
      matchOrdinalSubstring: true,
    );
    expect(filtered, isEmpty);

    final matched = index.filter(
      query: '12',
      reversed: true,
      includeVolume: true,
      matchOrdinalSubstring: true,
    );
    expect(matched, [11]);
  });

  testWidgets(
    'ReaderSelectionScope.narrationListenable only rebuilds affected blocks',
    (tester) async {
      final content = ChapterContent(
        blocks: [
          for (var i = 0; i < 12; i++)
            ChapterParagraph('第$i段测试正文内容：“这是一句独立对话测试文本，用于验证局部重绘隔离。”第二句测试。'),
        ],
      );
      final spec = ReaderLayoutSpec(
        viewport: const Size(390, 844),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(),
        fontFamily: null,
      );
      final layout = ReaderChapterLayout(
        title: '测试章节',
        content: content,
        spec: spec,
      );
      final narration = ValueNotifier<(int, int)?>(null);
      addTearDown(narration.dispose);
      final scope = ReaderSelectionScope(
        geometry: ReaderSelectionGeometry(),
        washColor: const Color(0x33FF9500),
        handleColor: const Color(0xFFE85D04),
        underlineColor: const Color(0xFFE85D04),
        narrationColor: const Color(0x33007AFF),
        narrationListenable: narration,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderPageContent(
              page: layout.pages.first,
              spec: spec,
              selectionScope: scope,
            ),
          ),
        ),
      );
      await tester.pump();

      final targetBlock = layout.blocks[2];
      var rebuiltMarks = 0;
      var rebuiltPage = 0;
      final prev = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (e, builtOnce) {
        if (e.widget is ReaderBlockMarkLayer) rebuiltMarks++;
        if (e.widget is ReaderPageContent) rebuiltPage++;
        prev?.call(e, builtOnce);
      };
      try {
        narration.value = (targetBlock.start + 1, targetBlock.start + 6);
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = prev;
      }

      expect(rebuiltPage, 0);
      expect(rebuiltMarks, 1);
    },
  );

  testWidgets('ShellDock ignores keyboard viewInsets updates', (tester) async {
    final inset = ValueNotifier<double>(0);
    addTearDown(inset.dispose);
    void noop(int _) {}
    final dock = ShellDock(
      selectedIndex: 0,
      onSelected: noop,
      staticMaterial: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: ValueListenableBuilder<double>(
          valueListenable: inset,
          child: dock,
          builder: (context, bottomInset, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(viewInsets: EdgeInsets.only(bottom: bottomInset)),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pump();

    var dockRebuilds = 0;
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, builtOnce) {
      if (e.widget is ShellDock) dockRebuilds++;
      prev?.call(e, builtOnce);
    };
    try {
      for (var i = 1; i <= 10; i++) {
        inset.value = i * 20.0;
        await tester.pump();
      }
    } finally {
      debugOnRebuildDirtyWidget = prev;
    }

    expect(dockRebuilds, 0);
  });

  testWidgets('MinePage skips redundant rebuilds across tab switches', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final directory = Directory.systemTemp.createTempSync('fqapp-mine-perf-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
    });

    final tab = ValueNotifier<int>(0);
    addTearDown(tab.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: tab,
            builder: (context, idx, _) => LazyIndexedStack(
              index: idx,
              children: const [
                SizedBox.expand(key: ValueKey('tab0')),
                SizedBox.expand(key: ValueKey('tab1')),
                MinePage(),
              ],
            ),
          ),
        ),
      ),
    );
    tab.value = 2;
    await tester.pump();
    await tester.pump();

    var mineRebuilds = 0;
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, builtOnce) {
      if (e.widget is MinePage ||
          e.widget.runtimeType.toString() == '_MinePageState') {
        mineRebuilds++;
      }
      prev?.call(e, builtOnce);
    };
    try {
      tab.value = 0;
      await tester.pump();
      tab.value = 2;
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = prev;
    }

    expect(mineRebuilds, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ArchiveFileCarousel CoverFlow does not rebuild wrapper per frame', (
    tester,
  ) async {
    final prevEink = einkModeNotifier.value;
    einkModeNotifier.value = false;
    addTearDown(() => einkModeNotifier.value = prevEink);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final entries = [
      for (var i = 0; i < 6; i++)
        ArchiveShelfEntry(item: _testBook(i), sourceLabel: '番茄'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: ArchiveFileCarousel(
            entries: entries,
            onOpen: (_) {},
            directReading: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    var transformWidgetBuilds = 0;
    final prev = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (e, builtOnce) {
      if (e.widget is CoverFlowTransformLayer) transformWidgetBuilds++;
      prev?.call(e, builtOnce);
    };
    try {
      final pageView = find.descendant(
        of: find.byType(ArchiveFileCarousel),
        matching: find.byType(PageView),
      );
      await tester.drag(pageView, const Offset(-60, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
    } finally {
      debugOnRebuildDirtyWidget = prev;
    }

    expect(transformWidgetBuilds, 0);
    await tester.pumpAndSettle();
  });
}
