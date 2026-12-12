import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/library_backup.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/book_txt_export.dart';

void main() {
  test('backup preserves chapter count and accepts older records', () {
    final backup = LibraryBackup.capture(
      shelf: const [],
      history: [
        {'id': '123', 'chapterCount': 42},
        {'id': '456'},
      ],
      watched: const {},
    );
    final restored = LibraryBackup.decode(backup.encode());
    expect(restored.history.first['chapterCount'], 42);
    expect(restored.history.last.containsKey('chapterCount'), isFalse);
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
