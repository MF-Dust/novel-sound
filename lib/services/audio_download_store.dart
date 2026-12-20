import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../models/chapter_media.dart';
import '../models/media_item.dart';
import '../src/rust/storage_audio_dto.dart';
import 'app_log.dart';
import 'encrypted_hive.dart';
import 'rust_storage_bridge.dart';
import 'secure_key_provider.dart';

/// 一章真人讲书/智能朗读音频的离线缓存记录。
///
/// 落盘的是**原始 cenc-aes-ctr 加密字节**：回放时把
/// `file://` 路径和内容密钥一起交给原生播放器，解密仍发生在 C 核心流层，
/// 磁盘上永远没有明文音频。
///
/// keyHex **不进章节记录本身**：它只存在同一个加密箱里的
/// `key:<itemId>|<toneId>` 条目下，读取时由 [AudioDownloadStore] 拼回
/// [CachedAudioChapter]。
@immutable
class CachedAudioChapter {
  const CachedAudioChapter({
    required this.bookId,
    required this.itemId,
    required this.toneId,
    required this.title,
    required this.index,
    required this.keyHex,
    required this.bytes,
    required this.filePath,
    required this.cachedAt,
    this.durationMs,
  });

  final String bookId;
  final String itemId;

  /// 下载时选定的音色（真人讲书是 `abook_id`，智能朗读是 `tts_tones` 的 id）。
  /// 同一章在不同音色下是**两份**不同的资源，记录与文件都按音色区分。
  final String toneId;
  final String title;
  final int index;

  /// 该流的内容密钥（hex）；明文流为空串。
  final String keyHex;
  final int bytes;
  final String filePath;
  final int cachedAt;
  final int? durationMs;

  /// 章节记录 as persisted：故意不带 keyHex。
  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'itemId': itemId,
    'toneId': toneId,
    'title': title,
    'index': index,
    'bytes': bytes,
    'filePath': filePath,
    'cachedAt': cachedAt,
    if (durationMs != null) 'durationMs': durationMs,
  };

  /// 用记录 + 单独存放的密钥拼回一条缓存章节。[keyHex] 对明文流是 ''。
  static CachedAudioChapter? fromMap(dynamic raw, {String keyHex = ''}) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final itemId = raw['itemId'];
    final toneId = raw['toneId'];
    final filePath = raw['filePath'];
    if (bookId is! String ||
        bookId.isEmpty ||
        itemId is! String ||
        itemId.isEmpty ||
        toneId is! String ||
        toneId.isEmpty ||
        filePath is! String ||
        filePath.isEmpty) {
      return null;
    }
    return CachedAudioChapter(
      bookId: bookId,
      itemId: itemId,
      toneId: toneId,
      title: raw['title']?.toString() ?? '',
      index: raw['index'] is num ? (raw['index'] as num).toInt() : 0,
      keyHex: keyHex,
      bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
      filePath: filePath,
      cachedAt: raw['cachedAt'] is num ? (raw['cachedAt'] as num).toInt() : 0,
      durationMs: raw['durationMs'] is num
          ? (raw['durationMs'] as num).toInt()
          : null,
    );
  }

  /// 离线回放的取流结果：url 是本地文件 URI，原生播放器据此走本地文件桥
  /// 并用同一把 key 解密。
  AudioSource toSource() => AudioSource(
    itemId: itemId,
    url: cachedAudioFileUrl(filePath),
    toneId: toneId,
    duration: durationMs == null ? null : Duration(milliseconds: durationMs!),
    keyHex: keyHex,
  );
}

/// Cached chapter playback URL. Windows drive paths cannot use
/// `file://$path` (that parses `C:` as a URI authority); encode them with
/// [Uri.file] so the native file bridge receives `file:///C:/...`.
String cachedAudioFileUrl(String filePath, {bool? onWindows}) =>
    (onWindows ?? Platform.isWindows)
    ? Uri.file(filePath, windows: true).toString()
    : 'file://$filePath';

/// 一本书在某个音色下的下载目录（书名/封面/章节表），入队时落库，管理界面
/// 靠它自举，不依赖打开过的页面传元数据。
@immutable
class CachedAudioBook {
  CachedAudioBook({
    required this.bookId,
    required this.title,
    required this.cover,
    required this.toneId,
    required List<Chapter> chapters,
  }) : chapters = List<Chapter>.unmodifiable(chapters);

