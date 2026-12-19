import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, {int status = 200}) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test(
    'API downloads skip the legacy text fallback and keep the real error',
    () async {
      final paths = <String>[];
      final api = ApiClient(
        baseUrl: 'http://backend.test',
        client: MockClient((request) async {
          paths.add(request.url.path);
          return _json({
            'code': 500,
            'message': 'upstream unavailable',
          }, status: 500);
        }),
      );
      await expectLater(
        api.chapterContent('chapter', allowPlainTextFallback: false),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'upstream unavailable',
          ),
        ),
      );
      // The empty legacy route must never be attempted for a download.
      expect(paths, ['/api/v1/chapters/chapter/novel']);
    },
  );

  test(
    'API reader keeps the plain-text fallback when the illustrated source fails',
    () async {
      final paths = <String>[];
      final api = ApiClient(
        baseUrl: 'http://backend.test',
        client: MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path.endsWith('/novel')) {
            return _json({'code': 500, 'message': 'unavailable'}, status: 500);
          }
          return _json({
            'code': 0,
            'data': {'content': '<p>正文</p>'},
          });
        }),
      );

      final content = await api.chapterContent('chapter');

      expect(paths, [
        '/api/v1/chapters/chapter/novel',
        '/api/v1/chapters/chapter',
      ]);
      expect(content.legacyText, '正文');
      expect(content.illustrationsChecked, isFalse);
    },
  );
}
