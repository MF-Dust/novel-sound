import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/storage_audio_dto.dart';
import 'encrypted_hive.dart';
import 'reader_preferences.dart' show ReaderHighlightStyle;
import 'rust_storage_bridge.dart';

/// One locally saved 划线: a paragraph the reader marked, kept on the device.
@immutable
class ReaderUnderline {
  final String bookId;
  final String chapterId;

  /// Upstream paragraph id, when the source carried one.
  final int? paraIndex;

  /// Ordinal of the paragraph inside the chapter, used when [paraIndex] is
  /// absent (`idx`-less content, e.g. a plain-text cache).
  final int blockIndex;

  final String text;
  final int createdAt;
  final ReaderHighlightStyle style;

  const ReaderUnderline({
    required this.bookId,
    required this.chapterId,
    required this.blockIndex,
    required this.text,
    this.paraIndex,
    this.createdAt = 0,
    this.style = ReaderHighlightStyle.underline,
  });

  /// See [paragraphUnderlineId].
  int get id =>
      paragraphUnderlineId(paraIndex: paraIndex, blockIndex: blockIndex);

  String get key => ReaderUnderlineStore.keyFor(
    bookId: bookId,
    chapterId: chapterId,
    paraIndex: paraIndex,
    blockIndex: blockIndex,
  );

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'chapterId': chapterId,
    if (paraIndex != null) 'paraIndex': paraIndex,
    'blockIndex': blockIndex,
    'text': text,
    'createdAt': createdAt,
    'style': style.name,
  };

  static ReaderUnderline? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final chapterId = raw['chapterId'];
    final text = raw['text'];
    final blockIndex = raw['blockIndex'];
    if (bookId is! String ||
        bookId.isEmpty ||
        chapterId is! String ||
        chapterId.isEmpty ||
        text is! String ||
        text.trim().isEmpty ||
        blockIndex is! num) {
      return null;
    }
    final paraIndex = raw['paraIndex'];
    final createdAt = raw['createdAt'];
    return ReaderUnderline(
      bookId: bookId,
      chapterId: chapterId,
      blockIndex: blockIndex.toInt(),
      text: text,
      paraIndex: paraIndex is num ? paraIndex.toInt() : null,
      style: ReaderHighlightStyle.parse(raw['style']),
      createdAt: createdAt is num && createdAt.isFinite ? createdAt.toInt() : 0,
    );
  }
}

/// Identity of one paragraph inside a chapter, for 划线 and the paragraph menu.
///
/// The upstream `idx` wins whenever the markup carries one. Plenty of chapters
/// do not: `/api/content` answers with plain text, and that path stores no ids
/// at all. Those paragraphs are still editable, so they fall back to their
/// display ordinal, negated to keep the two namespaces from colliding.
int paragraphUnderlineId({int? paraIndex, required int blockIndex}) =>
    paraIndex ?? -(blockIndex + 1);

/// One locally saved 划线 over a character range inside one chapter — the
/// selection-model counterpart of [ReaderUnderline], which marks whole
/// paragraphs. Both shapes share the same Hive box; [ReaderUnderline.fromMap]
/// rejects range maps (no `blockIndex`) and vice versa, so the two never
/// collide while scanning.
@immutable
class ReaderRangeUnderline {
  final String bookId;
  final String chapterId;

  /// Offsets into the original chapter text (the untransformed v2 layout).
  /// The reader maps display selections back before saving, so changing
  /// replacement rules does not move stored marks onto unrelated text.
  final int start;
  final int end;
  final String text;
  final int createdAt;
  final ReaderHighlightStyle style;

  /// Display-only marks (AI edits) can use a dotted stroke. User underlines
  /// always stay solid and are persisted without this flag.
  final bool dashed;

  /// True for a zero-width AI deletion marker. [start] and [end] are the same
  /// display offset; the painter draws a caret there instead of a glyph range.
  final bool deletion;

  /// Optional in-memory payload for display-only AI marks.
  final Object? payload;

  const ReaderRangeUnderline({
    required this.bookId,
    required this.chapterId,
    required this.start,
    required this.end,
    required this.text,
    this.createdAt = 0,
    this.style = ReaderHighlightStyle.underline,
    this.dashed = false,
    this.deletion = false,
    this.payload,
  });

  bool get isEmpty => end <= start;

