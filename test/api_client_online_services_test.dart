import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 官方 7.4.3.32 补齐的在线服务调用。
///
/// 每条用例同时断言**路径**和**查询参数**：路径错了会 404，参数名错了上游
/// 会静默回默认值（例如 `page_index` 写成 `pageIndex` 会一直回第一页），
/// 两种都不会抛异常，所以只能在这里钉死。
void main() {
  const base = 'http://localhost:9000';

  /// 记录每个请求的路径与查询参数，并回一个最小成功信封。
  Future<(ApiClient, List<Uri>)> recorder({
    Object data = const {},
  }) async {
    final urls = <Uri>[];
    final transport = MockClient((request) async {
      urls.add(request.url);
      return http.Response.bytes(
        utf8.encode(jsonEncode({'code': 0, 'data': data})),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    addTearDown(transport.close);
    return (ApiClient(client: transport, baseUrl: base), urls);
  }

  test('字体包列表走 /api/v1/fonts 并解析 data[]', () async {
    final (api, urls) = await recorder(
      data: [
        {'readerFontId': 7, 'fontTitle': '思源黑体', 'fileUrl': 'https://x/f.ttf'},
      ],
    );

    final fonts = await api.readerFontTypes(
      fontOrderKey: 'hot',
      requireVariableFonts: false,
    );

    expect(urls.single.path, '/api/v1/fonts');
    expect(urls.single.queryParameters['font_order_key'], 'hot');
    expect(urls.single.queryParameters['require_variable_fonts'], 'false');
    expect(fonts.single['readerFontId'], 7);
  });

  test('字体包列表失败时回空表而不是抛出', () async {
    final transport = MockClient((_) async => http.Response('boom', 500));
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: base);

    expect(await api.readerFontTypes(), isEmpty);
  });

  test('字号数据把字号放进路径', () async {
    final (api, urls) = await recorder(data: {'fontSize': 30});

    final payload = await api.readerFontData(30);

    expect(urls.single.path, '/api/v1/fonts/30');
    expect(urls.single.query, isEmpty);
    expect(payload['data'], {'fontSize': 30});
  });

  test('书单使用下划线参数名', () async {
    final (api, urls) = await recorder(data: {'totalCount': 0});

    await api.booklists(genre: 2, pageIndex: 3, pageCount: 10);

    expect(urls.single.path, '/api/v1/booklists');
    expect(urls.single.queryParameters, {
      'genre': '2',
      'page_index': '3',
      'page_count': '10',
    });
  });

  test('粉丝榜页签与列表挂在书下面', () async {
    final (api, urls) = await recorder();

    await api.fanRankTabs('123', rankType: 4, isPrevious: true);
    await api.fanRankList('123', rankType: 4, offset: 20, count: 10);

    expect(urls[0].path, '/api/v1/books/123/fan-rank/tabs');
    expect(urls[0].queryParameters, {'rank_type': '4', 'is_previous': 'true'});
    expect(urls[1].path, '/api/v1/books/123/fan-rank');
    expect(urls[1].queryParameters, {
      'rank_type': '4',
      'offset': '20',
      'count': '10',
    });
  });

  test('话题标签默认请求推荐标签', () async {
    final (api, urls) = await recorder();

    await api.topicTags(bookId: '123');

    expect(urls.single.path, '/api/v1/books/123/topic-tags');
    expect(urls.single.queryParameters, {'need_recommend_tag': 'true'});
  });

  test('论坛页没有书 ID 时不会拼出空路径段', () async {
    final (api, urls) = await recorder();

    await api.topicTags(forumId: 'f1');

    expect(urls.single.path, '/api/v1/topic-tags');
    expect(urls.single.queryParameters, {
      'forum_id': 'f1',
      'need_recommend_tag': 'true',
    });
  });

  test('账号资料走 POST，cookie 不出现在 URL 里', () async {
    final urls = <Uri>[];
    final bodies = <String>[];
    final transport = MockClient((request) async {
      urls.add(request.url);
      bodies.add(request.body);
      return http.Response.bytes(
        utf8.encode(jsonEncode({'code': 0, 'data': {'isVip': 1}})),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: base);

    final payload = await api.fanqieAccountProfile(
      cookie: 'sessionid=abc',
      resource: 'vip',
    );

    expect(urls.single.path, '/api/v1/account/fanqie/profile');
    expect(urls.single.query, isEmpty);
    expect(bodies.single, contains('"resource":"vip"'));
    expect(bodies.single, contains('sessionid=abc'));
    expect(payload['data'], {'isVip': 1});
  });
}
