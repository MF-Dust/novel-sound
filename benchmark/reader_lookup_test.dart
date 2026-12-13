// Run with flutter test benchmark/reader_lookup_test.dart -r expanded.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [100, 1000]) {
    test('$count paragraphs: selection and excerpt lookups', () {
      final layout = ReaderChapterLayout(
        title: 'Chapter',
        content: ChapterContent(
          blocks: List.generate(
            count,
            (i) => ChapterParagraph('Paragraph $i: some words for selection.'),
          ),
        ),
        spec: ReaderLayoutSpec(
          viewport: const Size(420, 800),
          textScaler: TextScaler.noScaling,
          preferences: const ReaderPreferences(),
          fontFamily: null,
        ),
      );
      // Visit every paragraph in a fixed permutation, including separators.
      final offsets = List.generate(10000, (i) {
        final block = layout.blocks[1 + (i * 37) % count];
        return i % 4 == 0 ? block.end : block.start + 3;
      });
      void measure(String name, int Function(int) lookup) {
        final samples = <int>[];
        var checksum = 0;
        for (var round = 0; round < 9; round++) {
          var sum = 0;
          final timer = Stopwatch()..start();
          for (final offset in offsets) {
            sum += lookup(offset);
          }
          timer.stop();
          if (round == 0) checksum = sum;
          expect(sum, checksum);
          if (round >= 2) samples.add(timer.elapsedMicroseconds);
        }
        samples.sort();
        debugPrint(
          '$count $name: ${samples[3]} us / ${offsets.length}, checksum=$checksum',
        );
      }

      measure('block', (i) => layout.blockAtOffset(i)?.start ?? -1);
      measure(
        'anchor',
        (i) => layout.blockForAnchor(i, isStart: true)?.start ?? -1,
      );
      measure('excerpt', (i) => layout.textInRange(i, i + 20).length);
    });
  }
}
