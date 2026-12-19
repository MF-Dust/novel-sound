import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/audio_download_transfer.dart';
import 'package:fqapp/services/audio_downloader.dart';
import 'package:fqapp/services/audio_subtitle_synth.dart';
import 'package:fqapp/services/download_resume_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/widgets/audio/audio_offline_section.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'support/rust_test_init.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRustForTest);

  group('Hotspot 1: AudioDownloader store event filtering', () {
    test(
      'completed batch downloads avoid O(N^2) isDownloaded scans and clean only removed keys or books',
      () async {
        final dir = Directory.systemTemp.createTempSync('fqapp-dl-h1-');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });

        final payload = Uint8List.fromList(List<int>.filled(64, 7));

        final store = _CountingAudioDownloadStore(dir);
        final downloader = AudioDownloader(
          store: store,
          concurrency: 4,
          progressThrottle: Duration.zero,
          transfer: ({
            required run,
            required journal,
            required source,
            required record,
            required connectTimeout,
            required readTimeout,
            required progress,
          }) async {
            await _recordFakeTransfer(
              run: run,
              journal: journal,
              source: source,
              record: record,
              bytes: payload,
              progress: progress,
            );
            return payload.length;
          },
          resolve: (bookId, itemId, toneId) async => AudioSource(
            itemId: itemId,
            toneId: toneId,
            url: 'https://example.invalid/$itemId',
          ),
        );
        addTearDown(downloader.dispose);

        const chapterCount = 40;
        final chapters1 = [
          for (var i = 0; i < chapterCount; i++)
            Chapter(itemId: 'c1-$i', title: 'Chapter $i', volumeName: ''),
        ];
        await downloader.enqueue(
          book: CachedAudioBook(
            bookId: 'book-1',
            title: 'Book 1',
            cover: '',
            toneId: 'tone-1',
            chapters: chapters1,
          ),
          chapters: chapters1,
        );
        await _waitUntil(
          () =>
              downloader.value.length == chapterCount &&
              downloader.value.every(
                (t) => t.status == AudioDownloadStatus.completed,
              ),
        );

        // Only per-task completion checks in _finish(onlyKey: key) may run;
        // saveChapter/ensureBook must never scan historical tasks (40*39/2=780).
        expect(store.isDownloadedCalls, lessThanOrEqualTo(chapterCount));
        expect(store.downloadedIdsCalls, 0);

        // Removing one chapter checks only that single key.
        store.resetCounters();
        await store.removeChapter('c1-0', toneId: 'tone-1');
        await _waitUntil(() => downloader.value.length == chapterCount - 1);
        expect(store.isDownloadedCalls, 1);
        expect(store.downloadedIdsCalls, 0);
        expect(downloader.value.any((t) => t.itemId == 'c1-0'), isFalse);

        // Enqueue a second book and delete book-1; book-2 stays untouched and
        // verification issues a single downloadedIds call for book-1.
        final chapters2 = [
          for (var i = 0; i < 3; i++)
            Chapter(itemId: 'c2-$i', title: 'Other $i', volumeName: ''),
        ];
        await downloader.enqueue(
          book: CachedAudioBook(
            bookId: 'book-2',
            title: 'Book 2',
            cover: '',
            toneId: 'tone-1',
            chapters: chapters2,
          ),
          chapters: chapters2,
        );
        await _waitUntil(
          () =>
              downloader.value.length == chapterCount - 1 + 3 &&
              downloader.value.every(
                (t) => t.status == AudioDownloadStatus.completed,
              ),
        );

        store.resetCounters();
        await store.removeBook('book-1', toneId: 'tone-1');
        await _waitUntil(() => downloader.value.length == 3);
        expect(store.downloadedIdsCalls, 1);
        expect(store.isDownloadedCalls, 0);
        expect(downloader.value.map((t) => t.itemId).toSet(), {
          'c2-0',
          'c2-1',
          'c2-2',
        });
      },
    );

    test(
      'plain ValueNotifier<int> stores still trigger cleanup on chapter removal',
      () async {
        final dir = Directory.systemTemp.createTempSync('fqapp-dl-legacy-');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
        final payload = Uint8List.fromList(List<int>.filled(32, 9));

        final store = _PlainNotifierAudioDownloadStore(dir);
        final downloader = AudioDownloader(
          store: store,
          progressThrottle: Duration.zero,
          transfer: ({
            required run,
            required journal,
            required source,
            required record,
            required connectTimeout,
            required readTimeout,
            required progress,
          }) async {
            await _recordFakeTransfer(
              run: run,
              journal: journal,
              source: source,
              record: record,
              bytes: payload,
              progress: progress,
            );
            return payload.length;
          },
          resolve: (bookId, itemId, toneId) async => AudioSource(
            itemId: itemId,
            toneId: toneId,
            url: 'https://example.invalid/$itemId',
          ),
        );
        addTearDown(downloader.dispose);

        final chapters = [
          Chapter(itemId: 'legacy-1', title: 'L1', volumeName: ''),
          Chapter(itemId: 'legacy-2', title: 'L2', volumeName: ''),
        ];
        await downloader.enqueue(
          book: CachedAudioBook(
            bookId: 'legacy-book',
            title: 'Legacy',
            cover: '',
            toneId: 't1',
            chapters: chapters,
          ),
          chapters: chapters,
        );
        await _waitUntil(
          () =>
              downloader.value.length == 2 &&
              downloader.value.every(
                (t) => t.status == AudioDownloadStatus.completed,
              ),
        );

        // A status-only observer must see the new queue on its first read.
        final oldSnapshot = downloader.value;
        List<AudioDownloadTask>? observed;
        downloader.statusChanges.addListener(() => observed = downloader.value);
        await store.removeChapter('legacy-1', toneId: 't1');
        await _waitUntil(() => downloader.value.length == 1);
        expect(downloader.value.single.itemId, 'legacy-2');
        expect(observed, same(downloader.value));
        expect(oldSnapshot, hasLength(2));
        expect(() => observed!.clear(), throwsUnsupportedError);
      },
    );
  });

  group('Hotspot 2: SubtitleSynthesis two-pointer & isolate parity', () {
    test(
      'two-pointer interpolation and buildAsync match legacy O(N*M) baseline exactly',
      () async {
        final buffer = StringBuffer();
        final points = <AudioSyncPoint>[];
        for (var p = 0; p < 120; p++) {
          final paraText =
              '第${p + 1}段第一句话很长需要仔细听清楚！第${p + 1}段第二句话继续推进剧情？'
              '第${p + 1}段第三句结尾，还有补充说明；最后收尾。';
          buffer.write(paraText);
          if (p < 119) buffer.write('\n');
          // Add multiple points inside a paragraph plus out-of-order noise.
          points.add(
            AudioSyncPoint(
              startTime: p * 3500 + 200,
              startPara: p,
              startParaOff: 0,
              endPara: p,
              endParaOff: 12,
            ),
          );
          if (p % 3 == 0) {
            points.add(
              AudioSyncPoint(
                startTime: p * 3500 + 1800,
                startPara: p,
                startParaOff: 18,
                endPara: p,
                endParaOff: paraText.length,
              ),
            );
          }
        }
        // Inject a non-monotonic time point that _anchorPairs must skip.
        points.insert(
          10,
          const AudioSyncPoint(
            startTime: 100,
            startPara: 3,
            startParaOff: 5,
            endPara: 3,
            endParaOff: 10,
          ),
        );

        final text = buffer.toString();
        const duration = Duration(milliseconds: 425000);
        final trackAnchors = AudioTimeTrack(points);

        final asyncTrack = await SubtitleSynthesis.buildAsync(
          text: text,
          duration: duration,
          anchors: trackAnchors,
        );
        final expected = await _legacyBuild(
          text: text,
          duration: duration,
          anchors: trackAnchors,
        );

        expect(asyncTrack.cues.length, expected.cues.length);
        for (var i = 0; i < expected.cues.length; i++) {
          expect(asyncTrack.cues[i].text, expected.cues[i].text);
          expect(asyncTrack.cues[i].startMs, expected.cues[i].startMs);
        }

        // Single anchor edge case (before first anchor, at anchor, after last).
        const singleText = '开头第一句。中间第二句。结尾第三句。';
        const singleDuration = Duration(seconds: 30);
        const singleAnchors = AudioTimeTrack([
          AudioSyncPoint(
            startTime: 8000,
            startPara: 0,
            startParaOff: 6,
            endPara: 0,
            endParaOff: 12,
          ),
        ]);
        final singleActual = await SubtitleSynthesis.buildAsync(
          text: singleText,
          duration: singleDuration,
          anchors: singleAnchors,
        );
        final singleExpected = await _legacyBuild(
          text: singleText,
          duration: singleDuration,
          anchors: singleAnchors,
        );
        expect(
          [for (final c in singleActual.cues) c.startMs],
          [for (final c in singleExpected.cues) c.startMs],
        );
      },
    );

    test(
      'buildAsync handles 4000 sentences and anchors linearly inside isolate',
      () async {
        final paragraphs = [for (var i = 0; i < 4000; i++) '第$i句测试内容，保持匀速朗读。'];
        final text = paragraphs.join('\n');
        final points = [
          for (var i = 0; i < 4000; i++)
            AudioSyncPoint(
              startTime: i * 1000,
              startPara: i,
              startParaOff: 0,
              endPara: i,
              endParaOff: paragraphs[i].length,
            ),
        ];
        const duration = Duration(milliseconds: 4000000);
        final anchors = AudioTimeTrack(points);
        final watch = Stopwatch()..start();
        final result = await SubtitleSynthesis.buildAsync(
          text: text,
          duration: duration,
          anchors: anchors,
        );
        watch.stop();
        final expected = await _legacyBuild(
          text: text,
          duration: duration,
          anchors: anchors,
        );
        expect(result.cues.length, 4000);
        expect(result.cues.first.startMs, expected.cues.first.startMs);
        expect(result.cues.last.startMs, expected.cues.last.startMs);
        expect(result.cues.last.startMs, greaterThan(3000000));
        expect(watch.elapsedMilliseconds, lessThan(2000));
      },
    );
  });

  group('Hotspot 3: progress throttling, task listenables, and heap pump', () {
    test(
      'throttles list notifications, isolates statusChanges, and updates per-task listenable',
      () async {
        final dir = Directory.systemTemp.createTempSync('fqapp-dl-h3-');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });

        final chunk = Uint8List.fromList(List<int>.filled(256 * 1024, 3));
        const totalChunks = 6;
        final totalBytes = chunk.length * totalChunks;
        final controller = StreamController<List<int>>();
        addTearDown(() async {
          if (!controller.isClosed) await controller.close();
        });

        final store = _CountingAudioDownloadStore(dir);
        final downloader = AudioDownloader(
          store: store,
          progressThrottle: const Duration(milliseconds: 60),
          transfer: ({
            required run,
            required journal,
            required source,
            required record,
            required connectTimeout,
            required readTimeout,
            required progress,
          }) async {
            final entry = DownloadResumeEntry(
              run.key,
              DownloadResumeStage.receiving,
              identity: source.identity(totalBytes, source.uri, null),
              record: record,
            );
            await journal.write(entry);
            run.entry = entry;
            final sink = run.files!.part.openWrite();
            var received = 0;
            controller.add(chunk);
            await for (final part in controller.stream) {
              run.check();
              sink.add(part);
              received += part.length;
              progress(received, totalBytes);
            }
            await sink.flush();
            await sink.close();
            return received;
          },
          resolve: (bookId, itemId, toneId) async => AudioSource(
            itemId: itemId,
            toneId: toneId,
            url: 'https://example.invalid/$itemId',
          ),
        );
        addTearDown(downloader.dispose);

        var listNotifications = 0;
        var statusNotifications = 0;
        final taskEvents = <AudioDownloadTask?>[];
        downloader.addListener(() => listNotifications++);
        downloader.statusChanges.addListener(() => statusNotifications++);
        final taskNotifier = downloader.taskListenable('ch-0', toneId: 't1');
        taskNotifier.addListener(() => taskEvents.add(taskNotifier.value));

        final chapter = Chapter(itemId: 'ch-0', title: 'Ch 0', volumeName: '');
        await downloader.enqueue(
          book: CachedAudioBook(
            bookId: 'b1',
            title: 'B1',
            cover: '',
            toneId: 't1',
            chapters: [chapter],
          ),
          chapters: [chapter],
        );

        // Wait until first 256 KiB chunk arrives (leading-edge notification).
        await _waitUntil(
          () => (taskNotifier.value?.received ?? 0) >= chunk.length,
        );
        final statusAfterStart = statusNotifications;
        final listBeforeBurst = listNotifications;

        // Send 2 chunks inside one throttle window; trailing timer batches them.
        controller
          ..add(chunk)
          ..add(chunk);
        await _waitUntil(
          () => (taskNotifier.value?.received ?? 0) == chunk.length * 3,
        );
        expect(listNotifications - listBeforeBurst, 1);
        expect(downloader.value.single.received, chunk.length * 3);

        // Send remaining chunks and close to finish.
        for (var i = 3; i < totalChunks; i++) {
          controller.add(chunk);
        }
        await controller.close();
        await _waitUntil(
          () => taskNotifier.value?.status == AudioDownloadStatus.completed,
        );

        // statusChanges fires only for structural/status transitions, not byte chunks.
        expect(statusNotifications - statusAfterStart, 1);
        expect(taskNotifier.value?.received, totalBytes);
        expect(taskEvents.last?.status, AudioDownloadStatus.completed);

        downloader.clearFinished();
        expect(taskNotifier.value, isNull);
      },
    );

    test(
      'priority heap dispatches lowest index first including resumed earlier tasks',
      () async {
        final dir = Directory.systemTemp.createTempSync('fqapp-dl-heap-');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });

        final gates = <String, Completer<void>>{};
        final started = <String>[];

        final store = _CountingAudioDownloadStore(dir);
        final downloader = AudioDownloader(
          store: store,
          concurrency: 1,
          progressThrottle: Duration.zero,
          transfer: ({
            required run,
            required journal,
            required source,
            required record,
            required connectTimeout,
            required readTimeout,
            required progress,
          }) async {
            final id = source.uri.pathSegments.last;
            started.add(id);
            final gate = gates.putIfAbsent(id, Completer<void>.new);
            await gate.future;
            run.check();
            const bytes = [1, 2, 3, 4, 5, 6, 7, 8];
            await _recordFakeTransfer(
              run: run,
              journal: journal,
              source: source,
              record: record,
              bytes: bytes,
              progress: progress,
            );
            return bytes.length;
          },
          resolve: (bookId, itemId, toneId) async => AudioSource(
            itemId: itemId,
            toneId: toneId,
            url: 'https://example.invalid/$itemId',
          ),
        );
        addTearDown(downloader.dispose);

        final chapters = [
          for (var i = 0; i < 4; i++)
            Chapter(itemId: 'h-$i', title: 'H$i', volumeName: ''),
        ];
        await downloader.enqueue(
          book: CachedAudioBook(
            bookId: 'heap-book',
            title: 'Heap Book',
            cover: '',
            toneId: 't1',
            chapters: chapters,
          ),
          chapters: chapters,
        );

        await _waitUntil(() => started.contains('h-0'));
        // Pause h-1 before it runs so h-2 runs next, then resume h-1 before h-2 finishes.
        downloader.pause('h-1', toneId: 't1');
        gates['h-0']!.complete();
        await _waitUntil(() => started.contains('h-2'));

        downloader.resume('h-1', toneId: 't1');
        gates['h-2']!.complete();
        await _waitUntil(() => started.contains('h-1'));
        gates['h-1']!.complete();
        gates.putIfAbsent('h-3', Completer<void>.new).complete();

        await _waitUntil(
          () => downloader.value.every(
            (t) => t.status == AudioDownloadStatus.completed,
          ),
        );
        expect(started, ['h-0', 'h-2', 'h-1', 'h-3']);
      },
    );

    testWidgets(
      'AudioOfflineSection skips full store scan on bookEnsured events',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('fqapp-offline-ui-');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
        final store = _CountingAudioDownloadStore(dir);
        final chapters = [Chapter(itemId: 'u1', title: 'U1', volumeName: '')];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AudioOfflineSection(
                bookId: 'ui-book',
                title: 'UI Book',
                cover: '',
                toneId: 't1',
                chapters: chapters,
                store: store,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        store.resetCounters();
        await store.ensureBook(
          CachedAudioBook(
            bookId: 'ui-book',
            title: 'UI Book',
            cover: '',
            toneId: 't1',
            chapters: chapters,
          ),
        );
        await tester.pump();
        expect(store.downloadedIdsCalls, 0);
        expect(store.totalBytesCalls, 0);
      },
    );
  });

  group('Hotspot 4: HiveAudioDownloadStore incremental index', () {
    test(
      'tracks downloadedIds and totalBytes across save, overwrite, removeChapter, removeBook, and reopen',
      () async {
        final dir = Directory.systemTemp.createTempSync('fqapp-hive-audio-');
        Hive.init(dir.path);
        addTearDown(() async {
          await Hive.close();
          if (dir.existsSync()) await dir.delete(recursive: true);
        });

        final keys = _FakeSecureKeyProvider();
        Future<Directory> dirResolver() async => dir;

        var store = HiveAudioDownloadStore(
          hive: Hive,
          keys: keys,
          directoryResolver: dirResolver,
        );
        final root = await store.directory();

        Future<String> writeOwnedFile(String name, int size) async {
          final file = File('${root.path}${Platform.pathSeparator}$name');
          await file.writeAsBytes(Uint8List(size));
          return file.path;
        }

        final f1 = await writeOwnedFile('b1_c1_t1.m4a', 100);
        final f2 = await writeOwnedFile('b1_c2_t1.m4a', 250);
        final f3 = await writeOwnedFile('b1_c1_t2.m4a', 400);
        final f4 = await writeOwnedFile('b2_c1_t1.m4a', 800);

        await store.saveChapter(
          CachedAudioChapter(
            bookId: 'book-1',
            itemId: 'c1',
            toneId: 't1',
            title: 'C1',
            index: 0,
            keyHex: 'aa',
            bytes: 100,
            filePath: f1,
            cachedAt: 1,
          ),
        );
        await store.saveChapter(
          CachedAudioChapter(
            bookId: 'book-1',
            itemId: 'c2',
            toneId: 't1',
            title: 'C2',
            index: 1,
            keyHex: 'bb',
            bytes: 250,
            filePath: f2,
            cachedAt: 2,
          ),
        );

        // First query warms the incremental index from the open box.
        expect(await store.downloadedIds('book-1', toneId: 't1'), {'c1', 'c2'});
        expect(await store.totalBytes(), 350);

        // Save more chapters after the index is already active.
        await store.saveChapter(
          CachedAudioChapter(
            bookId: 'book-1',
            itemId: 'c1',
            toneId: 't2',
            title: 'C1 T2',
            index: 0,
            keyHex: 'cc',
            bytes: 400,
            filePath: f3,
            cachedAt: 3,
          ),
        );
        await store.saveChapter(
          CachedAudioChapter(
            bookId: 'book-2',
            itemId: 'c9',
            toneId: 't1',
            title: 'B2 C9',
            index: 0,
            keyHex: 'dd',
            bytes: 800,
            filePath: f4,
            cachedAt: 4,
          ),
        );
        expect(await store.totalBytes(), 1550);
        expect(await store.downloadedIds('book-1', toneId: 't2'), {'c1'});
        expect(await store.downloadedIds('book-2', toneId: 't1'), {'c9'});

        // Overwrite an existing chapter with a new size (must replace, not double-count).
        final f1Updated = await writeOwnedFile('b1_c1_t1.m4a', 175);
        await store.saveChapter(
          CachedAudioChapter(
            bookId: 'book-1',
            itemId: 'c1',
            toneId: 't1',
            title: 'C1 updated',
            index: 0,
            keyHex: 'aa',
            bytes: 175,
            filePath: f1Updated,
            cachedAt: 5,
          ),
        );
        expect(await store.totalBytes(), 1625);
        expect(await store.downloadedIds('book-1', toneId: 't1'), {'c1', 'c2'});

        // removeChapter updates only that chapter and its bytes.
        await store.removeChapter('c2', toneId: 't1');
        expect(await store.downloadedIds('book-1', toneId: 't1'), {'c1'});
        expect(await store.totalBytes(), 1375);

        // Reopen box and verify the index rebuilds identically from disk.
        await Hive.close();
        store = HiveAudioDownloadStore(
          hive: Hive,
          keys: keys,
          directoryResolver: dirResolver,
        );
        expect(await store.totalBytes(), 1375);
        expect(await store.downloadedIds('book-1', toneId: 't1'), {'c1'});
        expect(await store.downloadedIds('book-1', toneId: 't2'), {'c1'});
        expect(await store.downloadedIds('book-2', toneId: 't1'), {'c9'});

        // removeBook removes only (book-1, t1) and leaves t2 and book-2 intact.
        await store.removeBook('book-1', toneId: 't1');
        expect(await store.downloadedIds('book-1', toneId: 't1'), isEmpty);
        expect(await store.downloadedIds('book-1', toneId: 't2'), {'c1'});
        expect(await store.downloadedIds('book-2', toneId: 't1'), {'c9'});
        expect(await store.totalBytes(), 1200);
      },
    );
  });
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Exact O(N*M) reference copied from commit 6b00a7b for parity verification.
Future<SubtitleTrack> _legacyBuild({
  required String text,
  required Duration duration,
  AudioTimeTrack? anchors,
}) async {
  final sentences = await SubtitleSynthesis.splitSentencesAsync(text);
  if (sentences.isEmpty || duration <= Duration.zero) {
    return SubtitleTrack.empty;
  }
  final offsets = <int>[];
  var cursor = 0;
  for (final sentence in sentences) {
    offsets.add(cursor);
    cursor += sentence.length;
  }
  final totalChars = cursor;
  if (totalChars <= 0) return SubtitleTrack.empty;

  final pairs = <({int offset, int ms})>[];
  if (anchors != null && anchors.isNotEmpty) {
    final paragraphs = text.replaceAll('\r\n', '\n').split('\n');
    final starts = <int>[];
    var acc = 0;
    for (final paragraph in paragraphs) {
      starts.add(acc);
      acc += paragraph.length + 1;
    }
    final body = [
      for (final point in anchors.points)
        if (!point.isTitle) point,
    ];
    final paras = body.map((point) => point.startPara).toSet();
    if (body.isNotEmpty &&
        paras.length == paragraphs.length &&
        paras.contains(0)) {
      for (final point in body) {
        final para = point.startPara;
        if (para < 0 || para >= starts.length) continue;
        final offset =
            starts[para] + point.startParaOff.clamp(0, paragraphs[para].length);
        if (offset < 0 || offset > text.length) continue;
        final previous = pairs.isEmpty ? null : pairs.last;
        if (previous != null &&
            (offset <= previous.offset || point.startTime < previous.ms)) {
          continue;
        }
        pairs.add((offset: offset, ms: point.startTime));
      }
    }
  }

  int msAtOffset(int offset, int durationMs) {
    if (pairs.isEmpty) return (durationMs * offset / totalChars).round();
    final first = pairs.first;
    if (offset <= first.offset) {
      final ratio = first.offset == 0 ? 0.0 : offset / first.offset;
      return (first.ms * ratio).round().clamp(0, durationMs);
    }
    for (var i = 1; i < pairs.length; i++) {
      final previous = pairs[i - 1];
      final current = pairs[i];
      if (offset > current.offset) continue;
      final span = current.offset - previous.offset;
      if (span <= 0) return current.ms;
      final ratio = (offset - previous.offset) / span;
      return (previous.ms + (current.ms - previous.ms) * ratio).round();
    }
    final last = pairs.last;
    final remainingChars = totalChars - last.offset;
    final remainingMs = durationMs - last.ms;
    if (remainingChars <= 0 || remainingMs <= 0) {
      return last.ms.clamp(0, durationMs);
    }
    final ratio = (offset - last.offset) / remainingChars;
    return (last.ms + remainingMs * ratio).round().clamp(0, durationMs);
  }

  final durationMs = duration.inMilliseconds;
  final cues = <SubtitleCue>[];
  var lastMs = -1;
  for (var i = 0; i < sentences.length; i++) {
    final startMs = pairs.isEmpty
        ? (durationMs * offsets[i] / totalChars).round()
        : msAtOffset(offsets[i], durationMs);
    final clamped = startMs < lastMs ? lastMs : startMs;
    cues.add(SubtitleCue(startMs: clamped, text: sentences[i]));
    lastMs = clamped;
  }
  return SubtitleTrack(cues);
}

