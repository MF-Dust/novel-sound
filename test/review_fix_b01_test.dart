import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('absoluteUrl scheme allowlist', () {
    late http.Client transport;
    late ApiClient api;

    setUp(() {
      transport = MockClient((_) async => http.Response('', 200));
      api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    });

    tearDown(() {
      transport.close();
    });

    test('drops absolute non-http(s) schemes and empty hosts', () {
      expect(api.absoluteUrl('file:///data/secret.mp4'), isEmpty);
      expect(api.absoluteUrl('content://com.example/secret'), isEmpty);
      expect(api.absoluteUrl('javascript:alert(1)'), isEmpty);
      expect(api.absoluteUrl('data:text/plain,hi'), isEmpty);
      expect(api.absoluteUrl('https://'), isEmpty);
      expect(api.absoluteUrl('http:relative'), isEmpty);
    });

    test('keeps http(s), backend-relative and protocol-relative URLs', () {
      expect(
        api.absoluteUrl(' /src/video.mp4 '),
        'http://localhost:9000/src/video.mp4',
      );
      expect(
        api.absoluteUrl('//cdn.example/video.mp4'),
        'http://cdn.example/video.mp4',
      );
      const signed = 'https://cdn.example/video.mp4?sign=a%2Fb+xyz';
      expect(api.absoluteUrl(' $signed '), signed);
    });
  });

  group('non-200 response bodies', () {
    test('surface the backend error message', () async {
      final transport = MockClient(
        (_) async => _json({'code': 400, 'message': '需要 url'}, status: 400),
      );
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      await expectLater(
        api.detail('1'),
        throwsA(
          isA<ApiException>()
              .having((error) => error.message, 'message', '需要 url')
              .having((error) => error.statusCode, 'statusCode', 400),
        ),
      );
    });

    test('fall back to the status when the body is not an envelope', () async {
      final transport = MockClient((_) async => http.Response('not json', 500));
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      await expectLater(
        api.detail('1'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'HTTP 500',
          ),
        ),
      );
    });
  });
}

http.Response _json(Object payload, {int status = 200}) => http.Response(
  jsonEncode(payload),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);
