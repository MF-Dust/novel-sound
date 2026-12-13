import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/request_gate.dart';

void main() {
  final aborted = throwsA(isA<BackendRequestAborted>());

  test(
    'survivors share a replacement even if its owner also cancels',
    () async {
      final gate = RequestGate(maxConcurrent: 1);
      final requests = List.generate(16, (_) => BackendRequest());
      final sends = <int>[];
      final results = [
        for (final (i, request) in requests.indexed)
          gate.run(
            'chapter',
            request: request,
            send: () async {
              sends.add(i);
              if (i < 2) {
                await request.whenCancelled;
                throw BackendRequestAborted('cancelled');
              }
              return 42;
            },
          ),
      ];
      final failures = [
        for (final i in [0, 1, 5]) expectLater(results[i], aborted),
      ];
      await Future<void>.delayed(Duration.zero);
      requests[5].cancel();
      requests[0].cancel();
      await Future<void>.delayed(Duration.zero);
      expect(sends, [0, 1]);
      requests[1].cancel();
      await Future.wait(failures);
      expect(
        await Future.wait([
          for (var i = 2; i < results.length; i++)
            if (i != 5) results[i],
        ]),
        everyElement(42),
      );
      expect(sends, [0, 1, 2]);
      expect(await gate.run('chapter', send: () async => 99), 99);
    },
  );

  test('cancelled queued owner leaves only one replacement in FIFO', () async {
    final gate = RequestGate(maxConcurrent: 1);
    final slot = Completer<int>();
    final busy = gate.run('other', send: () => slot.future);
    final request = BackendRequest();
    final owner = gate.run<int>(
      'key',
      request: request,
      send: () async => fail('cancelled queued send'),
    );
    final done = expectLater(owner, aborted);
    var sends = 0;
    final readers = List.generate(
      8,
      (_) => gate.run('key', send: () async => ++sends),
    );
    request.cancel();
    await done;
    slot.complete(0);
    await busy;
    expect(await Future.wait(readers), everyElement(1));
    expect(sends, 1);
  });

  test(
    'fatal errors never retry and unshared calls stay independent',
    () async {
      final gate = RequestGate();
      var sends = 0;
      Future<int> send() async {
        sends++;
        throw BackendRequestAborted('fatal', fatal: true);
      }

      await Future.wait(
        List.generate(
          4,
          (_) => expectLater(gate.run('k', send: send), aborted),
        ),
      );
      expect(sends, 1);
      await Future.wait(
        List.generate(
          4,
          (_) => gate.run('k', share: false, send: () async => ++sends),
        ),
      );
      expect(sends, 5);
    },
  );

  test('a timed-out joiner never sends after the owner cancels', () async {
    final gate = RequestGate();
    final response = Completer<int>();
    final owner = gate.run('k', send: () => response.future);
    final done = expectLater(owner, aborted);
    var sends = 0;
    await expectLater(
      gate.run(
        'k',
        timeout: const Duration(milliseconds: 5),
        send: () async => ++sends,
      ),
      throwsA(
        isA<BackendRequestAborted>().having(
          (e) => e.timedOut,
          'timedOut',
          true,
        ),
      ),
    );
    response.completeError(BackendRequestAborted('cancelled'));
    await done;
    await Future<void>.delayed(Duration.zero);
    expect(sends, 0);
  });
}
