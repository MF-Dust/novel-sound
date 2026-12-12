import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/media_item.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/reader.dart' as rust_reader;
import 'platform_channel.dart';

part 'imported_manifest_cache.dart';

const _maxBookFileBytes = 32 * 1024 * 1024;
const _bookIdPattern = r'^local_[0-9]+_[a-f0-9]+$';
const _coverFilePattern = r'^cover\.(?:png|jpg|svg)$';

/// An imported book and its ordered local chapter catalogue.
///
/// [directory] is the book's own private folder and [coverFile] the cover
/// stored inside it, or null when the source document carried none.
class ImportedBook {
  final String id;
  final String title;
  final String author;
  final String format;
  final DateTime addedAt;
  final List<Chapter> chapters;
  final String directory;
  final String? coverFile;
  final List<String> _chapterFiles;

  ImportedBook._({
    required this.id,
    required this.title,
    required this.author,
    required this.format,
    required this.addedAt,
    required this.directory,
    required this.coverFile,
    required List<Chapter> chapters,
    required List<String> chapterFiles,
  }) : chapters = List.unmodifiable(chapters),
       _chapterFiles = List.unmodifiable(chapterFiles);

  factory ImportedBook._fromDto(rust_reader.ImportedBookDto dto) =>
      ImportedBook._(
        id: dto.id,
        title: dto.title,
        author: dto.author,
        format: dto.format,
        addedAt: DateTime.fromMillisecondsSinceEpoch(dto.addedAtMs.toInt()),
        directory: dto.directory,
        coverFile: dto.coverFile,
        chapters: [
          for (final ch in dto.chapters)
            Chapter(itemId: ch.itemId, title: ch.title, volumeName: ''),
        ],
        chapterFiles: [for (final ch in dto.chapters) ch.fileName],
      );

  /// Absolute path of the stored cover, or null when the book has none.
  String? get coverPath {
    final file = coverFile;
    if (file == null) return null;
    return '$directory${Platform.pathSeparator}$file';
  }

  /// The shelf entry for this book. A book without artwork keeps an empty
  /// cover so the shelf paints its own default cover instead of a broken image.
  MediaItem toMediaItem() => MediaItem(
    id: id,
    title: title,
    cover: coverPath ?? '',
    author: author,
    badge: '本地',
    ep: chapters.length.toString(),
    kind: 'book',
  );
}

/// Local imported-book persistence delegated to the Rust `fqapi-book-io` core.
class ImportedBookStore {
  ImportedBookStore({Future<Directory> Function()? rootDirectoryProvider})
    : _rootDirectoryProvider =
          rootDirectoryProvider ?? getApplicationSupportDirectory;

  static final ImportedBookStore instance = ImportedBookStore();
  static const _picker = AppMethodChannel('fqapp/local_books');
  static bool isLocalBookId(String id) => RegExp(_bookIdPattern).hasMatch(id);

  final Future<Directory> Function() _rootDirectoryProvider;
  Future<Directory>? _rootFuture;
  final _chapterManifests = ImportedManifestCache<ImportedBook>();

  Future<Directory> _root() => _rootFuture ??= _createRoot();

  Future<ImportedBook?> pickAndImport() async {
    final selected = await _picker.invokeMapMethod<Object?, Object?>(
      'pickBookFile',
    );
    if (selected == null) return null;
    final fileName = selected['name']?.toString() ?? '';
    final decodedText = selected['text'] is String
        ? selected['text'] as String
        : null;
    final sourceByteLength = selected['byteLength'] is int
        ? selected['byteLength'] as int
        : null;
    final rawBytes = selected['bytes'];
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : rawBytes is List<int>
        ? Uint8List.fromList(rawBytes)
        : null;
    final isTxt = fileName.toLowerCase().endsWith('.txt');
    if (fileName.isEmpty ||
        (isTxt && (decodedText == null || sourceByteLength == null)) ||
        (!isTxt && bytes == null)) {
      throw const FormatException('无法读取所选文件');
    }
    return importBytes(
      fileName: fileName,
      bytes: bytes ?? Uint8List(0),
      decodedText: decodedText,
      sourceByteLength: sourceByteLength,
    );
  }