  final String bookId;
  final String title;
  final String cover;
  final String toneId;
  final List<Chapter> chapters;

  Map<String, dynamic> toMap() => {
    'bookId': bookId,
    'title': title,
    'cover': cover,
    'toneId': toneId,
    'chapters': [
      for (final chapter in chapters)
        {'itemId': chapter.itemId, 'title': chapter.title},
    ],
  };

  static CachedAudioBook? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final bookId = raw['bookId'];
    final toneId = raw['toneId'];
    if (bookId is! String || bookId.isEmpty || toneId is! String) return null;
    final rawChapters = raw['chapters'];
    final chapters = <Chapter>[
      if (rawChapters is List)
        for (final entry in rawChapters)
          if (entry is Map && entry['itemId'] is String)
            Chapter(
              itemId: entry['itemId'] as String,
              title: entry['title']?.toString() ?? '',
              volumeName: '',
            ),
    ];
    return CachedAudioBook(
      bookId: bookId,
      title: raw['title']?.toString() ?? '',
      cover: raw['cover']?.toString() ?? '',
      toneId: toneId,
      chapters: chapters,
    );
  }
}

/// 听书音频的离线缓存。
///
/// 只负责记录与文件归属；下载流程见 `audio_downloader.dart`，离线命中见
/// `audio_playback_controller.dart`。
abstract interface class AudioDownloadStore {
  /// 箱是否就绪。离线命中的读路径先看这个门：Hive 未初始化时触碰
  /// openBox 会产生拦不住的游离异步错误。
  bool get isReady;

  Future<void> warmUp();

  Future<Directory> directory();

  /// 记录一本书的章节表，下载管理界面靠它显示书名与进度。
  Future<void> ensureBook(CachedAudioBook book);

  Future<void> saveChapter(CachedAudioChapter chapter);

  Future<bool> isDownloaded(String itemId, {required String toneId});

  Future<CachedAudioChapter?> chapter(String itemId, {required String toneId});

  /// 某本书在某个音色下已下载的章节 id 集合。
  Future<Set<String>> downloadedIds(String bookId, {required String toneId});

  Future<void> removeChapter(String itemId, {required String toneId});

  Future<void> removeBook(String bookId, {required String toneId});

  Future<int> totalBytes();

  /// 记录变更计数；下载器与界面靠它同步「已下载」状态。
  ValueListenable<int> get changes;
}

enum AudioDownloadChangeKind {
  bookEnsured,
  chapterSaved,
  chapterRemoved,
  bookRemoved,
}

/// 描述一次离线音频存储变更，便于订阅方精确增量处理。
@immutable
class AudioDownloadChange {
  const AudioDownloadChange({
    required this.kind,
    this.bookId = '',
    this.itemId = '',
    this.toneId = '',
    this.bytes,
  });

  final AudioDownloadChangeKind kind;
  final String bookId;
  final String itemId;
  final String toneId;
  final int? bytes;
}

/// 兼容 `ValueListenable<int>` 接口的变更通知器，额外附带最近一次事件详情。
class AudioDownloadChanges extends ValueNotifier<int> {
  AudioDownloadChanges([super.value = 0]);

  AudioDownloadChange? _latest;

  AudioDownloadChange? get latest => _latest;

  void record(AudioDownloadChange change) {
    _latest = change;
    value = value + 1;
  }
}

/// 离线音频元数据存储。原生运行时优先落到 Rust `fqapi-storage` (`redb`) 的
/// 三张加密表，未加载原生库或显式传入自定义 Hive / `keys` 时回落到加密 Hive 箱
/// `audio_download_v1`（保留类名以兼容调用方的类型判断）。
class HiveAudioDownloadStore implements AudioDownloadStore {
  HiveAudioDownloadStore({
    HiveInterface? hive,
    this._keys,
    Future<Directory> Function()? directoryResolver,
  }) : _hive = hive ?? Hive,
       _dirResolver = directoryResolver;

  static final HiveAudioDownloadStore instance = HiveAudioDownloadStore();

  static const _boxName = 'audio_download_v1';
  static const _booksTable = 'audio_download_books';
  static const _chaptersTable = 'audio_download_chapters';
  static const _keysTable = 'audio_download_keys';
  static const _bookPrefix = 'book:';
  static const _chapterPrefix = 'chapter:';
  static const _keyPrefix = 'key:';

