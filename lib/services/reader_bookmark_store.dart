import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/storage_audio_dto.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';

/// A local reading location, independent of underlines and shelf membership.
@immutable
class ReaderBookmark {
  const ReaderBookmark({
    required this.bookId,
    required this.chapterId,
    required this.title,
    required this.text,
    required this.sourceOffset,
    required this.createdAt,
  });

  final String bookId;
  final String chapterId;
  final String title;
  final String text;

  /// Offset into the untransformed source chapter, not its current display.
  final int sourceOffset;
  final int createdAt;

  String get key => jsonEncode([bookId, chapterId, sourceOffset]);

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'title': title,
    'text': text,
    'sourceOffset': sourceOffset,
    'createdAt': createdAt,
  };

  static int? _nonnegativeInteger(dynamic value) {
    if (value is! num || !value.isFinite || value < 0) return null;
    final integer = value.toInt();
    return integer == value ? integer : null;
  }

  static ReaderBookmark? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final chapterId = raw['chapterId'];
    final title = raw['title'];
    final text = raw['text'];
    final sourceOffset = _nonnegativeInteger(raw['sourceOffset']);
    final createdAt = _nonnegativeInteger(raw['createdAt']);
    if (bookId is! String ||
        bookId.trim().isEmpty ||
        chapterId is! String ||
        chapterId.trim().isEmpty ||
        title is! String ||
        text is! String ||
        sourceOffset == null ||
        createdAt == null) {
      return null;
    }
    return ReaderBookmark(
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      sourceOffset: sourceOffset,
      createdAt: createdAt,
    );
  }
}

/// Device-only bookmarks. Reads join the write queue so a reload always sees
/// preceding saves/deletions. Failed operations do not poison subsequent work.
class ReaderBookmarkStore {
  ReaderBookmarkStore._();

  static final ReaderBookmarkStore instance = ReaderBookmarkStore._();
  static bool hiveReady = false;
  static const _boxName = 'reader_bookmarks_v1';
  static const int maxEntries = 2000;

