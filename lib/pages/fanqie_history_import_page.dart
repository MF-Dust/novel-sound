import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/fanqie_library_capture.dart';
import '../services/app_log.dart';
import '../services/backend_transport.dart';
import '../services/fanqie_account_service.dart';
import '../services/fanqie_history_import_service.dart';
import '../services/fanqie_library_capture_service.dart';
import '../services/fanqie_library_import_service.dart';
import '../services/linux_platform.dart';
import '../services/user_facing_error.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/wenku/wenku_ui.dart';

class FanqieHistoryImportPage extends StatefulWidget {
  const FanqieHistoryImportPage({super.key});

  @override
  State<FanqieHistoryImportPage> createState() =>
      _FanqieHistoryImportPageState();
}

class _FanqieHistoryImportPageState extends State<FanqieHistoryImportPage> {
  final _service = FanqieHistoryImportService();
  final _collector = FanqieLibraryCaptureService();
  FanqieLibraryCapture? _capture;
  final _libraryImporter = FanqieLibraryImportService();
  FanqieImportPreview? _libraryPreview;
  String? _captureProgress;
  BackendRequest? _request;
  bool _error = false;
  bool _loadingLatest = true;
  String _previewSource = '最近采集';
  bool _busy = false;
  String? _message;

  /// Expanded state of the capture details block; the page owns it so a
  /// scroll-out does not collapse the block.
  bool _captureExpanded = false;
  final _previewKey = GlobalKey();
  final _messageKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (isLinuxDesktop) {
      _loadingLatest = false;
    } else {
      unawaited(_loadLatest());
    }
  }

  @override
  void dispose() {
    _cancelRead();
    super.dispose();
  }

  void _cancelRead() {
    if (_request == null) return;
    _request!.cancel();
    unawaited(_service.cancelLogin());
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = false;
    });
    try {
      await action();
    } catch (error, stack) {
      final cancelled = error is BackendRequestAborted && !error.timedOut;
      if (!cancelled) {
        AppLog.w('fanqie_import', '番茄导入操作未完成', error: error, stack: stack);
      }
      if (!mounted) return;
      setState(() {
        _error = true;
        _message = switch (error) {
          FormatException() => error.message,
          BackendRequestAborted(timedOut: true) => '操作超时，请检查网络后重试。',
          BackendRequestAborted() => '读取已取消，未导入本机',
          MissingPluginException() =>
            isLinuxDesktop
                ? '当前环境无法选择文件，请检查桌面文件选择器后重试'
                : '当前环境不支持此操作，请使用 Android 应用',
          // Never display raw platform/network exceptions containing account data.
          PlatformException() =>
            isLinuxDesktop ? '文件操作未完成，请重试' : '登录或文件操作未完成，请重试',
          _ when isNetworkOrTimeoutError(error) =>
            '网络连接异常，请检查网络后重试。若正在合并，部分记录可能已写入，可重复导入。',
          _ =>
            isLinuxDesktop
                ? '文件读取或导入未完成，请检查文件后重试。若正在合并，部分记录可能已写入，可重复导入。'
                : '操作未完成，请稍后重试。若正在合并，部分记录可能已写入，可重复导入。',
        };
      });
    } finally {
      _request = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _captureProgress = null;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final target =
              (_message != null ? _messageKey : _previewKey).currentContext;
          if (target != null) {
            unawaited(
              Scrollable.ensureVisible(
                target,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                alignment: .1,
              ),
            );
          }
        });
      }
    }
  }

  Future<void> _collect() => _run(() async {
    setState(() {
      _libraryPreview = null;
      _captureProgress = '等待你在官方页面完成登录';
    });
    final request = BackendRequest();
    _request = request;
    final scheme = Theme.of(context).colorScheme;
    final capture = await _collector.collect(request, (message) {
      if (mounted) setState(() => _captureProgress = message);
    }, dark: scheme.brightness == Brightness.dark);
    if (mounted) {
      setState(() {
        if (capture != null) _capture = capture;
        _captureProgress = null;
      });
    }
    if (capture == null || capture.sources.isEmpty) {
      if (mounted) setState(() => _message = '采集已取消，未保存新文件');
      return;
    }
    // Keep the in-memory result available for export even if private storage
    // fails. A partial capture is useful evidence and never merges itself.
    try {
      final saved = await _collector.save(capture);
      if (mounted) {
        setState(
          () => _message = saved ? '书架数据已保存，解析后即可预览并导入' : '本机保存未完成，当前数据仍可导出',
        );
      }
    } on PlatformException {
      if (mounted) setState(() => _message = '本机保存失败，当前数据仍可导出');
    }
  });

  Future<void> _pick() => _run(() async {
    setState(() => _libraryPreview = null);
    final preview = await _service.pickFile();
    if (!mounted) return;
    setState(() {
      if (preview == null) {
        _message = '已取消选择';
      } else {
        _previewSource = '历史文件';
        _libraryPreview = FanqieImportPreview(
          [
            for (final record in preview.validated.history)
              {
                ...record,
                'author': record['author'] ?? '',
                'fanqieImported': true,
              },
          ],
          0,
          0,
          preview.sourceCount - preview.validated.history.length,
          shelfIds: const {},
        );
      }
    });
  });

  Future<void> _resumeMetadata() => _run(() async {
    final seed = _capture;
    if (seed == null) return;
    setState(() => _libraryPreview = null);
    final request = BackendRequest();
    _request = request;
    final capture = await _collector.completeMetadata(seed, request, (message) {
      if (mounted) setState(() => _captureProgress = message);
    });
    if (mounted) setState(() => _capture = capture);
    final saved = await _collector.save(capture);
    if (mounted) {
      setState(
        () => _message = saved ? '补取结果已保存，可导出完整分卷包；未修改本机书架' : '保存未完成，请先导出当前结果',
      );
    }
  });

  Future<void> _prepareLibrary() => _run(() async {
    final capture = _capture;
    if (capture == null) return;
    setState(() => _libraryPreview = null);
    final request = BackendRequest();
    _request = request;
    final preview = await _libraryImporter.prepare(capture, request, (message) {
      if (mounted) setState(() => _captureProgress = message);
    });
    if (mounted) {
      setState(() {
        _libraryPreview = preview;
        _previewSource = '番茄书架';
      });
    }
  });

  Future<void> _mergeLibrary() => _run(() async {
    final preview = _libraryPreview;
    if (preview == null) return;
    final result = await _libraryImporter.merge(preview);
    if (mounted) {
      setState(() {
        _libraryPreview = null;
        _message = result.shelf > 0
            ? '已合并书架 ${result.shelf} 本、历史 ${result.history} 本；'
                  '保留较新的本机阅读位置。重复导入不会产生重复书籍。'
            : '已合并历史 ${result.history} 本（未新增书架）；'
                  '保留较新的本机阅读位置。重复导入不会产生重复书籍。';
      });
    }
  });

  String _previewSummary(FanqieImportPreview parsed) {
    final history = parsed.historyCount;
    if (_previewSource == '历史文件') {
      return '历史文件仅包含阅读记录，将 $history 本导入浏览历史，'
          '不加入书架；保留较新的本机阅读位置。';
    }
    if (parsed.shelfCount == 0 && parsed.shelfSourceFailed) {
      return '书架接口未能采集成功，本次仅将 $history 本导入浏览历史，'
          '不写入书架；保留较新的本机阅读位置。';
    }
    if (parsed.shelfCount == 0) {
      return '未采集到书架作品，本次仅将 $history 本导入浏览历史；'
          '保留较新的本机阅读位置。';
    }
    return '将 ${parsed.shelfCount} 本小说或听书加入本机书架，'
        '$history 本小说加入浏览历史，保留较新的本机阅读位置。';
  }

  String _mergeButtonLabel(FanqieImportPreview parsed) => parsed.shelfCount > 0
      ? '导入书架 ${parsed.shelfCount} 本、历史 ${parsed.historyCount} 本'
      : '导入 ${parsed.historyCount} 本到浏览历史';

  Future<void> _loadLatest() async {
    try {
      final capture = await _collector.latest();
      if (mounted) setState(() => _capture = capture);
    } on Exception {
      // The online and file paths stay available if no private capture exists.
    } finally {
      if (mounted) setState(() => _loadingLatest = false);
    }
  }

  Future<void> _logout() => _run(() async {
    await FanqieAccountService.instance.logout();
    if (mounted) setState(() => _message = '已退出本应用中的番茄网页登录，已采集的数据仍保留');
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final parsed = _libraryPreview;
    final capture = _capture;
    final enabled = !_busy && !_loadingLatest;
    final muted = TextStyle(
      fontSize: 13,
      height: 1.7,
      color: scheme.onSurfaceVariant,
    );
    final subtle = muted.copyWith(fontSize: 12, color: scheme.onSurfaceVariant);
    final captureInfo =
        '${capture?.received ?? 0} 个响应已保存 · 无需重新登录'
        '${capture != null && capture.stopReason.isNotEmpty ? ' · 部分采集' : ''}';
    final content = <Widget>[
      SettingsHeading(
        title: '书架和进度，一起带回来',
        subtitle: isLinuxDesktop
            ? 'Linux 仅支持导入已保存的番茄历史 JSON，预览后合并到本机浏览历史。'
            : '导入账号书架的小说和听书；仅小说写入浏览历史。',
      ),
      const SizedBox(height: 24),
      const SettingsSection(
        key: ValueKey('fanqie-sources-section'),
        title: '选择导入来源',
        code: 'MIGRATION / SOURCE',
      ),
      const SizedBox(height: 14),
      SettingsCard(
        archiveDividers: false,
        children: [
          if (!isLinuxDesktop)
            SettingsActionRow(
              key: const ValueKey('fanqie-collect'),
              title: '从番茄账号读取',
              enabled: enabled,
              onPressed: _collect,
            ),
          SettingsActionRow(
            key: const ValueKey('fanqie-pick'),
            title: '从历史文件导入',
            enabled: enabled,
            onPressed: _pick,
          ),
        ],
      ),
      if (_loadingLatest)
        const Padding(
          padding: EdgeInsets.only(top: 20),
          child: LinearProgressIndicator(minHeight: 2),
        ),
      if (_busy) ...[
        const SizedBox(height: 20),
        ContentPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: AppText(
                  _captureProgress ?? '正在处理，请稍候…',
                  style: muted.copyWith(fontSize: 13),
                ),
              ),
              const SizedBox(height: 10),
              const LinearProgressIndicator(minHeight: 2),
              if (_request != null)
                GlassTextButton(
                  onPressed: _cancelRead,
                  child: const AppText('取消读取'),
                ),
            ],
          ),
        ),
      ],
      if (capture != null) ...[
        const SizedBox(height: 28),
        const SettingsSection(title: '最近一次采集', code: 'MIGRATION / CAPTURED'),
        const SizedBox(height: 14),
        SettingsCard(
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: AppText(captureInfo, style: muted.copyWith(fontSize: 13)),
            ),
            SettingsActionRow(
              key: const ValueKey('fanqie-use-capture'),
              title: '使用已保存的书架数据',
              enabled: enabled,
              onPressed: _prepareLibrary,
            ),
            _captureDetails(capture, muted: muted),
          ],
        ),
      ],
      if (parsed != null) ...[
        const SizedBox(height: 28),
        SettingsSection(
          key: _previewKey,
          title: '导入预览 · $_previewSource',
          code: 'MIGRATION / PREVIEW',
          subtitle: parsed.records.isEmpty
              ? ''
              : '共 ${parsed.records.length} 本',
        ),
        const SizedBox(height: 14),
        SettingsCard(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsStats(
                  values: {
                    '加入书架': parsed.shelfCount,
                    '加入历史': parsed.historyCount,
                    '章节已定位': parsed.matched,
                    '待重试': parsed.unresolved,
                  },
                ),
                const SizedBox(height: 14),
                Text(
                  _previewSummary(parsed),
                  style: muted.copyWith(fontSize: 13),
                ),
                const SizedBox(height: 8),
                Text('未取得章节的作品从头开始；已定位的作品从对应章节开头续读。', style: subtle),
                const SizedBox(height: 16),
              ],
            ),
            for (final record in parsed.previewRecords.take(6))
              _recordRow(
                record,
                inShelf: parsed.shelfIds.contains(record['id']),
              ),
            if (parsed.records.length > 6)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(
                  parsed.shelfCount > 0
                      ? '仅展示前 6 本（书架优先），导入包含书架 ${parsed.shelfCount} 本、历史 ${parsed.historyCount} 本'
                      : '仅展示前 6 本，导入包含全部 ${parsed.records.length} 本浏览历史',
                  style: subtle,
                ),
              ),
            SettingsAction(
              key: const ValueKey('fanqie-merge'),
              label: _mergeButtonLabel(parsed),
              onPressed: enabled && parsed.records.isNotEmpty
                  ? _mergeLibrary
                  : null,
            ),
          ],
        ),
      ],
      if (_message case final message?) ...[
        const SizedBox(height: 20),
        KeyedSubtree(
          key: _messageKey,
          child: SettingsMessage(message: message, error: _error),
        ),
      ],
      const SizedBox(height: 24),
      Text(
        isLinuxDesktop
            ? 'Linux 仅支持历史 JSON 文件导入，不支持账号读取或最近采集。选择文件后先预览，确认后才合并到本机。'
            : '只读取番茄数据，不向账号写入。网页登录状态保存在本应用中，可在右上角退出；'
                  '导出文件不含登录凭证。',
        style: subtle,
      ),
    ];
    return PopScope(
      canPop: !_busy,
      child: SettingsArchivePage(
        title: '导入番茄书架',
        code: 'MIGRATION / FANQIE',
        actions: [if (!isLinuxDesktop) _loginActions(enabled)],
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              key: const ValueKey('fanqie-import-scroll'),
              padding: featurePadding(context),
              children: content,
            ),
          ),
        ),
      ),
    );
  }

  /// 采集详情：来源统计与补齐/导出操作。
  Widget _captureDetails(
    FanqieLibraryCapture capture, {
    required TextStyle muted,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return SettingsDisclosure(
      key: const ValueKey('fanqie-capture-details'),
      title: '采集详情与文件',
      expanded: _captureExpanded,
      onExpandedChanged: (value) => setState(() => _captureExpanded = value),
      children: [
        if (capture.stopReason.isNotEmpty)
          SettingsMessage(message: capture.stopReason, error: true),
        Text(
          '已保存 ${capture.parts.length} 个分卷，失败 ${capture.failed} 个响应。'
          '响应数量不是书籍数量。',
          style: muted.copyWith(fontSize: 12),
        ),
        for (final group in _captureSummary(capture).entries)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    group.key,
                    style: TextStyle(color: scheme.onSurface, fontSize: 12),
                  ),
                ),
                Flexible(
                  child: Text(
                    group.value,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            SettingsAction(
              label: '补齐书籍资料',
              compact: true,
              onPressed: _busy ? null : _resumeMetadata,
            ),
            SettingsAction(
              label: '导出原始数据',
              compact: true,
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      final saved = await _collector.export(capture);
                      if (mounted) {
                        setState(
                          () => _message = saved ? '原始数据文件已导出' : '已取消导出',
                        );
                      }
                    }),
            ),
          ],
        ),
      ],
    );
  }

  static String _recordKey(Map<String, dynamic> record) =>
      '${record['id'] ?? record['bookId'] ?? identityHashCode(record)}';

  Widget _recordRow(Map<String, dynamic> record, {required bool inShelf}) {
    final scheme = Theme.of(context).colorScheme;
    final title = (record['title'] as String).isEmpty
        ? '未注明书名'
        : record['title'] as String;
    final chapter =
        record['ep'] as String? ??
        (record['chapterId'] == null ? '未取得阅读章节' : '打开时重新匹配章节');
    final subtitle = '${inShelf ? '书架 + 历史 · ' : '仅历史 · '}$chapter';
    return Padding(
      key: ValueKey('fanqie-record-${_recordKey(record)}'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          _cover(
            record,
            soft: scheme.surfaceContainerHighest,
            icon: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: scheme.onSurface, fontSize: 14),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _loginActions(bool enabled) => PopupMenuButton<String>(
    enabled: enabled,
    tooltip: '登录管理',
    onSelected: (_) => _logout(),
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'logout', child: Text('退出网页登录')),
    ],
  );

  Widget _cover(
    Map<String, dynamic> record, {
    required Color soft,
    required Color icon,
  }) => ClipRRect(
    borderRadius: BorderRadius.circular(5),
    child: SizedBox(
      width: 34,
      height: 46,
      child: (record['cover'] as String? ?? '').isEmpty
          ? ColoredBox(
              color: soft,
              child: Icon(LucideIcons.book_open, color: icon, size: 18),
            )
          : Image.network(
              record['cover'] as String,
              cacheWidth: (34 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => ColoredBox(
                color: soft,
                child: Icon(LucideIcons.book_open, color: icon, size: 18),
              ),
            ),
    ),
  );

  Map<String, String> _captureSummary(FanqieLibraryCapture capture) {
    const labels = {
      'shelf_list': '书架列表',
      'shelf_info': '书架完整信息',
      'history': '阅读历史',
      'progress_list': '进度列表',
      'progress_batch': '按作品查询进度',
      'folder_list': '文件夹列表',
      'folder_detail': '文件夹内容',
      'topping': '置顶信息',
      'tabs': '书架标签',
      'book_detail': '书籍详情',
    };
    return {
      for (final entry in labels.entries)
        entry.value: [
          for (final status in ['received', 'failed', 'incomplete'])
            '${{'received': '收到', 'failed': '失败', 'incomplete': '分页未完成'}[status]} '
                '${capture.sources.where((s) => s['resource'] == entry.key && s['status'] == status).length}',
        ].join(' / '),
    };
  }
}
