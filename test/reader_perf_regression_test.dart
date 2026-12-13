import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/widgets/audio/audio_subtitle_scroller.dart';
import 'package:fqapp/widgets/reader/reader_chapter_layout.dart';
import 'package:fqapp/widgets/reader/reader_controls.dart';
import 'package:fqapp/widgets/reader/reader_joined_scroll.dart';
import 'package:fqapp/widgets/reader/reader_page_curl.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final exitFirst in [true, false]) {
    testWidgets(
      'cold reader paints before catalog save (exit first: $exitFirst)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final cache = _BlockedCatalog();
        await tester.pumpWidget(
          MaterialApp(
            home: ReaderPage(
              bookId: 'book',
              title: 'Book',
              startIndex: 0,
              chapters: [
                Chapter(itemId: 'one', title: 'First', volumeName: ''),
              ],
              chapterCache: cache,
              chapterLoader: (_) async => '正文不等待目录写入。',
            ),
          ),
        );
        final surface = find.byKey(const ValueKey('reader-page-surface'));
        for (var i = 0; i < 20 && surface.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(surface, findsOneWidget);
        expect(cache.started, isTrue);
        expect(cache.written, isFalse);
        if (exitFirst) await tester.pumpWidget(const SizedBox());
        cache.resume.complete();
        await tester.pump();
        expect(cache.written, !exitFirst);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('subtitle ticks reuse rows until a cue changes', (tester) async {
    const track = SubtitleTrack([
      SubtitleCue(startMs: 0, text: '第一句'),
      SubtitleCue(startMs: 1000, text: '第二句'),
      SubtitleCue(startMs: 2000, text: '第三句'),
    ]);
    const current = Key('audio-subtitle-current');
    Widget player(int positionMs) => MaterialApp(
      home: Center(
        child: SizedBox(
          width: 280,
          height: 110,
          child: AudioSubtitleScroller(
            track: track,
            position: Duration(milliseconds: positionMs),
            viewportHeight: 110,
          ),
        ),
      ),
    );

    await tester.pumpWidget(player(0));
    final firstRow = tester.widget<Text>(find.byKey(current));
    expect(firstRow.data, '第一句');
    await tester.pumpWidget(player(200));
    expect(tester.widget<Text>(find.byKey(current)), same(firstRow));

    await tester.pumpWidget(player(1000));
    final secondRow = tester.widget<Text>(find.byKey(current));
    expect(secondRow.data, '第二句');
    final before = tester.getTopLeft(find.byKey(current));
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.widget<Text>(find.byKey(current)), same(secondRow));
    expect(tester.getTopLeft(find.byKey(current)).dy, lessThan(before.dy));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'ReaderControls fractionListenable updates progress without rebuilding dock actions',
    (tester) async {
      final fraction = ValueNotifier<double?>(0.2);
      addTearDown(fraction.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                ReaderControls(
                  preferences: const ReaderPreferences(useClassicBottomBar:true),
                  chapterIndex: 0,
                  chapterTitle: '第一章',
                  fractionListenable: fraction,
                  animation: const AlwaysStoppedAnimation<double>(1.0),
                  previewing: false,
                  onPrevious: () {},
                  onNext: () {},
                  onPreview: (_) {},
                  onCommitted: (_) {},
                  onPreviewChanged: (_) {},
                  onDirectory: () {},
                  onBookmarks: () {},
                  onAppearance: () {},
                  onOperations: () {},
                  onFind: () {},
                  onNight: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final dockBefore = tester.widget(
        find.byKey(const ValueKey('reader-liquid-dock')),
      );
      final actionBefore = tester.widget(
        find.byKey(const ValueKey('reader-catalogue-entry')),
      );
      final progressBefore = tester.widget(
        find.byKey(const ValueKey(('reader-chapter-progress', 0))),
      );

      final rebuiltKeys = <Key?>[];
      final previousCallback = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        rebuiltKeys.add(element.widget.key);
        previousCallback?.call(element, builtOnce);
      };
      try {
        fraction.value = 0.75;
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = previousCallback;
      }

      final dockAfter = tester.widget(
        find.byKey(const ValueKey('reader-liquid-dock')),
      );
      final actionAfter = tester.widget(
        find.byKey(const ValueKey('reader-catalogue-entry')),
      );
      final progressAfter = tester.widget(
        find.byKey(const ValueKey(('reader-chapter-progress', 0))),
      );

      expect(identical(progressBefore, progressAfter), isFalse);
      expect(identical(dockBefore, dockAfter), isTrue);
      expect(identical(actionBefore, actionAfter), isTrue);
      expect(
        rebuiltKeys,
        contains(const ValueKey(('reader-chapter-progress', 0))),
      );
      expect(
        rebuiltKeys,
        isNot(contains(const ValueKey('reader-liquid-dock'))),
      );
      expect(
        rebuiltKeys,
        isNot(contains(const ValueKey('reader-catalogue-entry'))),
      );
      expect(
        rebuiltKeys,
        isNot(contains(const ValueKey('reader-bookmarks-entry'))),
      );
      expect(rebuiltKeys, isNot(contains(const ValueKey('reader-settings'))));
      expect(
        rebuiltKeys,
        isNot(contains(const ValueKey('reader-night-entry'))),
      );
    },
  );

  testWidgets(
    'ReaderPageCurl progressListenable animates 10 frames with zero child rebuilds',
    (tester) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 300),
      );
      addTearDown(controller.dispose);

      var outgoingBuilds = 0;
      var incomingBuilds = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 360,
            height: 640,
            child: ReaderPageCurl(
              progressListenable: controller,
              forward: true,
              backgroundColor: Colors.white,
              outgoing: Builder(
                builder: (_) {
                  outgoingBuilds++;
                  return const ColoredBox(color: Colors.amber);
                },
              ),
              incoming: Builder(
                builder: (_) {
                  incomingBuilds++;
                  return const ColoredBox(color: Colors.blue);
                },
              ),
            ),
          ),
        ),
      );

      // ReaderPageCurl mounts `outgoing` in both the visible clip slot and
      // the reflected flap slot, and `incoming` once.
      expect(outgoingBuilds, 2);
      expect(incomingBuilds, 1);

      controller.forward();
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }

      expect(controller.value, closeTo(1.0, 0.001));
      expect(outgoingBuilds, 2);
      expect(incomingBuilds, 1);
    },
  );

  test(
    'ReaderChapterLayout.buildAsync matches sync output and preserves grapheme cuts',
    () async {
      final content = ChapterContent(
        blocks: [
          for (var i = 0; i < 16; i++)
            ChapterParagraph(
              '第$i段：“你好世界！”Hello world e\u0301 👨‍👩‍👧‍👦 '
                      '这是一个包含中文、English、组合字符e\u0301和家庭表情👨‍👩‍👧‍👦的测试段落。' *
                  2,
            ),
        ],
      );
      final spec = ReaderLayoutSpec(
        viewport: const Size(220, 420),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.4),
        fontFamily: null,
      );

      final syncLayout = ReaderChapterLayout(
        title: '测试标题',
        content: content,
        spec: spec,
      );
      final asyncLayout = await ReaderChapterLayout.buildAsync(
        title: '测试标题',
        content: content,
        spec: spec,
        frameBudget: Duration.zero,
      );

      expect(asyncLayout.blocks.length, syncLayout.blocks.length);
      expect(asyncLayout.contentHeight, syncLayout.contentHeight);
      expect(asyncLayout.textLength, syncLayout.textLength);
      expect(asyncLayout.pages.length, syncLayout.pages.length);
      expect(
        asyncLayout.dialogueRangesByBlock,
        syncLayout.dialogueRangesByBlock,
      );

      for (var i = 0; i < syncLayout.blocks.length; i++) {
        final s = syncLayout.blocks[i];
        final a = asyncLayout.blocks[i];
        expect(a.text, s.text);
        expect(a.start, s.start);
        expect(a.height, s.height);
        expect(a.lines.length, s.lines.length);

        final boundaries = <int>{0};
        var offset = 0;
        for (final ch in a.text.characters) {
          boundaries.add(offset += ch.length);
        }
        for (var j = 0; j < s.lines.length; j++) {
          expect(a.lines[j].start, s.lines[j].start);
          expect(a.lines[j].end, s.lines[j].end);
          expect(a.lines[j].top, s.lines[j].top);
          expect(a.lines[j].bottom, s.lines[j].bottom);
          expect(boundaries, contains(a.lines[j].start));
          expect(boundaries, contains(a.lines[j].end));
        }
      }

      for (var p = 0; p < syncLayout.pages.length; p++) {
        expect(asyncLayout.pages[p].start, syncLayout.pages[p].start);
        expect(asyncLayout.pages[p].end, syncLayout.pages[p].end);
      }

      await expectLater(
        () => ReaderChapterLayout.buildAsync(
          title: '测试标题',
          content: content,
          spec: spec,
          frameBudget: Duration.zero,
          isCancelled: () => true,
        ),
        throwsA(isA<ReaderLayoutCancelledException>()),
      );
    },
  );

  testWidgets(
    'ReaderJoinedScroll cached geometry & binary search track prepended and appended chapters',
    (tester) async {
      final spec = ReaderLayoutSpec(
        viewport: const Size(360, 600),
        textScaler: TextScaler.noScaling,
        preferences: const ReaderPreferences(fontSize: 18, lineHeight: 1.4),
        fontFamily: null,
      );
      JoinedReaderChapter buildChapter(int idx) {
        final content = ChapterContent(
          blocks: [
            for (var p = 0; p < 14; p++)
              ChapterParagraph('Chapter $idx paragraph $p: ${'正文测试内容。' * 4}'),
          ],
        );
        final layout = ReaderChapterLayout(
          title: 'Chapter $idx',
          content: content,
          spec: spec,
        );
        return JoinedReaderChapter(
          'chapter-$idx',
          'raw-$idx',
          content,
          null,
          layout,
        );
      }

      final chapters = List.generate(5, buildChapter);
      final comments = Completer<void>();
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final joinedKey = GlobalKey<ReaderJoinedScrollState>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 600,
              child: ReaderJoinedScroll(
                key: joinedKey,
                controller: controller,
                index: 2,
                chapter: chapters[2],
                chapterCount: chapters.length,
                catalogRevision: 0,
                chapterIndexById: {
                  for (var i = 0; i < chapters.length; i++)
                    chapters[i].chapterId: i,
                },
                loader: (index, _) async => chapters[index],
                decorate: (index, base) async {
                  if (index != 1) return null;
                  await comments.future;
                  return JoinedReaderChapter(
                    base.chapterId,
                    base.text,
                    base.content,
                    base.replacement,
                    base.layout,
                    ideas: const ChapterIdeas(
                      paragraphs: [ParagraphIdeas(paraIndex: 1, count: 3)],
                    ),
                    underlines: const {1: ReaderHighlightStyle.underline},
                  );
                },
                onPosition: (_) {},
                onDragStart: () {},
                blockBuilder: (_, chapterLayout, block) =>
                    ReaderBlockContent(block: block, spec: chapterLayout.spec),
              ),
            ),
          ),
        ),
      );
      // Pump frames so adjacent chapters (1 and 3) load and settle.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      final state = joinedKey.currentState!;
      expect(state.chapterAt(1), isNotNull);
      expect(state.chapterAt(2), isNotNull);
      expect(state.chapterAt(3), isNotNull);

      expect(state.chapterAt(1)!.ideas.isEmpty, isTrue);
      controller.jumpTo(state.chapterStart(2) + 73.5);
      await tester.pump();
      final oldStart = state.chapterStart(2);
      comments.complete();
      await tester.pumpAndSettle();
      expect(state.chapterAt(1)!.underlines, {1:ReaderHighlightStyle.underline});
      expect(state.chapterStart(2), greaterThan(oldStart));
      expect(state.position!.index, 2);
      expect(state.position!.scroll, closeTo(73.5, 0.01));

      // Scroll up near chapter 1 start to prepend chapter 0.
      controller.jumpTo(state.chapterStart(1) + 40);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(state.chapterAt(0), isNotNull);

      // Scroll down near chapter 3 to append chapter 4.
      controller.jumpTo(state.chapterStart(3) + 40);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(state.chapterAt(4), isNotNull);

      // Scroll back to chapter 2 so chapters 1..4 (and 0 if retained) are
      // verified with binary-search chapterStart / position.
      final loadedIndices = [
        for (var i = 0; i < 5; i++)
          if (state.chapterAt(i) != null) i,
      ];
      expect(loadedIndices.length, greaterThanOrEqualTo(4));

      for (var k = 0; k < loadedIndices.length - 1; k++) {
        final a = loadedIndices[k];
        final b = loadedIndices[k + 1];
        expect(state.chapterStart(a), lessThan(state.chapterStart(b)));
      }

      for (final i in loadedIndices) {
        final target = (state.chapterStart(i) + 40).clamp(
          0.0,
          controller.position.maxScrollExtent,
        );
        controller.jumpTo(target);
        for (var p = 0; p < 4; p++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final postPos = state.position;
        expect(postPos, isNotNull);
        expect(postPos!.index, i);
        expect(postPos.start, closeTo(state.chapterStart(i), 0.01));
        expect(postPos.scroll, closeTo(40.0, 0.01));
      }
    },
  );

  test(
    'clear drains active saves and invalidates queued and late saves',
    () async {
      final writes = ChapterCacheWrites();
      final started = Completer<void>();
      final resume = Completer<void>();
      final events = <String>[];
      final epoch = writes.epoch('book');
      writes.schedule('book', epoch, () async {
        started.complete();
        await resume.future;
        events.add('saved');
      });
      await started.future;
      writes.schedule('book', epoch, () async => events.add('queued'));
      final cleared = writes.clear('book', () async => events.add('clear'));
      resume.complete();
      await cleared;
      writes.schedule('book', epoch, () async => events.add('late'));
      final done = Completer<void>();
      writes.schedule(
        'book',
        writes.epoch('book'),
        () async => done.complete(),
      );
      await done.future;
      expect(events, ['saved', 'clear']);
    },
  );

  test('clear before the download commit prevents a stale pin', () async {
    final cache = _CacheChangingAtCommit();
    final download = ChapterDownload(
      cache: cache,
      book: CachedBook(
        id: 'book',
        title: 'Book',
        chapters: [
          Chapter(itemId: 'chapter', title: 'Chapter', volumeName: ''),
        ],
      ),
      loader: (_) async => throw StateError('unexpected fetch'),
      onContentAvailable: (_, _, _) {
        unawaited(cache.automaticWrites.clear('book', () async {}));
      },
    );
    addTearDown(download.dispose);
    await download.start(startIndex: 0, count: 1, pin: true);
    expect(download.value.running, isFalse);
    expect(download.value.completed, 0);
    expect(cache.pinnedText, isNull);
  });

  test(
    'ChapterDownload pins the cache read at commit after an update',
    () async {
      final cache = _CacheChangingAtCommit();
      final download = ChapterDownload(
        cache: cache,
        book: CachedBook(
          id: 'book',
          title: 'Book',
          chapters: [
            Chapter(itemId: 'chapter', title: 'Chapter', volumeName: ''),
          ],
        ),
        loader: (_) async =>
            throw StateError('A complete cache should be reused'),
        onContentAvailable: (_, text, content) {
          expect(content.legacyText, 'Updated body');
          expect(text, content.toCacheText());
          expect(cache.pinnedText, isNull);
        },
      );
      addTearDown(download.dispose);

      await download.start(startIndex: 0, count: 1, pin: true);

      expect(download.value.completed, 1);
      expect(cache.reads, 2);
      expect(
        ChapterContent.fromCacheText(cache.pinnedText!).legacyText,
        'Updated body',
      );
    },
  );

  test(
    'ChapterCacheStore enforces maxEntries/maxBytes and evicts LRU entries cleanly',
    () async {
      final dir = Directory.systemTemp.createTempSync('fqapp-cache-perf-');
      Hive.init(dir.path);
      addTearDown(() async {
        await Hive.close();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });

      final store = ChapterCacheStore(
        hive: Hive,
        keys: _FakeSecureKeyProvider(),
        maxEntries: 3,
        maxBytes: 2048,
      );
      await store.saveBook(
        CachedBook(
          id: 'book-1',
          title: 'Test Book',
          chapters: [
            for (var i = 1; i <= 5; i++)
              Chapter(itemId: 'ch-$i', title: 'Chapter $i', volumeName: ''),
          ],
        ),
      );

      for (var i = 1; i <= 3; i++) {
        await store.write(
          bookId: 'book-1',
          chapterId: 'ch-$i',
          title: 'Chapter $i',
          text: 'Chapter $i body ${'A' * 64}',
        );
      }
      var stats = await store.stats(bookId: 'book-1');
      expect(stats.chapterCount, 3);
      expect(stats.byteCount, lessThanOrEqualTo(2048));

      // Touch ch-1 so ch-2 becomes the LRU entry.
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-1'), isNotNull);

      // Adding ch-4 exceeds maxEntries=3 and should evict ch-2.
      await store.write(
        bookId: 'book-1',
        chapterId: 'ch-4',
        title: 'Chapter 4',
        text: 'Chapter 4 body ${'B' * 64}',
      );
      stats = await store.stats(bookId: 'book-1');
      expect(stats.chapterCount, 3);
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-2'), isNull);
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-1'), isNotNull);
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-3'), isNotNull);
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-4'), isNotNull);

      // Switching back keeps the active book even when its chapters are older.
      await store.write(bookId: 'other', chapterId: 'x', title: 'x', text: 'x');
      await store.write(
        bookId: 'book-1',
        chapterId: 'new',
        title: 'new',
        text: 'new',
      );
      expect(await store.read(bookId: 'other', chapterId: 'x'), isNull);
      expect((await store.stats(bookId: 'book-1')).chapterCount, 3);

      // Pinned chapters live outside the automatic budget and stay intact.
      await store.write(
        bookId: 'book-1',
        chapterId: 'ch-5',
        title: 'Chapter 5',
        text: 'Chapter 5 body ${'C' * 64}',
        pinned: true,
      );
      expect(await store.read(bookId: 'book-1', chapterId: 'ch-5'), isNotNull);
    },
  );

  test(
    'legacy chapters migrate to a lazy cache and recover an interrupted write',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'fqapp-cache-migration-',
      );
      Hive.init(dir.path);
      addTearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });
      final keys = _FakeSecureKeyProvider();
      const bodyName = 'chapter_cache_v1';
      const catalogName = 'chapter_cache_catalog_v1';
      const chapterKey = 'chapter:["novel","c1"]';
      const original = '旧正文';
      final legacy = await EncryptedHive.openBox<dynamic>(
        Hive,
        bodyName,
        keys: keys,
      );
      await legacy.put(chapterKey, {
        'bookId': 'novel',
        'chapterId': 'c1',
        'title': '第一章',
        'text': original,
        'pinned': true,
      });
      await legacy.close();

      var store = ChapterCacheStore(keys: keys, maxEntries: 1);
      expect((await store.stats()).byteCount, 9);
      expect((await store.cachedBook('novel'))?.chapters.single.title, '第一章');
      final encryptedBody = EncryptedHive.encryptedBoxName(bodyName);
      expect(Hive.lazyBox<dynamic>(encryptedBody).lazy, isTrue);
      await Hive.close();

      store = ChapterCacheStore(keys: keys, maxEntries: 1);
      expect(await store.cachedChapterIds('novel'), {'c1'});
      expect(Hive.isBoxOpen(encryptedBody), isFalse);
      expect(await store.read(bookId: 'novel', chapterId: 'c1'), original);
      final catalog = Hive.box<dynamic>(
        EncryptedHive.encryptedBoxName(catalogName),
      );
      final body = Hive.lazyBox<dynamic>(encryptedBody);
      await catalog.put('_pending_chapter_keys', [chapterKey]);
      await body.put(chapterKey, {
        'bookId': 'novel',
        'chapterId': 'c1',
        'title': '第一章',
        'text': '更新后的正文',
        'pinned': true,
      });
      await Hive.close();

      store = ChapterCacheStore(keys: keys, maxEntries: 1);
      expect((await store.stats()).byteCount, 18);
      for (final id in ['c2', 'c3']) {
        await store.write(bookId: 'other', chapterId: id, title: id, text: id);
      }
      expect(await store.cachedChapterIds('novel'), {'c1'});
      expect(await store.cachedChapterIds('other'), {'c3'});
      await store.clear(bookId: 'novel');
      expect(await store.read(bookId: 'novel', chapterId: 'c1'), isNull);
      expect((await store.stats()).bookCount, 1);
    },
  );
}

class _BlockedCatalog extends ChapterCacheStore {
  final resume = Completer<void>();
  bool started = false;
  bool written = false;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async => null;

  @override
  Future<void> saveBook(CachedBook book) {
    started = true;
    return resume.future;
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    written = true;
  }
}

class _CacheChangingAtCommit extends ChapterCacheStore {
  int reads = 0;
  String? pinnedText;

  @override
  Future<void> saveBook(CachedBook book) async {}

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    final body = reads++ == 0 ? 'Prefetched body' : 'Updated body';
    return ChapterContent.fromPlainText(
      body,
      illustrationsChecked: true,
    ).toCacheText();
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    if (pinned) pinnedText = text;
  }
}

class _FakeSecureKeyProvider extends SecureKeyProvider {
  final Uint8List _key = Uint8List.fromList(
    List<int>.generate(32, (i) => i + 1),
  );

  @override
  Future<Uint8List?> getOrCreateKey({
    String name = SecureKeyProvider.hiveBoxKeyName,
  }) async => _key;
}
