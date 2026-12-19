import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/book_updates.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _paths = <String>[];
var _batchMode = 'ok';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<http.Response> _handle(http.Request request) async {
  final path = request.url.path;
  _paths.add(path);
  if (path == '/api/v1/books/batch') {
    if (_batchMode == 'http-error') {
      return _json({'error': 'not supported'}, status: 404);
    }
    if (_batchMode == 'legacy-envelope') {
      // 旧核心把 /books/batch 当作 book_id=batch 的单本详情路由。
      return _json({
        'code': 0,
        'data': {'book_id': 'batch', 'book_name': '不是数组'},
      });
    }
    final ids = request.url.queryParameters['ids']!.split(',');
    return _json({
      'code': 0,
      'data': [
        for (final id in ids)
          {
            'book_id': id,
            'book_name': '书名$id',
            'author': '作者$id',
            'serial_count': '3',
            'thumb_url': 'https://c.test/$id.jpg',
          },
      ],
    });
  }
  final detail = RegExp(r'^/api/v1/books/([^/]+)/detail$').firstMatch(path);
  if (detail != null) {
    final id = Uri.decodeComponent(detail.group(1)!);
    return _json({
      'code': 0,
      'data': {
        'book_id': id,
        'book_name': '书名$id',
        'author': '作者$id',
        'serial_count': '7',
        'thumb_url': 'https://c.test/$id.jpg',
      },
    });
  }
  return _json({'error': 'unexpected ${request.url}'}, status: 404);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    http.runWithClient(() => ApiClient.instance, () => MockClient(_handle));
  });

  setUp(() {
    _paths.clear();
    _batchMode = 'ok';
  });

  test('loadBookUpdateSnapshots 用批量详情一次取回多本', () async {
    final snapshots = await loadBookUpdateSnapshots(['a', 'b']);

    expect(_paths, ['/api/v1/books/batch']);
    expect(snapshots.keys, unorderedEquals(['a', 'b']));
    expect(snapshots['a']!.chapterCount, 3);
    expect(snapshots['a']!.title, '书名a');
    expect(snapshots['a']!.author, '作者a');
    expect(snapshots['a']!.cover, 'https://c.test/a.jpg');
  });

  test('空 id 不发请求', () async {
    expect(await loadBookUpdateSnapshots(const []), isEmpty);
    expect(await loadBookUpdateSnapshots(const ['', '']), isEmpty);
    expect(_paths, isEmpty);
  });

  test('批量端点不可用时退回逐本 detail', () async {
    _batchMode = 'http-error';

    final snapshots = await loadBookUpdateSnapshots(['a', 'b', 'c', 'd']);

    expect(snapshots.keys, unorderedEquals(['a', 'b', 'c', 'd']));
    expect(
      snapshots.values.every((snapshot) => snapshot.chapterCount == 7),
      isTrue,
    );
    expect(_paths.where((path) => path == '/api/v1/books/batch'), hasLength(1));
    expect(
      _paths.where((path) => path.endsWith('/detail')),
      unorderedEquals([
        '/api/v1/books/a/detail',
        '/api/v1/books/b/detail',
        '/api/v1/books/c/detail',
        '/api/v1/books/d/detail',
      ]),
    );
  });

  test('旧核心把批量路由答成单本对象时也退回逐本 detail', () async {
    _batchMode = 'legacy-envelope';

    final snapshots = await loadBookUpdateSnapshots(['a']);

    expect(snapshots['a']!.chapterCount, 7);
    expect(_paths, ['/api/v1/books/batch', '/api/v1/books/a/detail']);
  });

  test('loadBookChapterCount 仍走单本 detail 兼容旧调用', () async {
    expect(await loadBookChapterCount('a'), 7);
    expect(_paths, ['/api/v1/books/a/detail']);
  });
}
