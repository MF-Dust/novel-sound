// flutter test benchmark/library_ui_test.dart -r expanded
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/widgets/mine/mine_top_books.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/library_stats_fixture.dart';

void main() {
  testWidgets('open the complete 500-book reading rank', (tester) async {
    final rank = List.generate(
      500,
      (i) => ReadingRankItem(
        entry: {'id': '$i', 'title': 'Book $i'},
        minutes: 500.0 - i,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMineRankSheet(context, rank, (_) {}),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    final samples = <int>[];
    for (var i = 0; i < 6; i++) {
      await tester.tap(find.text('Open'));
      final timer = Stopwatch()..start();
      await tester.pumpAndSettle();
      timer.stop();
      if (i > 0) samples.add(timer.elapsedMicroseconds);
      final rows = find.byType(MineRankRow, skipOffstage: false);
      if (i == 0) debugPrint('mounted ranking rows: ${rows.evaluate().length}');
      await tester.tap(find.text('Book 0'));
      await tester.pumpAndSettle();
      expect(rows, findsNothing);
    }
    samples.sort();
    debugPrint('rank open median: ${samples[2]} us');
  });

  testWidgets('toggle one selection on a 5000-item shelf', (tester) async {
    const count = 5000;
    await tester.runAsync(() async {
      final shelf = await openTestShelf();
      await shelf.putAll({
        for (var i = 0; i < count; i++)
          ShelfStore.keyFor('audio', '$i'): {
            'id': '$i',
            'kind': 'audio',
            'title': 'Book $i',
            'addedAt': i,
          },
      });
      // Reading order differs from insertion order.
      await EncryptedHive.box<dynamic>(Hive, 'history').putAll({
        for (var i = 0; i < count; i++)
          'audio:$i': {
            'contentId': '$i',
            'kind': 'audio',
            'time': (i * 7919) % count,
          },
      });
    });
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          connectivity: () async => (online: false, metered: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = find.byType(ShelfNovelRow).first;
    await tester.longPress(first);
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 本'), findsOneWidget);
    final samples = <int>[];
    for (var i = 0; i < 9; i++) {
      final timer = Stopwatch()..start();
      await tester.tap(first);
      await tester.pump();
      timer.stop();
      if (i >= 2) samples.add(timer.elapsedMicroseconds);
      expect(find.text('已选择 ${i % 2} 本'), findsOneWidget);
      await tester.pumpAndSettle();
    }
    samples.sort();
    debugPrint('shelf toggle median: ${samples[3]} us');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