  /// True when this record marks exactly [start]..[end] — the 删除划线 state.
  bool coversExactly(int start, int end) =>
      this.start == start && this.end == end;

  /// True when the selection sits entirely inside this mark, so removing it
  /// cannot cut through an unrelated underline.
  bool contains(int start, int end) => this.start <= start && end <= this.end;

  String get key => ReaderUnderlineStore.rangeKeyFor(
    bookId: bookId,
    chapterId: chapterId,
    start: start,
    end: end,
  );

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'start': start,
    'end': end,
    'text': text,
    'createdAt': createdAt,
    'style': style.name,
  };

  static ReaderRangeUnderline? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final chapterId = raw['chapterId'];
    final text = raw['text'];
    final start = raw['start'];
    final end = raw['end'];
    if (bookId is! String ||
        bookId.isEmpty ||
        chapterId is! String ||
        chapterId.isEmpty ||
        text is! String ||
        text.trim().isEmpty ||
        start is! num ||
        end is! num ||
        end <= start) {
      return null;
    }
    final createdAt = raw['createdAt'];
    return ReaderRangeUnderline(
      bookId: bookId,
      chapterId: chapterId,
      start: start.toInt(),
      end: end.toInt(),
      text: text,
      style: ReaderHighlightStyle.parse(raw['style']),
      createdAt: createdAt is num && createdAt.isFinite ? createdAt.toInt() : 0,
    );
  }
}

/// Local 划线 storage.
/// The official client keeps these server-side per account; the backend has no such
/// endpoint, so this stays on the device. Identity is (book, chapter,
/// paragraph), and a paragraph's id wins over its ordinal because titles and
/// pictures can shift the ordinal between parses.
class ReaderUnderlineStore {
  ReaderUnderlineStore._();

  static final ReaderUnderlineStore instance = ReaderUnderlineStore._();
  static const _boxName = 'reader_underlines_v1';
  static const int maxEntries = 2000;

  /// Set once Hive has a directory (app bootstrap). Widget tests that never
  /// call Hive.initFlutter() leave this false, so nothing touches a box that
  /// cannot be opened yet.
  static bool hiveReady = false;

  final HiveInterface _hive = Hive;
  final ValueNotifier<int> changes = ValueNotifier(0);

  Future<Box<dynamic>>? _opening;
  Future<void>? _writes;

  bool get isReady =>
      RustStorageBridge.isReady || EncryptedHive.isBoxOpen(_hive, _boxName);

  Future<bool> _ensureNative() async {
    if (!identical(_hive, Hive)) return false;
    final ok = await RustStorageBridge.ensureInitialized();
    if (!ok) return false;
    await RustStorageBridge.ensureStoreMigrated(
      _boxName,
      _collectLegacyEntries,
      table: 'reader_underlines',
    );
    return true;
  }

  Future<List<StoreKvEntryDto>> _collectLegacyEntries() async {
    if (!hiveReady) return const <StoreKvEntryDto>[];
    final encName = EncryptedHive.encryptedBoxName(_boxName);
    if (!await _hive.boxExists(encName) && !await _hive.boxExists(_boxName)) {
      return const <StoreKvEntryDto>[];
    }
    final box = await _box();
    if (box == null) {
      // The legacy box is on disk but unreadable right now (no usable key, or
      // an I/O failure). Returning an empty batch would record the store as
      // migrated and lose these 划线 for good, so abort instead: nothing is
      // committed and the next call retries the migration.
      throw StateError('划线旧存储存在但无法打开，迁移未完成，稍后重试');
    }
    final entries = <StoreKvEntryDto>[];
    for (final raw in box.values) {
      final p = ReaderUnderline.fromMap(raw);
      if (p != null) {
        final key = '${p.bookId}\x00${p.chapterId}\x00p\x00${p.id}';
        final payload = utf8.encode(
          jsonEncode({
            'book_id': p.bookId,
            'chapter_id': p.chapterId,
            'kind': 'p',
            'para_index': p.paraIndex,
            'block_index': p.blockIndex,
            'start': 0,
            'end': 0,
            'text': p.text,
            'created_at': p.createdAt,
            'style': p.style.name,
          }),
        );
        entries.add(
          StoreKvEntryDto(key: key, value: Uint8List.fromList(payload)),
        );
        continue;
      }
      final r = ReaderRangeUnderline.fromMap(raw);
      if (r != null) {
        final key =
            '${r.bookId}\x00${r.chapterId}\x00r\x00${r.start.toString().padLeft(10, '0')}\x00${r.end.toString().padLeft(10, '0')}';
        final payload = utf8.encode(
          jsonEncode({
            'book_id': r.bookId,
            'chapter_id': r.chapterId,
            'kind': 'r',
            'para_index': null,
            'block_index': 0,
            'start': r.start,
            'end': r.end,
            'text': r.text,
            'created_at': r.createdAt,
            'style': r.style.name,
          }),
        );
        entries.add(
          StoreKvEntryDto(key: key, value: Uint8List.fromList(payload)),
        );
      }
    }
    return entries;
  }

