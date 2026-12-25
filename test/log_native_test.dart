import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/logging/log_codec.dart';
import 'package:fqapp/services/logging/log_file_store.dart';
import 'package:fqapp/services/logging/log_models.dart';
import 'package:fqapp/services/logging/log_viewer_controller.dart';
import 'package:fqapp/services/logging/rust_log_source.dart';

import 'support/rust_test_init.dart';

void main() {
  setUpAll(initRustForTest);

  test('Rust parsing keeps levels, time zones and continuations', () async {
    const text =
        '[W] 2026-01-02T03:04:05 net: a: b\n  at x\n[E] 2026-01-02T03:04:06Z core: c\n';
    final app = await LogCodec.parseText(text);
    expect(app, hasLength(2));
    expect(app.first.level, LogLevel.warn);
    expect(app.first.message, 'a: b\n  at x');
    expect(app.first.time, DateTime(2026, 1, 2, 3, 4, 5));

    final core = await RustLogSource.parseText(text);
    expect(core.first.time, DateTime.utc(2026, 1, 2, 3, 4, 5));
    expect(core.last.time, DateTime.utc(2026, 1, 2, 3, 4, 6));
  });

  test('export text is redacted and reports omitted entries', () async {
    final entry = LogEntry(
      time: DateTime(2026),
      level: LogLevel.info,
      tag: 'net',
      message: 'https://e.com?token=s3cr3t',
    );
    final text = await formatLogLines([entry, entry], maxLines: 1);
    expect(text, startsWith('... 省略 1 条 ...\n'));
    expect(text, isNot(contains('s3cr3t')));
  });

  group('LogFileStore', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('log_native'));
    tearDown(() => dir.deleteSync(recursive: true));

    test(
      'entries captured before the core loads are redacted on disk',
      () async {
        final ready = Completer<void>();
        final store = LogFileStore();
        final started = store.start(
          resolveDirectory: () async => dir,
          bufferedEntries: () => [
            LogEntry(
              time: DateTime(2026),
              level: LogLevel.info,
              tag: 'boot',
              message: 'Authorization: Bearer early-secret',
            ),
          ],
          onHistory: (_) {},
          runtimeReady: () => ready.future,
        );
        ready.complete();
        await started;
        await store.close();
        final text = File('${dir.path}/app.log').readAsStringSync();
        expect(text, contains('boot: Authorization: Bearer <redacted>'));
        expect(text, isNot(contains('early-secret')));
      },
    );

    test('a failed core still leaves a log file', () async {
      final store = LogFileStore();
      await store.start(
        resolveDirectory: () async => dir,
        bufferedEntries: () => [
          LogEntry(
            time: DateTime(2026),
            level: LogLevel.error,
            tag: 'boot',
            message: 'core failed',
          ),
        ],
        onHistory: (_) {},
        runtimeReady: () => Future.error(StateError('no core')),
      );
      await store.close();
      expect(
        File('${dir.path}/app.log').readAsStringSync(),
        contains('core failed'),
      );
    });

    test(
      'history survives a truncated character and honours the limit',
      () async {
        File('${dir.path}/app.log').writeAsBytesSync([
          ...utf8.encode('[I] 2026-01-01T00:00:00 a: 1\n'),
          ...utf8.encode('[I] 2026-01-01T00:00:01 a: 2\n'),
          ...utf8.encode('[I] 2026-01-01T00:00:02 a: 书').take(29),
        ]);
        late List<LogEntry> history;
        final store = LogFileStore(historyLimit: 2);
        await store.start(
          resolveDirectory: () async => dir,
          bufferedEntries: () => const [],
          onHistory: (entries) => history = entries,
        );
        await store.close();
        expect(history, hasLength(2));
        expect(history.first.message, '2');
      },
    );
  });

  test('viewer keeps entry identity across Rust polls', () async {
    var text = '[I] 2026-01-01T00:00:00 core: 1\n';
    final controller = LogViewerController(
      rustReader: () async => text,
      rustRefresh: const Duration(hours: 1),
    )..selectSource(LogSource.rust);
    addTearDown(controller.dispose);
    await controller.refreshRust();
    final first = controller.entries.single;
    text += '[I] 2026-01-01T00:00:01 core: 2\n';
    await controller.refreshRust();
    expect(controller.entries, hasLength(2));
    expect(controller.entries.first, same(first));
  });
}
