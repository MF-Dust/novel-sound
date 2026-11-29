import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../services/library_store.dart';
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
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: ArchiveSection(
                title: '最近阅读',
                code: 'RECENT / RESUME',
                subtitle: '共 ${history.length} 条记录',
              ),
            ),
            if (history.length > previewCount) ...[
              const SizedBox(width: 8),
              GlassTextButton(
                key: const ValueKey('mine-recent-show-all'),
                compact: true,
                onPressed: () =>
                    showMineRecentReadingSheet(context, history, onOpen),
                child: const AppText('全部'),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < preview.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _RecentReadingRow(
            entry: preview[i],
            onTap: () => onOpen(preview[i]),
          ),
        ],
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
    contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
    children: [
      for (var i = 0; i < history.length; i++) ...[
        if (i > 0) const SizedBox(height: 8),
        _RecentReadingRow(
          entry: history[i],
          onTap: () {
            Navigator.pop(context);
            onOpen(history[i]);
          },
        ),
      ],
    ],
  );
}

class _RecentReadingRow extends StatelessWidget {
  const _RecentReadingRow({required this.entry, required this.onTap});

  final Map<String, dynamic> entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = '${entry['title'] ?? ''}'.trim();
    final item = MediaItem(
      id: (entry['contentId'] ?? entry['id'] ?? '').toString(),
      title: title.isEmpty ? '未知作品' : title,
      cover: '${entry['cover'] ?? ''}',
      author: '${entry['author'] ?? ''}',
      badge: '',
      ep: '',
      kind: '${entry['kind'] ?? 'book'}',
      source: historySource(entry),
      seriesId: entry['seriesId']?.toString(),
      episodeId: entry['episodeId']?.toString(),
    );
    return ContentPanel(
      onTap: onTap,
      child: Row(
        children: [
          ShelfCoverImage(
            item: item,
            width: 36,
            height: 48,
            radius: ArchiveDesign.coverRadius,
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
                  style: const TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                AppText(
                  _metaText(entry),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.3,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          const ArchiveIcon(CupertinoIcons.chevron_right, size: 14),
        ],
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
      'manga' when episode != null => '看到第${episode + 1}话',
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
