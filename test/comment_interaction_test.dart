import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/widgets/detail/detail_comment_tile.dart';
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
}
