import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';
import '../apple_books/apple_books_design.dart';
import 'mine_top_book_common.dart';

typedef MineOpenEntry = void Function(Map<String, dynamic> entry);

/// 读得最多：按时长排的前 5 本，超过 5 本时右上角「全部」打开完整列表。
class MineTopBooks extends StatelessWidget {
  static const previewCount = 5;

  final List<ReadingRankItem> rank;
  final MineOpenEntry onOpen;

  const MineTopBooks({super.key, required this.rank, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppleBooksSectionHeader(
          title: '读得最多',
          subtitle: rank.isEmpty ? null : '累计 ${rank.length} 本',
          action: rank.length > previewCount
              ? CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                  onPressed: () => showMineRankSheet(context, rank, onOpen),
                  child: Text(
                    '全部',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: palette.eink ? Colors.black : palette.accentText,
                    ),
                  ),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (rank.isEmpty)
          AppleBooksGroupedCard(
            showDividers: false,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '读过的书会按时长排在这里',
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: palette.secondaryInk,
                  ),
                ),
              ),
            ],
          )
        else
          AppleBooksGroupedCard(
            dividerIndent: 52,
            children: [
              for (var i = 0; i < rank.length && i < previewCount; i++)
                MineRankRow(
                  rank: i + 1,
                  item: rank[i],
                  onTap: () => onOpen(rank[i].entry),
                ),
            ],
          ),
      ],
    );
  }
}

/// 完整排行。点一行先收起弹层，再交给 [onOpen] 打开原内容。
Future<void> showMineRankSheet(
  BuildContext context,
  List<ReadingRankItem> rank,
  MineOpenEntry onOpen,
) async {
  final palette = AppleBooksPalette.of(context);
  await showAppleBooksSheet<void>(
    context: context,
    title: '全部 ${rank.length} 本',
    backgroundColor: palette.groupedCanvas,
    builder: (sheetContext) => AppleBooksGroupedList(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      shrinkWrap: true,
      dividerIndent: 52,
      itemCount: rank.length,
      itemBuilder: (_, index) {
        final item = rank[index];
        return Material(
          type: MaterialType.transparency,
          child: MineRankRow(
            rank: index + 1,
            item: item,
            onTap: () {
              Navigator.pop(sheetContext);
              onOpen(item.entry);
            },
          ),
        );
      },
    ),
  );
}

class MineRankRow extends StatelessWidget {
  final int rank;
  final ReadingRankItem item;
  final VoidCallback onTap;

  const MineRankRow({
    super.key,
    required this.rank,
    required this.item,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                '$rank',
                style: AppleBooksTypography.chartNumberFor(context).copyWith(
                  fontSize: 18,
                  color: palette.eink
                      ? Colors.black
                      : (rank <= 3 ? palette.accentText : palette.tertiaryInk),
                ),
              ),
            ),
            const SizedBox(width: 8),
            AppleBooksCoverFrame(
              isAudiobook: item.entry['kind'] == 'audio',
              radius: 7,
              elevated: !palette.eink,
              child: MineTopBookCover(
                url: item.entry['cover']?.toString() ?? '',
                placeholderColor: palette.secondarySurface,
                iconColor: palette.tertiaryInk,
                borderRadius: 0,
                isAudiobook: item.entry['kind'] == 'audio',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    mineTopBookMeta(item.entry),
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
            const SizedBox(width: 10),
            Text(
              formatReadingDuration(item.minutes),
              style: TextStyle(
                fontSize: 12.5,
                height: 1.3,
                color: palette.secondaryInk,
                fontFeatures: const [ui.FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
