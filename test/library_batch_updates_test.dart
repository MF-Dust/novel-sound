import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/library_stats_fixture.dart';

final _paths = <String>[];

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<http.Response> _handle(http.Request request) async {
  final path = request.url.path;
  _paths.add(path);
  if (path == '/api/v1/books/batch') {
    final ids = request.url.queryParameters['ids']!.split(',');
    return _json({
      'code': 0,
      'data': [
        for (final id in ids)
          {
            'book_id': id,
            'book_name': '连载测试',
            'author': '作者',
            'serial_count': '3',
          },
      ],
    });
  }
  return _json({'error': 'unexpected ${request.url}'}, status: 404);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    http.runWithClient(() => ApiClient.instance, () => MockClient(_handle));
  });

  testWidgets('书架更新检查走批量详情端点并显示新章节', (tester) async {
    _paths.clear();
    await tester.runAsync(() async {
      await openTestShelf();
      await ShelfStore.instance.add(
        MediaItem(
          id: '1',
          title: '连载测试',
          cover: '',
          author: '作者',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
      await LibraryStore.instance.addHistory({
        'id': '1',
        'kind': 'book',
        'title': '连载测试',
        'chapterId': 'c2',
        'episode': 1,
        'chapterCount': 2,
        'progress': 1.0,
      });
    });

    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          connectivity: () async => (online: true, metered: false),
        ),
      ),
    );
    for (var i = 0; i < 40 && find.text('更新').evaluate().isEmpty; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('更新'), findsOneWidget);
    expect(find.textContaining('更新 · 第2章 · 共3章'), findsOneWidget);
    expect(_paths, ['/api/v1/books/batch']);
    // Let the batch loop's zero-delay yield finish before disposing the page.
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
