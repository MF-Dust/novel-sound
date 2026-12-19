import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/chapter_cache_store.dart';

/// In-memory [ChapterCache] for tests: records writes and keeps chapter bodies.
class MemoryChapterCache implements ChapterCache {
  final Map<String, Map<String, String>> _texts = {};
  final List<String> reads = [];
  final List<
    ({String bookId, String chapterId, String title, String text, bool pinned})
  >
  writes = [];
  int saveBookCalls = 0;
  CachedBook? saved;

  @override
  int get chapterCapacity => 500;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    reads.add(chapterId);
    return _texts[bookId]?[chapterId];
  }

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {
    writes.add((
      bookId: bookId,
      chapterId: chapterId,
      title: title,
      text: text,
      pinned: pinned,
    ));
    (_texts[bookId] ??= {})[chapterId] = text;
  }

  @override
  Future<void> saveBook(CachedBook book) async {
    saveBookCalls++;
    saved = book;
  }

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async =>
      _texts[bookId]?.keys.toSet() ?? <String>{};

  @override
  Future<CachedBook?> cachedBook(String bookId) async =>
      saved?.id == bookId ? saved : null;

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async =>
      saved?.id == bookId ? saved : null;
}

CachedBook bookWithChapters(int chapterCount) => CachedBook(
  id: 'book-1',
  title: '书',
  chapters: [
    for (var i = 1; i <= chapterCount; i++)
      Chapter(itemId: 'c$i', title: '第$i章', volumeName: ''),
  ],
);
