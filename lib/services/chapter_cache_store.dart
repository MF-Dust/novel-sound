import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../models/media_item.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/storage_audio_dto.dart' show ChapterCacheBatchEntryDto;
import 'app_log.dart';
import 'chapter_cache_bytes.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';
import 'secure_key_provider.dart';

abstract interface class ChapterCache {
  Future<String?> read({required String bookId, required String chapterId});

  /// Writes one chapter of [bookId].
  ///
  /// [pinned] marks a chapter the user asked to download: pinned chapters are
  /// never evicted and do not consume the automatic cache's budget, which is
  /// what lets a whole-book download run past [chapterCapacity] intact.
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  });
  Future<void> saveBook(CachedBook book);
  Future<Set<String>> cachedChapterIds(String bookId);

  /// [bookId] 的缓存目录，只在它确实还有缓存章节时返回；目录本身被清掉时用
  /// 缓存章节重建。null 表示这本书没有可离线阅读的正文。
  ///
  /// 书架点书与详情页兜底只关心一本书，用它比 [books] 便宜。
  Future<CachedBook?> cachedBook(String bookId);

  /// [bookId] 保存过的目录，不要求正文还在。未保存时返回 null。
  Future<CachedBook?> savedCatalogue(String bookId);

  /// Chapters the automatic cache keeps before evicting the least recently read
  /// ones. Chapters written with `pinned: true` are outside this budget.
  int get chapterCapacity;
}

/// Order reader and download writes with clears, including native I/O in flight.
class ChapterCacheWrites {
  Future<void> _tail = Future.value();
  int _serial = 0;
  int _all = 0;
  final _books = <String, int>{};
  int epoch(String bookId) => _books[bookId] ?? _all;

  void schedule(String bookId, int token, Future<void> Function() save) {
    // Yield to text preparation before copying and encoding a long catalog.
    _tail = _tail
        .then(
          (_) => Future<void>(() async {
            if (token == epoch(bookId)) await save();
          }),
        )
        .catchError((Object error) {
          debugPrint('自动缓存章节失败：$error');
        });
  }

  Future<void> clear(String? bookId, Future<void> Function() remove) {
    if (bookId == null) {
      _all = ++_serial;
      _books.clear();
    } else {
      _books[bookId] = ++_serial;
    }
    return commit(remove);
  }

  Future<void> commit(Future<void> Function() write) {
    final result = _tail.then((_) => write());
    _tail = result.catchError((Object _) {});
    return result;
  }
}

class CachedBook {
  final String id;
  final String title;
  final String cover;
  final List<Chapter> chapters;

  CachedBook({
    required this.id,
    required this.title,
    this.cover = '',
    required List<Chapter> chapters,
  }) : chapters = List.unmodifiable(chapters);

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'cover': cover,
    'chapters': [
      for (final chapter in chapters)
        {
          'itemId': chapter.itemId,
          'title': chapter.title,
          'volumeName': chapter.volumeName,
          // Older catalogues restore an empty version; opening paragraph
          // comments resolves it from the online directory on demand.
          'version': chapter.version,
        },
    ],
  };

  static CachedBook? fromMap(dynamic raw) {
    if (raw is! Map || raw['id'] is! String || raw['chapters'] is! List) {
      return null;
    }
    final chapters = <Chapter>[];
    for (final value in raw['chapters'] as List) {
      if (value is! Map || value['itemId'] is! String) continue;
      final id = value['itemId'] as String;
      if (id.isEmpty) continue;
      chapters.add(
        Chapter(
          itemId: id,
          title: value['title']?.toString() ?? '',
          volumeName: value['volumeName']?.toString() ?? '',
          version: value['version']?.toString() ?? '',
        ),
      );
    }
    if (chapters.isEmpty) return null;
    return CachedBook(
      id: raw['id'] as String,
      title: raw['title']?.toString() ?? '未知书籍',
      cover: raw['cover']?.toString() ?? '',
      chapters: chapters,
    );
  }
}

