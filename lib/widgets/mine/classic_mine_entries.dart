// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../pages/about_page.dart';
import '../../pages/cached_books_page.dart';
import '../../pages/fanqie_account_page.dart';
import '../../pages/library_backup_page.dart';
import '../../pages/multi_device_sync_page.dart';
import '../../pages/my_notes_page.dart';
import '../../services/chapter_cache_store.dart';
import '../../services/fanqie_account_service.dart';
import '../../services/sync/multi_device_sync_service.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 手机「我的」的两个主要工具入口。
class ClassicMinePrimaryTools extends StatelessWidget {
  const ClassicMinePrimaryTools({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        homeGutter,
        homeSectionGap,
        homeGutter,
        0,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: palette.line, width: 0.8),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Expanded(
              child: _PrimaryTool(
                icon: LucideIcons.hard_drive_download,
                label: '离线缓存',
                onTap: () => _push(context, const CachedBooksPage()),
              ),
            ),
            Container(width: 0.8, height: 24, color: palette.line),
            Expanded(
              child: _PrimaryTool(
                icon: LucideIcons.archive_restore,
                label: '备份与导入',
                onTap: () => _push(context, const LibraryBackupPage()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 半格工具：最小 56dp 触控高度，文案在格内折行以免横向溢出。
class _PrimaryTool extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _PrimaryTool({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      semanticLabel: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: palette.ink),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    color: palette.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 我的 页底部的入口列表。应用设置在标题栏齿轮。
///
/// [showTools] 为 false 时省略离线缓存与备份导入，供手机把这两个工具提到摘要下方。
class ClassicMineEntries extends StatelessWidget {
  final bool showTools;
  final int? noteCount;
  final int? cachedBookCount;
  final int? cachedBytes;

  const ClassicMineEntries({
    super.key,
    this.showTools = true,
    this.noteCount,
    this.cachedBookCount,
    this.cachedBytes,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        FanqieAccountService.instance,
        MultiDeviceSyncService.instance,
      ]),
      builder: (context, _) {
        final account = FanqieAccountService.instance;
        final sync = MultiDeviceSyncService.instance;
        return Padding(
          padding: const EdgeInsets.only(top: homeSectionGap),
          child: Column(
            children: [
              Divider(height: 1, thickness: 0.6, color: palette.line),
              ClassicMineEntryRow(
                key: const ValueKey('classic-mine-fanqie-account'),
                icon: LucideIcons.user_round,
                label: '番茄账号',
                trailingText: !account.available
                    ? '不支持'
                    : account.busy
                    ? '同步中'
                    : account.loggedIn
                    ? '已登录'
                    : '未登录',
                onTap: () => _push(context, const FanqieAccountPage()),
              ),
              ClassicMineEntryRow(
                key: const ValueKey('classic-mine-sync'),
                icon: LucideIcons.refresh_cw,
                label: '多端同步',
                trailingText: sync.busy
                    ? '同步中'
                    : sync.enabled
                    ? '已开启'
                    : '未配置',
                onTap: () => _push(context, const MultiDeviceSyncPage()),
              ),
              ClassicMineEntryRow(
                key: const ValueKey('classic-mine-notes'),
                icon: LucideIcons.bookmark,
                label: '书签与划线',
                trailingText: noteCount == null
                    ? null
                    : (noteCount! > 0 ? '$noteCount 条' : '暂无'),
                onTap: () => _push(context, const MyNotesPage()),
              ),
              if (showTools) ...[
                ClassicMineEntryRow(
                  key: const ValueKey('classic-mine-cache'),
                  icon: LucideIcons.hard_drive_download,
                  label: '离线缓存',
                  trailingText: cachedBookCount == null
                      ? null
                      : cachedBookCount! <= 0
                      ? '暂无缓存'
                      : (cachedBytes ?? 0) > 0
                      ? '$cachedBookCount本 · ${formatCacheBytes(cachedBytes!)}'
                      : '$cachedBookCount本',
                  onTap: () => _push(context, const CachedBooksPage()),
                ),
                ClassicMineEntryRow(
                  key: const ValueKey('classic-mine-backup'),
                  icon: LucideIcons.archive_restore,
                  label: '备份与导入',
                  onTap: () => _push(context, const LibraryBackupPage()),
                ),
              ],
              ClassicMineEntryRow(
                key: const ValueKey('classic-mine-about'),
                icon: LucideIcons.info,
                label: '关于',
                trailingText: AboutPage.versionText,
                onTap: () => _push(context, const AboutPage()),
              ),
            ],
          ),
        );
      },
    );
  }
}

void _push(BuildContext context, Widget page) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

class ClassicMineEntryRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? trailingText;
  final VoidCallback onTap;

  const ClassicMineEntryRow({
    super.key,
    required this.icon,
    required this.label,
    this.trailingText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return HomePressable(
      onTap: onTap,
      borderRadius: BorderRadius.zero,
      semanticLabel: label,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Row(
            children: [
              Icon(icon, size: 19, color: palette.ink),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.3,
                    color: palette.ink,
                  ),
                ),
              ),
              if (trailingText != null && trailingText!.isNotEmpty) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: Text(
                    trailingText!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.3,
                      color: palette.muted,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              Icon(LucideIcons.chevron_right, size: 16, color: palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}
