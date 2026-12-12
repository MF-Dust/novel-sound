import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/widgets/detail/detail_review_composer.dart';
import 'package:fqapp/widgets/detail/detail_reviews.dart';
import 'package:fqapp/widgets/detail/detail_reviews_sheet.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  BookComment comment({int digg = 5}) => BookComment(
    id: '42',
    text: '写得真好',
    diggCount: digg,
    replyCount: 2,
    userName: '读者甲',
  );

  testWidgets('tap like toggles once and updates count', (tester) async {
    final calls = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailCommentTile(
            comment: comment(),
            likeHandler: (id, {required liked}) async {
              calls.add(liked);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('detail_like_42')), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail_like_42')));
    await tester.pumpAndSettle();
    expect(calls, [true]);
    expect(find.text('6'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('detail_like_42')));
    await tester.pumpAndSettle();
    expect(calls, [true, false]);
    expect(find.text('5'), findsOneWidget);
  });

  testWidgets('failed like keeps count and shows hint', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailCommentTile(
            comment: comment(),
            likeHandler: (id, {required liked}) async => false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detail_like_42')));
    await tester.pumpAndSettle();
    expect(find.text('5'), findsOneWidget);
    expect(find.textContaining('点赞失败'), findsOneWidget);
  });

  testWidgets('reply button submits through handler', (tester) async {
    String? sent;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailCommentTile(
            comment: comment(),
            replyHandler: (text) async {
              sent = text;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detail_reply_write_42')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '同意，写得好');
    await tester.tap(find.text('发表'));
    await tester.pumpAndSettle();
    expect(sent, '同意，写得好');
  });

  testWidgets('reviews header exposes the write entry', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviews(
            page: BookCommentPage(
              comments: [comment()],
              totalCount: 1,
            ),
            bookId: '111',
            onWriteReview: () => opened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const Key('detail_reviews_write')));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('write entry stays hidden without a handler', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviews(
            page: BookCommentPage(
              comments: [comment()],
              totalCount: 1,
            ),
            bookId: '111',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('detail_reviews_write')), findsNothing);
  });

  testWidgets('composer returns the text and the tapped score', (tester) async {
    BookReviewDraft? draft;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  draft = await showDetailReviewComposer(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 空正文时不能发表。
    final send = tester.widget<TextButton>(
      find.byKey(const Key('detail_review_composer_send')),
    );
    expect(send.onPressed, isNull);

    await tester.enterText(
      find.byKey(const Key('detail_review_composer_text')),
      '  节奏很稳  ',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_review_composer_star_4')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('detail_review_composer_score')),
      findsOneWidget,
    );
    expect(find.text('8 分'), findsOneWidget);

    await tester.tap(find.byKey(const Key('detail_review_composer_send')));
    await tester.pumpAndSettle();
    expect(draft?.text, '节奏很稳');
    expect(draft?.score, 8);
  });

  testWidgets('tapping the same star clears the score', (tester) async {    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDetailReviewComposer(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_review_composer_star_2')));
    await tester.pumpAndSettle();
    expect(find.text('4 分'), findsOneWidget);
    await tester.tap(find.byKey(const Key('detail_review_composer_star_2')));
    await tester.pumpAndSettle();
    expect(find.text('未评分'), findsOneWidget);
  });

  testWidgets('sheet write entry reloads the first page', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviewsSheet(
            bookId: '111',
            title: '测试书',
            initialComments: BookCommentPage(
              comments: [comment()],
              totalCount: 1,
            ),
            loader: (offset) async {
              loads++;
              return BookCommentPage(
                comments: [comment()],
                totalCount: 2,
                nextOffset: offset + 20,
              );
            },
            onWriteReview: () async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('detail_reviews_sheet_write')));
    await tester.pumpAndSettle();
    expect(loads, 1);
  });

  testWidgets('sheet hides the write entry without a handler', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviewsSheet(
            bookId: '111',
            title: '测试书',
            initialComments: BookCommentPage(
              comments: [comment()],
              totalCount: 1,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('detail_reviews_sheet_write')), findsNothing);
  });
}
