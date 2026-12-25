import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/models/comment_reply.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('ApiClient.paragraphComments errors and legacy shape', () {
    test(
      'business error codes throw ApiException instead of empty page',
      () async {
        for (final code in [110001, 103001, 1301008, 999999]) {
          final transport = MockClient(
            (_) async => http.Response.bytes(
              utf8.encode(jsonEncode({'code': code, 'message': '未知异常'})),
              200,
            ),
          );
          addTearDown(transport.close);
          final api = ApiClient(
            client: transport,
            baseUrl: 'http://localhost:9000',
          );
          await expectLater(
            api.paragraphComments(
              'book',
              'chapter',
              itemVersion: 'v',
              paraIndex: 1,
            ),
            throwsA(
              isA<ApiException>()
                  .having((e) => e.upstreamCode, 'upstreamCode', code)
                  .having((e) => e.message, 'message', '未知异常'),
            ),
          );
        }
      },
    );

    test('uppercase BaseResp/Code/Message throws ApiException', () async {
      final code = 110001;
      final transport = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'BaseResp': {
                'StatusCode': code,
                'StatusMessage': 'unknown error',
              },
              'Code': code,
              'Message': '未知异常',
            }),
          ),
          200,
        ),
      );
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      await expectLater(
        api.paragraphComments(
          'book',
          'chapter',
          itemVersion: 'v',
          paraIndex: 1,
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.upstreamCode, 'upstreamCode', code)
              .having((e) => e.message, 'message', '未知异常'),
        ),
      );
    });

    test('uses msg field when message is absent on unavailable code', () async {
      final transport = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(jsonEncode({'code': 103001, 'msg': '参数无效'})),
          200,
        ),
      );
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      await expectLater(
        api.paragraphComments(
          'book',
          'chapter',
          itemVersion: 'v',
          paraIndex: 1,
        ),
        throwsA(
          isA<ApiException>()
              .having((e) => e.upstreamCode, 'upstreamCode', 103001)
              .having((e) => e.message, 'message', '参数无效'),
        ),
      );
    });

    test('legacy-shaped fallback envelope parses into comments', () async {
      final transport = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'code': 0,
              'data': {
                'common_list_info': {
                  'total': 80964,
                  'has_more': true,
                  'cursor': '20',
                },
                'data_list': [
                  {
                    'comment': {
                      'comment_id': 'legacy-1',
                      'common': {
                        'content': {
                          'text': '旧接口段评',
                          'image_data_list': {
                            'image_data': [
                              {'web_url': 'https://example.test/legacy.jpg'},
                            ],
                          },
                        },
                        'user_info': {
                          'base_info': {
                            'user_name': '旧用户',
                            'user_id_str': '42',
                          },
                          'user_tag': {'is_author': true},
                        },
                      },
                      'stat': {'digg_count': 7, 'reply_count': 3},
                    },
                  },
                ],
              },
            }),
          ),
          200,
        ),
      );
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
      );
      final page = await api.paragraphComments(
        'book',
        'chapter',
        itemVersion: 'v',
        paraIndex: 1,
      );
      expect(page.totalCount, 80964);
      expect(page.hasMore, isTrue);
      final comment = page.comments.single;
      expect(comment.text, '旧接口段评');
      expect(comment.userName, '旧用户');
      expect(comment.isAuthor, isTrue);
      expect(comment.diggCount, 7);
      expect(comment.replyCount, 3);
    });

    test('commentReplies honors explicit timeout override', () async {
      final transport = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return http.Response.bytes(
          utf8.encode(jsonEncode({'code': 0, 'data': {}})),
          200,
        );
      });
      addTearDown(transport.close);
      final api = ApiClient(
        client: transport,
        baseUrl: 'http://localhost:9000',
        timeout: const Duration(seconds: 5),
      );
      await expectLater(
        api.commentReplies(
          'book',
          'comment',
          groupId: 'chapter',
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('ReaderIdeasSheet error display and retry', () {
    const ideas = ChapterIdeas(
      itemVersion: 'v1',
      paragraphs: [ParagraphIdeas(paraIndex: 1, count: 12)],
    );

    Future<void> pumpSheet(
      WidgetTester tester, {
      required Future<BookCommentPage> Function(ParagraphIdeas, String?) load,
      Future<CommentReplyPage> Function(String commentId)? replyLoader,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderIdeasSheet(
              ideas: ideas,
              preset: ReaderThemePreset.light,
              initialParaIndex: 1,
              loadComments: load,
              replyLoader: replyLoader,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('failed load shows real error and retry recovers', (
      tester,
    ) async {
      var calls = 0;
      await pumpSheet(
        tester,
        load: (_, _) async {
          calls++;
          if (calls == 1) {
            throw const ApiException('未知异常', upstreamCode: 110001);
          }
          return const BookCommentPage(
            comments: [BookComment(id: 'ok', text: '重试恢复的段评')],
            totalCount: 1,
          );
        },
      );
      expect(find.text('评论加载失败'), findsOneWidget);
      expect(find.byKey(const Key('reader-ideas-error')), findsOneWidget);
      expect(find.text('未知异常（错误码 110001）'), findsOneWidget);
      await tester.tap(find.byKey(const Key('reader-ideas-retry')));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('重试恢复的段评'), findsOneWidget);
      expect(find.text('评论加载失败'), findsNothing);
    });

    testWidgets('failed pagination shows real error above retry', (
      tester,
    ) async {
      var calls = 0;
      await pumpSheet(
        tester,
        load: (_, cursor) async {
          calls++;
          if (cursor == null) {
            return const BookCommentPage(
              comments: [BookComment(id: 'c1', text: '第一页评论')],
              totalCount: 2,
              hasMore: true,
              nextOffset: 1,
            );
          }
          throw const ApiException('服务繁忙', upstreamCode: 110001);
        },
      );
      expect(calls, greaterThanOrEqualTo(2));
      expect(find.byKey(const Key('reader-ideas-more-error')), findsOneWidget);
      expect(find.text('服务繁忙（错误码 110001）'), findsOneWidget);
      expect(find.text('加载失败，点击重试'), findsOneWidget);
    });

    testWidgets('failed reply expand shows real error message', (tester) async {
      await pumpSheet(
        tester,
        load: (_, _) async => const BookCommentPage(
          comments: [BookComment(id: 'c1', text: '带回复评论', replyCount: 3)],
          totalCount: 1,
        ),
        replyLoader: (_) async {
          throw const ApiException('回复暂不可用', upstreamCode: 110001);
        },
      );
      await tester.tap(find.byKey(const ValueKey('reader_reply_toggle_c1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('reader_reply_error_text_c1')),
        findsOneWidget,
      );
      expect(find.text('回复暂不可用（错误码 110001）'), findsOneWidget);
      expect(find.text('回复加载失败，点击重试'), findsOneWidget);
    });
  });
}
