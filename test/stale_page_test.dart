import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/detail/detail_reviews_sheet.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:material_ui/material_ui.dart';

BookCommentPage _page(String prefix, int next, {int count = 1}) =>
    BookCommentPage(
      comments: [
        for (var i = 0; i < count; i++)
          BookComment(id: '$prefix$i', text: '$prefix$i'),
      ],
      totalCount: 100,
      hasMore: true,
      nextOffset: next,
    );

void main() {
  testWidgets('发表书评后重载首屏，在途的旧分页不再混入', (tester) async {
    final requests = <(int, Completer<BookCommentPage>)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DetailReviewsSheet(
            bookId: '1',
            title: '',
            initialComments: _page('initial', 20),
            loader: (offset) {
              final completer = Completer<BookCommentPage>();
              requests.add((offset, completer));
              return completer.future;
            },
            onWriteReview: () async => true,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('detail_reviews_load_more')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('detail_reviews_sheet_write')));
    await tester.pump();

    expect([for (final r in requests) r.$1], [20, 0]);
    requests[0].$2.complete(_page('stale', 40));
    await tester.pump();
    requests[1].$2.complete(_page('fresh', 20));
    await tester.pump();

    expect(find.byKey(const ValueKey('sheet_review_stale0')), findsNothing);
    expect(find.byKey(const ValueKey('sheet_review_fresh0')), findsOneWidget);
  });

  testWidgets('发表段评后重载首屏，在途的旧分页不再混入', (tester) async {
    final requests = <(String?, Completer<BookCommentPage>)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderIdeasSheet(
            ideas: const ChapterIdeas(
              paragraphs: [ParagraphIdeas(paraIndex: 0, count: 100)],
            ),
            preset: ReaderThemePreset.light,
            loadComments: (_, cursor) {
              final completer = Completer<BookCommentPage>();
              requests.add((cursor, completer));
              return completer.future;
            },
            publishHandler: (_) async => true,
          ),
        ),
      ),
    );
    requests[0].$2.complete(_page('first', 20));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect([for (final r in requests) r.$1], [null, '20']);

    await tester.tap(find.text('发表段评'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byType(TextField), '新段评');
    await tester.tap(find.text('发表'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(requests.last.$1, isNull);

    requests.last.$2.complete(_page('fresh', 20));
    await tester.pump();
    requests[1].$2.complete(_page('stale', 40));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('reader_idea_fresh0')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader_idea_stale0')), findsNothing);
  });
}
