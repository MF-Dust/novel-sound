import 'platform_channel.dart';
import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/fanqie_library_capture.dart';
import '../models/fanqie_library_import.dart';
import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import 'api_client.dart';
import 'app_log.dart';
import 'backend_transport.dart';
import 'library_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';

class FanqieImportPreview {
  final List<Map<String, dynamic>> records;
  final int matched;
  final int unresolved;
  final int skipped;
  final Set<String> shelfIds;
  final Set<String> shelfGroupNames;
  final Map<String, String> shelfBookGroups;
  final bool hasShelfSource;
  final bool shelfSourceFailed;

  const FanqieImportPreview(
    this.records,
    this.matched,
    this.unresolved,
    this.skipped, {
    this.shelfIds = const {},
    this.shelfGroupNames = const {},
    this.shelfBookGroups = const {},
    this.hasShelfSource = false,
    this.shelfSourceFailed = false,
  });

  List<Map<String, dynamic>> get shelfRecords => [
    for (final record in records)
      if (shelfIds.contains(FanqieLibraryImport.shelfKeyOf(record))) record,
  ];

  int get shelfCount => shelfRecords.length;

  List<Map<String, dynamic>> get historyRecords => [
    for (final record in records)
      if (record['kind'] != 'audio') record,
  ];

  int get historyCount => historyRecords.length;

  List<Map<String, dynamic>> get previewRecords => [
    for (final record in records)
      if (shelfIds.contains(FanqieLibraryImport.shelfKeyOf(record))) record,
    for (final record in records)
      if (!shelfIds.contains(FanqieLibraryImport.shelfKeyOf(record))) record,
  ];
}

class FanqieLibraryImportService {
  static const _files = AppMethodChannel('fqapp/library_backup');