class _CountingAudioDownloadStore implements AudioDownloadStore {
  _CountingAudioDownloadStore(this._dir);

  final Directory _dir;
  final Map<String, CachedAudioChapter> _chapters = {};
  int isDownloadedCalls = 0;
  int downloadedIdsCalls = 0;
  int totalBytesCalls = 0;

  @override
  final AudioDownloadChanges changes = AudioDownloadChanges();

  void resetCounters() {
    isDownloadedCalls = 0;
    downloadedIdsCalls = 0;
    totalBytesCalls = 0;
  }

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => _dir;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {
    changes.record(
      AudioDownloadChange(
        kind: AudioDownloadChangeKind.bookEnsured,
        bookId: book.bookId,
        toneId: book.toneId,
      ),
    );
  }

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {
    _chapters['${chapter.itemId}|${chapter.toneId}'] = chapter;
    changes.record(
      AudioDownloadChange(
        kind: AudioDownloadChangeKind.chapterSaved,
        bookId: chapter.bookId,
        itemId: chapter.itemId,
        toneId: chapter.toneId,
        bytes: chapter.bytes,
      ),
    );
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async {
    isDownloadedCalls++;
    return _chapters.containsKey('$itemId|$toneId');
  }

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => _chapters['$itemId|$toneId'];

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async {
    downloadedIdsCalls++;
    return {
      for (final chapter in _chapters.values)
        if (chapter.bookId == bookId && chapter.toneId == toneId)
          chapter.itemId,
    };
  }

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {
    final removed = _chapters.remove('$itemId|$toneId');
    changes.record(
      AudioDownloadChange(
        kind: AudioDownloadChangeKind.chapterRemoved,
        bookId: removed?.bookId ?? '',
        itemId: itemId,
        toneId: toneId,
      ),
    );
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {
    _chapters.removeWhere(
      (_, chapter) => chapter.bookId == bookId && chapter.toneId == toneId,
    );
    changes.record(
      AudioDownloadChange(
        kind: AudioDownloadChangeKind.bookRemoved,
        bookId: bookId,
        toneId: toneId,
      ),
    );
  }

  @override
  Future<int> totalBytes() async {
    totalBytesCalls++;
    var total = 0;
    for (final chapter in _chapters.values) {
      total += chapter.bytes;
    }
    return total;
  }
}

class _PlainNotifierAudioDownloadStore implements AudioDownloadStore {
  _PlainNotifierAudioDownloadStore(this._dir);

  final Directory _dir;
  final Map<String, CachedAudioChapter> _chapters = {};

  @override
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  @override
  bool get isReady => true;

  @override
  Future<void> warmUp() async {}

  @override
  Future<Directory> directory() async => _dir;

  @override
  Future<void> ensureBook(CachedAudioBook book) async {
    changes.value++;
  }

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) async {
    _chapters['${chapter.itemId}|${chapter.toneId}'] = chapter;
    changes.value++;
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) async =>
      _chapters.containsKey('$itemId|$toneId');

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => _chapters['$itemId|$toneId'];

  @override
  Future<Set<String>> downloadedIds(
    String bookId, {
    required String toneId,
  }) async => {
    for (final chapter in _chapters.values)
      if (chapter.bookId == bookId && chapter.toneId == toneId) chapter.itemId,
  };

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) async {
    _chapters.remove('$itemId|$toneId');
    changes.value++;
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) async {
    _chapters.removeWhere(
      (_, chapter) => chapter.bookId == bookId && chapter.toneId == toneId,
    );
    changes.value++;
  }

  @override
  Future<int> totalBytes() async {
    var total = 0;
    for (final chapter in _chapters.values) {
      total += chapter.bytes;
    }
    return total;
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

Future<void> _recordFakeTransfer({
  required DownloadRun run,
  required DownloadResumeStore journal,
  required DownloadSource source,
  required DownloadRecord record,
  required List<int> bytes,
  required void Function(int received, int? total) progress,
}) async {
  final entry = DownloadResumeEntry(
    run.key,
    DownloadResumeStage.receiving,
    identity: source.identity(bytes.length, source.uri, null),
    record: record,
  );
  await journal.write(entry);
  run.entry = entry;
  await run.files!.part.writeAsBytes(bytes, flush: true);
  progress(bytes.length, bytes.length);
}
