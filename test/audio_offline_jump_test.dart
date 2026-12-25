import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryReaderStore implements ReaderStore {
  _MemoryReaderStore({this.entry});
  Map<String, dynamic>? entry;

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {}

  @override
  Future<void> addHistory(Map<String, dynamic> entry) async {
    this.entry = Map<String, dynamic>.from(entry);
  }

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async =>
      entry == null ? null : Map<String, dynamic>.from(entry!);

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {}
}

class _MemoryAudioDownloadStore extends Fake implements AudioDownloadStore {
  final Map<String, CachedAudioChapter> chapters = {};
  final ValueNotifier<int> _changes = ValueNotifier(0);

  @override
  bool get isReady => true;

  @override
  ValueListenable<int> get changes => _changes;

  @override
  Future<CachedAudioChapter?> chapter(
    String itemId, {
    required String toneId,
  }) async => chapters['$itemId|$toneId'];
}

class _FakeNativePlayer extends Fake implements NativePlayer {
  _FakeNativePlayer({required this.totalDuration});

  final Duration totalDuration;
  final calls = <String>[];
  @override
  String iosMediaOwner = '';

  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _playCtrl = StreamController<bool>.broadcast();
  final _compCtrl = StreamController<bool>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<Object>.broadcast();

  bool _created = false;
  bool _playing = false;
  bool _playWhenReady = false;
  Duration _position = Duration.zero;

  @override
  int? get playerId => 1;
  @override
  bool get isCreated => _created;
  @override
  bool get playing => _playing;
  @override
  bool get playWhenReady => _playWhenReady;
  @override
  bool get buffering => false;
  @override
  bool get completed => false;
  @override
  Object? get lastError => null;
  @override
  Duration get position => _position;
  @override
  Duration get duration => totalDuration;
  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durCtrl.stream;
  @override
  Stream<bool> get playingStream => _playCtrl.stream;
  @override
  Stream<bool> get completedStream => _compCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufCtrl.stream;
  @override
  Stream<Object> get errorStream => _errCtrl.stream;

  @override
  Future<int> create(String cdnUrl, String keyHex, {int? startMs}) async {
    calls.add('create:$cdnUrl');
    _created = true;
    _durCtrl.add(totalDuration);
    return 1;
  }

  @override
  Future<void> setRate(double rate) async {
    calls.add('rate:$rate');
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek:${position.inSeconds}');
    _position = position;
    _posCtrl.add(position);
  }

  @override
  Future<void> play() async {
    calls.add('play');
    _playWhenReady = true;
    _playing = true;
    _playCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playWhenReady = false;
    _playing = false;
    _playCtrl.add(false);
  }

  @override
  Future<void> pauseForInterruption() => pause();

  @override
  Future<void> dispose() async {
    calls.add('dispose');
    await _posCtrl.close();
    await _durCtrl.close();
    await _playCtrl.close();
    await _compCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
  }
}

