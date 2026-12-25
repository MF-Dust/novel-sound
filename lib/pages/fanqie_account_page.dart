import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_log.dart';
import '../services/backend_transport.dart';
import '../services/fanqie_account_service.dart';
import '../services/shelf_store.dart';
import '../services/user_facing_error.dart';
import '../widgets/mine/fanqie_sms_login_form.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

/// Official-account login and bidirectional shelf/progress sync.
///
/// 登录有两条路：官方 WebView 与站内短信登录（手机号 + 验证码，走
/// `/passport/mobile/*`，会话、Token 与固定设备 id 存平台安全存储）。同步拉取
/// 账号书架、历史与进度并保留较新的本机位置，同时将本地书架变动队列重试上行。
class FanqieAccountPage extends StatefulWidget {
  const FanqieAccountPage({super.key});

  @override
  State<FanqieAccountPage> createState() => _FanqieAccountPageState();
}

class _FanqieAccountPageState extends State<FanqieAccountPage> {
  final FanqieAccountService _service = FanqieAccountService.instance;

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
    } catch (error, stack) {
      AppLog.w('fanqie_account', '番茄网页登录未完成', error: error, stack: stack);
      _notice(
        isNetworkOrTimeoutError(error)
            ? '登录超时或网络连接异常，请检查网络后重试。'
            : '登录未完成，请稍后重试。',
        error: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 站内短信登录成功后与网页登录同一条路径：报一句状态然后开始同步。
  Future<void> _loggedInBySms() async {
    if (!mounted) return;
    _notice('已登录番茄账号，正在同步书架与阅读进度…');
    await _sync();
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
    } on BackendRequestAborted catch (error, stack) {
      if (error.timedOut) {
        AppLog.w('fanqie_account', '番茄账号同步超时', error: error, stack: stack);
        _notice('同步超时，请检查网络后重试。', error: true);
      } else {
        _notice('同步已取消，未完成的数据没有写入。', error: true);
      }
    } on FormatException catch (error) {
      _notice(error.message, error: true);
    } on PlatformException catch (error, stack) {
      AppLog.w('fanqie_account', '番茄账号同步平台异常', error: error, stack: stack);
      _notice('同步未完成，请稍后重试。', error: true);
    } catch (error, stack) {
      AppLog.w('fanqie_account', '番茄账号同步未完成', error: error, stack: stack);
      _notice(
        isNetworkOrTimeoutError(error)
            ? '同步超时或网络连接异常，请检查网络后重试。'
            : '同步未完成，请稍后重试。',
        error: true,
      );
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
      parts.add('部分书架请求未成功，结果可能不完整');
    }
    if (summary.shelf > 0) {
      parts.add('书架 ${summary.shelf} 本');
    }
    if (summary.removed > 0) parts.add('移除云端已删 ${summary.removed} 本');
    if (summary.groups > 0) parts.add('新增分组 ${summary.groups} 个');
    if (summary.groupAssignments > 0) {
      parts.add('${summary.groupAssignments} 本归入分组');
    }
    if (summary.history > 0) parts.add('历史 ${summary.history} 本');
    if (parts.isEmpty) parts.add('没有发现新的书架或历史记录');
    final suffix = summary.unresolved > 0
        ? '；${summary.unresolved} 本暂未匹配到章节，打开时会重新匹配'
        : '';
    return '同步完成：${parts.join('，')}$suffix。保留较新的本机阅读位置。';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _service,
      builder: (context, _) => _buildPage(context),
    );
  }

  Widget _buildPage(BuildContext context) {
    final loggedIn = _service.loggedIn;
    final summary = _service.lastSummary;
    final working = _working;
    final content = <Widget>[
      SettingsHeading(
        title: '登录番茄，书架跟着来',
        subtitle: _service.available
            ? '登录官方账号后，同步账号书架、分组、阅读历史与进度，并支持把本机书架改动写回番茄账号。'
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
            if (!loggedIn) ...[
              SettingsActionRow(
                title: '用官方网页登录',
                enabled: !working && !_checking,
                onPressed: _login,
              ),
              FanqieSmsLoginForm(
                enabled: !working && !_checking,
                onSendCode: _service.sendLoginCode,
                onSendCodeWithCaptcha: (mobile, captcha) =>
                    _service.sendLoginCode(mobile, captcha: captcha),
                onLogin: (mobile, code) =>
                    _service.loginWithSmsCode(mobile: mobile, code: code),
                onLoginWithOptions:
                    (mobile, code, {String captcha = '', bool? register}) =>
                        _service.loginWithSmsCode(
                          mobile: mobile,
                          code: code,
                          captcha: captcha,
                          register: register,
                        ),
                onOpenWebLogin: () => unawaited(_login()),
                onLoggedIn: _loggedInBySms,
              ),
            ],
            if (loggedIn) ...[
              SettingsActionRow(
                title: '立即同步书架与进度',
                enabled: !working,
                onPressed: _sync,
              ),
              SettingsActionRow(
                title: '退出登录',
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
              SettingsToggleRow(
                icon: LucideIcons.trash,
                title: '同步云端书架删除',
                description: '仅移除此前已同步过、且在番茄云端已删除的书籍；本地导入书与未上传书籍不会被删除。',
                value: _service.syncRemoteDeletions,
                onChanged: working ? null : _service.setSyncRemoteDeletions,
              ),
              if (summary != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SettingsStats(
                      values: {
                        '书架': summary.shelf,
                        if (summary.removed > 0) '移除': summary.removed,
                        '新增分组': summary.groups,
                        '归入分组': summary.groupAssignments,
                        '历史': summary.history,
                        '已定位章节': summary.matched,
                        '待重新匹配': summary.unresolved,
                      },
                    ),
                    if (summary.shelfSourceFailed) ...[
                      const SizedBox(height: 10),
                      Text(
                        '部分书架请求未成功，本次结果可能不完整；下次同步会重试。',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
          // 收藏夹是独立功能，不是上面同步的普通书架分组。
          if (_service.loggedIn) ...[
            const SizedBox(height: 20),
            SettingsSection(title: '番茄收藏夹', code: 'ACCOUNT / FOLDERS'),
            const SizedBox(height: 14),
            _FolderSection(service: _service, enabled: !working),
          ],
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
                    color: Theme.of(context).colorScheme.onSurface,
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
        '登录凭证（Cookie / X-Tt-Token / 设备 ID）仅保存在本机安全存储或官方网页存储中，'
        '退出时会通知官方登出接口并清理本机凭证；同步导出文件不包含任何凭证。',
        style: TextStyle(
          fontSize: 12,
          height: 1.7,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ];
    return SettingsArchivePage(
      title: '番茄账号',
      code: 'ACCOUNT / FANQIE',
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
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
    final scheme = Theme.of(context).colorScheme;
    final title = checking
        ? '正在检查登录状态…'
        : loggedIn
        ? '已登录番茄账号'
        : '未登录番茄账号';
    final subtitle = checking
        ? '读取本机保存的官方网页登录状态'
        : loggedIn
        ? '拉取会保留较新的本机阅读位置与本地书；本机书架增删会自动排队同步至番茄账号。'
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
            color: loggedIn ? scheme.primary : scheme.onSurfaceVariant,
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
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: scheme.onSurfaceVariant,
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

/// 番茄书架分组：列出、新建，并把本地书架的番茄书推进去。
class _FolderSection extends StatefulWidget {
  const _FolderSection({required this.service, required this.enabled});

  final FanqieAccountService service;
  final bool enabled;

  @override
  State<_FolderSection> createState() => _FolderSectionState();
}

class _FolderSectionState extends State<_FolderSection> {
  List<FanqieFolder>? _folders;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final folders = await widget.service.listFolders();
    if (mounted) setState(() => _folders = folders);
  }

  Future<void> _create() async {
    final name = await _askName();
    if (!mounted || name == null || name.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final result = await widget.service.createFolder(name);
      if (!mounted) return;
      // 失败时直接显示上游原话（例如「已经有同名的收藏夹」），
      // 而不是笼统的「失败」——那句话本身就告诉用户该怎么办。
      _toast(result.ok ? '已新建分组「${name.trim()}」' : result.error!);
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 把本地书架里的书推进这个分组。
  Future<void> _pushShelf(FanqieFolder folder) async {
    final ids = [
      for (final record in ShelfStore.instance.records())
        if (record.item.id.isNotEmpty) record.item.id,
    ];
    if (ids.isEmpty) {
      _toast('本地书架里没有可同步的书');
      return;
    }
    setState(() => _busy = true);
    try {
      final ok = await widget.service.putBooksInFolder(
        folderId: folder.id,
        bookIds: ids,
      );
      if (!mounted) return;
      _toast(ok == 0 ? '推送失败，请稍后重试' : '已推送 $ok 本书到「${folder.name}」');
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askName() => showDialog<String>(
    context: context,
    builder: (context) {
      final controller = TextEditingController();
      return AlertDialog(
        title: const Text('新建收藏夹'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: '分组名称'),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('创建'),
          ),
        ],
      );
    },
  );

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final folders = _folders;
    final scheme = Theme.of(context).colorScheme;
    return SettingsCard(
      children: [
        if (folders == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (folders.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '还没有分组。番茄的分组存在账号上，建好之后在其他设备也能看到。',
              style: TextStyle(
                fontSize: 12,
                height: 1.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final folder in folders)
            SettingsLinkRow(
              key: ValueKey('fanqie-folder-${folder.id}'),
              icon: LucideIcons.folder,
              title: folder.name,
              subtitle: '${folder.itemCount} 本 · 点击把本地书架的书推入',
              onTap: widget.enabled && !_busy ? () => _pushShelf(folder) : null,
            ),
        const SizedBox(height: 8),
        SettingsLinkRow(
          key: const ValueKey('fanqie-folder-create'),
          icon: LucideIcons.folder_plus,
          title: '新建分组',
          subtitle: _busy ? '正在处理…' : '创建收藏夹，不会创建普通书架分组',
          onTap: widget.enabled && !_busy ? _create : null,
        ),
      ],
    );
  }
}
