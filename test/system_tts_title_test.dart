import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/listening_session.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/narration_sentence.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/system_tts.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/rust_test_init.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRustForTest);

  List<ChapterBlock> bodyOf(String text, String title) =>
      ChapterContent.fromPlainText(text).withoutLeadingTitle(title).blocks;

  group('systemTtsSpokenText', () {
    test('speaks the chapter title before the body', () {
      final spoken = systemTtsSpokenText('第一章', bodyOf('正文。', '第一章'));
      expect(spoken.text, '第一章\n正文。');
      expect(spoken.titleLength, 3);
      expect(systemTtsTitlePrefixLength('第一章', bodyOf('正文。', '第一章')), 4);
    });

    test('a blank title contributes no prefix', () {
      final spoken = systemTtsSpokenText('   ', bodyOf('正文。', '   '));
      expect(spoken.text, '正文。');
      expect(spoken.titleLength, 0);
      expect(systemTtsTitlePrefixLength('   ', bodyOf('正文。', '   ')), 0);
    });

    test('a repeated leading title is not spoken twice', () {
      final blocks = bodyOf('第一章\n第一章\n正文。', '第一章');
      final spoken = systemTtsSpokenText('第一章', blocks);
      expect(spoken.text, '第一章\n正文。');
      expect(spoken.titleLength, 0);
      expect(systemTtsTitlePrefixLength('第一章', blocks), 0);
    });

    test('whitespace differences do not duplicate the title', () {
      const blocks = [ChapterParagraph('第 一 章'), ChapterParagraph('正文。')];
      final spoken = systemTtsSpokenText('第一章', blocks);
      expect(spoken.text, '第 一 章\n正文。');
      expect(spoken.titleLength, 0);
    });

    test('a title-only chapter still has speakable text', () {
      final spoken = systemTtsSpokenText('第一章', const []);
      expect(spoken.text, '第一章');
      expect(spoken.titleLength, 3);
      expect(systemTtsTitlePrefixLength('第一章', const []), 0);
    });

    test('images between paragraphs are excluded from spoken text', () {
      const blocks = [
        ChapterParagraph('正文一。'),
        ChapterImage(url: 'https://example.org/cover.png'),
        ChapterParagraph('正文二。'),
      ];
      final spoken = systemTtsSpokenText('第一章', blocks);
      expect(spoken.text, '第一章\n正文一。\n正文二。');
      expect(spoken.titleLength, 3);
    });

    test('the title is its own first utterance, separate from the body', () {
      const text = '第一章\n第一句。第二句。';
      final first = nextSentenceRange(text, 0, maxLength: 300)!;
      expect(text.substring(first.start, first.end), '第一章\n');
      final second = nextSentenceRange(text, first.end, maxLength: 300)!;
      expect(text.substring(second.start, second.end), '第一句。');
    });
  });

  group('SystemTtsBook.plainText', () {
    test('includes the chapter title before the body', () {
      final content = ChapterContent.fromPlainText('正文。');
      expect(SystemTtsBook.plainText(content, '第一章'), '第一章\n正文。');
    });

    test('does not repeat a title already stripped as leading paragraph', () {
      final content = ChapterContent.fromPlainText('第一章\n正文。');
      expect(SystemTtsBook.plainText(content, '第一章'), '第一章\n正文。');
    });

    test('blank title leaves the body unchanged', () {
      final content = ChapterContent.fromPlainText('正文。');
      expect(SystemTtsBook.plainText(content, '  '), '正文。');
    });
  });

  group('narrationLayoutRange title prefix', () {
    final spec = ReaderLayoutSpec(
      viewport: const Size(400, 600),
      textScaler: TextScaler.noScaling,
      preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.4),
      fontFamily: null,
    );

    ReaderChapterLayout layout(String title, List<ChapterBlock> blocks) =>
        ReaderChapterLayout(
          title: title,
          content: ChapterContent(blocks: blocks),
          spec: spec,
        );

    test('spoken title range maps onto the layout title block', () {
      final chapter = layout('第一章', const [
        ChapterParagraph('第一句。第二句。'),
        ChapterParagraph('第三句。'),
      ]);
      expect(
        narrationLayoutRange(chapter, (start: 0, end: 4), spokenTitleLength: 3),
        (start: 0, end: 3),
      );
      expect(
        narrationLayoutRange(chapter, (start: 4, end: 8), spokenTitleLength: 3),
        (start: 4, end: 8),
      );
      expect(
        narrationLayoutRange(chapter, (
          start: 13,
          end: 17,
        ), spokenTitleLength: 3),
        (start: 13, end: 17),
      );
    });

    test('without a spoken title prefix the body still starts at block 1', () {
      final chapter = layout('第一章', const [
        ChapterParagraph('第一句。'),
        ChapterParagraph('第二句。'),
      ]);
      expect(narrationLayoutRange(chapter, (start: 0, end: 4)), (
        start: 4,
        end: 8,
      ));
    });

    test('separator-only ranges map to nothing', () {
      final chapter = layout('第一章', const [
        ChapterParagraph('第一句。'),
        ChapterParagraph('第二句。'),
      ]);
      expect(
        narrationLayoutRange(chapter, (start: 3, end: 4), spokenTitleLength: 3),
        isNull,
      );
      expect(
        narrationLayoutRange(chapter, (start: 8, end: 9), spokenTitleLength: 3),
        isNull,
      );
    });
  });

  group('ListeningSession spokenTitleLength', () {
    tearDown(ListeningSession.instance.clear);

    test('publishes and clears the spoken title prefix length', () {
      final session = ListeningSession.instance;
      session.update(
        bookId: 'book-1',
        chapterId: 'chapter-1',
        chapterTitle: '第一章',
        position: Duration.zero,
        duration: Duration.zero,
        playing: true,
        sentenceRange: (start: 0, end: 4),
        spokenTitleLength: 3,
      );
      expect(session.sentenceRange, (start: 0, end: 4));
      expect(session.spokenTitleLength, 3);

      session.clear();
      expect(session.sentenceRange, isNull);
      expect(session.spokenTitleLength, 0);
    });

    test('title highlight maps through the session range', () {
      final spec = ReaderLayoutSpec(
        viewport: const Size(400, 600),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.4),
        fontFamily: null,
      );
      final chapter = ReaderChapterLayout(
        title: '第一章',
        content: ChapterContent(blocks: const [ChapterParagraph('正文。')]),
        spec: spec,
      );
      final session = ListeningSession.instance;
      session.update(
        bookId: 'book-1',
        chapterId: 'chapter-1',
        chapterTitle: '第一章',
        position: Duration.zero,
        duration: Duration.zero,
        playing: true,
        sentenceRange: (start: 0, end: 4),
        spokenTitleLength: 3,
      );
      final range = session.sentenceRange!;
      expect(
        narrationLayoutRange(
          chapter,
          range,
          spokenTitleLength: session.spokenTitleLength,
        ),
        (start: 0, end: 3),
      );
    });
  });
  testWidgets('SystemTtsPlayback speaks the chapter title before the body', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final events = StreamController<dynamic>.broadcast();
    final spoken = <String>[];
    final ids = <String>[];
    final previousInvoke = PlatformChannels.invoke;
    final previousEvents = PlatformChannels.events;
    PlatformChannels.invoke = (channel, method, arguments) async {
      if (channel == 'fqapp/system_tts') {
        if (method == 'speak') {
          final payload = arguments as Map;
          spoken.add(payload['text'] as String);
          ids.add(payload['id'] as String);
        } else if (method == 'initialize') {
          return 300;
        }
      }
      return null;
    };
    PlatformChannels.events = (name) => name == 'fqapp/system_tts_events'
        ? events.stream
        : const Stream.empty();

    final book = SystemTtsBook(
      bookId: 'book-1',
      title: '书',
      chapters: [Chapter(itemId: 'c1', title: '第一章', volumeName: '')],
      startIndex: 0,
      initialContent: ChapterContent(blocks: const [ChapterParagraph('正文。')]),
    );
    final playback = SystemTtsPlayback(
      book,
      beforePlay: () async {},
      onStop: () {},
    );
    try {
      playback.start();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(spoken, ['第一章\n', '正文。']);
      expect(ListeningSession.instance.sentenceRange, (start: 0, end: 4));
      expect(ListeningSession.instance.spokenTitleLength, 3);

      events.add({'type': 'done', 'id': ids.first});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(ListeningSession.instance.sentenceRange, (start: 4, end: 7));
      expect(ListeningSession.instance.spokenTitleLength, 3);

      events.add({'type': 'done', 'id': ids.last});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(playback.completed, isTrue);
    } finally {
      await playback.close();
      ListeningSession.instance.clear();
      await events.close();
      PlatformChannels.invoke = previousInvoke;
      PlatformChannels.events = previousEvents;
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