void main() {
  late Directory tempDir;
  late File audioFile;
  late _MemoryAudioDownloadStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('fqapp-audio-offline-');
    audioFile = File('${tempDir.path}/chapter.m4a')
      ..writeAsBytesSync([1, 2, 3]);
    store = _MemoryAudioDownloadStore();
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  CachedAudioChapter downloaded({
    String itemId = '1',
    String toneId = 'toneA',
  }) => CachedAudioChapter(
    bookId: 'book',
    itemId: itemId,
    toneId: toneId,
    title: '第$itemId章',
    index: int.parse(itemId) - 1,
    keyHex: '',
    bytes: 3,
    filePath: audioFile.path,
    cachedAt: 0,
    durationMs: 600000,
  );

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (done()) return;
    }
    fail('Timed out waiting for offline playback');
  }

  Future<BuildContext> listeningSession(
    WidgetTester tester, {
    required List<_FakeNativePlayer> players,
    required List<String> requests,
    String? initialToneId,
    TimePointLoader? timePoints,
    _MemoryReaderStore? history,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) =>
            AudioPlaybackScope(navigatorKey: navigator, child: child!),
        home: AudioPage(
          bookId: 'book',
          title: '测试听书',
          chapters: [
            for (final id in ['1', '2'])
              Chapter(itemId: id, title: '第$id章', volumeName: ''),
          ],
          initialToneId: initialToneId,
          historyStore: history ?? _MemoryReaderStore(),
          downloadStore: store,
          voicesLoader: () async => const [],
          extrasLoader: (_) async => const AudioExtras(),
          sourceLoader: (itemId, {toneId}) async {
            requests.add('$itemId:$toneId');
            if (itemId != '1' || requests.length > 1) {
              throw const SocketException('offline');
            }
            return AudioSource(
              itemId: itemId,
              toneId: 'toneA',
              url: 'https://cdn.invalid/1.m4a',
            );
          },
          timePointLoader: timePoints,
          playerFactory: () {
            final player = _FakeNativePlayer(
              totalDuration: const Duration(minutes: 10),
            );
            players.add(player);
            return player;
          },
        ),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    await waitFor(tester, () => players.isNotEmpty && players.first.playing);
    return tester.element(find.byType(AudioPage));
  }

  testWidgets(
    'automatic voice uses the active download for a cross-chapter seek',
    (tester) async {
      store.chapters['2|toneA'] = downloaded(itemId: '2');
      final players = <_FakeNativePlayer>[];
      final requests = <String>[];
      final context = await listeningSession(
        tester,
        players: players,
        requests: requests,
      );
      expect(requests, ['1:0']);

      expect(
        AudioPlaybackScope.jumpToChapter(
          context,
          '2',
          const Duration(seconds: 37),
        ),
        isTrue,
      );
      await waitFor(
        tester,
        () =>
            requests.length > 1 || (players.length > 1 && players.last.playing),
      );
      expect(requests, ['1:0']);
      expect(players.last.calls, contains(startsWith('create:file://')));
      expect(players.last.calls, contains('seek:37'));
    },
  );

  testWidgets('cold resume with a saved automatic voice can seek offline', (
    tester,
  ) async {
    store.chapters['1|toneA'] = downloaded();
    final players = <_FakeNativePlayer>[];
    final requests = <String>[];
    final context = await listeningSession(
      tester,
      players: players,
      requests: requests,
      history: _MemoryReaderStore(
        entry: {
          'id': 'book',
          'kind': 'audio',
          'chapterId': '1',
          'toneId': 'toneA',
          'automaticTone': true,
          'position': 25.0,
        },
      ),
    );
    expect(requests, isEmpty);
    expect(players.single.calls, contains('seek:25'));
    expect(
      AudioPlaybackScope.seekActive(context, const Duration(seconds: 53)),
      isTrue,
    );
    await tester.pump();
    expect(players.single.calls, contains('seek:53'));
    expect(requests, isEmpty);
  });

  testWidgets(
    'a missing automatic download does not force the previous voice online',
    (tester) async {
      store.chapters['2|toneB'] = downloaded(itemId: '2', toneId: 'toneB');
      final players = <_FakeNativePlayer>[];
      final requests = <String>[];
      final context = await listeningSession(
        tester,
        players: players,
        requests: requests,
      );
      expect(
        AudioPlaybackScope.jumpToChapter(context, '2', Duration.zero),
        isTrue,
      );
      await waitFor(tester, () => requests.length > 1 || players.length > 1);
      expect(requests, ['1:0', '2:0']);
      expect(players, hasLength(1));
    },
  );

  testWidgets(
    'offline paragraph jump reuses active timeline and honors autoplay intent',
    (tester) async {
      store.chapters['1|toneA'] = downloaded();
      final players = <_FakeNativePlayer>[];
      final requests = <String>[];
      var lookups = 0;
      final context = await listeningSession(
        tester,
        players: players,
        requests: requests,
        initialToneId: 'toneA',
        timePoints: (itemId, toneId) async {
          if (++lookups > 1) throw const SocketException('offline');
          return const AudioTimeTrack([
            AudioSyncPoint(
              startTime: 42000,
              startPara: 3,
              startParaOff: 0,
              endPara: 3,
              endParaOff: 12,
            ),
          ], novelItemId: '1');
        },
      );
      await tester.pump();
      expect(AudioPlaybackScope.togglePlayback(context, 'book'), isTrue);
      await waitFor(tester, () => !players.first.playing);
      expect(lookups, 1);

      expect(
        AudioPlaybackScope.jumpToParagraph(
          context,
          '1',
          paraIndex: 3,
          ordinal: 3,
        ),
        isTrue,
      );
      await waitFor(
        tester,
        () => players.first.calls.contains('seek:42') || lookups > 1,
      );
      expect(lookups, 1);
      expect(players, hasLength(1));
      expect(players.first.calls, contains('seek:42'));
      expect(players.first.playing, isFalse);

      expect(
        AudioPlaybackScope.jumpToParagraph(
          context,
          '1',
          paraIndex: 3,
          ordinal: 3,
          autoplay: true,
        ),
        isTrue,
      );
      await waitFor(tester, () => players.first.playing);
      expect(lookups, 1);
      expect(players, hasLength(1));
      expect(requests, isEmpty);
    },
  );
}
