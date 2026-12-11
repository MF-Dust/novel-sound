import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/library_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('rapid shelf taps only start one resume lookup', (tester) async {
    SharedPreferences.setMockInitialValues({'shelfLayout': 'list'});
    final directory = Directory.systemTemp.createTempSync('fqapp-shelf-test-');
    Hive.init(directory.path);
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    await tester.runAsync(() async {
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ShelfStore.instance.add(
        MediaItem(
          id: '123',
          title: 'Rapid tap test book',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: 'book',
        ),
      );
    });

    final readerStore = _PendingHistory();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          readerStore: readerStore,
          directoryLoader: (_) async => [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('shelf-book-book:123'));
    expect(row, findsOneWidget);
    for (var i = 0; i < 5; i++) {
      await tester.tap(row);
      await tester.pump();
    }
    final lookups = readerStore.lookups;
    await tester.pumpWidget(const SizedBox.shrink());
    readerStore.pending.complete(null);
    await tester.pump();
    expect(lookups, 1);
  });
}

class _PendingHistory implements ReaderStore {
  final pending = Completer<Map<String, dynamic>?>();
  int lookups = 0;

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) {
    lookups++;
    return pending.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
