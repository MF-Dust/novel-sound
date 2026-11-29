import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_books_page.dart';
import '../../pages/fanqie_account_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/multi_device_sync_page.dart';
import '../../pages/my_notes_page.dart';
import '../../pages/settings_page.dart';
import '../../services/app_style_tokens.dart';
import '../../services/chapter_cache_store.dart';
import '../../services/fanqie_account_service.dart';
import '../../services/sync/multi_device_sync_service.dart';
import '../wenku/wenku_ui.dart';

/// “我的”页的入口卡片，顺序沿用 Wenku8 Flutter 的设置／数据分层，并展示
/// 本机账号、同步、笔记与缓存的实时状态。
class MineEntries extends StatelessWidget {
  const MineEntries({
    super.key,
    this.noteCount,
    this.cachedBookCount,
    this.cachedBytes,
  });

  final int? noteCount;
  final int? cachedBookCount;
  final int? cachedBytes;

  @override
  Widget build(BuildContext context) {
    final style = AppStyleTokens.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        FanqieAccountService.instance,
        MultiDeviceSyncService.instance,
      ]),
      builder: (context, _) {
        final account = FanqieAccountService.instance;
        final sync = MultiDeviceSyncService.instance;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FeatureEntry(
              key: const ValueKey('mine-fanqie-account'),
              title: '番茄账号',
              subtitle: _accountSubtitle(account),
              trailingText: _accountTrailing(account),
              icon: CupertinoIcons.person_crop_circle,
              onTap: () => _push(context, const FanqieAccountPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-settings'),
              title: '设置',
              subtitle: '阅读、外观、播放与本地数据',
              icon: CupertinoIcons.settings,
              onTap: () => _push(context, const SettingsPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-cache'),
              title: '离线缓存',
              subtitle: '离线续读、导出 TXT 与清理缓存',
              trailingText: _cacheTrailing(),
              icon: CupertinoIcons.tray_arrow_down,
              onTap: () => _push(context, const CachedBooksPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-sync'),
              title: '多端同步',
              subtitle: _syncSubtitle(sync),
              trailingText: _syncTrailing(sync),
              icon: CupertinoIcons.arrow_2_circlepath,
              onTap: () => _push(context, const MultiDeviceSyncPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-notes'),
              title: '书签与划线',
              subtitle: '查看与管理全书签和划线摘录',
              trailingText: _noteTrailing(),
              icon: CupertinoIcons.bookmark,
              onTap: () => _push(context, const MyNotesPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-backup'),
              title: '备份与导入',
              subtitle: '本机备份、恢复与外部书架导入',
              icon: CupertinoIcons.archivebox,
              onTap: () => _push(context, const LibraryBackupPage()),
            ),
            SizedBox(height: style.entryGap),
            FeatureEntry(
              key: const ValueKey('mine-about'),
              title: '关于',
              subtitle: '版本、开源许可与项目信息',
              trailingText: AboutPage.versionText,
              icon: CupertinoIcons.info_circle,
              onTap: () => _push(context, const AboutPage()),
            ),
          ],
        );
      },
    );
  }

  String? _accountTrailing(FanqieAccountService account) {
    if (!account.available) return '不支持';
    if (account.busy) return '同步中';
    return account.loggedIn ? '已登录' : '未登录';
  }

  String _accountSubtitle(FanqieAccountService account) {
    if (!account.available) return '当前平台无官方网页登录，可从备份与导入读取';
    if (account.busy) return account.status ?? '正在同步账号书架与阅读进度…';
    if (account.loggedIn) {
      final last = account.lastSync;
      if (last != null) return '上次同步 ${_formatSyncTime(last)}';
      return '已登录 · 点击同步书架、历史与阅读进度';
    }
    return '登录并同步账号书架、历史与阅读进度';
  }

  String _syncTrailing(MultiDeviceSyncService sync) {
    if (sync.busy) return '同步中';
    if (sync.enabled) return '已开启';
    return '未配置';
  }

  String _syncSubtitle(MultiDeviceSyncService sync) {
    if (sync.busy) return '正在与云端同步收藏和阅读记录…';
    if (sync.enabled) {
      final provider = SyncProvider.byId(sync.config['provider'] ?? 'webdav');
      final last = sync.lastSuccess;
      if (last != null) {
        return '${provider.title} · 上次同步 ${_formatSyncTime(last)}';
      }
      return '${provider.title} · ${sync.status}';
    }
    return 'WebDAV 与网盘同步收藏和阅读进度';
  }

  String? _noteTrailing() {
    final count = noteCount;
    if (count == null) return null;
    return count > 0 ? '$count 条' : '暂无';
  }

  String? _cacheTrailing() {
    final count = cachedBookCount;
    if (count == null) return null;
    if (count <= 0) return '暂无缓存';
    final bytes = cachedBytes ?? 0;
    return bytes > 0 ? '$count本 · ${formatCacheBytes(bytes)}' : '$count本';
  }
}

String _formatSyncTime(DateTime time) {
  final local = time.toLocal();
  final today = DateUtils.dateOnly(DateTime.now());
  final day = DateUtils.dateOnly(local);
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(local.hour)}:${two(local.minute)}';
  if (day == today) return '今天 $hm';
  if (day == DateTime(today.year, today.month, today.day - 1)) return '昨天 $hm';
  return '${local.month}月${local.day}日 $hm';
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
