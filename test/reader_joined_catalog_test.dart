import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final spec = ReaderLayoutSpec(
    viewport: const Size(360, 600),
    textScaler: TextScaler.noScaling,
    preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.4),
    fontFamily: null,
  );

  JoinedReaderChapter buildChapter(String id) {
    final content = ChapterContent(
      blocks: [
        for (var p = 0; p < 14; p++)
          ChapterParagraph('$id paragraph $p: ${'正文测试内容。' * 4}'),
      ],
    );
    return JoinedReaderChapter(
      id,
      'raw-$id',
      content,
      null,
      ReaderChapterLayout(title: 'Chapter $id', content: content, spec: spec),
    );
  }

  testWidgets(
    'catalog insertion remaps the window by chapter identity and keeps the anchor',
    (tester) async {
      final a = buildChapter('a');
      final b = buildChapter('b');
      final c = buildChapter('c');
      final catalog = ValueNotifier<_Catalog>(
        _Catalog(chapters: [a, b, c], index: 1, revision: 0),
      );
      addTearDown(catalog.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final joinedKey = GlobalKey<ReaderJoinedScrollState>();

      await tester.pumpWidget(
        _JoinedCatalogHarness(
          catalog: catalog,
          joinedKey: joinedKey,
          controller: controller,
        ),
      );
      await _settle(tester);
      final state = joinedKey.currentState!;
      expect(state.chapterAt(0), same(a));
      expect(state.chapterAt(2), same(c));

      controller.jumpTo(state.chapterStart(1) + 40);
      await tester.pump();
      expect(state.position!.index, 1);
      final anchor = state.position!.chapter.layout.textOffsetAtScroll(
        state.position!.scroll,
      );

      // An ordinary scroll within the window must not be treated as a catalog
      // change: the measured window stays put.
      controller.jumpTo(state.chapterStart(2) + 20);
      await tester.pump();
      expect(state.chapterAt(0), same(a));
      controller.jumpTo(state.chapterStart(1) + 40);
      await tester.pump();

      // A refresh that rebuilds the list without moving chapters must keep
      // the measured window (resume from background does this often).
      catalog.value = _Catalog(chapters: [a, b, c], index: 1, revision: 5);
      await tester.pump();
      expect(state.chapterAt(0), same(a));
      expect(state.chapterAt(2), same(c));

      final d = buildChapter('d');
      catalog.value = _Catalog(chapters: [d, a, b, c], index: 2, revision: 6);
      await _settle(tester);

      // The old index 1 held b and old index 2 held c. Keeping the window
      // keyed by index would show c at 2, b at 3 and save the wrong chapter.
      expect(state.chapterAt(2), same(b));
      expect(state.chapterAt(1), same(a));
      expect(state.chapterAt(3), same(c));
      expect(state.position!.index, 2);
      expect(
        state.position!.chapter.layout.textOffsetAtScroll(
          state.position!.scroll,
        ),
        anchor,
      );
    },
  );

  testWidgets('catalog reorder follows chapters instead of indices', (
    tester,
  ) async {
    final a = buildChapter('a');
    final b = buildChapter('b');
    final c = buildChapter('c');
    final catalog = ValueNotifier<_Catalog>(
      _Catalog(chapters: [a, b, c], index: 1, revision: 0),
    );
    addTearDown(catalog.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final joinedKey = GlobalKey<ReaderJoinedScrollState>();

    await tester.pumpWidget(
      _JoinedCatalogHarness(
        catalog: catalog,
        joinedKey: joinedKey,
        controller: controller,
      ),
    );
    await _settle(tester);
    final state = joinedKey.currentState!;
    controller.jumpTo(state.chapterStart(1) + 40);
    await tester.pump();
    final anchor = state.position!.chapter.layout.textOffsetAtScroll(
      state.position!.scroll,
    );

    catalog.value = _Catalog(chapters: [a, c, b], index: 2, revision: 1);
    await _settle(tester);

    expect(state.chapterAt(0), same(a));
    expect(state.chapterAt(1), same(c));
    expect(state.chapterAt(2), same(b));
    expect(state.position!.index, 2);
    expect(
      state.position!.chapter.layout.textOffsetAtScroll(state.position!.scroll),
      anchor,
    );
  });

  testWidgets('catalog shrink drops cached chapters that left the catalog', (
    tester,
  ) async {
    final a = buildChapter('a');
    final b = buildChapter('b');
    final c = buildChapter('c');
    final d = buildChapter('d');
    final catalog = ValueNotifier<_Catalog>(
      _Catalog(chapters: [a, b, c, d], index: 2, revision: 0),
    );
    addTearDown(catalog.dispose);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final joinedKey = GlobalKey<ReaderJoinedScrollState>();

    await tester.pumpWidget(
      _JoinedCatalogHarness(
        catalog: catalog,
        joinedKey: joinedKey,
        controller: controller,
      ),
    );
    await _settle(tester);
    final state = joinedKey.currentState!;
    expect(state.chapterAt(1), same(b));
    expect(state.chapterAt(3), same(d));
    controller.jumpTo(state.chapterStart(2) + 40);
    await tester.pump();
    final anchor = state.position!.chapter.layout.textOffsetAtScroll(
      state.position!.scroll,
    );

    catalog.value = _Catalog(chapters: [a, b, c], index: 2, revision: 1);
    await _settle(tester);

    expect(state.chapterAt(2), same(c));
    expect(state.chapterAt(3), isNull);
    expect(state.position!.index, 2);
    expect(
      state.position!.chapter.layout.textOffsetAtScroll(state.position!.scroll),
      anchor,
    );

    // Removing a chapter before the visible one shifts every later index down.
    catalog.value = _Catalog(chapters: [b, c], index: 1, revision: 2);
    await _settle(tester);

    expect(state.chapterAt(0), same(b));
    expect(state.chapterAt(1), same(c));
    expect(state.chapterAt(2), isNull);
    expect(state.position!.index, 1);
    expect(
      state.position!.chapter.layout.textOffsetAtScroll(state.position!.scroll),
      anchor,
    );
  });

  testWidgets(
    'in-flight load from the previous catalog cannot land on a new index',
    (tester) async {
      final a = buildChapter('a');
      final b = buildChapter('b');
      final c = buildChapter('c');
      final d = buildChapter('d');
      final lateC = Completer<JoinedReaderChapter>();
      final catalog = ValueNotifier<_Catalog>(
        _Catalog(
          chapters: [a, b, c],
          index: 1,
          revision: 0,
          load: (chapters, index) =>
              index == 2 ? lateC.future : Future.value(chapters[index]),
        ),
      );
      addTearDown(catalog.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final joinedKey = GlobalKey<ReaderJoinedScrollState>();

      await tester.pumpWidget(
        _JoinedCatalogHarness(
          catalog: catalog,
          joinedKey: joinedKey,
          controller: controller,
        ),
      );
      await _settle(tester);
      final state = joinedKey.currentState!;
      expect(state.chapterAt(0), same(a));
      expect(state.chapterAt(2), isNull);
      controller.jumpTo(state.chapterStart(1) + 40);
      await tester.pump();
      final anchor = state.position!.chapter.layout.textOffsetAtScroll(
        state.position!.scroll,
      );

      catalog.value = _Catalog(
        chapters: [d, a, b, c],
        index: 2,
        revision: 1,
        load: (chapters, index) => Future.value(chapters[index]),
      );
      await _settle(tester);
      expect(state.chapterAt(2), same(b));
      expect(state.chapterAt(3), same(c));

      // The loader request started before the refresh now completes with the
      // chapter it was asked for under the old index. It must be discarded
      // rather than overwrite the chapter that moved to that index.
      lateC.complete(c);
      await _settle(tester);
      expect(state.chapterAt(2), same(b));
      expect(state.chapterAt(3), same(c));
      expect(state.position!.index, 2);
      expect(
        state.position!.chapter.layout.textOffsetAtScroll(
          state.position!.scroll,
        ),
        anchor,
      );
    },
  );

  testWidgets(
    'ReaderPage follows the visible chapter through a catalog refresh',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'reader_page_mode': 'scroll',
        'reader_scroll_chapter_mode': 'joined',
      });
      final a = _catalogChapter('a');
      final b = _catalogChapter('b');
      final c = _catalogChapter('c');
      final d = _catalogChapter('d');
      final harnessKey = GlobalKey<_ReaderCatalogHarnessState>();
      await tester.pumpWidget(
        MaterialApp(
          home: _ReaderCatalogHarness(
            key: harnessKey,
            chapters: [a, b, c],
            startIndex: 1,
          ),
        ),
      );
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(ReaderJoinedScroll).evaluate().isNotEmpty) break;
      }
      expect(find.byType(ReaderJoinedScroll), findsOneWidget);
      final state = tester.state<ReaderJoinedScrollState>(
        find.byType(ReaderJoinedScroll),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (state.chapterAt(0) != null && state.chapterAt(2) != null) break;
      }
      expect(state.chapterAt(0)?.chapterId, 'a');
      expect(state.chapterAt(2)?.chapterId, 'c');

      state.jumpToChapterOffset(1, 40);
      await tester.pump();
      expect(state.position!.index, 1);
      final anchor = state.position!.chapter.layout.textOffsetAtScroll(
        state.position!.scroll,
      );

      // The directory refresh inserts a chapter before the one being read. The
      // host remaps its own _index; the joined window must follow it instead of
      // reporting the old index and saving progress for the wrong chapter.
      harnessKey.currentState!.refresh([d, a, b, c]);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(state.chapterAt(2)?.chapterId, 'b');
      expect(state.chapterAt(1)?.chapterId, 'a');
      expect(state.chapterAt(3)?.chapterId, 'c');
      expect(state.position!.index, 2);
      expect(
        state.position!.chapter.layout.textOffsetAtScroll(
          state.position!.scroll,
        ),
        anchor,
      );
    },
  );
}