  static ReaderUnderline _toParagraph(UnderlineRecordDto dto) =>
      ReaderUnderline(
        bookId: dto.bookId,
        chapterId: dto.chapterId,
        paraIndex: dto.paraIndex,
        blockIndex: dto.blockIndex,
        text: dto.text,
        createdAt: dto.createdAt,
        style: ReaderHighlightStyle.parse(dto.style),
      );

  static ReaderRangeUnderline _toRange(UnderlineRecordDto dto) =>
      ReaderRangeUnderline(
        bookId: dto.bookId,
        chapterId: dto.chapterId,
        start: dto.start,
        end: dto.end,
        text: dto.text,
        createdAt: dto.createdAt,
        style: ReaderHighlightStyle.parse(dto.style),
      );

  static String? _rustKeyFromDartKey(String dartKey) {
    try {
      final decoded = jsonDecode(dartKey);
      if (decoded is! List) return null;
      if (decoded.length == 5 && decoded[0] == 'r') {
        final bookId = decoded[1] as String;
        final chapterId = decoded[2] as String;
        final start = decoded[3] as int;
        final end = decoded[4] as int;
        return '$bookId\x00$chapterId\x00r\x00${start.toString().padLeft(10, '0')}\x00${end.toString().padLeft(10, '0')}';
      }
      if (decoded.length == 4) {
        final bookId = decoded[0] as String;
        final chapterId = decoded[1] as String;
        final paraOrNeg1 = decoded[2] as int;
        final blockOrNeg1 = decoded[3] as int;
        final id = paraOrNeg1 != -1 ? paraOrNeg1 : -(blockOrNeg1 + 1);
        return '$bookId\x00$chapterId\x00p\x00$id';
      }
    } catch (_) {}
    return null;
  }

  Future<void> warmUp() async {
    if (await _ensureNative()) return;
    if (!hiveReady) return;
    try {
      await _box();
    } catch (_) {
      _opening = null;
    }
  }

  static String keyFor({
    required String bookId,
    required String chapterId,
    int? paraIndex,
    required int blockIndex,
  }) => jsonEncode([
    bookId,
    chapterId,
    paraIndex ?? -1,
    paraIndex != null ? -1 : blockIndex,
  ]);

  /// Key space of [ReaderRangeUnderline]: the `r` tag keeps range keys apart
  /// from the 4-tuple paragraph keys above.
  static String rangeKeyFor({
    required String bookId,
    required String chapterId,
    required int start,
    required int end,
  }) => jsonEncode(['r', bookId, chapterId, start, end]);

  static int _createdAtOf(dynamic raw) =>
      ReaderUnderline.fromMap(raw)?.createdAt ??
      ReaderRangeUnderline.fromMap(raw)?.createdAt ??
      0;

  /// Opens the box, or null when storage is unavailable.
  ///
  /// Hive throws when it has no directory yet (a bare widget test, or a device
  /// where the data directory could not be created). A rejected open is not
  /// cached, so a later call can succeed once storage exists.
  Future<Box<dynamic>?> _box() async {
    if (!hiveReady) return null;
    try {
      // Hive throws synchronously when it has no directory yet, so the call
      // itself has to sit inside the guard, not only its await.
      final pending = _opening ??= EncryptedHive.openBox<dynamic>(
        _hive,
        _boxName,
      );
      final box = await pending;
      if (box.isOpen) return box;
      _opening = null;
    } catch (_) {
      _opening = null;
      return null;
    }
    return _box();
  }

