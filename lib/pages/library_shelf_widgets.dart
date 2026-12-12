part of 'library_page.dart';

/// 书架 tab 的媒介类型筛选胶囊行：全部 / 小说 / 听书。
class _ShelfKindFilter extends StatelessWidget {
  const _ShelfKindFilter({required this.selected, required this.onChanged});

  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    const kinds = [(null, '全部'), ('book', '小说'), ('audio', '听书')];
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final (value, label) in kinds)
          _KindPill(
            key: Key('library-shelf-kind-${value ?? 'all'}'),
            label: label,
            selected: selected == value,
            palette: palette,
            onTap: () => onChanged(value),
          ),
      ],
    );
  }
}

class _KindPill extends StatelessWidget {
  const _KindPill({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final AppleBooksPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final background = selected
        ? (palette.eink ? Colors.black : palette.ink)
        : (palette.eink ? Colors.white : palette.secondarySurface);
    final foreground = selected
        ? (palette.eink ? Colors.white : palette.canvas)
        : palette.ink;
    final side = palette.eink && !selected
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide.none;
    final shape = AppleBooksShape.superellipse(
      AppleBooksShape.pillRadius,
      side: side,
    );

    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: background,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: shape,
          splashFactory: NoSplash.splashFactory,
          highlightColor: palette.eink
              ? Colors.transparent
              : palette.ink.withValues(alpha: 0.06),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 56, minHeight: 30),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: AppText(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
