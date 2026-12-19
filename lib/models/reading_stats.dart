import '../services/media_history_store.dart';
import '../services/library_store.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/storage_audio_dto.dart' as rust_dto;
import 'value_guards.dart';

/// Pre-tracking history entries have no measured time; each one counts as a
/// flat estimate until the book records real reading time.
const double flatBookMinutes = 10;

/// One book in 读得最多, with its measured (or estimated) total minutes.
class ReadingRankItem {
  final Map<String, dynamic> entry;
  final double minutes;

  const ReadingRankItem({required this.entry, required this.minutes});

  String get title => entry['title']?.toString() ?? '未知';
}

/// Aggregates the local reading history and the measured read-time map into
/// what 我的 shows. Pure: callers pass store snapshots and a clock.
class ReadingStats {
  /// Minutes per unpadded Hive day key (`2026-1-2`).
  final Map<String, double> dayMinutes;

  /// Books sorted by total minutes, longest first.
  final List<ReadingRankItem> rank;

  /// Measured local listening time, already included in [totalMinutes].
  final double listeningMinutes;

  final double? _nativeTotalMinutes;
  final double? _nativeWeekMinutes;
  final int? _nativeStreakDays;

  const ReadingStats._(
    this.dayMinutes,
    this.rank,
    this.listeningMinutes, {
    double? totalMinutes,
    double? weekMinutes,
    int? streakDays,
  }) : _nativeTotalMinutes = totalMinutes,
       _nativeWeekMinutes = weekMinutes,
       _nativeStreakDays = streakDays;

  static const empty = ReadingStats._({}, [], 0);

  /// Aggregates reading statistics off the Dart UI thread via Rust
  /// (`fqapi-storage::stats`), falling back to local Dart aggregation only when
  /// the native core is unavailable (e.g. unit tests without RustLib).
  static Future<ReadingStats> fromStoreAsync(
    LibraryStore store, {
    List<Map<String, dynamic>>? history,
    DateTime? today,
  }) async {
    final rows = history ?? store.historySnapshot();
    if (!RustLib.instance.initialized) {
      return ReadingStats.fromStore(store, history: rows);
    }
    final now = today ?? DateTime.now();
    final readTime = store.readTimeSnapshot();
    final kinds = store.readTimeKindSnapshot();
    final rtInputs = <rust_dto.ReadTimeEntryInputDto>[
      for (final book in readTime.entries)
        for (final day in book.value.entries)
          rust_dto.ReadTimeEntryInputDto(
            dayKey: day.key,
            bookId: book.key,
            seconds: day.value,
            kind: kinds[book.key],
          ),
    ];
    final histInputs = <rust_dto.HistoryStatsInputDto>[
      for (var i = 0; i < rows.length; i++)
        rust_dto.HistoryStatsInputDto(
          id: historyStatisticsId(rows[i]),
          kind: rows[i]['kind']?.toString() ?? 'book',
          timeMs: (rows[i]['time'] as num?)?.toInt() ?? 0,
          index: i,
        ),
    ];
    final dto = await rust.computeReadingStatsNative(
      readTime: rtInputs,
      history: histInputs,
      todayYear: now.year,
      todayMonth: now.month,
      todayDay: now.day,
      tzOffsetMs: now.timeZoneOffset.inMilliseconds,
    );
    return ReadingStats._(
      {for (final d in dto.dayMinutes) d.dayKey: d.minutes},
      [
        for (final r in dto.rank)
          ReadingRankItem(
            entry: r.historyIndex != null && r.historyIndex! < rows.length
                ? rows[r.historyIndex!]
                : _historyForStatisticsId(r.id, r.kind),
            minutes: r.minutes,
          ),
      ],
      dto.listeningMinutes,
      totalMinutes: dto.totalMinutes,
      weekMinutes: dto.weekMinutes,
      streakDays: dto.streakDays,
    );
  }

  factory ReadingStats.from({
    required List<Map<String, dynamic>> history,
    required Map<String, Map<String, double>> readTime,
    Map<String, String> readTimeKinds = const {},
  }) => ReadingStats._aggregate(
    history,
    ReadTimeSummary.fromSnapshot(readTime, readTimeKinds),
  );

  factory ReadingStats.fromStore(
    LibraryStore store, {
    List<Map<String, dynamic>>? history,
  }) => ReadingStats._aggregate(
    history ?? store.historySnapshot(),
    store.readTimeSummary(),
  );

