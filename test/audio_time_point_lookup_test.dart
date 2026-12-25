import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/services/audio_time_point_lookup.dart';

void main() {
  AudioSyncPoint point(int id, int ms, {bool title = false}) => AudioSyncPoint(
    startTime: ms,
    startPara: id,
    startParaOff: 0,
    endPara: id,
    endParaOff: 1,
    isTitle: title,
  );

  test(
    'prefer the earliest exact time, then ordinal, then title-shifted ordinal',
    () {
      final track = AudioTimeTrack([
        point(7, 500),
        point(2, 100),
        point(1, 200),
        point(7, 300),
        point(1, 50),
        point(9, 0),
      ]);
      expect(startMsForParagraph(track, paraIndex: 7, ordinal: 1), 300);
      expect(startMsForParagraph(track, paraIndex: 8, ordinal: 1), 50);
      expect(startMsForParagraph(track, ordinal: 0), 50);
      expect(startMsForParagraph(track, paraIndex: 9, ordinal: -1), 0);
      expect(startMsForParagraph(track, ordinal: -1), isNull);
    },
  );

  test(
    'exclude title markers and invalid times just like the native lookup',
    () {
      final track = AudioTimeTrack([
        point(0, 1, title: true),
        point(10000, 3),
        point(-1, 6),
        point(2, -1),
      ]);
      for (final id in [0, 10000, -1, 2]) {
        expect(startMsForParagraph(track, paraIndex: id, ordinal: id), isNull);
      }
      expect(startMsForParagraph(AudioTimeTrack.empty, ordinal: 0), isNull);
    },
  );

  test(
    'novelChapterId filters multi-chapter narrator tracks while keeping untagged tracks',
    () {
      const multi = AudioTimeTrack([
        AudioSyncPoint(
          startTime: 1000,
          startPara: 2,
          startParaOff: 0,
          endPara: 2,
          endParaOff: 5,
          novelItemId: 'ch-1',
        ),
        AudioSyncPoint(
          startTime: 9000,
          startPara: 2,
          startParaOff: 0,
          endPara: 2,
          endParaOff: 5,
          novelItemId: 'ch-2',
        ),
      ]);
      expect(
        startMsForParagraph(multi, novelChapterId: 'ch-2', ordinal: 2),
        9000,
      );
      expect(
        startMsForParagraph(multi, novelChapterId: 'ch-3', ordinal: 2),
        isNull,
      );
      final untagged = AudioTimeTrack([point(2, 4200)]);
      expect(
        startMsForParagraph(untagged, novelChapterId: 'ch-1', ordinal: 2),
        4200,
      );
    },
  );
}
