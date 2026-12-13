// 本地接口服务台（fqapp 专有功能，上游没有对应页面）。
//
// One console built on the ported Wenku8 `ArchiveFeaturePage` surfaces
// (`ContentPanel`, `GlassTextButton`). The backend probe, copy behaviour and
// `SettingsArchivePage` shell (which also drops the back affordance in the
// Windows right pane) are shared with the other settings pages.

import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/backend_service.dart';
import '../services/desktop_platform.dart';
import '../services/linux_platform.dart';
import '../widgets/settings/core_proxy_settings_panel.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'log_viewer_page.dart';

/// Local API service console.
///
/// The backend exposes a read-only HTTP API on loopback so external readers
/// (Legado book sources, local tooling) can consume it. There is no built-in
/// Web UI any more: this page is the only place the interface is described.
///
/// Deliberately short. Three things matter here — is it running, what address
/// do I paste elsewhere, and let me check that address actually answers. The
/// endpoint list is a reference, so it stays collapsed until asked for.
class ApiServicePage extends StatefulWidget {
  const ApiServicePage({super.key});

  @override
  State<ApiServicePage> createState() => _ApiServicePageState();
}

class _ApiServicePageState extends State<ApiServicePage> {
  String _status = '';
  bool _checking = false;
  bool _showEndpoints = false;

  /// Device-pool size reported by `/health`; null until the first answer.
  int? _devices;

  /// Result of the manual connectivity check, null when never run.
  String? _probeResult;
  bool _probeOk = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  String get _base {
    final base = BackendService.instance.baseUrl;
    return base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  }