  factory ReadingStats._aggregate(
    List<Map<String, dynamic>> history,
    ReadTimeSummary summary,
  ) {
    final dayMinutes = summary.dayMinutes;
    final byBook = <String, ReadingRankItem>{};
    final historyById = <String, Map<String, dynamic>>{};
    for (final entry in history) {
      historyById.putIfAbsent(historyStatisticsId(entry), () => entry);
    }

    summary.secondsById.forEach((id, seconds) {
      final minutes = seconds / 60;
      if (minutes <= 0) return;
      final entry =
          historyById[id] ?? _historyForStatisticsId(id, summary.kinds[id]);
      if (entry['kind'] == 'manga') return;
      byBook[id] = ReadingRankItem(entry: entry, minutes: minutes);
    });

    // Older entries without measured time contribute a flat estimate.
    for (final entry in history) {
      final id = historyStatisticsId(entry);
      if (summary.secondsById.containsKey(id)) continue;
      final time = (entry['time'] as num?)?.toInt() ?? 0;
      final day = readingDayKey(DateTime.fromMillisecondsSinceEpoch(time));
      dayMinutes[day] = (dayMinutes[day] ?? 0) + flatBookMinutes;
      if (entry['kind'] == 'manga') continue;
      final existing = byBook[id];
      byBook[id] = ReadingRankItem(
        entry: existing?.entry ?? entry,
        minutes: (existing?.minutes ?? 0) + flatBookMinutes,
      );
    }
    final rank = byBook.values.toList()
      ..sort((a, b) => b.minutes.compareTo(a.minutes));
    return ReadingStats._(dayMinutes, rank, summary.listeningSeconds / 60);
  }

  bool get isEmpty => dayMinutes.isEmpty;

  double get totalMinutes =>
      _nativeTotalMinutes ?? dayMinutes.values.fold(0, (a, b) => a + b);

  double minutesOn(DateTime day) => dayMinutes[readingDayKey(day)] ?? 0;

  /// Monday through [today] of the current calendar week.
  double weekMinutes(DateTime today) {
    if (_nativeWeekMinutes != null) return _nativeWeekMinutes;
    var sum = 0.0;
    for (var back = 0; back < today.weekday; back++) {
      sum += minutesOn(DateTime(today.year, today.month, today.day - back));
    }
    return sum;
  }

  /// Consecutive days with reading, ending today. A day not yet read keeps
  /// yesterday's streak alive, so the count does not drop to 0 at midnight.
  int streakDays(DateTime today) {
    if (_nativeStreakDays != null) return _nativeStreakDays;
    var day = DateTime(today.year, today.month, today.day);
    if (minutesOn(day) <= 0) day = DateTime(day.year, day.month, day.day - 1);
    var streak = 0;
    while (minutesOn(day) > 0) {
      streak++;
      day = DateTime(day.year, day.month, day.day - 1);
    }
    return streak;
  }
}

String readingDayKey(DateTime d) => formatReadingDayKey(d);

/// Sixteen calendar weeks, with Monday in the first row of every column.
List<DateTime> readingHeatmapDates(DateTime selected) {
  final start = DateTime(
    selected.year,
    selected.month,
    selected.day - (selected.weekday - DateTime.monday) - 15 * 7,
  );
  return [
    for (var index = 0; index < 112; index++)
      DateTime(start.year, start.month, start.day + index),
  ];
}

String formatReadingDuration(double minutes) {
  final totalMin = minutes.round();
  if (totalMin <= 0) return '0分钟';
  final days = totalMin ~/ (24 * 60);
  final hours = (totalMin % (24 * 60)) ~/ 60;
  final mins = totalMin % 60;
  return [
    if (days > 0) '$days天',
    if (hours > 0) '$hours小时',
    if (mins > 0) '$mins分钟',
  ].join();
}

/// A history-shaped entry for read time whose history row was cleared, so
/// 读得最多 can still reopen the original content and kind.
Map<String, dynamic> _historyForStatisticsId(String id, [String? storedKind]) {
  for (final kind in const {'audio': '听书'}.entries) {
    final prefix = '${kind.key}:';
    if (!id.startsWith(prefix) || id.length == prefix.length) continue;
    final contentId = id.substring(prefix.length);
    return {
      'id': id,
      'bookId': contentId,
      'contentId': contentId,
      'kind': kind.key,
      'title': '${kind.value} $contentId',
    };
  }
  final kind = storedKind?.trim();
  return {
    'id': id,
    'bookId': id,
    'title': id,
    if (kind != null && kind.isNotEmpty) 'kind': kind,
  };
}
