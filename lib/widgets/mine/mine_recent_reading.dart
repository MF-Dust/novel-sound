import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/media_history_store.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_media_card.dart';
import '../home/home_sheet.dart';
import '../wenku/wenku_ui.dart';

typedef MineRecentOpen = void Function(Map<String, dynamic> entry);

/// 个人页「最近阅读」预览：展示最近打开的最多 3 条记录，点击直接续读；
/// 超过 3 条时可通过「全部」弹层浏览完整本机阅读历史。
class MineRecentReading extends StatelessWidget {
  const MineRecentReading({
    super.key,
    required this.history,
    required this.onOpen,
  });

  static const previewCount = 3;

  final List<Map<String, dynamic>> history;
  final MineRecentOpen onOpen;

  @override
  Widget build(BuildContext context) {
    if (history.isEmpty) return const SizedBox.shrink();
    final preview = history.take(previewCount).toList(growable: false);
    return Column(
      key: const ValueKey('mine-recent-reading'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppleBooksSectionHeader(
          title: '最近阅读',
          subtitle: '共 ${history.length} 条记录',
          action: history.length > previewCount
              ? GlassTextButton(
                  key: const ValueKey('mine-recent-show-all'),
                  compact: true,
                  onPressed: () =>
                      showMineRecentReadingSheet(context, history, onOpen),
                  child: const AppText('全部'),
                )
              : null,
        ),
        const SizedBox(height: 12),
        AppleBooksGroupedCard(
          radius: 16,
          dividerIndent: 64,
          children: [
            for (final entry in preview)
              _RecentReadingRow(entry: entry, onTap: () => onOpen(entry)),
          ],
        ),
      ],
    );
  }
}

Future<void> showMineRecentReadingSheet(
  BuildContext context,
  List<Map<String, dynamic>> history,
  MineRecentOpen onOpen,
) async {
  await showHomeSheet<void>(
    context: context,
    title: '最近阅读 (${history.length})',
    scrollable: AppleBooksGroupedList(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      shrinkWrap: true,
      dividerIndent: 64,
      itemCount: history.length,
      itemBuilder: (context, index) {
        final entry = history[index];
        return Material(
          type: MaterialType.transparency,
          child: _RecentReadingRow(
            entry: entry,
            onTap: () {
              Navigator.pop(context);
              onOpen(entry);
            },
          ),
        );
      },
    ),
  );
}

class _RecentReadingRow extends StatelessWidget {
  const _RecentReadingRow({required this.entry, required this.onTap});

  final Map<String, dynamic> entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final title = '${entry['title'] ?? ''}'.trim();
    final item = mediaItemFromHistory(
      entry,
      title: title.isEmpty ? '未知作品' : title,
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
            AppleBooksCoverFrame(
              radius: 7,
              elevated: false,
              child: ShelfCoverImage(
                item: item,
                width: 36,
                height: 48,
                radius: 7,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  AppText(
                    _metaText(entry),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.3,
                      color: palette.secondaryInk,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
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

  static String _metaText(Map<String, dynamic> entry) {
    final kind = entry['kind']?.toString() ?? 'book';
    final episode = (entry['episode'] as num?)?.toInt();
    final epText = entry['ep']?.toString().trim() ?? '';
    final time = (entry['time'] as num?)?.toInt() ?? 0;
    final progress = switch (kind) {
      'audio' when episode != null => '听到第${episode + 1}集',
      _ when episode != null => '读到第${episode + 1}章',
      _ when epText.isNotEmpty => epText,
      _ => null,
    };
    return [
      homeKindLabel(kind),
      ?progress,
      if (time > 0) _relativeDay(DateTime.fromMillisecondsSinceEpoch(time)),
    ].join(' · ');
  }

  static String _relativeDay(DateTime time) {
    final now = DateTime.now();
    final today = DateUtils.dateOnly(now);
    final day = DateUtils.dateOnly(time);
    if (day == today) return '今天';
    if (day == DateTime(today.year, today.month, today.day - 1)) return '昨天';
    return '${time.month}月${time.day}日';
  }
}
