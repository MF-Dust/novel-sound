import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/widgets/audio/audio_sections.dart';

void main() {
  testWidgets('related-work cards grow with large system text', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final scale in [1.5, 2.0, 2.5]) {
      await tester.pumpWidget(
        _scaled(
          scale,
          AudioRelatedRow(
            works: const [
              RelatedWork(
                kind: 'book',
                id: 'b',
                title: '原著长篇小说标题',
                label: '原著小说',
              ),
            ],
            onTap: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'related at $scale');
    }
  });

  testWidgets('tone cards grow with large system text', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final scale in [1.5, 2.0]) {
      await tester.pumpWidget(
        _scaled(
          scale,
          AudioToneSection(
            tones: const [
              AudioTone(
                id: 'a',
                title: '温柔女声',
                description: '自然流畅',
                badge: '升级',
              ),
              AudioTone(id: 'b', title: '沉稳男声', description: '声临其境'),
            ],
            selectedId: 'a',
            currentChapterTitle: '第一章 初入江湖',
            onSelect: (_) {},
            onReadAlong: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'tone at $scale');
    }
  });

  testWidgets('the voice section mirrors the official cards and works', (
    tester,
  ) async {
    var shownVoices = 0;
    var readAlong = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioToneSection(
            tones: const [
              AudioTone(id: 'a', title: '温柔女声', description: '自然流畅'),
            ],
            selectedId: 'a',
            currentChapterTitle: '第一章 初入江湖',
            onSelect: (_) {},
            onReadAlong: () => readAlong++,
            onShowVoices: () => shownVoices++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('智能朗读'), findsOneWidget);
    expect(find.text('边听边读'), findsOneWidget);
    await tester.tap(find.byKey(const Key('audio-voice')));
    await tester.tap(find.byKey(const Key('audio_read_along')));
    expect(shownVoices, 1);
    expect(readAlong, 1);
  });

  testWidgets('multi-role voices carry the 多角色 corner ribbon', (tester) async {
    // 官方把「多角色」做成音色片右上角的一片丝带（截图 2.jpg）：多角色音色有、
    // 普通音色没有。这是版式的一部分，不该只靠音色名里有没有「多角色」三个字。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioToneSection(
            tones: const [
              AudioTone(
                id: 'multi',
                title: '升级版',
                description: '自然流畅',
                isMultiTone: true,
              ),
              AudioTone(id: 'plain', title: '成熟大叔', description: '超自然'),
            ],
            selectedId: 'multi',
            currentChapterTitle: '第113章 龙族怨魂',
            onSelect: (_) {},
            onReadAlong: () {},
            onShowVoices: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('audio_tone_multi_multi')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('audio_tone_multi_plain')), findsNothing);
    expect(find.text('多角色'), findsOneWidget);
  });
}

Widget _scaled(double scale, Widget child) => MaterialApp(
  builder: (context, view) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: view!,
  ),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);
