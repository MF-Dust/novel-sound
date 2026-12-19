import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/fanqie_history.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_txt_export.dart';
import 'package:fqapp/src/rust/api.dart' as rust;
import 'package:fqapp/widgets/reader/reader_find_panel.dart';

import 'support/rust_test_init.dart';

void main() {
  setUpAll(initRustForTest);

  test('backup preserves chapter count and accepts older records', () {
    final backup = LibraryBackup.capture(
      shelf: const [],
      history: [
        {'id': '123', 'chapterCount': 42},
        {'id': '456'},
      ],
    );
    final restored = LibraryBackup.decode(backup.encode());
    expect(restored.history.first['chapterCount'], 42);
    expect(restored.history.last.containsKey('chapterCount'), isFalse);
  });

  test('Rust-backed find, history preview, and backup round-trip', () async {
    final search = await findInReader(
      const [
        ReaderFindParagraph(start: 0, text: '😀Hello 世界 hello'),
      ],
      'HELLO',
    );
    expect(search.matches.map((m) => (m.start, m.end)).toList(), [
      (2, 7),
      (11, 16),
    ]);

    final historyBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'code': 0,
          'data': {
            'has_more': false,
            'next_offset': 0,
            'data_list': [
              {
                'book_id': '12345',
                'book_name': '测试书',
                'book_type': 0,
                'read_timestamp_ms': 1000,
              },
              {
                'book_id': '12345',
                'book_name': '测试书-新',
                'book_type': 0,
                'read_timestamp_ms': 2000,
              },
            ],
          },
        }),
      ),
    );
    final preview = await FanqieHistoryPreview.fromBytesAsync(historyBytes);
    expect(preview.sourceCount, 2);
    expect(preview.duplicateCount, 1);
    expect(preview.validated.history.single['title'], '测试书-新');

    final encoded = await rust.libraryBackupEncodeNative(
      jsonText: jsonEncode(preview.validated.toJson()),
    );
    final decoded = LibraryBackup.fromValidatedJson(
      await rust.libraryBackupDecodeNative(bytes: encoded),
    );
    expect(decoded.history.single['id'], '12345');
  });

  for (final offline in [true, false]) {
    test(
      'TXT export uses cached directory only on failure (offline: $offline)',
      () async {
        final sink = _Sink();
        final cached = Chapter(itemId: '1', title: '第一章', volumeName: '');
        final extra = Chapter(itemId: '2', title: '第二章', volumeName: '');
        final export = BookTxtExport(
          directoryLoader: (_) async {
            if (offline) throw TimeoutException('offline');
            return [cached, extra];
          },
          cachedChapters: [cached],
          chapterLoader: (chapter) async => '正文${chapter.itemId}',
          sink: sink,
        );
        addTearDown(export.dispose);
        await export.start(bookId: '123', title: 'Book');
        expect(export.value.failed, 0);
        expect(sink.text, contains('正文1'));
        expect(sink.text.contains('正文2'), !offline);
      },
    );
  }
}

class _Sink implements TxtSink {
  String text = '';

  @override
  Future<ExportTarget> saveText({
    required String fileName,
    required String text,
  }) async {
    this.text = text;
    return ExportTarget(path: fileName, isPublic: true);
  }
}
