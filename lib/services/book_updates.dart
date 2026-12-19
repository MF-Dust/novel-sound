import '../models/book_detail.dart';
import '../models/media_item.dart';
import 'api_client.dart';

typedef BookDirectoryLoader = Future<List<Chapter>> Function(String bookId);
typedef BookChapterCountLoader = Future<int> Function(String bookId);

Future<List<Chapter>> loadBookDirectory(String bookId) async =>
    (await ApiClient.instance.directoryChapters(
      bookId,
    )).expand((volume) => volume).toList(growable: false);

class BookUpdateSnapshot {
  const BookUpdateSnapshot({
    this.chapterCount = 0,
    this.title = '',
    this.cover = '',
    this.author = '',
  });

  final int chapterCount;
  final String title;
  final String cover;
  final String author;
}

Future<BookUpdateSnapshot> loadBookUpdateSnapshot(String bookId) async {
  final detail = BookDetail.fromPayload(
    await ApiClient.instance.detail(bookId),
  );
  return BookUpdateSnapshot(
    chapterCount: detail.serialCount,
    title: detail.title,
    cover: detail.cover,
    author: detail.author.name,
  );
}

/// 一轮批量更新探测：把 [bookIds] 的详情一次性拿回来。
///
/// 番茄的 `bookapi/multi-detail` 一次能问 100 本，比逐本打 `/detail` 少两个
/// 数量级的请求；书架更新检测吃这一个结果。旧核心或请求失败时退回逐本
/// 探测（每批 3 本并发），不让一次批量失败把整轮更新检测清空。
Future<Map<String, BookUpdateSnapshot>> loadBookUpdateSnapshots(
  List<String> bookIds,
) async {
  final ids = [
    for (final id in bookIds)
      if (id.isNotEmpty) id,
  ];
  if (ids.isEmpty) return const {};
  List<Map<String, dynamic>> rows;
  try {
    rows = await ApiClient.instance.bookDetailsBatch(ids);
  } catch (_) {
    return _loadUpdateSnapshotsOneByOne(ids);
  }
  // 旧核心会把批量路由当作单本详情/正文路由，返回 200 但 data 不是数组；
  // 空结果同样退回逐本，兼容未包含批量端点的核心。
  if (rows.isEmpty) return _loadUpdateSnapshotsOneByOne(ids);
  final out = <String, BookUpdateSnapshot>{};
  for (final row in rows) {
    final detail = BookDetail.fromPayload(row);
    if (detail.bookId.isEmpty) continue;
    out[detail.bookId] = BookUpdateSnapshot(
      chapterCount: detail.serialCount,
      title: detail.title,
      cover: detail.cover,
      author: detail.author.name,
    );
  }
  if (out.isEmpty) return _loadUpdateSnapshotsOneByOne(ids);
  return out;
}

Future<Map<String, BookUpdateSnapshot>> _loadUpdateSnapshotsOneByOne(
  List<String> ids,
) async {
  final out = <String, BookUpdateSnapshot>{};
  for (var i = 0; i < ids.length; i += 3) {
    await Future.wait(
      ids.skip(i).take(3).map((id) async {
        try {
          out[id] = await loadBookUpdateSnapshot(id);
        } catch (_) {
          // 单本更新检测失败不清空进度或阻止其他书籍更新。
        }
      }),
    );
  }
  return out;
}

Future<int> loadBookChapterCount(String bookId) async =>
    (await loadBookUpdateSnapshot(bookId)).chapterCount;