  /// 章节记录与内容密钥的键名。密钥单独一条，永不写进章节记录（P1-4 约定）。
  static String _chapterKey(String itemId, String toneId) =>
      '$_chapterPrefix$itemId|$toneId';
  static String _keyKey(String itemId, String toneId) =>
      '$_keyPrefix$itemId|$toneId';
  static String _bookKey(String bookId, String toneId) =>
      '$_bookPrefix$bookId|$toneId';

  final HiveInterface _hive;
  final SecureKeyProvider? _keys;
  final Future<Directory> Function()? _dirResolver;
  Directory? _dir;

  @override
  final AudioDownloadChanges changes = AudioDownloadChanges();

  Future<Box<dynamic>>? _opening;
  Future<void>? _nativeInitializing;
  Future<void>? _writes;
  Box<dynamic>? _indexedBox;
  bool _nativeReady = false;
  int _generation = 0;
  final Map<(String, String), Set<String>> _downloadedIndex = {};
  final Set<String> _downloadedChapterKeys = {};
  int _cachedTotalBytes = 0;

  bool get _canUseNative => identical(_hive, Hive) && _keys == null;
  bool get _useNative =>
      _nativeReady && _canUseNative && RustStorageBridge.isReady;

  @override
  bool get isReady => _useNative || EncryptedHive.isBoxOpen(_hive, _boxName);

  @visibleForTesting
  void resetForTest() {
    _generation++;
    _opening = null;
    _nativeInitializing = null;
    _writes = null;
    _nativeReady = false;
    _dir = null;
    _resetIndex();
    changes._latest = null;
    changes.value = 0;
  }

  @override
  Future<void> warmUp() async {
    if (_canUseNative) {
      final ready = await RustStorageBridge.ensureInitialized();
      if (ready && RustStorageBridge.isReady) {
        await _warmUpNative();
        return;
      }
    }
    try {
      await _box();
    } catch (_) {
      // 可选数据：打不开就退化为「本会话不查离线」。
      _opening = null;
    }
  }

  Future<void> _warmUpNative() {
    if (_nativeReady) return Future<void>.value();
    final inflight = _nativeInitializing;
    if (inflight != null) return inflight;
    final generation = _generation;
    late final Future<void> future;
    future =
        () async {
          await RustStorageBridge.runCustomMigration(
            _boxName,
            _migrateLegacyToNative,
            table: _booksTable,
          );
          if (generation != _generation) return;
          final entries = await RustStorageBridge.listPrefix(
            table: _chaptersTable,
            prefix: _chapterPrefix,
          );
          if (generation != _generation) return;
          _hydrateIndexFromNative(entries);
          _nativeReady = true;
        }().whenComplete(() {
          if (identical(_nativeInitializing, future)) {
            _nativeInitializing = null;
          }
        });
    _nativeInitializing = future;
    return future;
  }

  Future<void> _migrateLegacyToNative() async {
    final encName = EncryptedHive.encryptedBoxName(_boxName);
    final alreadyOpen = EncryptedHive.isBoxOpen(_hive, _boxName);
    if (!alreadyOpen &&
        !await _hive.boxExists(encName) &&
        !await _hive.boxExists(_boxName)) {
      return;
    }
    // An existing legacy box that cannot be opened/read must throw so
    // `runCustomMigration` does not record an empty migration marker.
    final box = alreadyOpen
        ? EncryptedHive.box<dynamic>(_hive, _boxName)
        : await _openBox();
    try {
      final booksPuts = <StoreKvEntryDto>[];
      final chaptersPuts = <StoreKvEntryDto>[];
      final keysPuts = <StoreKvEntryDto>[];
      for (final rawKey in box.keys) {
        if (rawKey is! String) continue;
        final value = box.get(rawKey);
        if (rawKey.startsWith(_bookPrefix)) {
          final normalized = _toJsonMap(value);
          if (normalized == null) continue;
          try {
            booksPuts.add(_encodeJsonEntry(rawKey, normalized));
          } catch (error, stack) {
            AppLog.w(
              'audio_download',
              '迁移离线音频书籍记录失败，已跳过无法编码的条目',
              error: error,
              stack: stack,
            );
          }
        } else if (rawKey.startsWith(_chapterPrefix)) {
          final normalized = _toJsonMap(value);
          if (normalized == null) continue;
          normalized.remove('keyHex');
          try {
            chaptersPuts.add(_encodeJsonEntry(rawKey, normalized));
          } catch (error, stack) {
            AppLog.w(
              'audio_download',
              '迁移离线音频章节记录失败，已跳过无法编码的条目',
              error: error,
              stack: stack,
            );
          }
        } else if (rawKey.startsWith(_keyPrefix)) {
          if (value is String) {
            keysPuts.add(
              StoreKvEntryDto(
                key: rawKey,
                value: Uint8List.fromList(utf8.encode(value)),
              ),
            );
          }
        }
      }
      if (booksPuts.isNotEmpty ||
          chaptersPuts.isNotEmpty ||
          keysPuts.isNotEmpty) {
        await RustStorageBridge.applyMultiBatch(
          ops: [
            StoreTableBatchDto(
              table: _booksTable,
              puts: booksPuts,
              deletes: const <String>[],
              clearFirst: false,
            ),
            StoreTableBatchDto(
              table: _chaptersTable,
              puts: chaptersPuts,
              deletes: const <String>[],
              clearFirst: false,
            ),
            StoreTableBatchDto(
              table: _keysTable,
              puts: keysPuts,
              deletes: const <String>[],
              clearFirst: false,
            ),
          ],
        );
      }
    } finally {
      if (!alreadyOpen && box.isOpen) {
        await box.close();
      }
    }
  }

