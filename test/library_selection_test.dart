import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/shelf_view_state.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/shelf_group_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:fqapp/widgets/wenku/book_collection_layout.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';

import 'support/library_stats_fixture.dart';

Future<void> _mountShelf(WidgetTester tester, {ThemeData? theme}) async {
  await tester.runAsync(() async {
    final shelf = await openTestShelf();
    await shelf.putAll({
      ShelfStore.keyFor('book', '1'): {
        'id': '1',
        'title': 'B',
        'kind': 'book',
        'addedAt': 3,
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
      theme: theme,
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
    final other = find.byKey(const ValueKey('shelf-book-audio:1'));
    final selectAll = find.byKey(const Key('shelf-select-all'));
    final remove = find.byKey(const Key('shelf-remove-action'));
    await tester.longPress(first);
    await tester.pumpAndSettle();
    final original = tester.widget<ShelfNovelRow>(first);
    expect(original.selected, isTrue);
    expect(tester.widget<ShelfNovelRow>(other).selected, isFalse);

    await tester.tap(find.byKey(const Key('library-shelf-kind-audio')));
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(find.text('已选择 2 本'), findsOneWidget);
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 本'), findsOneWidget);
    await tester.tap(find.byKey(const Key('library-shelf-kind-all')));
    await tester.pumpAndSettle();
    expect(tester.widget<ShelfNovelRow>(first).selected, isTrue);
    await tester.tap(first);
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
    expect(titles(), ['B', 'A']);
    await tester.runAsync(() => view.setSort(ShelfSort.title));
    await tester.pumpAndSettle();
    expect(titles(), ['A', 'B']);
    await tester.runAsync(
      () => view.setCategoryOf(ShelfTabScope.shelf, ShelfGroupStore.unfiled),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final id = await groups.addGroup('Favorites');
      await groups.assignKeys(['book:1'], id);
    });
    await tester.pumpAndSettle();
    expect(titles(), ['A']);
    await tester.runAsync(
      () => ShelfStore.instance.removeKeys([ShelfStore.keyFor('audio', '1')]),
    );
    await tester.pumpAndSettle();
    expect(titles(), isEmpty);

    await tester.runAsync(
      () => EncryptedHive.box<dynamic>(Hive, 'history').putAll({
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
    expect(titles(), isEmpty);
  });

  Future<void> removeFirstBook(WidgetTester tester, {ThemeData? theme}) async {
    await _mountShelf(tester, theme: theme);
    await tester.longPress(find.byKey(const ValueKey('shelf-book-book:1')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final changes = ShelfStore.instance.listenable;
      final written = Completer<void>();
      void onChanged() {
        if (!written.isCompleted) written.complete();
      }

      changes.addListener(onChanged);
      try {
        await tester.tap(find.byKey(const Key('shelf-remove-action')));
        await written.future.timeout(const Duration(seconds: 5));
      } finally {
        changes.removeListener(onChanged);
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('shelf-undo-button')), findsOneWidget);
  }

  testWidgets('移出书架提示 4 秒自动收起且可手动关闭不撤销（#934）', (tester) async {
    await removeFirstBook(tester);
    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.duration, const Duration(seconds: 4));
    expect(snack.persist, isFalse);
    expect(snack.showCloseIcon, isTrue);

    await tester.tap(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(ShelfStore.instance.records().map((r) => r.item.id), ['1']);
  });

  testWidgets('开启无障碍导航时移出提示延长至 10 秒并自动消失（#934）', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final dark = AppTheme.createTheme(Brightness.dark);
    await removeFirstBook(tester, theme: dark);
    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.duration, const Duration(seconds: 10));
    expect(snack.persist, isFalse);
    expect(dark.snackBarTheme.closeIconColor, Colors.white);

    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const Key('shelf-undo-button')), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  });
}
