import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:fqapp/services/chapter_download.dart';

import 'support/memory_chapter_cache.dart';

void main() {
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

  test('空正文章节保留具体失败原因', () async {
    final cache = MemoryChapterCache();
    final download = ChapterDownload(
      cache: cache,
      book: bookWithChapters(1),
      loader: (chapter) async => '',
    );
    addTearDown(download.dispose);

    await download.start(startIndex: 0, count: 1);

    expect(download.value.message, contains('原因：章节正文为空'));
    expect(cache.writes, isEmpty);
  });
}