@immutable
class ChapterCacheStats {
  final int chapterCount;
  final int byteCount;

  /// Books with cached text, not catalogue-only entries.
  final int bookCount;

  const ChapterCacheStats({
    required this.chapterCount,
    required this.byteCount,
    int? bookCount,
  }) : bookCount = bookCount ?? (chapterCount > 0 ? 1 : 0);
}

class CachedBookSummary {
  final CachedBook book;
  final ChapterCacheStats stats;

  const CachedBookSummary(this.book, this.stats);
}

/// Stores encrypted chapter bodies lazily and indexes only small metadata.
class ChapterCacheStore implements ChapterCache {
  ChapterCacheStore({
    HiveInterface? hive,
    this._keys,
    this.maxEntries = 500,
    this.maxBytes = 80 * 1024 * 1024,
    this.catalogTtl = const Duration(days: 30),
  }) : _hive = hive ?? Hive;

  static final ChapterCacheStore instance = ChapterCacheStore();
  static const _boxName = 'chapter_cache_v1';
  static const _catalogBoxName = 'chapter_cache_catalog_v1';
  static const _indexVersion = '_chapter_index_v2';
  static const _pendingKey = '_pending_chapter_keys';

  final HiveInterface _hive;
  final SecureKeyProvider? _keys;
  final int maxEntries;
  final int maxBytes;
  final Duration catalogTtl;
  final ValueNotifier<int> changes = ValueNotifier(0);

  Future<LazyBox<dynamic>>? _opening;
  Future<Box<dynamic>>? _catalogOpening;
  Future<void> _writes = Future<void>.value();
  final _books = <String, _BookCacheIndex>{};
  final _savedBookKeys = <String>{};
  final _unpinned = <String, _CachedChapter>{};
  int _unpinnedBytes = 0;
  int _lastAccessTime = 0;

  @override
  int get chapterCapacity => maxEntries;

  bool get isCatalogReady =>
      (RustStorageBridge.isReady && identical(_hive, Hive) && _keys == null) ||
      EncryptedHive.isBoxOpen(_hive, _catalogBoxName);

  Future<bool> _ensureNative() async {
    if (!identical(_hive, Hive) ||
        _keys != null ||
        !RustStorageBridge.isRuntimeLoaded) {
      return false;
    }
    final ok = await RustStorageBridge.ensureInitialized();
    if (!ok) return false;
    // Rust refuses `meta` as a migration target, so the marker is committed
    // with an empty batch onto the cache's own business table.
    await RustStorageBridge.runCustomMigration(
      _boxName,
      _migrateLegacyToRust,
      table: 'chapter_cache_meta',
    );
    return true;
  }