  Future<FanqieImportPreview> prepare(
    FanqieLibraryCapture capture,
    BackendRequest request,
    void Function(String) progress, {
    // 仅测试注入；生产缺省走 ApiClient.directoryChapters。
    Future<List<List<Chapter>>> Function(String bookId)? directoryLoader,
  }) async {
    void checkCancelled() {
      if (request.isCancelled) throw BackendRequestAborted('请求已取消');
    }

    Future<void> visitSources(
      void Function(Map<String, dynamic> source) onSource,
    ) async {
      if (capture.parts.isEmpty) {
        for (final source in capture.sources) {
          onSource(source);
        }
        return;
      }
      var totalBytes = 0;
      final uniqueParts = capture.parts.toSet().toList(growable: false);
      for (var i = 0; i < uniqueParts.length; i++) {
        final name = uniqueParts[i];
        checkCancelled();
        progress('正在读取备份分卷（${i + 1}/${uniqueParts.length}）');
        final bytes = await _files.invokeMethod<Uint8List>(
          'readFanqieCapturePart',
          {'name': name},
        );
        if (bytes == null) throw const FormatException('原始分卷缺失，未导入');
        totalBytes += bytes.length;
        if (totalBytes > 128 * 1024 * 1024) {
          throw const FormatException('采集分卷总量超过 128 MB，未导入');
        }
        final part = jsonDecode(utf8.decode(bytes));
        if (part is! Map ||
            part['format'] != 'fqapp.fanqie-library-part' ||
            part['version'] != 1 ||
            part['sources'] is! List) {
          throw const FormatException('原始分卷格式不兼容，未导入');
        }
        for (final source in part['sources'] as List) {
          if (source is! Map<String, dynamic>) {
            throw const FormatException('原始响应格式不兼容，未导入');
          }
          onSource(source);
        }
      }
    }

    late final List<Map<String, dynamic>> records;
    late final int skipped;
    late final Set<String> shelfIds;
    late final Set<String> shelfGroupNames;
    late final Map<String, String> shelfBookGroups;
    late final bool hasShelfSource;
    late final bool shelfSourceFailed;

    if (RustLib.instance.initialized) {
      final sourcesJson = <String>[];
      final partsBytes = <Uint8List>[];
      if (capture.parts.isEmpty) {
        for (final source in capture.sources) {
          sourcesJson.add(jsonEncode(source));
        }
      } else {
        var totalBytes = 0;
        for (final name in capture.parts.toSet()) {
          checkCancelled();
          final bytes = await _files.invokeMethod<Uint8List>(
            'readFanqieCapturePart',
            {'name': name},
          );
          if (bytes == null) throw const FormatException('原始分卷缺失，未导入');
          totalBytes += bytes.length;
          if (totalBytes > 128 * 1024 * 1024) {
            throw const FormatException('采集分卷总量超过 128 MB，未导入');
          }
          partsBytes.add(bytes);
        }
      }
      final nativePreview = await rust.fanqiePrepareImportNative(
        sourcesJson: sourcesJson,
        partsBytes: partsBytes,
      );
      records = (jsonDecode(nativePreview.recordsJson) as List)
          .cast<Map<String, dynamic>>();
      skipped = nativePreview.skipped;
      shelfIds = nativePreview.shelfIds.toSet();
      shelfGroupNames = nativePreview.shelfGroupNames.toSet();
      shelfBookGroups = (jsonDecode(nativePreview.shelfBookGroupsJson) as Map)
          .map((key, value) => MapEntry('$key', '$value'));
      hasShelfSource = nativePreview.hasShelfSource;
      shelfSourceFailed = nativePreview.shelfSourceFailed;
    } else {
      final parser = FanqieLibraryImport();
      await visitSources(parser.addSource);
      records = parser.records;
      skipped = parser.skipped;
      shelfIds = parser.shelfIds;
      shelfGroupNames = parser.shelfGroupNames;
      shelfBookGroups = parser.shelfBookGroups;
      hasShelfSource = parser.hasShelfSource;
      shelfSourceFailed = parser.shelfSourceFailed;
    }
    if (records.length > 10000) throw const FormatException('作品超过 10000 本，未导入');
    var matched = 0;
    var unresolved = 0;
    final withChapterIndexes = [
      for (var i = 0; i < records.length; i++)
        if (records[i]['chapterId'] != null) i,
    ];
    checkCancelled();
    if (withChapterIndexes.length > 200) {
      // Stable chapter IDs are sufficient for the reader to restore progress
      // when the current directory still contains the same chapter. Avoid
      // downloading thousands of full directories before a large import can be
      // confirmed; each book resolves its saved ID when opened.
      unresolved = withChapterIndexes.length;
      progress('已保留 ${withChapterIndexes.length} 本阅读进度，打开书籍时按章节记录定位');
    } else {
      final load = directoryLoader ?? ApiClient.instance.directoryChapters;
      await ApiClient.instance.withCancellation(request, () async {
        // Small imports retain immediate chapter previews, with at most eight
        // directory requests in flight and no requests for books without progress.
        const maxConcurrent = 8;
        var next = 0;
        var completed = 0;
        var lastReported = -1;
        (Object, StackTrace)? failure;
        void reportProgress() {
          final target =
              completed == 1 || completed == withChapterIndexes.length
              ? completed
              : completed - (completed % 10);
          if (target <= lastReported) return;
          lastReported = target;
          progress(
            '正在匹配阅读章节（已完成 $completed/${withChapterIndexes.length} 本，'
            '已匹配 $matched 本）',
          );
        }

        if (withChapterIndexes.isNotEmpty) {
          lastReported = 0;
          progress('正在匹配阅读章节（已完成 0/${withChapterIndexes.length} 本）');
        }
        Future<void> worker() async {
          while (failure == null) {
            final slot = next++;
            if (slot >= withChapterIndexes.length) return;
            final index = withChapterIndexes[slot];
            try {
              checkCancelled();
              final record = records[index];
              final chapters = (await load(
                record['id'] as String,
              )).expand((volume) => volume).toList();
              final bool resolved;
              if (RustLib.instance.initialized) {
                final raw = await rust.fanqieResolveChapterNative(
                  recordJson: jsonEncode(record),
                  chaptersJson: jsonEncode([
                    for (final ch in chapters)
                      {'item_id': ch.itemId, 'title': ch.title},
                  ]),
                );
                final decoded = jsonDecode(raw) as Map<String, dynamic>;
                resolved = decoded['matched'] == true;
                final updated = decoded['record'];
                if (updated is Map<String, dynamic>) {
                  records[index] = updated;
                }
              } else {
                resolved = resolveFanqieChapter(record, chapters);
              }
              if (resolved) {
                matched++;
              } else {
                unresolved++;
              }
              completed++;
              reportProgress();
            } on BackendRequestAborted catch (error, stack) {
              failure ??= (error, stack);
              return;
            } catch (error, stack) {
              // Keep the stable chapter ID. The normal reader resolves it again
              // against the current directory when this book is opened. FRB
              // Result<_, String> errors arrive as raw Strings, not Exceptions.
              if (error is! Exception && error is! String) rethrow;
              AppLog.w(
                'fanqie_import',
                '匹配章节失败，保留章节 ID 等待打开时重试',
                error: error,
                stack: stack,
              );
              unresolved++;
              completed++;
              reportProgress();
            }
          }
        }

        await Future.wait([for (var i = 0; i < maxConcurrent; i++) worker()]);
        if (failure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }
      });
    }
    checkCancelled();
    return FanqieImportPreview(
      records,
      matched,
      unresolved,
      skipped,
      shelfIds: shelfIds,
      shelfGroupNames: shelfGroupNames,
      shelfBookGroups: shelfBookGroups,
      hasShelfSource: hasShelfSource,
      shelfSourceFailed: shelfSourceFailed,
    );
  }

