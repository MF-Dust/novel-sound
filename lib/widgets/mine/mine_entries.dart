import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_books_page.dart';
import '../../pages/fanqie_account_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/my_notes_page.dart';
import '../../pages/settings_page.dart';
import '../../services/chapter_cache_store.dart';
import '../../services/fanqie_account_service.dart';
import '../apple_books/apple_books_design.dart';
import '../wenku/wenku_ui.dart';

/// “我的”页的入口卡片：按 Apple Books / iOS Inset Grouped 分组排列，
/// 展示本机账号、缓存、笔记、备份、设置与关于入口的实时状态。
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
    return ListenableBuilder(
      listenable: Listenable.merge([FanqieAccountService.instance]),
      builder: (context, _) {
        final account = FanqieAccountService.instance;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppleBooksGroupedCard(
              dividerIndent: 56,
              children: [
                _MineEntryRow(
                  key: const ValueKey('mine-fanqie-account'),
                  title: '番茄账号',
                  subtitle: _accountSubtitle(account),
                  trailingText: _accountTrailing(account),
                  icon: CupertinoIcons.person_crop_circle,
                  badgeColor: AppleBooksPalette.booksOrangeLight,
                  onTap: () => _push(context, const FanqieAccountPage()),
                ),
                _MineEntryRow(
                  key: const ValueKey('mine-cache'),
                  title: '离线缓存',
                  subtitle: '离线续读、导出 TXT 与清理缓存',
                  trailingText: _cacheTrailing(),
                  icon: CupertinoIcons.tray_arrow_down,
                  badgeColor: const Color(0xFF007AFF),
                  onTap: () => _push(context, const CachedBooksPage()),
                ),
                _MineEntryRow(
                  key: const ValueKey('mine-notes'),
                  title: '书签与划线',
                  subtitle: '查看与管理全书签和划线摘录',
                  trailingText: _noteTrailing(),
                  icon: CupertinoIcons.bookmark,
                  badgeColor: const Color(0xFFFF9500),
                  onTap: () => _push(context, const MyNotesPage()),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AppleBooksGroupedCard(
              dividerIndent: 56,
              children: [
                _MineEntryRow(
                  key: const ValueKey('mine-backup'),
                  title: '备份与导入',
                  subtitle: '本机备份、恢复与外部书架导入',
                  icon: CupertinoIcons.archivebox,
                  badgeColor: const Color(0xFF34C759),
                  onTap: () => _push(context, const LibraryBackupPage()),
                ),
                _MineEntryRow(
                  key: const ValueKey('mine-settings'),
                  title: '设置',
                  subtitle: '阅读、外观、播放与本地数据',
                  icon: CupertinoIcons.settings,
                  badgeColor: const Color(0xFF8E8E93),
                  onTap: () => _push(context, const SettingsPage()),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AppleBooksGroupedCard(
              dividerIndent: 56,
              children: [
                _MineEntryRow(
                  key: const ValueKey('mine-about'),
                  title: '关于',
                  subtitle: '版本、开源许可与项目信息',
                  trailingText: AboutPage.versionText,
                  icon: CupertinoIcons.info_circle,
                  badgeColor: const Color(0xFF5856D6),
                  onTap: () => _push(context, const AboutPage()),
                ),
              ],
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

class _MineEntryRow extends StatelessWidget {
  const _MineEntryRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.badgeColor,
    required this.onTap,
    this.trailingText,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color badgeColor;
  final String? trailingText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final badge = palette.eink
        ? SizedBox(
            width: 28,
            height: 28,
            child: Center(
              child: ArchiveIcon(icon, size: 19, color: Colors.black),
            ),
          )
        : DecoratedBox(
            decoration: ShapeDecoration(
              color: badgeColor,
              shape: AppleBooksShape.superellipse(7),
            ),
            child: SizedBox(
              width: 28,
              height: 28,
              child: Center(
                child: ArchiveIcon(icon, size: 16, color: Colors.white),
              ),
            ),
          );

    return InkWell(
      onTap: () {
        AppHaptics.play(context, HapticCue.action);
        onTap();
      },
      splashFactory: NoSplash.splashFactory,
      highlightColor: palette.eink
          ? Colors.transparent
          : palette.ink.withValues(alpha: 0.04),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            badge,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    title,
                    style: TextStyle(
                      fontSize: 15.5,
                      height: 1.25,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.2,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  AppText(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: palette.secondaryInk,
                    ),
                  ),
                ],
              ),
            ),
            if (trailingText != null) ...[
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: AppText(
                  trailingText!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: palette.secondaryInk,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6),
            ArchiveIcon(
              CupertinoIcons.chevron_right,
              size: 14,
              color: palette.eink ? Colors.black : palette.tertiaryInk,
            ),
          ],
        ),
      ),
    );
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
