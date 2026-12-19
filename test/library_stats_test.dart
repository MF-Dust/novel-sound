import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/reading_stats.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:hive_ce/hive.dart';

import 'support/library_stats_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = LibraryStore.instance;
  final date = DateTime(2026, 1, 2);
  final day = readingDayKey(date);

  group('daily shelf counter', () {
    late Box<dynamic> times;
    setUp(() async {
      await openTestLibrary();
      times = EncryptedHive.box<dynamic>(Hive, 'read_time');
    });

    void check(int minutes) {
      final history = store.historySnapshot();
      final expected = ReadingStats.from(
        history: history,
        readTime: store.readTimeSnapshot(),
        readTimeKinds: store.readTimeKindSnapshot(),
      );
      final actual = ReadingStats.fromStore(store, history: history);
      expect(actual.dayMinutes, expected.dayMinutes);
      expect(actual.listeningMinutes, expected.listeningMinutes);
      expect(
        actual.rank.map((r) => r.entry),
        expected.rank.map((r) => r.entry),
      );
      expect(
        actual.rank.map((r) => r.minutes),
        expected.rank.map((r) => r.minutes),
      );
      final normalized = store.readTimeSnapshot().values.fold<double>(
        0,
        (sum, row) => sum + (row[day] ?? 0),
      );
      expect(normalized ~/ 60, minutes);
      expect(store.readMinutesOn(date), minutes);
    }

    test(
      'sums before rounding and ignores metadata and invalid counters',
      () async {
        await times.putAll({
          'book': {day: 28.5, '2026-1-1': 500, '_last_touched_v1': 100},
          'audio:1': {day: '31.5', '_media_kind_v1': '123'},
          'invalid': {day: 'NaN'},
          'negative': {day: -100},
          'missing': false,
        });
        check(1);
        expect(store.readMinutesOn(DateTime(2026, 1, 1)), 8);
        expect(store.readTimeSnapshot()['audio:1'], {day: 31.5});
        await times.delete('book');
        check(0);
      },
    );

    test(
      'legacy baseline and discarded seconds are not double counted',
      () async {
        await times.putAll({
          '1': {
            day: 240,
            '_new_media_time_v1': {day: 60},
          },
          'audio:1': {
            day: 120,
            '_legacy_media_time_v1': {
              'sourceId': '1',
              'days': {day: 180},
              'discardedDays': {day: 60},
            },
          },
        });
        check(5);
        expect(store.readTimeSnapshot()['1'], {day: 60.0});
        await times.delete('audio:1');
        await times.put('1', {
          day: 240,
          '_allocated_media_time_v1': {day: 180},
        });
        check(1);
      },
    );

    test('unmigrated history uses the Hive key, not the embedded id', () async {
      await EncryptedHive.box<dynamic>(Hive, 'history').put('7', {
        'id': 'wrong',
        'kind': 'audio',
      });
      await times.put('7', {
        day: 240,
        '_new_media_time_v1': {day: 60},
      });
      check(4);
      expect(store.readTimeSnapshot()['audio:7'], {day: 180.0});
    });

    test(
      'direct statistics distinguish zero, missing and typed time',
      () async {
        await EncryptedHive.box<dynamic>(Hive, 'history').putAll({
          for (final id in ['zero', 'missing'])
            id: {'time': date.millisecondsSinceEpoch, 'kind': 'book'},
        });
        await times.putAll({
          'zero': {day: 0},
          'missing': {'_media_kind_v1': 'book', '_last_touched_v1': 500},
          'audio:1': {day: 120},
          '2': {day: '180', '_media_kind_v1': ' audio '},
          '3': {day: 60, '_media_kind_v1': 'manga'},
        });
        check(6);
        final stats = ReadingStats.fromStore(store);
        expect(stats.minutesOn(date), 16);
        expect(stats.listeningMinutes, 5);
        expect(stats.rank.map((r) => r.minutes), [10, 3, 2]);
      },
    );

    test(
      'increments reuse copied counters without mutating old Hive values',
      () async {
        await times.put('a', {
          day: '90',
          '_new_media_time_v1': {day: '30'},
        });
        final before = times.get('a') as Map;
        await store.accumulateReadTime('a', 'book', 30, at: date);
        await store.accumulateReadTime('a', 'book', 60, at: date);
        expect(before[day], '90');
        expect(before['_new_media_time_v1'][day], '30');
        expect(times.get('a')['_new_media_time_v1'][day], 120.0);
        check(3);
      },
    );

    test('mixed key types preserve snapshot collision semantics', () async {
      await times.put('a', {1: 60, '1': 90, day: 60});
      check(1);
      expect(ReadingStats.fromStore(store).totalMinutes, 2.5);
    });

    test('old days outside the retention window stay hidden', () async {
      await times.put('1', {
        for (var i = 0; i <= LibraryStore.readTimeRetentionDays; i++)
          readingDayKey(DateTime(2026, 1, 2 + i)): 60,
      });
      check(0);
      expect(store.readMinutesOn(DateTime(2026, 1, 3)), 1);
    });
  });

  test(
    'heatmap, listening totals and ranking preserve distinct inclusion rules',
    () {
      final stats = ReadingStats.from(
        history: [
          {'id': 'a', 'title': 'first'},
          {'id': 'a', 'title': 'second'},
          {'id': 'old', 'time': date.millisecondsSinceEpoch},
          {'id': 'old', 'time': date.millisecondsSinceEpoch},
          {'id': 'm', 'kind': 'manga', 'time': date.millisecondsSinceEpoch},
        ],
        readTime: {
          'a': {day: 120},
          'audio:123': {day: 180},
          'legacy': {day: 240},
          'manga:m': {day: 60},
        },
        readTimeKinds: {'legacy': 'audio', 'manga:m': 'manga'},
      );
      expect(stats.minutesOn(date), 30);
      expect(stats.totalMinutes, 30);
      expect(stats.listeningMinutes, 7);
      expect(stats.rank.map((r) => r.minutes), [20, 4, 3, 2]);
      expect(stats.rank.last.title, 'first');
    },
  );
}
