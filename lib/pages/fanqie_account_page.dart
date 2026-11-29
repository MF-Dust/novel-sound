import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/backend_transport.dart';
import '../services/fanqie_account_service.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Official-account login and pull-only shelf sync.
///
/// The login page is the same official WebView the import flow uses. A sync
/// reuses the fixed read-only capture and merge pipeline: it adds and refreshes
/// local shelf/history entries, keeps the newer local reading position, and
/// never writes to the account.
class FanqieAccountPage extends StatefulWidget {
  const FanqieAccountPage({super.key, this.service});

  /// Test seam; production uses the shared singleton.
  @visibleForTesting
  final FanqieAccountService? service;

  @override
  State<FanqieAccountPage> createState() => _FanqieAccountPageState();
}

class _FanqieAccountPageState extends State<FanqieAccountPage> {
  late final FanqieAccountService _service =
      widget.service ?? FanqieAccountService.instance;

  BackendRequest? _request;
  bool _checking = true;
  bool _busy = false;
  String? _progress;
  String? _message;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  Future<void> _initialize() async {
    await _service.initialize();
    if (mounted && _service.available) {
      await _service.refreshSession();
    }
    if (mounted) setState(() => _checking = false);
  }

  bool get _working => _busy || _service.busy;

  void _notice(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _error = error;
    });
  }

  Future<void> _login() async {
    if (_working) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = false;
    });
    try {
      final scheme = Theme.of(context).colorScheme;
      final ok = await _service.login(
        dark: scheme.brightness == Brightness.dark,
        eink: HomePalette.of(context).eink,
      );
      if (!mounted) return;
      if (!ok) {
        _notice('已取消登录，本机数据没有变化。');
        return;
      }
      // Release the login guard before the sync guard checks it.
      setState(() => _busy = false);
      _notice('已登录番茄账号，正在同步书架与阅读进度…');
      await _sync();
    } on MissingPluginException {
      _notice('当前平台不支持番茄账号登录。', error: true);
    } on PlatformException {
      _notice('登录窗口未能打开，请稍后重试。', error: true);
    } catch (_) {
      _notice('登录未完成，请检查网络后重试。', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sync() async {
    if (_working) return;
    final request = BackendRequest();
    _request = request;
    setState(() {
      _progress = '正在读取番茄账号…';
      _message = null;
      _error = false;
    });
    try {
      final summary = await _service.sync(
        request: request,
        progress: (message) {
          if (mounted) setState(() => _progress = message);
        },
      );
      if (!mounted) return;
      _notice(_summaryMessage(summary), error: summary.shelfSourceFailed);
    } on FanqieNotLoggedInException {
      _notice('登录已过期，请重新登录番茄账号。', error: true);
    } on BackendRequestAborted {
      _notice('同步已取消，未完成的数据没有写入。', error: true);
    } on FormatException catch (error) {
      _notice(error.message, error: true);
    } on PlatformException {
      _notice('同步未完成，请稍后重试。', error: true);
    } catch (_) {
      _notice('同步未完成，请检查网络后重试。', error: true);
    } finally {
      _request = null;
      if (mounted) setState(() => _progress = null);
    }
  }

  void _cancel() {
    _request?.cancel();
    _notice('正在取消同步…');
  }

  Future<void> _logout() async {
    if (_working) return;
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '退出番茄账号',
      message: '会清除本应用内的番茄网页登录状态；已同步到本机的书架和历史不会删除。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _service.logout();
    _notice('已退出番茄账号，本机书架和历史保持不变。');
  }

  String _summaryMessage(FanqieSyncSummary summary) {
    final parts = <String>[];
    if (summary.shelfSourceFailed) {
      parts.add('书架接口未成功，本次只合并了阅读历史');
    } else if (summary.shelf > 0) {
      parts.add('书架 ${summary.shelf} 本');
    }
    if (summary.history > 0) parts.add('历史 ${summary.history} 本');
    if (parts.isEmpty) parts.add('没有发现新的书架或历史记录');
    final suffix = summary.unresolved > 0
        ? '；${summary.unresolved} 本暂未匹配到章节，打开时会重新匹配'
        : '';
    return '同步完成：${parts.join('，')}$suffix。保留较新的本机阅读位置。';
  }

  String _lastSyncText() {
    final last = _service.lastSync;
    if (last == null) return '还没有同步过';
    final local = last.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '上次同步：${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) => _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final loggedIn = _service.loggedIn;
    final summary = _service.lastSummary;
    final working = _working;
    final content = <Widget>[
      SettingsHeading(
        icon: LucideIcons.user_round,
        title: '登录番茄，书架跟着来',
        subtitle: _service.available
            ? '登录官方账号后，把账号书架、阅读历史和进度同步到本机。只读取，不向账号写入。'
            : '当前平台没有官方登录窗口；可在“备份与导入”里导入已保存的番茄历史文件。',
      ),
      const SizedBox(height: 24),
      SettingsSection(title: '账号', code: 'ACCOUNT / SESSION'),
      const SizedBox(height: 14),
      _statusCard(loggedIn: loggedIn, checking: _checking),
      if (_service.available) ...[
        const SizedBox(height: 14),
        SettingsCard(
          children: [
            if (!loggedIn)
              SettingsActionRow(
                icon: CupertinoIcons.person_crop_circle,
                classicIcon: LucideIcons.log_in,
                title: '登录番茄账号',
                subtitle: '打开番茄官方页面完成登录和验证',
                enabled: !working && !_checking,
                onPressed: _login,
              ),
            if (loggedIn) ...[
              SettingsActionRow(
                icon: CupertinoIcons.arrow_2_circlepath,
                classicIcon: LucideIcons.refresh_cw,
                title: '立即同步书架与进度',
                subtitle: _lastSyncText(),
                enabled: !working,
                onPressed: _sync,
              ),
              SettingsActionRow(
                icon: CupertinoIcons.square_arrow_right,
                classicIcon: LucideIcons.log_out,
                title: '退出登录',
                subtitle: '清除本应用内的网页登录状态',
                enabled: !working,
                onPressed: _logout,
              ),
            ],
          ],
        ),
        if (loggedIn) ...[
          const SizedBox(height: 24),
          SettingsSection(title: '同步', code: 'ACCOUNT / SYNC'),
          const SizedBox(height: 14),
          SettingsCard(
            children: [
              SettingsToggleRow(
                icon: LucideIcons.clock,
                title: '自动同步',
                description: '启动后最多每 6 小时同步一次；失败只记录日志，不影响本机阅读。',
                value: _service.autoSync,
                onChanged: working ? null : _service.setAutoSync,
              ),
              if (summary != null)
                SettingsCardRow(
                  classicPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SettingsStats(
                        values: {
                          '书架': summary.shelf,
                          '历史': summary.history,
                          '已定位章节': summary.matched,
                          '待重新匹配': summary.unresolved,
                        },
                      ),
                      if (summary.shelfSourceFailed) ...[
                        const SizedBox(height: 10),
                        Text(
                          '书架接口没有成功，本次只合并了阅读历史；下次同步会重试。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: classic
                                ? HomePalette.of(context).muted
                                : Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ],
      ],
      if (working) ...[
        const SizedBox(height: 20),
        ContentPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                liveRegion: true,
                child: AppText(
                  _progress ?? _service.status ?? '正在同步，请稍候…',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    color: classic
                        ? HomePalette.of(context).ink
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const LinearProgressIndicator(minHeight: 2),
              if (_request != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _cancel,
                    child: const Text('取消同步'),
                  ),
                ),
            ],
          ),
        ),
      ],
      if (_message case final message?) ...[
        const SizedBox(height: 20),
        SettingsMessage(message: message, error: _error),
      ],
      const SizedBox(height: 24),
      Text(
        '登录状态保存在本应用的官方网页存储中，可随时退出；同步文件不包含登录凭证，'
        '也不会修改番茄账号里的书架或进度。',
        style: TextStyle(
          fontSize: 12,
          height: 1.7,
          color: classic
              ? HomePalette.of(context).muted
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ];
    return SettingsArchivePage(
      title: '番茄账号',
      code: 'ACCOUNT / FANQIE',
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: classic ? 640 : 760),
          child: ListView(
            key: const ValueKey('fanqie-account-scroll'),
            padding: featurePadding(context),
            children: content,
          ),
        ),
      ),
    );
  }

  Widget _statusCard({required bool loggedIn, required bool checking}) {
    final classic = AppUiScope.isClassic(context);
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final title = checking
        ? '正在检查登录状态…'
        : loggedIn
        ? '已登录番茄账号'
        : '未登录番茄账号';
    final subtitle = checking
        ? '读取本机保存的官方网页登录状态'
        : loggedIn
        ? '同步只读取账号数据；本机新增的书和阅读位置不会被删除。'
        : '登录后可同步账号书架、阅读历史和进度。';
    return ContentPanel(
      child: Row(
        children: [
          Icon(
            loggedIn
                ? LucideIcons.circle_check
                : checking
                ? LucideIcons.loader
                : LucideIcons.user_round,
            size: 26,
            color: loggedIn
                ? (classic ? palette.accentText : scheme.primary)
                : (classic ? palette.muted : scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: classic ? palette.ink : scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: classic ? palette.muted : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