  Future<T> _serialize<T>(
    Future<T> Function(Box<dynamic>) action, {
    required T onUnavailable,
    bool failWhenUnavailable = false,
  }) {
    final prev = _writes;
    final operation = (prev ?? Future<void>.value()).then((_) async {
      final box = await _box();
      if (box == null) {
        if (failWhenUnavailable) {
          throw StateError('划线存储不可用');
        }
        return onUnavailable;
      }
      return action(box);
    });
    late final Future<void> tail;
    tail = operation.then<void>(
      (_) {
        if (identical(_writes, tail)) _writes = null;
      },
      onError: (Object _) {
        if (identical(_writes, tail)) _writes = null;
      },
    );
    _writes = tail;
    return operation;
  }

  /// Every saved underline of one chapter, keyed by [ReaderUnderline.key].
  Future<Map<String, ReaderUnderline>> load(
    String bookId,
    String chapterId,
  ) async {
    if (await _ensureNative()) {
      final rows = await rust.underlineLoadChapterNative(
        bookId: bookId,
        chapterId: chapterId,
      );
      final out = <String, ReaderUnderline>{};
      for (final row in rows) {
        if (row.isRange) continue;
        final entry = _toParagraph(row);
        out[entry.key] = entry;
      }
      return out;
    }
    return _serialize((box) async {
      final out = <String, ReaderUnderline>{};
      for (final raw in box.values) {
        final entry = ReaderUnderline.fromMap(raw);
        if (entry == null) continue;
        if (entry.bookId != bookId || entry.chapterId != chapterId) continue;
        out[entry.key] = entry;
      }
      return out;
    }, onUnavailable: const {});
  }

  /// Book-wide reads for the notes panel. Unlike the chapter paint path,
  /// unavailable storage is an error, so it is never presented as no notes.
  Future<List<ReaderUnderline>> loadBook(String bookId) async {
    if (await _ensureNative()) {
      final rows = await rust.underlineLoadBookNative(bookId: bookId);
      return [
        for (final row in rows)
          if (!row.isRange) _toParagraph(row),
      ];
    }
    return _serialize(
      (box) async {
        final out = <ReaderUnderline>[];
        for (final raw in box.values) {
          final entry = ReaderUnderline.fromMap(raw);
          final range = ReaderRangeUnderline.fromMap(raw);
          if (entry == null && range == null) {
            throw const FormatException('划线记录无法读取');
          }
          if (entry?.bookId == bookId) out.add(entry!);
        }
        return out;
      },
      onUnavailable: const [],
      failWhenUnavailable: true,
    );
  }