  void _hydrateIndexFromNative(List<StoreKvEntryDto> entries) {
    _resetIndex();
    for (final entry in entries) {
      final record = _decodeNativeMap(entry.value);
      if (!_isChapter(record)) continue;
      final map = record!;
      _indexChapter(
        map['bookId'] as String,
        map['itemId'] as String,
        map['toneId'] as String,
        _chapterBytes(map),
      );
    }
  }

  static Map<String, dynamic>? _toJsonMap(dynamic raw) {
    if (raw is! Map) return null;
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is! String) return null;
      result[key] = _toJsonValue(entry.value);
    }
    return result;
  }

  static dynamic _toJsonValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _toJsonValue(entry.value),
      };
    }
    if (value is List) {
      return [for (final item in value) _toJsonValue(item)];
    }
    return value;
  }

  static Uint8List _encodeJsonBytes(Map<String, dynamic> record) =>
      Uint8List.fromList(utf8.encode(jsonEncode(record)));

  static StoreKvEntryDto _encodeJsonEntry(
    String key,
    Map<String, dynamic> record,
  ) => StoreKvEntryDto(key: key, value: _encodeJsonBytes(record));

  static Map<String, dynamic>? _decodeNativeMap(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Skip corrupt UTF-8/JSON/non-map entries.
    }
    return null;
  }

  static String _decodeNativeString(Uint8List? bytes) {
    if (bytes == null) return '';
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return '';
    }
  }

  Future<T> _serializeNative<T>(Future<T> Function() action) {
    final prev = _writes;
    final generation = _generation;
    final operation = (prev ?? Future<void>.value()).then((_) async {
      if (!_nativeReady) {
        await _warmUpNative();
      }
      if (generation != _generation) {
        throw StateError('AudioDownloadStore was reset');
      }
      return action();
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

  Future<Box<dynamic>> _box() async {
    if (EncryptedHive.isBoxOpen(_hive, _boxName)) {
      final box = EncryptedHive.box<dynamic>(_hive, _boxName);
      if (!identical(_indexedBox, box)) _resetIndex();
      return box;
    }
    _resetIndex();
    final opening = _opening ??= _openBox();
    try {
      return await opening;
    } finally {
      if (identical(_opening, opening)) _opening = null;
    }
  }

  Future<Box<dynamic>> _openBox() => EncryptedHive.openBox<dynamic>(
    _hive,
    _boxName,
    keys: _keys,
    requireEncryption: true,
  );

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
        _opening = null;
        if (identical(_writes, tail)) _writes = null;
      },
    );
    _writes = tail;
    return operation;
  }

  @override
  Future<Directory> directory() async {
    final existing = _dir;
    if (existing != null) return existing;
    final root =
        await (_dirResolver?.call() ?? getApplicationSupportDirectory());
    final dir = Directory('${root.path}${Platform.pathSeparator}offline-audio');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  bool _isChapter(dynamic value) =>
      value is Map &&
      value['bookId'] is String &&
      (value['bookId'] as String).isNotEmpty &&
      value['itemId'] is String &&
      (value['itemId'] as String).isNotEmpty &&
      value['toneId'] is String &&
      (value['toneId'] as String).isNotEmpty &&
      value['filePath'] is String &&
      (value['filePath'] as String).isNotEmpty;

  int _chapterBytes(dynamic value) {
    if (!_isChapter(value)) return 0;
    final size = (value as Map)['bytes'];
    return size is num && size.isFinite && size > 0 ? size.toInt() : 0;
  }

  void _resetIndex() {
    _indexedBox = null;
    _downloadedIndex.clear();
    _downloadedChapterKeys.clear();
    _cachedTotalBytes = 0;
  }

  void _ensureIndex(Box<dynamic> box) {
    if (identical(_indexedBox, box)) return;
    _downloadedIndex.clear();
    _downloadedChapterKeys.clear();
    var bytes = 0;
    for (final value in box.values) {
      if (!_isChapter(value)) continue;
      final record = value as Map;
      final bookId = record['bookId'] as String;
      final itemId = record['itemId'] as String;
      final toneId = record['toneId'] as String;
      final added = _downloadedIndex
          .putIfAbsent((bookId, toneId), () => <String>{})
          .add(itemId);
      _downloadedChapterKeys.add(_chapterKey(itemId, toneId));
      if (added) bytes += _chapterBytes(record);
    }
    _cachedTotalBytes = bytes;
    _indexedBox = box;
  }

  void _indexChapter(String bookId, String itemId, String toneId, int bytes) {
    final added = _downloadedIndex
        .putIfAbsent((bookId, toneId), () => <String>{})
        .add(itemId);
    _downloadedChapterKeys.add(_chapterKey(itemId, toneId));
    if (added && bytes > 0) _cachedTotalBytes += bytes;
  }

  void _unindexRawChapter(dynamic raw) {
    if (!_isChapter(raw)) return;
    final record = raw as Map;
    final bookId = record['bookId'] as String;
    final itemId = record['itemId'] as String;
    final toneId = record['toneId'] as String;
    final key = (bookId, toneId);
    final ids = _downloadedIndex[key];
    final removed = ids?.remove(itemId) ?? false;
    if (ids != null && ids.isEmpty) _downloadedIndex.remove(key);
    _downloadedChapterKeys.remove(_chapterKey(itemId, toneId));
    if (!removed) return;
    final bytes = _chapterBytes(record);
    if (bytes > 0) {
      final remaining = _cachedTotalBytes - bytes;
      _cachedTotalBytes = remaining < 0 ? 0 : remaining;
    }
  }

  @override
  Future<void> ensureBook(CachedAudioBook book) {
    if (_canUseNative && RustStorageBridge.isReady) {
      final generation = _generation;
      return _serializeNative(() async {
        if (book.bookId.isEmpty || book.chapters.isEmpty) return;
        final record = book.toMap()
          ..['cachedAt'] = DateTime.now().millisecondsSinceEpoch;
        await RustStorageBridge.putKv(
          table: _booksTable,
          key: _bookKey(book.bookId, book.toneId),
          value: _encodeJsonBytes(record),
        );
        if (generation != _generation) return;
        changes.record(
          AudioDownloadChange(
            kind: AudioDownloadChangeKind.bookEnsured,
            bookId: book.bookId,
            toneId: book.toneId,
          ),
        );
      });
    }
    return _serialize((box) async {
      if (book.bookId.isEmpty || book.chapters.isEmpty) return;
      final record = book.toMap()
        ..['cachedAt'] = DateTime.now().millisecondsSinceEpoch;
      await box.put(_bookKey(book.bookId, book.toneId), record);
      changes.record(
        AudioDownloadChange(
          kind: AudioDownloadChangeKind.bookEnsured,
          bookId: book.bookId,
          toneId: book.toneId,
        ),
      );
    });
  }

  @override
  Future<void> saveChapter(CachedAudioChapter chapter) {
    if (_canUseNative && RustStorageBridge.isReady) {
      final generation = _generation;
      return _serializeNative(() async {
        if (chapter.bookId.isEmpty ||
            chapter.itemId.isEmpty ||
            chapter.toneId.isEmpty) {
          return;
        }
        await _requireExistingFile(chapter.filePath, chapter.bytes);
        final chapterKey = _chapterKey(chapter.itemId, chapter.toneId);
        final keyKey = _keyKey(chapter.itemId, chapter.toneId);
        final previous = _decodeNativeMap(
          await RustStorageBridge.getKv(table: _chaptersTable, key: chapterKey),
        );
        final chapterMap = chapter.toMap();
        await RustStorageBridge.applyMultiBatch(
          ops: [
            StoreTableBatchDto(
              table: _keysTable,
              puts: [
                StoreKvEntryDto(
                  key: keyKey,
                  value: Uint8List.fromList(utf8.encode(chapter.keyHex)),
                ),
              ],
              deletes: const <String>[],
              clearFirst: false,
            ),
            StoreTableBatchDto(
              table: _chaptersTable,
              puts: [_encodeJsonEntry(chapterKey, chapterMap)],
              deletes: const <String>[],
              clearFirst: false,
            ),
          ],
        );
        if (generation != _generation) return;
        _unindexRawChapter(previous);
        _indexChapter(
          chapter.bookId,
          chapter.itemId,
          chapter.toneId,
          _chapterBytes(chapterMap),
        );
        changes.record(
          AudioDownloadChange(
            kind: AudioDownloadChangeKind.chapterSaved,
            bookId: chapter.bookId,
            itemId: chapter.itemId,
            toneId: chapter.toneId,
            bytes: chapter.bytes,
          ),
        );
      });
    }
    return _serialize((box) async {
      if (chapter.bookId.isEmpty ||
          chapter.itemId.isEmpty ||
          chapter.toneId.isEmpty) {
        return;
      }
      await _requireExistingFile(chapter.filePath, chapter.bytes);
      final chapterKey = _chapterKey(chapter.itemId, chapter.toneId);
      final indexReady = identical(_indexedBox, box);
      final previous = indexReady ? box.get(chapterKey) : null;
      final chapterMap = chapter.toMap();
      // 先写密钥：中途崩溃只会留下一条孤立密钥（下次删除/重下覆盖），
      // 不会出现「记录说有 key 但箱里没有」的不可播记录。
      try {
        await box.put(_keyKey(chapter.itemId, chapter.toneId), chapter.keyHex);
        await box.put(chapterKey, chapterMap);
        await box.flush();
      } catch (_) {
        _resetIndex();
        rethrow;
      }
      if (indexReady) {
        _unindexRawChapter(previous);
        _indexChapter(
          chapter.bookId,
          chapter.itemId,
          chapter.toneId,
          _chapterBytes(chapterMap),
        );
      }
      changes.record(
        AudioDownloadChange(
          kind: AudioDownloadChangeKind.chapterSaved,
          bookId: chapter.bookId,
          itemId: chapter.itemId,
          toneId: chapter.toneId,
          bytes: chapter.bytes,
        ),
      );
    });
  }

  @override
  Future<bool> isDownloaded(String itemId, {required String toneId}) {
    if (_canUseNative && RustStorageBridge.isReady) {
      return _serializeNative(() async {
        if (itemId.isEmpty || toneId.isEmpty) return false;
        return _downloadedChapterKeys.contains(_chapterKey(itemId, toneId));
      });
    }
    return _serialize((box) async {
      if (itemId.isEmpty || toneId.isEmpty) return false;
      return _isChapter(box.get(_chapterKey(itemId, toneId)));
    });
  }

  @override
  Future<CachedAudioChapter?> chapter(String itemId, {required String toneId}) {
    if (_canUseNative && RustStorageBridge.isReady) {
      return _serializeNative(() async {
        if (itemId.isEmpty || toneId.isEmpty) return null;
        final raw = _decodeNativeMap(
          await RustStorageBridge.getKv(
            table: _chaptersTable,
            key: _chapterKey(itemId, toneId),
          ),
        );
        if (!_isChapter(raw)) return null;
        final keyHex = _decodeNativeString(
          await RustStorageBridge.getKv(
            table: _keysTable,
            key: _keyKey(itemId, toneId),
          ),
        );
        return CachedAudioChapter.fromMap(raw, keyHex: keyHex);
      });
    }
    return _serialize((box) async {
      if (itemId.isEmpty || toneId.isEmpty) return null;
      final raw = box.get(_chapterKey(itemId, toneId));
      if (!_isChapter(raw)) return null;
      final keyHex = box.get(_keyKey(itemId, toneId));
      return CachedAudioChapter.fromMap(
        raw,
        keyHex: keyHex is String ? keyHex : '',
      );
    });
  }

  @override
  Future<Set<String>> downloadedIds(String bookId, {required String toneId}) {
    if (_canUseNative && RustStorageBridge.isReady) {
      return _serializeNative(() async {
        if (bookId.isEmpty || toneId.isEmpty) return <String>{};
        final ids = _downloadedIndex[(bookId, toneId)];
        return ids == null ? <String>{} : Set<String>.of(ids);
      });
    }
    return _serialize((box) async {
      if (bookId.isEmpty || toneId.isEmpty) return <String>{};
      _ensureIndex(box);
      final ids = _downloadedIndex[(bookId, toneId)];
      return ids == null ? <String>{} : Set<String>.of(ids);
    });
  }

  @override
  Future<void> removeChapter(String itemId, {required String toneId}) {
    if (_canUseNative && RustStorageBridge.isReady) {
      final generation = _generation;
      return _serializeNative(() async {
        if (itemId.isEmpty || toneId.isEmpty) return;
        final chapterKey = _chapterKey(itemId, toneId);
        final raw = _decodeNativeMap(
          await RustStorageBridge.getKv(table: _chaptersTable, key: chapterKey),
        );
        final valid = _isChapter(raw);
        final bookId = valid ? raw!['bookId'] as String : '';
        final remainingIds = bookId.isNotEmpty
            ? _downloadedIndex[(bookId, toneId)]
            : null;
        final deleteBook =
            bookId.isNotEmpty &&
            remainingIds != null &&
            remainingIds.length == 1 &&
            remainingIds.contains(itemId);
        await RustStorageBridge.applyMultiBatch(
          ops: [
            StoreTableBatchDto(
              table: _chaptersTable,
              puts: const <StoreKvEntryDto>[],
              deletes: [chapterKey],
              clearFirst: false,
            ),
            StoreTableBatchDto(
              table: _keysTable,
              puts: const <StoreKvEntryDto>[],
              deletes: [_keyKey(itemId, toneId)],
              clearFirst: false,
            ),
            if (deleteBook)
              StoreTableBatchDto(
                table: _booksTable,
                puts: const <StoreKvEntryDto>[],
                deletes: [_bookKey(bookId, toneId)],
                clearFirst: false,
              ),
          ],
        );
        if (generation != _generation) return;
        if (valid) _unindexRawChapter(raw);
        try {
          if (valid) {
            await _deleteOwnedFile(raw!['filePath'] as String);
          }
        } finally {
          if (generation == _generation) {
            changes.record(
              AudioDownloadChange(
                kind: AudioDownloadChangeKind.chapterRemoved,
                bookId: bookId,
                itemId: itemId,
                toneId: toneId,
              ),
            );
          }
        }
      });
    }
    return _serialize((box) async {
      if (itemId.isEmpty || toneId.isEmpty) return;
      final raw = box.get(_chapterKey(itemId, toneId));
      if (_isChapter(raw)) await _deleteOwnedFile(raw['filePath'] as String);
      try {
        await box.deleteAll([
          _chapterKey(itemId, toneId),
          _keyKey(itemId, toneId),
        ]);
        await box.flush();
      } catch (_) {
        _resetIndex();
        rethrow;
      }
      if (identical(_indexedBox, box)) _unindexRawChapter(raw);
      changes.record(
        AudioDownloadChange(
          kind: AudioDownloadChangeKind.chapterRemoved,
          bookId: _isChapter(raw) ? raw['bookId'] as String : '',
          itemId: itemId,
          toneId: toneId,
        ),
      );
    });
  }

  @override
  Future<void> removeBook(String bookId, {required String toneId}) {
    if (_canUseNative && RustStorageBridge.isReady) {
      final generation = _generation;
      return _serializeNative(() async {
        if (bookId.isEmpty || toneId.isEmpty) return;
        final ids = _downloadedIndex[(bookId, toneId)]?.toList() ?? const [];
        final chapterDeletes = <String>[];
        final keyDeletes = <String>[];
        final removedRecords = <Map<String, dynamic>>[];
        for (final itemId in ids) {
          final chapterKey = _chapterKey(itemId, toneId);
          final raw = _decodeNativeMap(
            await RustStorageBridge.getKv(
              table: _chaptersTable,
              key: chapterKey,
            ),
          );
          if (!_isChapter(raw)) continue;
          chapterDeletes.add(chapterKey);
          keyDeletes.add(_keyKey(itemId, toneId));
          removedRecords.add(raw!);
        }
        await RustStorageBridge.applyMultiBatch(
          ops: [
            StoreTableBatchDto(
              table: _booksTable,
              puts: const <StoreKvEntryDto>[],
              deletes: [_bookKey(bookId, toneId)],
              clearFirst: false,
            ),
            if (chapterDeletes.isNotEmpty)
              StoreTableBatchDto(
                table: _chaptersTable,
                puts: const <StoreKvEntryDto>[],
                deletes: chapterDeletes,
                clearFirst: false,
              ),
            if (keyDeletes.isNotEmpty)
              StoreTableBatchDto(
                table: _keysTable,
                puts: const <StoreKvEntryDto>[],
                deletes: keyDeletes,
                clearFirst: false,
              ),
          ],
        );
        if (generation != _generation) return;
        for (final raw in removedRecords) {
          _unindexRawChapter(raw);
        }
        try {
          for (final raw in removedRecords) {
            await _deleteOwnedFile(raw['filePath'] as String);
          }
        } finally {
          if (generation == _generation) {
            changes.record(
              AudioDownloadChange(
                kind: AudioDownloadChangeKind.bookRemoved,
                bookId: bookId,
                toneId: toneId,
              ),
            );
          }
        }
      });
    }
    return _serialize((box) async {
      if (bookId.isEmpty || toneId.isEmpty) return;
      _ensureIndex(box);
      final doomed = <String>[_bookKey(bookId, toneId)];
      final removedRecords = <dynamic>[];
      final ids = _downloadedIndex[(bookId, toneId)];
      if (ids != null) {
        for (final itemId in ids.toList()) {
          final raw = box.get(_chapterKey(itemId, toneId));
          if (!_isChapter(raw)) continue;
          doomed
            ..add(_chapterKey(itemId, toneId))
            ..add(_keyKey(itemId, toneId));
          removedRecords.add(raw);
          await _deleteOwnedFile((raw as Map)['filePath'] as String);
        }
      }
      try {
        await box.deleteAll(doomed);
      } catch (_) {
        _resetIndex();
        rethrow;
      }
      if (identical(_indexedBox, box)) {
        for (final raw in removedRecords) {
          _unindexRawChapter(raw);
        }
      }
      changes.record(
        AudioDownloadChange(
          kind: AudioDownloadChangeKind.bookRemoved,
          bookId: bookId,
          toneId: toneId,
        ),
      );
    });
  }

  @override
  Future<int> totalBytes() {
    if (_canUseNative && RustStorageBridge.isReady) {
      return _serializeNative(() async => _cachedTotalBytes);
    }
    return _serialize((box) async {
      _ensureIndex(box);
      return _cachedTotalBytes;
    });
  }

  Future<void> _requireExistingFile(String path, int bytes) async {
    final file = File(path);
    if (bytes <= 0 || !await file.exists()) {
      throw FileSystemException('Completed download file conflict', path);
    }
  }

  /// 只删属于本箱目录的文件。
  ///
  /// 记录里的路径可以被改箱内容的人指向任意位置，直接 `File(...).delete()`
  /// 就成了任意文件删除。路径不在 `offline-audio`
  /// 根内时保留文件、只删记录。两边都解析成真实路径再比：`absolute` 不折叠
  /// `..`，`<root>/../x` 会被误判为根内。
  Future<void> _deleteOwnedFile(String filePath) async {
    try {
      final root = await (await directory()).resolveSymbolicLinks();
      final file = File(filePath);
      if (await FileSystemEntity.type(filePath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return;
      }
      final resolved = await file.resolveSymbolicLinks();
      if (!_within(root, resolved)) return;
      await file.delete();
      if (await file.exists()) {
        throw FileSystemException(
          'Download file deletion incomplete',
          filePath,
        );
      }
    } on ArgumentError catch (_) {
      // Invalid persisted paths do not authorize a file deletion.
    }
  }

  static bool _within(String root, String candidate) {
    final normalizedRoot = root.replaceAll('\\', '/').toLowerCase();
    final normalized = candidate.replaceAll('\\', '/').toLowerCase();
    return normalized == normalizedRoot ||
        normalized.startsWith('$normalizedRoot/');
  }
}
