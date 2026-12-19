import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_paged_view.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final spec = ReaderLayoutSpec(
    viewport: const Size(300, 400),
    textScaler: TextScaler.noScaling,
    preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.35),
    fontFamily: null,
  );

  ChapterContent pagedContent() => ChapterContent(
    blocks: [
      for (var i = 0; i < 80; i++)
        ChapterParagraph('第$i段：这是用于验证快速翻页与分片排版的正文内容，包含足够多的字符来产生多页。'),
    ],
  );

  test('ReaderChapterLayoutBuilder resumes slices and matches sync layout', () {
    final content = pagedContent();
    final sync = ReaderChapterLayout(
      title: '测试章节',
      content: content,
      spec: spec,
    );
    final builder = ReaderChapterLayoutBuilder(
      title: '测试章节',
      content: content,
      spec: spec,
    );
    addTearDown(builder.dispose);

    var steps = 0;
    while (!builder.isDone) {
      builder.step(maxElements: 2);
      steps++;
      expect(steps, lessThan(200));
    }
    final result = builder.result!;
    expect(steps, greaterThan(1));
    expect(result.blocks.length, sync.blocks.length);
    expect(result.pages.length, sync.pages.length);
    expect(result.contentHeight, sync.contentHeight);
    expect(result.textLength, sync.textLength);
    for (var i = 0; i < sync.blocks.length; i++) {
      final expected = sync.blocks[i];
      final actual = result.blocks[i];
      expect(actual.text, expected.text);
      expect(actual.start, expected.start);
      expect(actual.top, expected.top);
      expect(actual.height, expected.height);
      expect(actual.lines.length, expected.lines.length);
    }
    for (var i = 0; i < sync.pages.length; i++) {
      expect(result.pages[i].start, sync.pages[i].start);
      expect(result.pages[i].end, sync.pages[i].end);
      expect(result.pages[i].fragments.length, sync.pages[i].fragments.length);
    }
  });

  testWidgets('rapid taps during a slide turn are queued and catch up', (
    tester,
  ) async {
    final layout = ReaderChapterLayout(
      title: '测试章节',
      content: pagedContent(),
      spec: spec,
    );
    expect(layout.pages.length, greaterThanOrEqualTo(5));
    final pagedKey = GlobalKey<ReaderPagedViewState>();
    final changed = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(300, 400)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 400,
                child: ReaderPagedView(
                  key: pagedKey,
                  layout: layout,
                  pageIndex: 0,
                  hasPreviousChapter: false,
                  hasNextChapter: false,
                  onPageChanged: changed.add,
                  onBoundary: (_) async {},
                  onDragStart: () {},
                  turnStyle: ReaderPageTurnStyle.slide,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final state = pagedKey.currentState!;
    final firstTurn = state.turnPage(1);
    await tester.pump(const Duration(milliseconds: 40));
    unawaited(state.turnPage(1));
    unawaited(state.turnPage(1));
    expect(state.pendingTurnDirections, [1, 1]);
    expect(state.isTurning, isTrue);

    await tester.pumpAndSettle();
    await firstTurn;
    expect(changed.last, 3);
    expect(state.pendingTurnDirections, isEmpty);
    expect(state.isTurning, isFalse);
  });

  testWidgets('rapid taps also queue for the curl page-turn style', (
    tester,
  ) async {
    final layout = ReaderChapterLayout(
      title: '测试章节',
      content: pagedContent(),
      spec: spec,
    );
    final pagedKey = GlobalKey<ReaderPagedViewState>();
    final changed = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(300, 400)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                height: 400,
                child: ReaderPagedView(
                  key: pagedKey,
                  layout: layout,
                  pageIndex: 0,
                  hasPreviousChapter: false,
                  hasNextChapter: false,
                  onPageChanged: changed.add,
                  onBoundary: (_) async {},
                  onDragStart: () {},
                  turnStyle: ReaderPageTurnStyle.curl,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final state = pagedKey.currentState!;
    final firstTurn = state.turnPage(1);
    await tester.pump(const Duration(milliseconds: 40));
    unawaited(state.turnPage(1));
    expect(state.pendingTurnDirections, [1]);
    await tester.pumpAndSettle();
    await firstTurn;
    expect(changed.last, 2);
    expect(state.pendingTurnDirections, isEmpty);
    expect(state.isTurning, isFalse);
  });
}