  Future<({int shelf, int history, int groups, int assignments})> merge(
    FanqieImportPreview preview,
  ) async {
    final shelfRecords = preview.shelfRecords;
    if (shelfRecords.isNotEmpty && !ShelfStore.instance.isReady) {
      throw StateError('书架尚未初始化');
    }
    final assignments = {
      for (final book in shelfRecords)
        ShelfIdentity.contentKeyFor(
          book['kind'] as String,
          book['id'] as String,
        ): ?preview.shelfBookGroups[FanqieLibraryImport.shelfKeyOf(book)],
    };
    final names = {...preview.shelfGroupNames, ...assignments.values};
    if (names.isNotEmpty && !ShelfGroupStore.instance.isReady) {
      throw StateError('书架分类尚未初始化');
    }
    final history = await LibraryStore.instance.mergeFanqie(
      preview.historyRecords,
    );
    final shelf = shelfRecords.isEmpty
        ? 0
        : await ShelfStore.instance.mergeFanqie([
            for (final record in shelfRecords)
              ShelfRecord(
                item: MediaItem(
                  id: record['id'] as String,
                  title: (record['title'] as String).isEmpty
                      ? '未知作品'
                      : record['title'] as String,
                  cover: record['cover'] as String,
                  author: record['author'] as String,
                  ep: record['ep'] as String? ?? '',
                  kind: record['kind'] as String,
                  badge: '',
                ),
                addedAt: DateTime.fromMillisecondsSinceEpoch(
                  record['time'] as int,
                ),
              ),
          ]);
    // Reuse the fill-only merge: local assignments (including explicit
    // unfiled) win. Stable ids also keep deleted imported groups deleted.
    if (names.isEmpty) {
      return (shelf: shelf, history: history, groups: 0, assignments: 0);
    }
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法生成书架分组标识');
    }
    final ids = <String, String>{};
    for (final name in names) {
      ids[name] = await rust.fanqieGroupIdNative(name: name);
    }
    final merged = await ShelfGroupStore.instance.mergeBackup({
      'version': 1,
      'groups': {
        for (final entry in ids.entries)
          entry.value: {'name': entry.key, 'at': 0},
      },
      'assignments': {
        for (final entry in assignments.entries)
          entry.key: {'group': ids[entry.value], 'at': 0},
      },
    });
    return (
      shelf: shelf,
      history: history,
      groups: merged.groups,
      assignments: merged.assignments,
    );
  }
}
