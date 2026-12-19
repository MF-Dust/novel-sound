// flutter test benchmark/library_stats_test.dart -r expanded
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:hive_ce/hive.dart';

import '../test/support/library_stats_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('library daily counter and full statistics', () async {
    await openTestLibrary();
    final store = LibraryStore.instance;
    final today = DateTime(2026, 6, 30);
    final keys = List.generate(
      90,
      (i) => readingDayKey(DateTime(2026, 6, 30 - i)),
    );
    const count = 1000;
    await EncryptedHive.box<dynamic>(Hive, 'history').putAll({
      for (var i = 0; i < count; i++)
        '$i': {'kind': 'book', 'time': i, 'title': 'Book $i'},
    });
    await EncryptedHive.box<dynamic>(Hive, 'read_time').putAll({
      for (var i = 0; i < count; i++)
        '$i': {for (final day in keys) day: 60.0, '_media_kind_v1': 'book'},
    });
    void measure(String label, int expected, int Function() work) {
      final samples = <int>[];
      for (var i = 0; i < 9; i++) {
        final timer = Stopwatch()..start();
        final result = work();
        timer.stop();
        expect(result, expected);
        if (i >= 2) samples.add(timer.elapsedMicroseconds);
      }
      samples.sort();
      debugPrint('$label: ${samples[3]} us, result=$expected');
    }

    measure('daily minutes', count, () => store.readMinutesOn(today));
    measure(
      'direct statistics minutes',
      count * keys.length,
      () => ReadingStats.fromStore(store).totalMinutes.round(),
    );
    measure(
      'snapshot statistics minutes',
      count * keys.length,
      () => ReadingStats.from(
        history: store.historySnapshot(),
        readTime: store.readTimeSnapshot(),
        readTimeKinds: store.readTimeKindSnapshot(),
      ).totalMinutes.round(),
    );
  });
}
