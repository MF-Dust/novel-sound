part of '../audio_sections.dart';

/// Companion works: the original novel and any adaptation.
class AudioRelatedRow extends StatelessWidget {
  final List<RelatedWork> works;
  final void Function(RelatedWork work) onTap;

  const AudioRelatedRow({super.key, required this.works, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final eink = AudioPageThemeScope.einkOf(context);
    if (works.isEmpty) return const SizedBox.shrink();
    final textScaler = MediaQuery.textScalerOf(context);
    // A horizontal list forces a tight height on its cards, so derive the row
    // height from the scaled title/label instead of a fixed 76px.
    final rowHeight = math.max(
      82.0,
      textScaler.scale(12.5) * 1.35 * 2 +
          textScaler.scale(11) * 1.4 +
          5 +
          16 +
          4,
    );
    return SizedBox(
      height: rowHeight,
      child: ListView.separated(
        key: const Key('audio_related_row'),
        scrollDirection: Axis.horizontal,
        itemCount: works.length,
        separatorBuilder: (context, _) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final work = works[index];
          return HomePressable(
            key: ValueKey('audio_related_${work.kind}_${work.id}'),
            semanticLabel: '${work.label}：${work.title}',
            onTap: () => onTap(work),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 218,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: eink ? Colors.black : theme.line.withValues(alpha: 0.8),
                  width: eink ? 1 : 0.8,
                ),
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 44,
                      height: 68,
                      child: work.cover.isEmpty
                          ? ColoredBox(
                              color: theme.card,
                              child: Icon(
                                LucideIcons.book,
                                size: 18,
                                color: theme.muted,
                              ),
                            )
                          : Image.network(
                              work.cover,
                              fit: BoxFit.cover,
                              // 44x58 logical thumbnail; decode at 2×.
                              cacheWidth: 96,
                              errorBuilder: (context, _, _) => ColoredBox(
                                color: theme.card,
                                child: Icon(
                                  LucideIcons.book,
                                  size: 18,
                                  color: theme.muted,
                                ),
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          work.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.ink,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          work.label,
                          style: TextStyle(color: theme.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