Chapter _catalogChapter(String id) =>
    Chapter(itemId: id, title: 'Chapter $id', volumeName: '');

String _catalogChapterText(String id) =>
    List.generate(14, (p) => '$id paragraph $p: ${'正文测试内容。' * 4}').join('\n\n');

class _ReaderCatalogHarness extends StatefulWidget {
  const _ReaderCatalogHarness({
    super.key,
    required this.chapters,
    required this.startIndex,
  });

  final List<Chapter> chapters;
  final int startIndex;

  @override
  State<_ReaderCatalogHarness> createState() => _ReaderCatalogHarnessState();
}

class _ReaderCatalogHarnessState extends State<_ReaderCatalogHarness> {
  late List<Chapter> chapters = widget.chapters;

  void refresh(List<Chapter> next) => setState(() => chapters = next);

  @override
  Widget build(BuildContext context) => ReaderPage(
    bookId: 'book',
    title: 'Book',
    chapters: chapters,
    startIndex: widget.startIndex,
    localOnly: true,
    chapterLoader: (chapter) async => _catalogChapterText(chapter.itemId),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

class _Catalog {
  _Catalog({
    required this.chapters,
    required this.index,
    required this.revision,
    Future<JoinedReaderChapter> Function(
      List<JoinedReaderChapter> chapters,
      int index,
    )?
    load,
  }) : load = load ?? ((chapters, index) => Future.value(chapters[index]));

  final List<JoinedReaderChapter> chapters;
  final int index;
  final int revision;
  final Future<JoinedReaderChapter> Function(
    List<JoinedReaderChapter> chapters,
    int index,
  )
  load;

  Map<String, int> get indexById => {
    for (var i = 0; i < chapters.length; i++) chapters[i].chapterId: i,
  };
}

class _JoinedCatalogHarness extends StatelessWidget {
  const _JoinedCatalogHarness({
    required this.catalog,
    required this.joinedKey,
    required this.controller,
  });

  final ValueNotifier<_Catalog> catalog;
  final GlobalKey<ReaderJoinedScrollState> joinedKey;
  final ScrollController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          height: 600,
          child: ValueListenableBuilder<_Catalog>(
            valueListenable: catalog,
            builder: (context, value, _) => ReaderJoinedScroll(
              key: joinedKey,
              controller: controller,
              index: value.index,
              chapter: value.chapters[value.index],
              chapterCount: value.chapters.length,
              catalogRevision: value.revision,
              chapterIndexById: value.indexById,
              loader: (index, _) => value.load(value.chapters, index),
              onPosition: (_) {},
              onDragStart: () {},
              blockBuilder: (_, chapterLayout, block) =>
                  SizedBox(height: block.height, child: Text(block.text)),
            ),
          ),
        ),
      ),
    );
  }
}
