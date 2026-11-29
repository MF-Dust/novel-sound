part of 'library_page.dart';

/// 书架 tab 的媒介类型筛选行:全部 / 小说 / 漫画 / 听书。
class _ShelfKindFilter extends StatelessWidget {
  const _ShelfKindFilter({required this.selected, required this.onChanged});

  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const kinds = [
        (null, '全部'),
        ('book', '小说'),
        ('manga', '漫画'),
        ('audio', '听书'),
      ];
      const gap = 6.0;
      const padding = 9.0;
      final labelWidth = MediaQuery.textScalerOf(context).scale(13) * 2;
      final minimum = (labelWidth + padding * 2).clamp(
        HomeChip.minTapTarget,
        double.infinity,
      );
      final available = constraints.maxWidth;
      final capacity = ((available + gap) / (minimum + gap)).floor().clamp(
        1,
        kinds.length,
      );
      final rows = (kinds.length / capacity).ceil();
      final columns = (kinds.length / rows).ceil();
      final width = ((available - gap * (columns - 1)) / columns)
          .floorToDouble()
          .clamp(0.0, rows == 1 ? minimum + 12 : available);
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final (value, label) in kinds)
            SizedBox(
              width: width,
              child: HomeChip(
                key: Key('library-shelf-kind-${value ?? 'all'}'),
                label: label,
                horizontalPadding: padding,
                selected: selected == value,
                onTap: () => onChanged(value),
              ),
            ),
        ],
      );
    },
  );
}
