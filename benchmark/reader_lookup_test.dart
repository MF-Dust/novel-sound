// Run with flutter test benchmark/reader_lookup_test.dart -r expanded.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/widgets/reader/cue_index.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('repaginate a chapter at a saved line', () {
    final layout = ReaderChapterLayout(
      title: 'Chapter',
      content: ChapterContent(
        blocks: List.generate(
          100,
          (i) => ChapterParagraph('Paragraph $i: ${'some words. ' * 30}'),
        ),
      ),
      spec: ReaderLayoutSpec(
        viewport: const Size(420, 800),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(),
        fontFamily: null,
      ),
    );
    final anchors = [
      for (final block in layout.blocks)
        if (block.lines.length > 1) block.start + block.lines[1].start,
    ];
    final samples = <int>[];
    var checksum = 0;
    for (var round = 0; round < 9; round++) {
      var sum = 0;
      final timer = Stopwatch()..start();
      for (final anchor in anchors) {
        sum += layout.withPageStartAt(anchor).pages.length;
      }
      timer.stop();
      if (round == 0) checksum = sum;
      expect(sum, checksum);
      if (round >= 2) samples.add(timer.elapsedMicroseconds);
    }
    samples.sort();
    debugPrint(
      'repagination: ${samples[3]} us / ${anchors.length}, checksum=$checksum',
    );
  });

  for (final count in [100, 1000]) {
    test('$count paragraphs: selection and excerpt lookups', () {
      final layout = ReaderChapterLayout(
        title: 'Chapter',
        content: ChapterContent(
          blocks: List.generate(
            count,
            (i) => ChapterParagraph(
              'Paragraph $i: some words for selection.',
              paraIndex: 2 * i,
            ),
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
      measure('source', (i) => layout.sourceTextInRange(i, i + 20).length);
      measure('audio', (i) {
        final id = 2 * (i % count);
        return audioTimePointLayoutRange(layout, id, 0, id, 4)!.start;
      });
      final track = SubtitleTrack(
        List.generate(
          count,
          (i) => SubtitleCue(startMs: i * 1000, text: 'Paragraph $i:'),
        ),
      );
      final samples = <int>[];
      for (var round = 0; round < 9; round++) {
        final timer = Stopwatch()..start();
        final index = CueIndex.build(layout: layout, track: track);
        timer.stop();
        expect(index.spans.length, count);
        if (round >= 2) samples.add(timer.elapsedMicroseconds);
      }
      samples.sort();
      debugPrint('$count cue build: ${samples[3]} us');
      final index = CueIndex.build(layout: layout, track: track);
      measure('cue', (i) => index.firstSpanIn(i, i + 40)?.start ?? -1);
    });
  }
}
