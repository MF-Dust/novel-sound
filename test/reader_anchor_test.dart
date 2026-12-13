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

  test('indexed lookups match a linear scan across gaps and images', () {
    for (final title in ['', 'Title']) {
      final chapter = ReaderChapterLayout(
        title: title,
        content: ChapterContent(
          blocks: const [
            ChapterParagraph('第一段'),
            ChapterImage(url: 'https://example.org/image'),
            ChapterParagraph(''),
            ChapterParagraph('末段'),
          ],
        ),
        spec: layout.spec,
      );
      for (var i = -1; i <= chapter.textLength + 1; i++) {
        ReaderContentBlock? holding, before, after;
        for (final block in chapter.blocks) {
          if (block.start <= i && i < block.end) holding = block;
          if (block.isTitle || block.isImage || block.lines.isEmpty) continue;
          if (block.start < i) {
            before = block;
          } else {
            after ??= block;
          }
        }
        expect(chapter.blockAtOffset(i), holding);
        expect(
          chapter.blockForAnchor(i, isStart: true),
          holding ?? after ?? before,
        );
        expect(chapter.blockForAnchor(i, isStart: false), holding ?? before);
        for (var end = i; end <= chapter.textLength + 1; end++) {
          final expected = StringBuffer();
          for (final block in chapter.blocks) {
            if (block.isImage) continue;
            for (var j = block.start; j < block.end; j++) {
              if (j >= i && j < end) {
                expected.write(block.text[j - block.start]);
              }
            }
          }
          expect(chapter.textInRange(i, end), expected.toString());
        }
      }
    }
  });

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
