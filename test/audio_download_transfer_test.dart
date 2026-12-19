import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/audio_download_transfer.dart';
import 'package:fqapp/services/download_resume_store.dart';

import 'support/rust_test_init.dart';

List<int> audioPayload(int length, int seed) =>
    List<int>.generate(length, (index) => (index * 31 + seed) & 0xff);

class _Origin {
  _Origin(this.server, this.uri, this.ranges, this._served);

  final HttpServer server;
  final Uri uri;

  /// Every `Range` header the client sent, in request order.
  final List<String?> ranges;
  final Future<void> _served;

  Future<void> close() async {
    await server.close(force: true);
    await _served;
  }
}

Future<_Origin> _serve(
  Future<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final ranges = <String?>[];
  final served = () async {
    await for (final request in server) {
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      await handler(request);
      await request.response.close();
    }
  }();
  final origin = _Origin(
    server,
    Uri.parse('http://127.0.0.1:${server.port}/a.m4a'),
    ranges,
    served,
  );
  addTearDown(origin.close);
  return origin;
}

Future<int> _runTransfer({
  required Directory root,
  required DownloadKey key,
  required Uri uri,
  required DownloadResumeEntry? entry,
  required DownloadRecord record,
}) async {
  final files = await DownloadFiles.inDirectory(root, key);
  final run = DownloadRun(key, 0)
    ..files = files
    ..entry = entry;
  return transferDownload(
    run: run,
    journal: DownloadResumeStore.memory(),
    source: DownloadSource(uri: uri, containerId: 'c_audio', keyHex: 'k_audio'),
    record: record,
    clientFactory: HttpClient.new,
    connectTimeout: const Duration(seconds: 10),
    readTimeout: const Duration(seconds: 20),
    progress: (_, _) {},
  );
}

void main() {
  setUpAll(initRustForTest);
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('audio-transfer-');
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'orphan part without identity restarts instead of splicing a 206',
    () async {
      final payload = audioPayload(4096, 91);
      const staleLength = 1000;
      // A source that changed under the client would happily serve the new tail for a
      // resume request; appending it to the stale prefix corrupts the file.
      final origin = await _serve((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        request.response.headers.set(HttpHeaders.etagHeader, '"v2"');
        if (range == null) {
          request.response.headers.contentLength = payload.length;
          request.response.add(payload);
        } else {
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.contentLength = payload.length - staleLength;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $staleLength-${payload.length - 1}/${payload.length}',
          );
          request.response.add(payload.sublist(staleLength));
        }
      });

      final key = DownloadKey(DownloadKind.audio, 'ch_orphan', 'tone1');
      final files = await DownloadFiles.inDirectory(root, key);
      await files.part.writeAsBytes(List<int>.filled(staleLength, 0xaa));

      final completed = await _runTransfer(
        root: root,
        key: key,
        uri: origin.uri,
        entry: null,
        record: DownloadRecord(title: 'orphan', index: 1, cachedAt: 1),
      );

      expect(completed, payload.length);
      expect(await files.part.readAsBytes(), payload);
      expect(origin.ranges, [
        null,
      ], reason: 'a part without a trusted identity must not be resumed');
    },
  );

  test('verified journal entry still resumes through 206', () async {
    final payload = audioPayload(4096, 37);
    const prefixLength = 1500;
    final origin = await _serve((request) async {
      request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.contentLength = payload.length - prefixLength;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $prefixLength-${payload.length - 1}/${payload.length}',
      );
      request.response.add(payload.sublist(prefixLength));
    });

    final key = DownloadKey(DownloadKind.audio, 'ch_resume', 'tone1');
    final files = await DownloadFiles.inDirectory(root, key);
    await files.part.writeAsBytes(payload.sublist(0, prefixLength));
    final record = DownloadRecord(title: 'resume', index: 1, cachedAt: 1);
    final source = DownloadSource(
      uri: origin.uri,
      containerId: 'c_audio',
      keyHex: 'k_audio',
    );

    final completed = await _runTransfer(
      root: root,
      key: key,
      uri: origin.uri,
      entry: DownloadResumeEntry(
        key,
        DownloadResumeStage.receiving,
        identity: source.identity(
          payload.length,
          origin.uri,
          DownloadIdentity.strongTag('"v1"'),
        ),
        record: record,
      ),
      record: record,
    );

    expect(completed, payload.length);
    expect(await files.part.readAsBytes(), payload);
    expect(origin.ranges, ['bytes=$prefixLength-']);
  });
}
