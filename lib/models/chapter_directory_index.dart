import 'media_item.dart';

/// Shared cached search & volume metadata for large chapter lists.
class ChapterDirectoryIndex {
  ChapterDirectoryIndex._(this.chapters) : _length = chapters.length;

  static final Expando<ChapterDirectoryIndex> _cache =
      Expando<ChapterDirectoryIndex>();

  /// Returns a cached index for [chapters], rebuilding if the list length changed.
  static ChapterDirectoryIndex of(List<Chapter> chapters) {
    final existing = _cache[chapters];
    if (existing != null && existing._length == chapters.length) {
      return existing;
    }
    final created = ChapterDirectoryIndex._(chapters);
    _cache[chapters] = created;
    return created;
  }

  final List<Chapter> chapters;
  final int _length;

  List<String>? _titlesLower;
  List<String>? _volumesLower;
  bool _hasVolumeMeta = false;
  late final bool grouped;
  late final Map<String, int> firstChapterInVolume;
  late final Map<String, int> volumeCounts;

  void ensureVolumeMeta() {
    if (_hasVolumeMeta) return;
    _hasVolumeMeta = true;
    final nonEmptyTrimmed = <String>{};
    final first = <String, int>{};
    final counts = <String, int>{};
    for (var i = 0; i < chapters.length; i++) {
      final volume = chapters[i].volumeName;
      first.putIfAbsent(volume, () => i);
      counts[volume] = (counts[volume] ?? 0) + 1;
      if (volume.isNotEmpty) {
        final trimmed = volume.trim();
        if (trimmed.isNotEmpty) nonEmptyTrimmed.add(trimmed);
      }
    }
    grouped = nonEmptyTrimmed.length > 1;
    firstChapterInVolume = first;
    volumeCounts = counts;
  }

  List<String> get titlesLower => _titlesLower ??= List<String>.generate(
    chapters.length,
    (i) => chapters[i].title.toLowerCase(),
    growable: false,
  );

  List<String> get volumesLower => _volumesLower ??= List<String>.generate(
    chapters.length,
    (i) => chapters[i].volumeName.toLowerCase(),
    growable: false,
  );

  /// Returns whether decimal digits of [value] (> 0) contain [needle].
  static bool containsAsciiDigits(int value, String needle) {
    if (needle.isEmpty) return true;
    if (needle.length > 9) return '$value'.contains(needle);
    final target = int.tryParse(needle);
    if (target == null) return false;
    var pow10 = 1;
    for (var i = 0; i < needle.length; i++) {
      pow10 *= 10;
    }
    final threshold = needle.codeUnitAt(0) == 0x30 ? pow10 : pow10 ~/ 10;
    var x = value;
    while (x >= threshold) {
      if (x % pow10 == target) return true;
      x ~/= 10;
    }
    return false;
  }

  static bool isAsciiDigits(String value) {
    if (value.isEmpty) return false;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (code < 0x30 || code > 0x39) return false;
    }
    return true;
  }

  /// Filters [chapters] into display order using cached lowercase fields.
  List<int> filter({
    required String query,
    bool reversed = false,
    bool caseInsensitive = true,
    bool includeVolume = false,
    bool matchExactOrdinalOnly = false,
    bool matchOrdinalSubstring = false,
  }) {
    final n = chapters.length;
    if (query.isEmpty) {
      return List<int>.generate(
        n,
        (i) => reversed ? n - 1 - i : i,
        growable: false,
      );
    }

    final normalized = caseInsensitive ? query.toLowerCase() : query;
    final exactOrdinal = matchExactOrdinalOnly
        ? int.tryParse(normalized)
        : null;
    if (exactOrdinal != null) {
      if (exactOrdinal < 1 || exactOrdinal > n) return [];
      final i = exactOrdinal - 1;
      return chapters[i].hasKnownIndex ? [i] : [];
    }
    final checkOrdinalSub = matchOrdinalSubstring && isAsciiDigits(normalized);
    final titles = caseInsensitive ? titlesLower : null;
    final volumes = includeVolume && caseInsensitive ? volumesLower : null;

    final out = <int>[];
    final start = reversed ? n - 1 : 0;
    final step = reversed ? -1 : 1;
    for (var i = start; i >= 0 && i < n; i += step) {
      final chapter = chapters[i];
      final titleMatch = titles != null
          ? titles[i].contains(normalized)
          : chapter.title.contains(normalized);
      if (titleMatch) {
        out.add(i);
        continue;
      }
      if (includeVolume) {
        final volMatch = volumes != null
            ? volumes[i].contains(normalized)
            : chapter.volumeName.contains(normalized);
        if (volMatch) {
          out.add(i);
          continue;
        }
      }
      if (checkOrdinalSub && containsAsciiDigits(i + 1, normalized)) {
        out.add(i);
      }
    }
    return out;
  }
}
