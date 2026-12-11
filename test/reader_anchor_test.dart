import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final layout = ReaderChapterLayout(
    title: 'Chapter one',
    content: ChapterContent(
      blocks: List.generate(
        20,
        (i) => ChapterParagraph('Paragraph $i: ${'Some words. ' * 30}'),
      ),
    ),
    spec: ReaderLayoutSpec(
      viewport: const Size(420, 360),
      textScaler: TextScaler.noScaling,
      preferences: const ReaderPreferences(fontSize: 19, lineHeight: 1.37),
      fontFamily: null,
    ),
  );

  test('restored page begins at the saved line without losing any lines', () {
    final fragment = layout.pages.first.fragments.firstWhere(
      (fragment) => fragment.lastLine > fragment.firstLine,
    );
    final lineStart =
        fragment.block.start +
        fragment.block.lines[fragment.firstLine + 1].start;
    expect(
      layout.pages[layout.pageForOffset(lineStart)].start,
      lessThan(lineStart),
    );

    final anchored = layout.withPageStartAt(lineStart + 2);
    final restoredPage = anchored.pages[anchored.pageForOffset(lineStart + 2)];
    expect(restoredPage.start, lineStart);
    expect(restoredPage.fragments.first.top, 0);
    expect(restoredPage.fragments.first.column, 0);
    expect(_lines(anchored), orderedEquals(_lines(layout)));
  });

  test('scrolling to a line and reading its anchor round-trips exactly', () {
    final lineStarts = <int>[
      for (final block in layout.blocks)
        for (final line in block.lines)
          if (block.start + line.start > 0 &&
              layout.scrollForTextOffset(block.start + line.start) <
                  layout.maxScroll)
            block.start + line.start,
    ];
    expect(lineStarts.length, greaterThan(10));
    for (final start in lineStarts) {
      expect(
        layout.textOffsetAtScroll(layout.scrollForTextOffset(start)),
        start,
      );
    }
  });
}

Iterable<(int, int)> _lines(ReaderChapterLayout layout) sync* {
  for (final page in layout.pages) {
    for (final fragment in page.fragments) {
      for (var line = fragment.firstLine; line <= fragment.lastLine; line++) {
        yield (fragment.block.index, line);
      }
    }
  }
}