  Future<Directory> _createRoot() async {
    final support = await _rootDirectoryProvider();
    final root = Directory(
      '${support.path}${Platform.pathSeparator}imported_books',
    );
    await root.create(recursive: true);
    return root;
  }

  /// Parses and stores a chosen TXT or EPUB in the Rust core.
  Future<ImportedBook> importBytes({
    required String fileName,
    required Uint8List bytes,
    String? decodedText,
    int? sourceByteLength,
  }) async {
    if (bytes.isEmpty && decodedText == null) {
      throw const FormatException('文件内容为空');
    }
    final byteLength = sourceByteLength ?? bytes.lengthInBytes;
    if (byteLength < 0) throw const FormatException('文件长度无效');
    if (byteLength > _maxBookFileBytes) {
      throw const FormatException('请选择小于 32 MB 的 TXT 或 EPUB 文件');
    }
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法导入本地书籍');
    }
    final root = await _root();
    try {
      final dto = await rust.importLocalBookFromBytesNative(
        rootDir: root.path,
        fileName: fileName,
        bytes: bytes,
        decodedText: decodedText,
        sourceByteLength: sourceByteLength != null
            ? BigInt.from(sourceByteLength)
            : null,
      );
      _chapterManifests.remove(dto.id);
      return ImportedBook._fromDto(dto);
    } on Exception {
      rethrow;
    } catch (error) {
      throw FormatException('$error');
    }
  }

  Future<ImportedBook?> book(String id) async {
    if (!isLocalBookId(id)) return null;
    final root = await _root();
    if (RustLib.instance.initialized) {
      final dto = await rust.loadImportedBookNative(
        rootDir: root.path,
        bookId: id,
      );
      return dto == null ? null : ImportedBook._fromDto(dto);
    }
    final manifest = File(
      '${root.path}${Platform.pathSeparator}$id${Platform.pathSeparator}book.json',
    );
    if (!await manifest.exists()) return null;
    try {
      final raw = jsonDecode(await manifest.readAsString(encoding: utf8));
      if (raw is! Map) return null;
      return _importedBookFromManifest(
        raw,
        expectedId: id,
        directory: '${root.path}${Platform.pathSeparator}$id',
      );
    } catch (_) {
      return null;
    }
  }

  Future<List<ImportedBook>> books() async {
    final root = await _root();
    if (RustLib.instance.initialized) {
      final dtos = await rust.listImportedBooksNative(rootDir: root.path);
      return [for (final dto in dtos) ImportedBook._fromDto(dto)];
    }
    final books = <ImportedBook>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final id = entity.path.replaceAll('\\', '/').split('/').last;
      if (!isLocalBookId(id)) continue;
      final book = await this.book(id);
      if (book != null) books.add(book);
    }
    books.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return books;
  }

  /// Deletes one imported book and its private directory.
  Future<bool> deleteBook(String id) async {
    if (!isLocalBookId(id)) return false;
    _chapterManifests.remove(id);
    final root = await _root();
    if (RustLib.instance.initialized) {
      return rust.deleteImportedBookNative(rootDir: root.path, bookId: id);
    }
    final directory = Directory('${root.path}${Platform.pathSeparator}$id');
    if (!await directory.exists()) return false;
    await directory.delete(recursive: true);
    return true;
  }

  Future<String> chapterText(String bookId, String chapterId) async {
    final root = await _root();
    if (RustLib.instance.initialized) {
      try {
        return await rust.readImportedChapterNative(
          rootDir: root.path,
          bookId: bookId,
          chapterId: chapterId,
        );
      } catch (error) {
        throw FileSystemException(error.toString());
      }
    }
    final record = await _chapterManifests.resolve(bookId, () => book(bookId));
    final index = record.chapters.indexWhere(
      (chapter) => chapter.itemId == chapterId,
    );
    if (index < 0) throw const FileSystemException('找不到本地章节');
    final file = File(
      [
        root.path,
        bookId,
        record._chapterFiles[index],
      ].join(Platform.pathSeparator),
    );
    return file.readAsString(encoding: utf8);
  }
}
