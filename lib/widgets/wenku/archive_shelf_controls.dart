part of 'archive_shelf.dart';

class _CoverFlowCard extends StatelessWidget {
  const _CoverFlowCard({
    required this.entry,
    required this.coverWidth,
    required this.coverHeight,
    required this.elevated,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final ArchiveShelfEntry entry;
  final double coverWidth;
  final double coverHeight;
  final bool elevated;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final isAudio = item.kind == 'audio';
    final effectiveHeight = isAudio ? coverWidth : coverHeight;
    return Semantics(
      label: '${item.title}，${item.author}',
      button: true,
      selected: selecting ? selected : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Center(
          child: SizedBox(
            width: coverWidth,
            height: effectiveHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                AppleBooksCoverFrame(
                  isAudiobook: isAudio,
                  radius: AppleBooksShape.largeCoverRadius,
                  elevated: elevated,
                  child: ShelfCoverImage(
                    item: item,
                    width: coverWidth,
                    height: effectiveHeight,
                    radius: 0,
                    decodeWidth: shelfCoverDecodeWidth(coverWidth, dpr),
                  ),
                ),
                if (entry.sourceLabel case final label?)
                  Positioned(top: 6, right: 6, child: BookSourceBadge(label)),
                if (!selecting && (entry.updated || entry.cached))
                  Positioned(
                    top: 6,
                    left: 6,
                    child: BookSourceBadge(entry.updated ? '更新' : '缓存'),
                  ),
                if (selecting)
                  Positioned.fill(
                    child: _ArchiveSelectionMark(selected: selected),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive Cover Flow quick scrubber pill with tabular `1 / N` counter.
class _CoverFlowScrubber extends StatefulWidget {
  const _CoverFlowScrubber({
    required this.current,
    required this.total,
    required this.looping,
    required this.palette,
    required this.onStep,
    required this.onScrubTo,
    required this.onSelect,
  });

  final int current;
  final int total;
  final bool looping;
  final AppleBooksPalette palette;
  final ValueChanged<int> onStep;
  final ValueChanged<int> onScrubTo;
  final ValueChanged<int> onSelect;

  @override
  State<_CoverFlowScrubber> createState() => _CoverFlowScrubberState();
}

class _CoverFlowScrubberState extends State<_CoverFlowScrubber> {
  double? _dragFraction;
  int? _lastDragIndex;

  double get _effectiveFraction {
    if (_dragFraction != null) return _dragFraction!;
    if (widget.total <= 1) return 0;
    return (widget.current / (widget.total - 1)).clamp(0.0, 1.0);
  }

  void _updateFromLocalDx(double dx, double width, {required bool commit}) {
    if (width <= 0 || widget.total <= 1) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final index = (fraction * (widget.total - 1)).round().clamp(
      0,
      widget.total - 1,
    );
    setState(() {
      _dragFraction = commit ? null : fraction;
    });
    if (index != _lastDragIndex) {
      _lastDragIndex = index;
      AppHaptics.play(context, HapticCue.shelfStep);
    }
    if (commit) {
      widget.onSelect(index);
      _lastDragIndex = null;
    } else {
      widget.onScrubTo(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final activeIndex = _dragFraction != null
        ? (_dragFraction! * (widget.total - 1)).round().clamp(
            0,
            widget.total - 1,
          )
        : widget.current;
    final canPrev = widget.looping || widget.current > 0;
    final canNext = widget.looping || widget.current < widget.total - 1;

    return DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.eink ? Colors.white : palette.secondarySurface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide(color: palette.separator, width: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ScrubberChevron(
              tooltip: '上一本',
              icon: CupertinoIcons.chevron_left,
              enabled: canPrev,
              palette: palette,
              onPressed: () => widget.onStep(-1),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 92,
              height: 24,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = constraints.maxWidth;
                  final thumbWidth = math.max(
                    16.0,
                    trackWidth / widget.total.clamp(2, 8),
                  );
                  final travel = math.max(0.0, trackWidth - thumbWidth);
                  final thumbLeft = _effectiveFraction * travel;
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (details) => _updateFromLocalDx(
                      details.localPosition.dx,
                      trackWidth,
                      commit: true,
                    ),
                    onHorizontalDragStart: (details) {
                      _lastDragIndex = widget.current;
                      _updateFromLocalDx(
                        details.localPosition.dx,
                        trackWidth,
                        commit: false,
                      );
                    },
                    onHorizontalDragUpdate: (details) => _updateFromLocalDx(
                      details.localPosition.dx,
                      trackWidth,
                      commit: false,
                    ),
                    onHorizontalDragEnd: (_) {
                      final committed = _lastDragIndex ?? widget.current;
                      setState(() => _dragFraction = null);
                      _lastDragIndex = null;
                      widget.onSelect(committed);
                    },
                    onHorizontalDragCancel: () {
                      setState(() => _dragFraction = null);
                      _lastDragIndex = null;
                    },
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        Container(
                          height: 4,
                          width: trackWidth,
                          decoration: ShapeDecoration(
                            color: palette.eink
                                ? Colors.black26
                                : palette.separator,
                            shape: AppleBooksShape.superellipse(
                              AppleBooksShape.pillRadius,
                            ),
                          ),
                        ),
                        Positioned(
                          left: thumbLeft,
                          child: Container(
                            width: thumbWidth,
                            height: 6,
                            decoration: ShapeDecoration(
                              color: palette.eink
                                  ? Colors.black
                                  : palette.accentGraphic,
                              shape: AppleBooksShape.superellipse(
                                AppleBooksShape.pillRadius,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            Semantics(
              label:
                  '第 ${activeIndex + 1} 本，共 ${widget.total} 本${widget.looping ? '，循环浏览' : ''}',
              child: AppText(
                '${activeIndex + 1} / ${widget.total}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.secondaryInk,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 4),
            _ScrubberChevron(
              tooltip: '下一本',
              icon: CupertinoIcons.chevron_right,
              enabled: canNext,
              palette: palette,
              onPressed: () => widget.onStep(1),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScrubberChevron extends StatelessWidget {
  const _ScrubberChevron({
    required this.tooltip,
    required this.icon,
    required this.enabled,
    required this.palette,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final bool enabled;
  final AppleBooksPalette palette;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: InkResponse(
      onTap: enabled ? onPressed : null,
      radius: 14,
      child: SizedBox(
        width: 24,
        height: 24,
        child: Icon(
          icon,
          size: 13,
          color: enabled
              ? palette.ink
              : palette.tertiaryInk.withValues(alpha: 0.45),
        ),
      ),
    ),
  );
}

class _ArchiveSelectionMark extends StatelessWidget {
  const _ArchiveSelectionMark({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Semantics(
          selected: selected,
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: selected
                  ? (palette.eink ? Colors.black : palette.accentGraphic)
                  : Colors.black.withValues(alpha: 0.28),
              border: Border.all(
                color: selected
                    ? (palette.eink ? Colors.black : palette.accentGraphic)
                    : Colors.white.withValues(alpha: 0.92),
                width: 1.5,
              ),
            ),
            child: selected
                ? const Icon(
                    CupertinoIcons.check_mark,
                    size: 13,
                    color: Colors.white,
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

/// Apple Books accent progress pill for the focused Cover Flow caption.
class _AccentProgressPill extends StatelessWidget {
  const _AccentProgressPill({required this.label, required this.palette});

  final String label;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: palette.eink
          ? Colors.white
          : palette.accent.withValues(alpha: 0.12),
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.pillRadius,
        side: palette.eink
            ? const BorderSide(color: Colors.black, width: 1)
            : BorderSide.none,
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      child: AppText(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: palette.eink ? Colors.black : palette.accentText,
        ),
      ),
    ),
  );
}