  Future<void> _migrateLegacyToRust() async {
    final hasCatalog =
        await _hive.boxExists(
          EncryptedHive.encryptedBoxName(_catalogBoxName),
        ) ||
        await _hive.boxExists(_catalogBoxName);
    final hasBody =
        await _hive.boxExists(EncryptedHive.encryptedBoxName(_boxName)) ||
        await _hive.boxExists(_boxName);
    if (!hasCatalog && !hasBody) return;

    final catalog = await _catalogBox();
    final body = await _bodyBox();
    final catalogMap = catalog.toMap();
    for (final entry in catalogMap.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String) continue;
      if (key.startsWith('book:')) {
        final parsed = CachedBook.fromMap(value);
        if (parsed == null) continue;
        final String encoded;
        try {
          encoded = jsonEncode(_toJsonSafe(value));
        } on JsonUnsupportedObjectError catch (error, stack) {
          AppLog.w(
            'chapter_cache',
            '迁移章节缓存目录失败，已跳过无法编码的条目',
            error: error,
            stack: stack,
          );
          continue;
        }
        await rust.chapterCacheSaveBookNative(
          bookId: parsed.id,
          catalogJson: encoded,
        );
        continue;
      }
      final chapter = _CachedChapter.fromMap(value);
      if (chapter == null) continue;
      final rawBody = await body.get(chapter.key);
      if (rawBody is! Map || rawBody['text'] is! String) continue;
      final text = rawBody['text'] as String;
      if (text.trim().isEmpty) continue;
      await rust.chapterCacheWriteNative(
        bookId: chapter.bookId,
        chapterId: chapter.chapterId,
        title: chapter.title,
        text: text,
        pinned: chapter.pinned,
        maxEntries: maxEntries,
        maxBytes: BigInt.from(maxBytes),
        nowUs: chapter.accessedAt,
      );
    }
  }

  static Object? _toJsonSafe(Object? value) {
    if (value == null || value is bool || value is String || value is int) {
      return value;
    }
    if (value is double) return value.isFinite ? value : null;
    if (value is List) {
      return [for (final item in value) _toJsonSafe(item)];
    }
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          '${entry.key}': _toJsonSafe(entry.value),
      };
    }
    return value;
  }

  static CachedBook _fallbackBookFromMetaRows(
    String bookId,
    List<Map<String, dynamic>> metas,
  ) => CachedBook(
    id: bookId,
    title: bookId,
    chapters: [
      for (final meta in metas)
        Chapter(
          itemId: meta['chapter_id'] as String? ?? '',
          title: meta['title'] as String? ?? '',
          volumeName: '',
        ),
    ],
  );

  Future<void> warmUp() async {
    if (await _ensureNative()) return;
    try {
      await _catalogBox();
    } catch (_) {
      // Opening is retried when a caller needs the cache.
    }
  }

  static bool _compact(int entries, int deleted) =>
      deleted >= 50 && deleted > entries ~/ 2;

  Future<LazyBox<dynamic>> _bodyBox() async {
    try {
      final box = await (_opening ??= EncryptedHive.openLazyBox<dynamic>(
        _hive,
        _boxName,
        keys: _keys,
        requireEncryption: true,
        compactionStrategy: _compact,
      ));
      if (box.isOpen) return box;
    } catch (_) {
      _opening = null;
      rethrow;
    }
    _opening = null;
    return _bodyBox();
  }

  Future<Box<dynamic>> _catalogBox() async {
    try {
      final box = await (_catalogOpening ??= _openCatalogue());
      if (box.isOpen) return box;
    } catch (_) {
      _catalogOpening = null;
      rethrow;
    }
    _catalogOpening = null;
    return _catalogBox();
  }

  Future<Box<dynamic>> _openCatalogue() async {
    final box = await EncryptedHive.openBox<dynamic>(
      _hive,
      _catalogBoxName,
      keys: _keys,
      requireEncryption: true,
      compactionStrategy: _compact,
    );
    if (box.get(_indexVersion) != true) await _migrateCatalogue(box);
    final pending = box.get(_pendingKey);
    if (pending is List && pending.isNotEmpty) {
      final body = await _bodyBox();
      for (final key in pending.whereType<String>()) {
        final chapter = _CachedChapter.fromBody(await body.get(key));
        if (chapter == null) {
          await box.delete(key);
        } else {
          await box.put(key, chapter.toMap());
        }
      }
      await box.delete(_pendingKey);
    }
    _books.clear();
    _savedBookKeys.clear();
    _unpinned.clear();
    _unpinnedBytes = 0;
    for (final key in box.keys.whereType<String>()) {
      if (key.startsWith('book:')) _savedBookKeys.add(key);
      if (!key.startsWith('chapter:')) continue;
      final chapter = _CachedChapter.fromMap(box.get(key));
      if (chapter == null) continue;
      (_books[chapter.bookId] ??= _BookCacheIndex()).put(chapter);
    }
    for (final book in _books.values) {
      if (book.pinnedCount > 0) continue;
      for (final chapter in book.chapters.values) {
        _unpinned[chapter.key] = chapter;
        _unpinnedBytes += chapter.bytes;
      }
    }
    return box;
  }

  Future<T> _enqueue<T>(Future<T> Function(Box<dynamic>) action) {
    final operation = _writes.then((_) async => action(await _catalogBox()));
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _) => _catalogOpening = null,
    );
    return operation;
  }

  static String _key(String bookId, String chapterId) =>
      'chapter:${jsonEncode([bookId, chapterId])}';

  int _nextAccessTime() {
    final now = DateTime.now().microsecondsSinceEpoch;
    return _lastAccessTime = now > _lastAccessTime ? now : _lastAccessTime + 1;
  }

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    if (await _ensureNative()) {
      final text = await rust.chapterCacheReadNative(
        bookId: bookId,
        chapterId: chapterId,
        nowUs: _nextAccessTime(),
      );
      if (text == null || text.trim().isEmpty) return null;
      return text;
    }
    await _catalogBox();
    final key = _key(bookId, chapterId);
    final box = await _bodyBox();
    final raw = await box.get(key);
    if (raw is! Map ||
        raw['bookId'] != bookId ||
        raw['chapterId'] != chapterId ||
        raw['text'] is! String) {
      return null;
    }
    final text = raw['text'] as String;
    if (text.trim().isEmpty) return null;
    final chapter = _unpinned[key];
    if (chapter != null) {
      final now = _nextAccessTime();
      chapter.accessedAt = now;
      if (now - chapter.savedAccessedAt >=
          const Duration(hours: 1).inMicroseconds) {
        // Update only small metadata. A newer write or eviction may supersede it.
        unawaited(
          _enqueue((catalog) async {
            if (!identical(_unpinned[key], chapter)) return;
            if (chapter.accessedAt - chapter.savedAccessedAt <
                const Duration(hours: 1).inMicroseconds) {
              return;
            }
            final accessedAt = chapter.accessedAt;
            await catalog.put(key, chapter.toMap());
            chapter.savedAccessedAt = accessedAt;
          }).catchError((Object error) {
            debugPrint('刷新章节缓存访问时间失败：$error');
          }),
        );
      }
    }
    return text;
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    if (await _ensureNative()) {
      if (bookId.isEmpty || chapterId.isEmpty || text.trim().isEmpty) return;
      final bytes = utf8.encode(text).length;
      if (bytes > maxBytes) throw StateError('该章节超过缓存容量上限');
      await rust.chapterCacheWriteNative(
        bookId: bookId,
        chapterId: chapterId,
        title: title,
        text: text,
        pinned: pinned,
        maxEntries: maxEntries,
        maxBytes: BigInt.from(maxBytes),
        nowUs: _nextAccessTime(),
      );
      changes.value++;
      return;
    }
    return _enqueue((catalog) async {
      if (bookId.isEmpty || chapterId.isEmpty || text.trim().isEmpty) return;
      final bytes = utf8.encode(text).length;
      if (bytes > maxBytes) throw StateError('该章节超过缓存容量上限');
      final previous = _books[bookId]?.chapters[chapterId];
      final chapter = _CachedChapter(
        bookId: bookId,
        chapterId: chapterId,
        title: title,
        bytes: bytes,
        accessedAt: _nextAccessTime(),
        pinned: pinned || previous?.pinned == true,
      );
      final key = chapter.key;
      final body = await _bodyBox();
      // Recover an interrupted body/metadata update by reading this key only.
      await catalog.put(_pendingKey, [key]);
      await body.put(key, {...chapter.toMap(), 'text': text});
      await catalog.putAll({key: chapter.toMap(), _pendingKey: null});
      final book = _books[bookId] ??= _BookCacheIndex();
      final wasPinned = book.pinnedCount > 0;
      book.put(chapter);
      if (!wasPinned && chapter.pinned) {
        for (final item in book.chapters.values) {
          _removeFromBudget(item.key);
        }
      } else if (book.pinnedCount == 0) {
        _removeFromBudget(key);
        _unpinned[key] = chapter;
        _unpinnedBytes += bytes;
        await _trim(body, catalog, keepBook: bookId);
      }
      changes.value++;
    });
  }

  /// Commit fresh pinned chapters in one atomic Rust `redb` write transaction.
  /// Returns `false` when native storage is unavailable, the book catalogue is
  /// absent, or any chapter already exists (caller falls back per chapter).
  Future<bool> tryWriteNewDownloads({
    required String bookId,
    required List<({Chapter chapter, String text})> entries,
    required bool Function() isActive,
    required bool Function() isEpochCurrent,
  }) async {
    if (!await _ensureNative() ||
        !isActive() ||
        !isEpochCurrent() ||
        bookId.isEmpty ||
        entries.isEmpty) {
      return false;
    }
    final baseUs = _nextAccessTime();
    _lastAccessTime = baseUs + entries.length - 1;
    final saved = await rust.chapterCacheTryWriteBatchNative(
      bookId: bookId,
      entries: [
        for (final (:chapter, :text) in entries)
          ChapterCacheBatchEntryDto(
            chapterId: chapter.itemId,
            title: chapter.title,
            text: text,
          ),
      ],
      maxBytes: BigInt.from(maxBytes),
      nowUs: baseUs,
    );
    if (saved) changes.value++;
    return saved;
  }

  void _removeFromBudget(String key) {
    _unpinnedBytes -= _unpinned.remove(key)?.bytes ?? 0;
  }

  Future<void> _trim(
    LazyBox<dynamic> body,
    Box<dynamic> catalog, {
    required String keepBook,
  }) async {
    if (_unpinned.length <= maxEntries && _unpinnedBytes <= maxBytes) return;
    int evictionOrder(_CachedChapter a, _CachedChapter b) {
      if (a.bookId != b.bookId) {
        if (a.bookId == keepBook) return 1;
        if (b.bookId == keepBook) return -1;
      }
      return a.accessedAt.compareTo(b.accessedAt);
    }

    // At capacity a normal insert displaces just one chapter. Find it in
    // one pass instead of copying and sorting the entire cache on every write.
    final oldest =
        _unpinned.length == maxEntries + 1 && _unpinnedBytes <= maxBytes
        ? [_unpinned.values.reduce((a, b) => evictionOrder(a, b) <= 0 ? a : b)]
        : (_unpinned.values.toList()..sort(evictionOrder));
    final removed = <_CachedChapter>[];
    var count = _unpinned.length;
    var bytes = _unpinnedBytes;
    for (final chapter in oldest) {
      if (count <= maxEntries && bytes <= maxBytes) break;
      removed.add(chapter);
      count--;
      bytes -= chapter.bytes;
    }
    await _deleteChapters(body, catalog, removed, [
      for (final item in removed) item.key,
    ]);
    await _sweepCatalogues(catalog, keepBook: keepBook);
  }

  Future<void> _deleteChapters(
    LazyBox<dynamic> body,
    Box<dynamic> catalog,
    Iterable<_CachedChapter> chapters,
    List<String> keys,
  ) async {
    if (keys.isEmpty) return;
    await catalog.put(_pendingKey, keys);
    await body.deleteAll(keys);
    await catalog.deleteAll(keys);
    await catalog.delete(_pendingKey);
    for (final chapter in chapters) {
      final book = _books[chapter.bookId]!;
      book.remove(chapter);
      if (book.chapters.isEmpty) _books.remove(chapter.bookId);
      _removeFromBudget(chapter.key);
    }
  }

  @override
  Future<void> saveBook(CachedBook book) async {
    if (await _ensureNative()) {
      if (book.id.isEmpty || book.chapters.isEmpty) return;
      await rust.chapterCacheSaveBookNative(
        bookId: book.id,
        catalogJson: jsonEncode({
          ...book.toMap(),
          'cachedAt': DateTime.now().millisecondsSinceEpoch,
        }),
      );
      return;
    }
    return _enqueue((box) async {
      if (book.id.isEmpty || book.chapters.isEmpty) return;
      await box.put('book:${book.id}', {
        ...book.toMap(),
        'cachedAt': DateTime.now().millisecondsSinceEpoch,
      });
      _savedBookKeys.add('book:${book.id}');
      await _sweepCatalogues(box, keepBook: book.id);
    });
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async {
    if (await _ensureNative()) {
      final ids = await rust.chapterCacheIdsNative(bookId: bookId);
      return ids.toSet();
    }
    return _enqueue(
      (_) async => _books[bookId]?.chapters.keys.toSet() ?? <String>{},
    );
  }

  Future<ChapterCacheStats> stats({String? bookId}) async {
    if (await _ensureNative()) {
      final dto = await rust.chapterCacheStatsNative(bookId: bookId);
      return ChapterCacheStats(
        chapterCount: dto.chapterCount.toInt(),
        byteCount: dto.byteCount.toInt(),
        bookCount: dto.bookCount.toInt(),
      );
    }
    return _enqueue((_) async {
      if (bookId != null) {
        return _books[bookId]?.stats ??
            const ChapterCacheStats(chapterCount: 0, byteCount: 0);
      }
      var chapters = 0;
      var bytes = 0;
      for (final book in _books.values) {
        chapters += book.chapters.length;
        bytes += book.bytes;
      }
      return ChapterCacheStats(
        chapterCount: chapters,
        byteCount: bytes,
        bookCount: _books.length,
      );
    });
  }

  CachedBook? _catalogue(Box<dynamic> box, String id) {
    final saved = CachedBook.fromMap(box.get('book:$id'));
    if (saved != null) return saved;
    final cached = _books[id];
    if (cached == null) return null;
    return CachedBook(
      id: id,
      title: id,
      chapters: [
        for (final chapter in cached.chapters.values)
          Chapter(
            itemId: chapter.chapterId,
            title: chapter.title,
            volumeName: '',
          ),
      ],
    );
  }

  Future<List<CachedBookSummary>> books() async {
    if (await _ensureNative()) {
      final rows = await rust.chapterCacheListBooksNative();
      final result = <CachedBookSummary>[];
      for (final row in rows) {
        if (row.chapterCount == BigInt.zero) continue;
        CachedBook? book;
        final catalogJson = row.catalogJson;
        if (catalogJson != null) {
          try {
            book = CachedBook.fromMap(jsonDecode(catalogJson));
          } catch (error, stack) {
            AppLog.w(
              'chapter_cache',
              '解析缓存书籍目录失败，回退重建',
              error: error,
              stack: stack,
            );
          }
        }
        book ??= await cachedBook(row.bookId);
        if (book == null) continue;
        result.add(
          CachedBookSummary(
            book,
            ChapterCacheStats(
              chapterCount: row.chapterCount.toInt(),
              byteCount: row.byteCount.toInt(),
            ),
          ),
        );
      }
      return result;
    }
    return _enqueue((box) async {
      final ids = _books.keys.toList()
        ..sort((a, b) => _books[b]!.lastWrite.compareTo(_books[a]!.lastWrite));
      return [
        for (final id in ids)
          CachedBookSummary(_catalogue(box, id)!, _books[id]!.stats),
      ];
    });
  }

  @override
  Future<CachedBook?> cachedBook(String bookId) async {
    if (await _ensureNative()) {
      final metaRows = await rust.storeKvListPrefixNative(
        table: 'chapter_cache_meta',
        prefix: '$bookId\x00',
      );
      if (metaRows.isEmpty) return null;
      final saved = await savedCatalogue(bookId);
      if (saved != null) return saved;
      final metas = <Map<String, dynamic>>[];
      for (final row in metaRows) {
        try {
          final meta = jsonDecode(utf8.decode(row.value));
          if (meta is Map<String, dynamic>) metas.add(meta);
        } catch (error, stack) {
          AppLog.w(
            'chapter_cache',
            '解析缓存章节元信息失败，已跳过',
            error: error,
            stack: stack,
          );
        }
      }
      return metas.isEmpty ? null : _fallbackBookFromMetaRows(bookId, metas);
    }
    return _enqueue(
      (box) async =>
          _books.containsKey(bookId) ? _catalogue(box, bookId) : null,
    );
  }

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async {
    if (await _ensureNative()) {
      final raw = await rust.chapterCacheLoadBookNative(bookId: bookId);
      if (raw == null) return null;
      try {
        return CachedBook.fromMap(jsonDecode(raw));
      } catch (error, stack) {
        AppLog.w('chapter_cache', '解析已保存书籍目录失败', error: error, stack: stack);
        return null;
      }
    }
    return _enqueue((box) async => _catalogue(box, bookId));
  }

  final automaticWrites = ChapterCacheWrites();

  Future<void> clear({String? bookId}) =>
      automaticWrites.clear(bookId, () => _clear(bookId));

  Future<void> _clear(String? bookId) async {
    if (await _ensureNative()) {
      if (bookId != null) {
        await rust.chapterCacheDeleteBookNative(bookId: bookId);
      } else {
        await rust.chapterCacheClearNative(includePinned: true);
      }
      changes.value++;
      return;
    }
    return _enqueue((catalog) async {
      final body = await _bodyBox();
      final chapters = bookId == null
          ? _books.values.expand((book) => book.chapters.values).toList()
          : _books[bookId]?.chapters.values.toList() ??
                const <_CachedChapter>[];
      final legacyKeys = body.keys
          .whereType<String>()
          .where(
            (key) =>
                key.startsWith('book:') &&
                (bookId == null || key == 'book:$bookId'),
          )
          .toList();
      await _deleteChapters(body, catalog, chapters, [
        ...legacyKeys,
        for (final chapter in chapters) chapter.key,
      ]);
      if (bookId == null) {
        await body.clear();
        await catalog.deleteAll(
          catalog.keys.where((key) => key != _indexVersion).toList(),
        );
        _savedBookKeys.clear();
      } else {
        await catalog.delete('book:$bookId');
        _savedBookKeys.remove('book:$bookId');
      }
      await body.compact();
      await catalog.compact();
      changes.value++;
    });
  }

  Future<void> _sweepCatalogues(
    Box<dynamic> box, {
    required String keepBook,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final detached = <({String key, int cachedAt})>[];
    for (final key in _savedBookKeys) {
      if (_books.containsKey(key.substring(5))) continue;
      final record = box.get(key);
      final timestamp = record is Map ? record['cachedAt'] : null;
      detached.add((key: key, cachedAt: timestamp is int ? timestamp : 0));
    }
    detached.sort((a, b) => a.cachedAt.compareTo(b.cachedAt));
    final expired = <String>[];
    var living = detached.length;
    for (final entry in detached) {
      if (entry.key != 'book:$keepBook' &&
          (now - entry.cachedAt >= catalogTtl.inMilliseconds ||
              living > maxEntries)) {
        expired.add(entry.key);
        living--;
      }
    }
    await box.deleteAll(expired);
    _savedBookKeys.removeAll(expired);
  }

  /// Older cache versions have only book-wide totals. Build the metadata once
  /// from lazy body reads, then subsequent opens only read the catalogue.
  Future<void> _migrateCatalogue(Box<dynamic> catalog) async {
    final exists =
        await _hive.boxExists(EncryptedHive.encryptedBoxName(_boxName)) ||
        await _hive.boxExists(_boxName);
    if (exists) {
      final body = await _bodyBox();
      final batch = <String, dynamic>{};
      for (final key in body.keys.whereType<String>()) {
        if (key.startsWith('chapter:')) {
          final chapter = _CachedChapter.fromBody(await body.get(key));
          if (chapter != null) batch[chapter.key] = chapter.toMap();
        } else if (key.startsWith('book:') && !catalog.containsKey(key)) {
          final book = CachedBook.fromMap(await body.get(key));
          if (book != null) batch[key] = book.toMap();
        }
        if (batch.length >= 64) {
          await catalog.putAll(batch);
          batch.clear();
        }
      }
      await catalog.putAll(batch);
    }
    final catalogues = <String, dynamic>{};
    for (final key in catalog.keys.whereType<String>()) {
      if (!key.startsWith('book:')) continue;
      final record = catalog.get(key);
      if (record is! Map || !record.containsKey('cachedChapterIds')) continue;
      catalogues[key] = Map<dynamic, dynamic>.of(record)
        ..remove('cachedChapterIds')
        ..remove('cachedChapterCount')
        ..remove('cachedByteCount')
        ..remove('pinned')
        ..remove('lastAccessedAt');
    }
    await catalog.putAll(catalogues);
    await catalog.put(_indexVersion, true);
  }
}

class _BookCacheIndex {
  final chapters = <String, _CachedChapter>{};
  int bytes = 0;
  int pinnedCount = 0;
  int lastWrite = 0;

  ChapterCacheStats get stats =>
      ChapterCacheStats(chapterCount: chapters.length, byteCount: bytes);

  void put(_CachedChapter chapter) {
    final previous = chapters[chapter.chapterId];
    if (previous != null) remove(previous);
    chapters[chapter.chapterId] = chapter;
    bytes += chapter.bytes;
    if (chapter.pinned) pinnedCount++;
    if (chapter.writtenAt > lastWrite) lastWrite = chapter.writtenAt;
  }

  void remove(_CachedChapter chapter) {
    chapters.remove(chapter.chapterId);
    bytes -= chapter.bytes;
    if (chapter.pinned) pinnedCount--;
  }
}

class _CachedChapter {
  _CachedChapter({
    required this.bookId,
    required this.chapterId,
    required this.title,
    required this.bytes,
    required this.accessedAt,
    required this.pinned,
    int? writtenAt,
  }) : writtenAt = writtenAt ?? accessedAt,
       savedAccessedAt = accessedAt;

  final String bookId;
  final String chapterId;
  final String title;
  final int bytes;
  final bool pinned;
  final int writtenAt;
  int accessedAt;
  int savedAccessedAt;

  late final String key = ChapterCacheStore._key(bookId, chapterId);

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'chapterId': chapterId,
    'title': title,
    'bytes': bytes,
    'accessedAt': accessedAt,
    'writtenAt': writtenAt,
    if (pinned) 'pinned': true,
  };

  static _CachedChapter? fromBody(dynamic raw) {
    if (raw is! Map ||
        raw['text'] is! String ||
        (raw['text'] as String).trim().isEmpty) {
      return null;
    }
    return fromMap(raw, bodyBytes: _byteCounter.bytesOf(raw));
  }

  static final _byteCounter = ChapterCacheByteCounter();

  static _CachedChapter? fromMap(dynamic raw, {int? bodyBytes}) {
    if (raw is! Map ||
        raw['bookId'] is! String ||
        raw['chapterId'] is! String ||
        (raw['bookId'] as String).isEmpty ||
        (raw['chapterId'] as String).isEmpty) {
      return null;
    }
    final bytes = bodyBytes ?? raw['bytes'];
    if (bytes is! int || bytes < 0) return null;
    final accessedAt = raw['accessedAt'];
    final writtenAt = raw['writtenAt'];
    return _CachedChapter(
      bookId: raw['bookId'] as String,
      chapterId: raw['chapterId'] as String,
      title: raw['title']?.toString() ?? '',
      bytes: bytes,
      accessedAt: accessedAt is int ? accessedAt : 0,
      writtenAt: writtenAt is int ? writtenAt : null,
      pinned: raw['pinned'] == true,
    );
  }
}

String formatCacheBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kib = bytes / 1024;
  if (kib < 1024) return '${kib.toStringAsFixed(kib < 10 ? 1 : 0)} KB';
  final mib = kib / 1024;
  return '${mib.toStringAsFixed(mib < 10 ? 1 : 0)} MB';
}
