import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/my_notes_page.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/mine/mine_recent_reading.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';
import 'package:material_ui/material_ui.dart';

class _Bookmarks extends Fake implements ReaderBookmarkStore {
  @override
  final changes = ValueNotifier<int>(0);

  @override
  Future<List<ReaderBookmark>> loadAll({
    bool failWhenUnavailable = true,
  }) async => List.generate(
    500,
    (i) => ReaderBookmark(
      bookId: 'b',
      chapterId: '$i',
      title: 'Chapter $i',
      text: 'Note $i',
      sourceOffset: 0,
      createdAt: 500 - i,
    ),
  );
}

class _Underlines extends Fake implements ReaderUnderlineStore {
  @override
  final changes = ValueNotifier<int>(0);

  @override
  Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> ranges})
  >
  loadAll({bool failWhenUnavailable = true}) async =>
      (paragraphs: <ReaderUnderline>[], ranges: <ReaderRangeUnderline>[]);
}

void main() {
  testWidgets(
    'recent history builds nearby covers and opens a distant entry once',
    (tester) async {
      final entries = List.generate(
        100,
        (i) => <String, dynamic>{
          'id': '$i',
          'title': 'Book $i',
          'kind': 'book',
        },
      );
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MineRecentReading(
              history: entries,
              onOpen: (entry) => opened.add(entry['id'] as String),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('mine-recent-show-all')));
      await tester.pumpAndSettle();
      final list = find.byType(AppleBooksGroupedList);
      final covers = find.descendant(
        of: list,
        matching: find.byType(ShelfCoverImage, skipOffstage: false),
        skipOffstage: false,
      );
      expect(covers.evaluate().length, inInclusiveRange(1, 20));
      expect(find.text('Book 99'), findsNothing);
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)),
      );
      for (var i = 0; i < 3; i++) {
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
      }
      expect(covers.evaluate().length, inInclusiveRange(1, 20));
      await tester.tap(find.text('Book 99').last);
      await tester.pumpAndSettle();
      expect(opened, ['99']);
      expect(list, findsNothing);
    },
  );

  testWidgets(
    'notes search and filters replace the lazy rows without losing the header',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MyNotesPage(
            bookmarkStore: _Bookmarks(),
            underlineStore: _Underlines(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('my-notes-search'));
      expect(find.text('Note 0'), findsOneWidget);
      expect(find.text('Note 499', skipOffstage: false), findsNothing);
      await tester.enterText(search, 'Note 499');
      await tester.pumpAndSettle();
      expect(find.text('Note 0'), findsNothing);
      expect(find.text('Note 499'), findsWidgets);
      await tester.tap(
        find.byKey(const ValueKey('my-notes-filter-underlines')),
      );
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的记录'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('my-notes-filter-all')));
      await tester.enterText(search, '');
      await tester.pumpAndSettle();
      expect(find.text('Note 0'), findsOneWidget);
    },
  );
}