  Future<List<ReaderRangeUnderline>> loadBookRanges(String bookId) async {
    if (await _ensureNative()) {
      final rows = await rust.underlineLoadBookNative(bookId: bookId);
      return [
        for (final row in rows)
          if (row.isRange) _toRange(row),
      ];
    }
    return _serialize(
      (box) async {
        final out = <ReaderRangeUnderline>[];
        for (final raw in box.values) {
          final entry = ReaderRangeUnderline.fromMap(raw);
          if (entry == null && ReaderUnderline.fromMap(raw) == null) {
            throw const FormatException('划线记录无法读取');
          }
          if (entry?.bookId == bookId) out.add(entry!);
        }
        return out;
      },
      onUnavailable: const [],
      failWhenUnavailable: true,
    );
  }

  Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> ranges})
  >
  loadAll({bool failWhenUnavailable = true}) async {
    if (await _ensureNative()) {
      final rows = await rust.underlineLoadAllNative();
      final paragraphs = <ReaderUnderline>[];
      final ranges = <ReaderRangeUnderline>[];
      for (final row in rows) {
        if (row.isRange) {
          ranges.add(_toRange(row));
        } else {
          paragraphs.add(_toParagraph(row));
        }
      }
      return (
        paragraphs: List<ReaderUnderline>.unmodifiable(paragraphs),
        ranges: List<ReaderRangeUnderline>.unmodifiable(ranges),
      );
    }
    return _serialize(
      (box) async {
        final paragraphs = <ReaderUnderline>[];
        final ranges = <ReaderRangeUnderline>[];
        for (final raw in box.values) {
          final paragraph = ReaderUnderline.fromMap(raw);
          if (paragraph != null) {
            paragraphs.add(paragraph);
            continue;
          }
          final range = ReaderRangeUnderline.fromMap(raw);
          if (range != null) {
            ranges.add(range);
            continue;
          }
          throw const FormatException('划线记录无法读取');
        }
        paragraphs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        ranges.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return (
          paragraphs: List<ReaderUnderline>.unmodifiable(paragraphs),
          ranges: List<ReaderRangeUnderline>.unmodifiable(ranges),
        );
      },
      onUnavailable: (
        paragraphs: const <ReaderUnderline>[],
        ranges: const <ReaderRangeUnderline>[],
      ),
      failWhenUnavailable: failWhenUnavailable,
    );
  }

  Future<void> add(ReaderUnderline underline) async {
    if (await _ensureNative()) {
      await rust.underlineSaveNative(
        record: UnderlineRecordDto(
          bookId: underline.bookId,
          chapterId: underline.chapterId,
          isRange: false,
          paraIndex: underline.paraIndex,
          blockIndex: underline.blockIndex,
          start: 0,
          end: 0,
          text: underline.text,
          createdAt: underline.createdAt,
          style: underline.style.name,
        ),
      );
      changes.value++;
      return;
    }
    return _serialize(
      (box) async {
        await box.put(underline.key, underline.toMap());
        await _evictBeyondMax(box);
        changes.value++;
      },
      onUnavailable: null,
      failWhenUnavailable: true,
    );
  }

  Future<void> addRange(ReaderRangeUnderline underline) async {
    if (await _ensureNative()) {
      await rust.underlineSaveNative(
        record: UnderlineRecordDto(
          bookId: underline.bookId,
          chapterId: underline.chapterId,
          isRange: true,
          paraIndex: null,
          blockIndex: 0,
          start: underline.start,
          end: underline.end,
          text: underline.text,
          createdAt: underline.createdAt,
          style: underline.style.name,
        ),
      );
      changes.value++;
      return;
    }
    return _serialize(
      (box) async {
        await box.put(underline.key, underline.toMap());
        await _evictBeyondMax(box);
        changes.value++;
      },
      onUnavailable: null,
      failWhenUnavailable: true,
    );
  }

  /// A failed eviction must surface through the surrounding [_serialize]
  /// chain — a fire-and-forget [Box.deleteAll] escaped it as an unhandled
  /// async error, and the store would keep treating the cap as recovered.
  Future<void> _evictBeyondMax(Box<dynamic> box) async {
    if (box.length <= maxEntries) return;
    final oldest = box.keys.toList()
      ..sort(
        (a, b) => _createdAtOf(box.get(a)).compareTo(_createdAtOf(box.get(b))),
      );
    await box.deleteAll(oldest.take(box.length - maxEntries));
  }

  /// Every saved range underline of one chapter, ordered by [start].
  Future<List<ReaderRangeUnderline>> loadRanges(
    String bookId,
    String chapterId,
  ) async {
    if (await _ensureNative()) {
      final rows = await rust.underlineLoadChapterNative(
        bookId: bookId,
        chapterId: chapterId,
      );
      return [
        for (final row in rows)
          if (row.isRange) _toRange(row),
      ];
    }
    return _serialize((box) async {
      final out = <ReaderRangeUnderline>[];
      for (final raw in box.values) {
        final entry = ReaderRangeUnderline.fromMap(raw);
        if (entry == null) continue;
        if (entry.bookId != bookId || entry.chapterId != chapterId) continue;
        out.add(entry);
      }
      out.sort((a, b) => a.start.compareTo(b.start));
      return out;
    }, onUnavailable: const []);
  }

  Future<void> remove(String key) async {
    if (await _ensureNative()) {
      final storageKey = _rustKeyFromDartKey(key);
      if (storageKey != null) {
        await rust.underlineDeleteNative(storageKey: storageKey);
      }
      changes.value++;
      return;
    }
    return _serialize(
      (box) async {
        await box.delete(key);
        changes.value++;
      },
      onUnavailable: null,
      failWhenUnavailable: true,
    );
  }

  Future<void> clearBook(String bookId) async {
    if (await _ensureNative()) {
      await rust.underlineClearBookNative(bookId: bookId);
      changes.value++;
      return;
    }
    return _serialize((box) async {
      final doomed = <dynamic>[];
      for (final key in box.keys) {
        final raw = box.get(key);
        final book =
            ReaderUnderline.fromMap(raw)?.bookId ??
            ReaderRangeUnderline.fromMap(raw)?.bookId;
        if (book == bookId) doomed.add(key);
      }
      if (doomed.isNotEmpty) await box.deleteAll(doomed);
      changes.value++;
    }, onUnavailable: null);
  }
}
