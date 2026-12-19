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
    var done = 0;
    final load = directoryLoader ?? ApiClient.instance.directoryChapters;
    await ApiClient.instance.withCancellation(request, () async {
      // 有界并发：最多 4 个目录请求同时在途，避免对一万本书一次性发起请求
      // 风暴，同时比原来的串行快一个数量级。第一个请求失败（取消或超时）后
      // 不再领取新书，等在途请求收尾再把错误抛给调用方。
      const maxConcurrent = 4;
      var next = 0;
      (Object, StackTrace)? failure;
      Future<void> worker() async {
        while (failure == null) {
          final index = next++;
          if (index >= records.length) return;
          try {
            checkCancelled();
            final record = records[index];
            progress('解析作品 ${++done}/${records.length}，已匹配 $matched 个章节');
            final chapterId = record['chapterId'];
            if (chapterId == null) continue;
            final chapters = (await load(
              record['id'] as String,
            )).expand((volume) => volume).toList();
            final bool resolved;
            if (RustLib.instance.initialized) {
              final raw = await rust.fanqieResolveChapterNative(
                recordJson: jsonEncode(record),
                chaptersJson: jsonEncode([
                  for (final ch in chapters)
                    {'itemId': ch.itemId, 'title': ch.title},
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
          } on BackendRequestAborted catch (error, stack) {
            failure ??= (error, stack);
            return;
          } on Exception {
            // Keep the stable chapter ID. The normal reader resolves it again
            // against the current directory when this book is opened.
            unresolved++;
          }
        }
      }

      await Future.wait([for (var i = 0; i < maxConcurrent; i++) worker()]);
      if (failure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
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
