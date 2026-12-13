import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:fqapp/widgets/wenku/book_collection_layout.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'support/library_stats_fixture.dart';

Future<void> _mountShelf(WidgetTester tester) async {
  await tester.runAsync(() async {
    final shelf = await openTestShelf();
    await shelf.putAll({
      ShelfStore.keyFor('book', '1'): {
        'id': '1',
        'title': 'B',
        'kind': 'book',
        'addedAt': 3,
      },
      ShelfStore.keyFor('book', '1', source: 'shuqi'): {
        'id': '1',
        'title': 'C',
        'kind': 'book',
        'source': 'shuqi',
        'addedAt': 2,
      },
      ShelfStore.keyFor('audio', '1'): {
        'id': '1',
        'title': 'A',
        'kind': 'audio',
        'addedAt': 1,
      },
    });
    await Hive.openBox<dynamic>(
      EncryptedHive.encryptedBoxName(ShelfGroupStore.boxName),
    );
    await ShelfGroupStore.instance.init();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: LibraryPage(
        connectivity: () async => (online: false, metered: false),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('selection only replaces changed rows and respects hidden keys', (
    tester,
  ) async {
    await _mountShelf(tester);
    final first = find.byKey(const ValueKey('shelf-book-book:1'));
    final other = find.byKey(const ValueKey('shelf-book-shuqi/book:1'));
    final selectAll = find.byKey(const Key('shelf-select-all'));
    final remove = find.byKey(const Key('shelf-remove-action'));
    await tester.longPress(first);
    await tester.pumpAndSettle();
    final original = tester.widget<ShelfNovelRow>(first);
    expect(original.selected, isTrue);
    expect(tester.widget<ShelfNovelRow>(other).selected, isFalse);
    await tester.tap(other);
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfNovelRow>(first), same(original));
    expect(tester.widget<ShelfNovelRow>(other).selected, isTrue);
    expect(find.text('已选择 2 本'), findsOneWidget);

    await tester.tap(find.byKey(const Key('library-shelf-kind-audio')));
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(find.text('已选择 3 本'), findsOneWidget);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(find.text('已选择 2 本'), findsOneWidget);
    await tester.tap(find.byKey(const Key('library-shelf-kind-all')));
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfNovelRow>(first).selected, isTrue);
    await tester.tap(first);
    await tester.tap(other);
    await tester.pumpAndSettle();
    expect(find.text('已选择 0 本'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(remove).onPressed, isNull);

    await tester.runAsync(
      () => ShelfViewStore.instance.setMode(BookCollectionMode.grid),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(const ValueKey('shelf-grid-book-book:1'));
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfBookGridTile>(tile).selected, isTrue);
    expect(tester.widget<OutlinedButton>(remove).onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('shelf-edit-done')));
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfBookGridTile>(tile).editing, isFalse);
    expect(remove, findsNothing);
  });

  testWidgets('carousel and list keep the same selection in edit mode', (
    tester,
  ) async {
    await _mountShelf(tester);
    final row = find.byKey(const ValueKey('shelf-book-book:1'));
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => ShelfViewStore.instance.setMode(BookCollectionMode.shelfList),
    );
    await tester.pumpAndSettle();

    final cover = find
        .descendant(
          of: find.byKey(const ValueKey('archive-shelf-carousel')),
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == 'B，',
          ),
        )
        .hitTestable()
        .first;
    expect(tester.widget<Semantics>(cover).properties.selected, isTrue);
    await tester.tap(cover);
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfNovelRow>(row).selected, isFalse);
    expect(tester.widget<Semantics>(cover).properties.selected, isFalse);
    await tester.tap(find.byKey(const Key('shelf-select-all')));
    await tester.pumpAndSettle();
    expect(tester.widget<Semantics>(cover).properties.selected, isTrue);
    expect(tester.widget<ShelfNovelRow>(row).selected, isTrue);
  });

  testWidgets('shelf order follows sorting, group revisions and removals', (
    tester,
  ) async {
    await _mountShelf(tester);
    final view = ShelfViewStore.instance;
    final groups = ShelfGroupStore.instance;
    Iterable<String> titles() => tester
        .widgetList<ShelfNovelRow>(find.byType(ShelfNovelRow))
        .map((row) => row.item.title);
    expect(titles(), ['B', 'C', 'A']);
    await tester.runAsync(() => view.setSort(ShelfSort.title));
    await tester.pumpAndSettle();
    expect(titles(), ['A', 'B', 'C']);
    await tester.runAsync(
      () => view.setCategoryOf(ShelfTabScope.shelf, ShelfGroupStore.unfiled),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final id = await groups.addGroup('Favorites');
      await groups.assignKeys(['book:1'], id);
    });
    await tester.pumpAndSettle();
    expect(titles(), ['A', 'C']);
    await tester.runAsync(
      () => ShelfStore.instance.removeKeys([ShelfStore.keyFor('audio', '1')]),
    );
    await tester.pumpAndSettle();
    expect(titles(), ['C']);

    await tester.runAsync(
      () => LibraryStore.instance.historyListenable.value.putAll({
        '7': {'title': 'Z', 'time': 2},
        '8': {'title': 'X', 'time': 1},
      }),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览历史'));
    await tester.pumpAndSettle();
    // History keeps chronological order, independent of shelf sort and group.
    expect(titles(), ['Z', 'X']);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('library-tabs')),
        matching: find.text('书架'),
      ),
    );
    await tester.pumpAndSettle();
    expect(titles(), ['C']);
  });
}