  @visibleForTesting
  static Future<bool> Function({
    required String bookId,
    required String chapterId,
    required int sourceOffset,
  })
  deleteNative = rust.bookmarkDeleteNative;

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
      table: 'reader_bookmarks',
    );
    return true;
  }

  Future<List<StoreKvEntryDto>> _collectLegacyEntries() async {
    if (!hiveReady) return const <StoreKvEntryDto>[];
    final encName = EncryptedHive.encryptedBoxName(_boxName);
    if (!await _hive.boxExists(encName) && !await _hive.boxExists(_boxName)) {
      return const <StoreKvEntryDto>[];
    }
    // An unopenable legacy box throws out of [_box] and aborts the migration:
    // committing an empty batch would record the store as migrated and drop the
    // bookmarks for good.
    final box = await _box();
    final entries = <StoreKvEntryDto>[];
    for (final raw in box.values) {
      final record = ReaderBookmark.fromMap(raw);
      if (record == null) continue;
      final key =
          '${record.bookId}\x00${record.chapterId}\x00${record.sourceOffset.toString().padLeft(10, '0')}';
      final payload = utf8.encode(
        jsonEncode({
          'book_id': record.bookId,
          'chapter_id': record.chapterId,
          'title': record.title,
          'text': record.text,
          'source_offset': record.sourceOffset,
          'created_at': record.createdAt,
        }),
      );
      entries.add(
        StoreKvEntryDto(key: key, value: Uint8List.fromList(payload)),
      );
    }
    return entries;
  }

  static ReaderBookmark _fromDto(BookmarkRecordDto dto) => ReaderBookmark(
    bookId: dto.bookId,
    chapterId: dto.chapterId,
    title: dto.title,
    text: dto.text,
    sourceOffset: dto.sourceOffset,
    createdAt: dto.createdAt,
  );

  Future<void> warmUp() async {
    if (await _ensureNative()) return;
    if (!hiveReady) return;
    try {
      await _box();
    } catch (_) {
      _opening = null;
    }
  }

  Future<Box<dynamic>> _box() async {
    if (!hiveReady) throw StateError('书签存储尚未就绪');
    try {
      final box = await (_opening ??= EncryptedHive.openBox<dynamic>(
        _hive,
        _boxName,
      ));
      if (box.isOpen) return box;
      _opening = null;
      final reopened = await (_opening = EncryptedHive.openBox<dynamic>(
        _hive,
        _boxName,
      ));
      if (!reopened.isOpen) throw StateError('书签存储已关闭');
      return reopened;
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<T> _serialize<T>(Future<T> Function(Box<dynamic>) action) {
    final prev = _writes;
    final operation = (prev ?? Future<void>.value()).then(
      (_) async => action(await _box()),
    );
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

  Future<List<ReaderBookmark>> loadBook(String bookId) async {
    if (await _ensureNative()) {
      final rows = await rust.bookmarkLoadBookNative(bookId: bookId);
      return List<ReaderBookmark>.unmodifiable(rows.map(_fromDto));
    }
    return _serialize((box) async {
      final records = <ReaderBookmark>[];
      for (final raw in box.values) {
        final record = ReaderBookmark.fromMap(raw);
        if (record == null) {
          // Preserve corrupt data for recovery; do not present it as an empty box.
          throw const FormatException('书签记录无法读取');
        }
        if (record.bookId == bookId) records.add(record);
      }
      records.sort((a, b) {
        final order = b.createdAt.compareTo(a.createdAt);
        return order == 0 ? a.key.compareTo(b.key) : order;
      });
      return List.unmodifiable(records);
    });
  }

  Future<List<ReaderBookmark>> loadAll({
    bool failWhenUnavailable = true,
  }) async {
    if (await _ensureNative()) {
      final rows = await rust.bookmarkLoadAllNative();
      return List<ReaderBookmark>.unmodifiable(rows.map(_fromDto));
    }
    if (!failWhenUnavailable && !hiveReady) return const [];
    return _serialize((box) async {
      final records = <ReaderBookmark>[];
      for (final raw in box.values) {
        final record = ReaderBookmark.fromMap(raw);
        if (record == null) {
          throw const FormatException('书签记录无法读取');
        }
        records.add(record);
      }
      records.sort((a, b) {
        final order = b.createdAt.compareTo(a.createdAt);
        return order == 0 ? a.key.compareTo(b.key) : order;
      });
      return List.unmodifiable(records);
    });
  }

  Future<void> add(ReaderBookmark record) async {
    if (ReaderBookmark.fromMap(record.toMap()) == null) {
      throw const FormatException('书签位置无效');
    }
    if (await _ensureNative()) {
      await rust.bookmarkSaveNative(
        record: BookmarkRecordDto(
          bookId: record.bookId,
          chapterId: record.chapterId,
          title: record.title,
          text: record.text,
          sourceOffset: record.sourceOffset,
          createdAt: record.createdAt,
        ),
      );
      changes.value++;
      return;
    }
    return _serialize((box) async {
      if (!box.containsKey(record.key) && box.length >= maxEntries) {
        throw StateError('书签已达 $maxEntries 条上限，请先删除不需要的书签');
      }
      await box.put(record.key, record.toMap());
      changes.value++;
    });
  }

  Future<void> remove(String key) async {
    if (await _ensureNative()) {
      final decoded = jsonDecode(key);
      if (decoded is List && decoded.length == 3) {
        final deleted = await deleteNative(
          bookId: decoded[0] as String,
          chapterId: decoded[1] as String,
          sourceOffset: decoded[2] as int,
        );
        if (deleted) changes.value++;
      }
      return;
    }
    return _serialize((box) async {
      if (!box.containsKey(key)) return;
      await box.delete(key);
      changes.value++;
    });
  }
}