  /// Reads `/health` once and keeps both the verdict and the device count.
  ///
  /// The count is the only real signal `/health` carries, so showing「运行中」
  /// alone threw it away. It does not touch upstream or the device pool's
  /// rotating budget, which is why the probe uses it instead of a search.
  Future<void> _refresh() async {
    if (_checking) return;
    setState(() => _checking = true);
    int? devices;
    var ok = false;
    try {
      final base = BackendService.instance.baseUrl;
      final response = await BackendService.instance.transport.send(
        'GET',
        Uri.parse('$base/health'),
        timeout: const Duration(seconds: 3),
      );
      if (response.statusCode == 200) {
        ok = true;
        try {
          final decoded = jsonDecode(utf8.decode(response.body));
          if (decoded is Map && decoded['devices'] is num) {
            devices = (decoded['devices'] as num).toInt();
          }
        } catch (_) {
          // A body we cannot parse still proves the listener answered.
        }
      }
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _status = ok ? '运行中' : '已停止';
      _devices = devices;
      _checking = false;
    });
  }

  /// Explicit self-test: reports what the client actually got back.
  ///
  /// [refresh] keeps the row's own state quiet; this one is a deliberate action
  /// so it is allowed to say "通了 / 不通" out loud.
  Future<void> _probe() async {
    if (_checking) return;
    setState(() => _checking = true);
    String result;
    var ok = false;
    try {
      final base = BackendService.instance.baseUrl;
      final response = await BackendService.instance.transport.send(
        'GET',
        Uri.parse('$base/health'),
        timeout: const Duration(seconds: 5),
      );
      ok = response.statusCode == 200;
      result = ok ? '通了 · HTTP 200' : '返回 HTTP ${response.statusCode}';
      if (ok) {
        try {
          final decoded = jsonDecode(utf8.decode(response.body));
          if (decoded is Map && decoded['devices'] is num) {
            result =
                '通了 · HTTP 200 · ${(decoded['devices'] as num).toInt()} 个设备';
          }
        } catch (_) {}
      }
    } catch (error) {
      result = '不通 · $error';
    }
    if (!mounted) return;
    setState(() {
      _probeOk = ok;
      _probeResult = result;
      _checking = false;
    });
    await _refresh();
  }

  Future<void> _copy(String label, String value) async {
    if (value.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制$label')));
  }

  Widget _proxySettingsPanel() => CoreProxySettingsPanel(
    applyChanges: () async {
      await BackendService.instance.restartForConfiguration();
      if (mounted) await _refresh();
    },
  );

  /// Endpoint reference: name, relative path, one-line purpose.
  static const _endpoints = <(String, String, String)>[
    ('搜索', '/api/v1/search/fanqie?query=', '替换为关键词'),
    ('详情', '/api/v1/books/{book_id}', '书名、作者、简介、封面'),
    ('目录', '/api/v1/books/{book_id}/directory', '章节列表'),
    ('正文', '/api/v1/chapters/{item_id}', '章节正文与插图'),
  ];

  @override
  Widget build(BuildContext context) {
    return SettingsArchivePage(
      title: '本地接口',
      code: 'SYSTEM / LOCAL API',
      child: _buildArchive(context),
    );
  }

  Widget _buildArchive(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final healthy = _status == '运行中';
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          key: const ValueKey('api-service-list'),
          padding: featurePadding(context),
          children: [
            // 状态：一行说完「跑没跑 + 几个设备 + 要不要再测一次」。
            ContentPanel(
              child: Row(
                children: [
                  Container(
                    key: const ValueKey('api-status-dot'),
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      // 运行中的状态点跟随主题前景色：墨水屏退化为纯黑。
                      color: healthy
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AppText(
                      _devices == null ? _status : '$_status · $_devices 个设备',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  GlassTextButton(
                    onPressed: _checking ? null : _probe,
                    compact: true,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_checking)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        else
                          const ArchiveIcon(
                            CupertinoIcons.waveform_path_ecg,
                            size: 16,
                          ),
                        const SizedBox(width: 6),
                        const AppText('自测'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_probeResult != null)
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 8),
                child: AppText(
                  _probeResult!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: _probeOk ? scheme.onSurface : scheme.error,
                  ),
                ),
              ),

            // 只有本机回环地址：接口不对外暴露。
            const SizedBox(height: 14),
            ContentPanel(
              key: const ValueKey('api-network-card'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _archiveAddressRow(label: '地址', value: _base),
                  const SizedBox(height: 4),
                  const SettingsHint('仅本机可访问（127.0.0.1）。', fontSize: 12),
                ],
              ),
            ),

            if (isWindowsDesktop || isLinuxDesktop) ...[
              const SizedBox(height: 14),
              _proxySettingsPanel(),
            ],

            // 接口是参考信息，默认收起；要用的人自己点开。
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: GlassTextButton(
                compact: true,
                onPressed: () =>
                    setState(() => _showEndpoints = !_showEndpoints),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ArchiveIcon(
                      _showEndpoints
                          ? CupertinoIcons.chevron_down
                          : CupertinoIcons.chevron_right,
                      size: 15,
                    ),
                    const SizedBox(width: 6),
                    AppText(_showEndpoints ? '隐藏接口' : '查看可用接口'),
                  ],
                ),
              ),
            ),
            if (_showEndpoints)
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < _endpoints.length; i++) ...[
                      if (i > 0) const Divider(height: 18),
                      _archiveEndpointRow(
                        name: _endpoints[i].$1,
                        path: _endpoints[i].$2,
                        hint: _endpoints[i].$3,
                      ),
                    ],
                    const SizedBox(height: 10),
                    const SettingsHint(
                      '路径拼在上面的地址后面；{ } 内是变量，需替换成实际 ID。',
                      fontSize: 12,
                    ),
                  ],
                ),
              ),

            const SizedBox(height: 14),
            ContentPanel(
              padding: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: SettingsLinkRow(
                  icon: CupertinoIcons.doc_plaintext,
                  title: '运行日志',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const LogViewerPage()),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Archive address line (Wenku8 row vocabulary).
  Widget _archiveAddressRow({required String label, required String value}) {
    final scheme = Theme.of(context).colorScheme;
    return JellyTapSurface(
      onTap: value.isEmpty ? null : () => _copy('地址', value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: AppText(
                label,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: AppText(
                value.isEmpty ? '等待服务启动' : value,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ),
            ArchiveIcon(
              CupertinoIcons.doc_on_doc,
              size: 15,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  /// Archive endpoint line (Wenku8 row vocabulary).
  Widget _archiveEndpointRow({
    required String name,
    required String path,
    required String hint,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return JellyTapSurface(
      onTap: () => _copy(name, '$_base$path'),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppText(
                  name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: AppText(
                    'GET',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            AppText(path, style: const TextStyle(fontFamily: 'monospace')),
            AppText(
              hint,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
