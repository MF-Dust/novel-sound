// flutter test benchmark/audio_request_test.dart -r expanded
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_time_track.dart';
import 'package:fqapp/services/audio_time_point_lookup.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/request_gate.dart';

void main() {
  test('shared GET after owner cancellation', () async {
    final gate = RequestGate();
    final cancelled = Completer<int>();
    var calls = 0;
    final owner = gate.run(
      'GET /chapter',
      send: () {
        calls++;
        return cancelled.future;
      },
    );
    final done = expectLater(owner, throwsA(isA<BackendRequestAborted>()));
    final readers = List.generate(
      32,
      (_) => gate.run(
        'GET /chapter',
        send: () async {
          calls++;
          return 42;
        },
      ),
    );
    await Future<void>.delayed(Duration.zero);
    cancelled.completeError(BackendRequestAborted('cancelled'));
    await done;
    expect(await Future.wait(readers), everyElement(42));
    debugPrint('32 readers + cancelled owner: $calls sends');
    expect(calls, 2);
  });

  test('paragraph playback lookup on 3000 time points', () {
    final track = AudioTimeTrack(
      List.generate(
        3000,
        (i) => AudioSyncPoint(
          startTime: i * 500,
          startPara: i ~/ 3,
          startParaOff: 0,
          endPara: i ~/ 3,
          endParaOff: 10,
        ),
      ),
    );
    final samples = <int>[];
    for (var round = 0; round < 9; round++) {
      final timer = Stopwatch()..start();
      var sum = 0;
      for (var i = 0; i < 1000; i++) {
        sum += startMsForParagraph(track, paraIndex: i, ordinal: i)!;
      }
      timer.stop();
      expect(sum, 749250000);
      if (round >= 2) samples.add(timer.elapsedMicroseconds);
    }
    samples.sort();
    debugPrint('1000 lookups: ${samples[3]} us');
  });
}
