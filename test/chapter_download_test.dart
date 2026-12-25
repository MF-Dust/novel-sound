import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/chapter_download.dart';
import 'package:fqapp/services/chapter_text_formatter.dart';

import 'support/memory_chapter_cache.dart';

class _EvictedMemoryCache extends MemoryChapterCache {
  var _seen = false;

  @override
  Future<String?> read({
    required String bookId,
    required String chapterId,
  }) async {
    if (chapterId == 'c2' && !_seen) {
      _seen = true;
      return ChapterContent.fromPlainText(
        '预取命中正文',
        illustrationsChecked: true,
      ).toCacheText();
    }
    return super.read(bookId: bookId, chapterId: chapterId);
  }
}

void main() {
  test('预取命中失效后补取与预取共享三个并发名额（#903）', () async {
    final cache = _EvictedMemoryCache();
    final book = bookWithChapters(5);
    var peak = 0;
    var active = 0;
    final hold = Completer<void>();
    final starting = Completer<void>();
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (c) async {
        active++;
        if (active > peak) peak = active;
        if (c.itemId == 'c4' && !starting.isCompleted) starting.complete();
        if (c.itemId == 'c1') await starting.future;
        if (c.itemId == 'c2' && !hold.isCompleted) hold.complete();
        if (int.parse(c.itemId.substring(1)) > 2) {
          await hold.future.timeout(
            const Duration(milliseconds: 200),
            onTimeout: () {},
          );
        }
        active--;
        return ChapterContent.fromPlainText(
          '正文${c.itemId}',
          illustrationsChecked: true,
        ).toCacheText();
      },
    );
    addTearDown(download.dispose);
    await download.start(startIndex: 0, count: 5, pin: true);
    expect(download.value.completed, 5);
    expect(peak, lessThanOrEqualTo(3));
  });

  test('预取失败时复用阅读器刚补齐的首个缺章，整批按顺序继续并固定缓存', () async {
    final book = bookWithChapters(6);
    final cache = MemoryChapterCache();
    String body(String id) => ChapterContent.fromPlainText(
      '正文$id',
      illustrationsChecked: true,
    ).toCacheText();
    await cache.write(
      bookId: book.id,
      chapterId: 'c1',
      title: '第1章',
      text: body('c1'),
    );
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        if (chapter.itemId == 'c2') {
          await cache.write(
            bookId: book.id,
            chapterId: chapter.itemId,
            title: chapter.title,
            text: body('阅读器'),
          );
          throw TimeoutException('download');
        }
        return body(chapter.itemId);
      },
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 1, count: 5, pin: true);

    expect(download.value.completed, 5, reason: download.value.message);
    expect(download.value.message, contains('缓存完成'));
    expect(await cache.read(bookId: book.id, chapterId: 'c2'), body('阅读器'));
    expect(
      cache.writes.where((w) => w.pinned).map((w) => w.chapterId),
      containsAllInOrder(['c2', 'c3', 'c4', 'c5', 'c6']),
    );
  });

  test('预取失败时只有章名的缓存不能冒充有效正文', () async {
    final book = bookWithChapters(2);
    final cache = MemoryChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        await cache.write(
          bookId: book.id,
          chapterId: chapter.itemId,
          title: chapter.title,
          text: ChapterContent.fromPlainText(
            chapter.title,
            illustrationsChecked: true,
          ).toCacheText(),
        );
        throw TimeoutException('download');
      },
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 2, pin: true);

    expect(download.value.completed, 0);
    expect(download.value.message, contains('原因：请求超时'));
    expect(cache.writes.where((w) => w.pinned), isEmpty);
  });

  test('慢章不阻塞其余并发槽位，缓冲窗口上限 12 且按序提交', () async {
    final book = bookWithChapters(16);
    final cache = MemoryChapterCache();
    final first = Completer<void>();
    final full = Completer<void>();
    final requested = <String>[];
    var active = 0;
    var peak = 0;
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        requested.add(chapter.itemId);
        active++;
        if (active > peak) peak = active;
        if (requested.length == 12 && !full.isCompleted) full.complete();
        if (chapter.itemId == 'c1') await first.future;
        await Future<void>.delayed(Duration.zero);
        active--;
        return '正文${chapter.itemId}';
      },
    );
    addTearDown(download.dispose);

    final running = download.start(startIndex: 0, count: 16, pin: true);
    try {
      await full.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      expect(requested, hasLength(12));
      expect(cache.writes, isEmpty);
      expect(download.value.completed, 0);
    } finally {
      first.complete();
      await running;
    }

    expect(peak, lessThanOrEqualTo(3));
    expect(download.value.completed, 16);
    expect(
      cache.writes.map((w) => w.chapterId),
      orderedEquals(book.chapters.map((c) => c.itemId)),
    );
  });

  test('下载失败保留真实原因并写入日志，不再统一提示检查网络', () async {
    AppLog.instance.clear();
    addTearDown(AppLog.instance.clear);
    final cache = MemoryChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: bookWithChapters(3),
      loader: (chapter) async => throw const ApiException('正文为空'),
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 3);

    final message = download.value.message!;
    expect(message, contains('已保存 0/3 章'));
    expect(message, contains('正文为空'));
    expect(message, isNot(contains('检查网络')));
    expect(cache.writes, isEmpty);

    final log = AppLog.instance.entries.lastWhere(
      (entry) => entry.tag == 'chapter-download',
    );
    expect(log.message, contains('type=ApiException'));
    expect(log.message, contains('chapter=c1'));
    expect(log.message, contains('reason=正文为空'));
  });

  test('下载失败原因覆盖超时且不泄漏 URL 参数', () async {
    AppLog.instance.clear();
    addTearDown(AppLog.instance.clear);
    final cache = MemoryChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: bookWithChapters(1),
      loader: (chapter) async => throw TimeoutException(
        'slow https://backend.test/chapter?token=secret',
      ),
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 1);

    final message = download.value.message!;
    expect(message, contains('原因：请求超时'));
    expect(message, isNot(contains('secret')));
    expect(cache.writes, isEmpty);
    final log = AppLog.instance.entries.lastWhere(
      (entry) => entry.tag == 'chapter-download',
    );
    expect(log.message, contains('type=TimeoutException'));
    expect(log.message, contains('<url>'));
    expect(log.message, isNot(contains('secret')));
  });

  test('空正文章节记录为缺章并继续下载，支持逐章与全部补下载（#923）', () async {
    final cache = MemoryChapterCache();
    final book = bookWithChapters(5);
    final emptyIds = {'c2', 'c4'};
    final requested = <String>[];
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: (chapter) async {
        requested.add(chapter.itemId);
        if (emptyIds.contains(chapter.itemId)) {
          return chapter.itemId == 'c4' ? chapter.title : '';
        }
        return '正文${chapter.itemId}';
      },
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 5, pin: true);

    expect(download.value.completed, 3);
    expect(download.value.total, 5);
    expect(download.value.incomplete, isTrue);
    expect(download.value.missingTextChapters.map((c) => c.itemId), [
      'c2',
      'c4',
    ]);
    expect(download.value.message, contains('正文为空'));
    expect(cache.writes.map((w) => w.chapterId), ['c1', 'c3', 'c5']);

    // Retry only c4; c2 remains missing.
    emptyIds.remove('c4');
    requested.clear();
    await download.retryMissingText(book.chapters[3]);
    expect(requested, ['c4']);
    expect(download.value.completed, 4);
    expect(download.value.missingTextChapters.map((c) => c.itemId), ['c2']);

    // Retry all remaining gaps (only c2).
    emptyIds.remove('c2');
    requested.clear();
    await download.retryMissingText();
    expect(requested, ['c2']);
    expect(download.value.completed, 5);
    expect(download.value.incomplete, isFalse);
    expect(download.value.missingTextChapters, isEmpty);
  });
}
