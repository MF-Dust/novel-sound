// Ported from Wenku8_Flutter@ebcd7f1, lib/reader_tools.dart
// ReaderChapterProgress(compact: true). fqapp supplies a measured 0..1 chapter
// fraction; this is no longer a chapter-index slider. Engine and persistence
// remain owned by ReaderPage. The source's hint, semantics and drag lifecycle
// are retained through ReaderValueSlider.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reader_preferences.dart';
import '../apple_books/apple_books_design.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';
import 'reader_value_slider.dart';

class ReaderChapterProgress extends StatefulWidget {
  const ReaderChapterProgress({
    super.key,
    required this.preset,
    required this.fraction,
    required this.chapterLabel,
    this.currentPage,
    this.totalPages,
    required this.onPreview,
    required this.onCommitted,
    required this.onPreviewChanged,
    this.onPrevious,
    this.onNext,
  });

  final ReaderThemePreset preset;
  final double? fraction;
  final String chapterLabel;
  final int? currentPage;
  final int? totalPages;
  final ValueChanged<double> onPreview;
  final ValueChanged<double> onCommitted;
  final ValueChanged<bool> onPreviewChanged;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  State<ReaderChapterProgress> createState() => _ReaderChapterProgressState();
}

class _ReaderChapterProgressState extends State<ReaderChapterProgress> {
  final _hint = OverlayPortalController();
  final _hintLink = LayerLink();
  late final _preview = ValueNotifier<double>(widget.fraction ?? 0);

  @override
  void dispose() {
    _preview.dispose();
    super.dispose();
  }

  Widget _progressHint(BuildContext context) => Positioned(
    left: 0,
    top: 0,
    child: CompositedTransformFollower(
      link: _hintLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.topCenter,
      followerAnchor: Alignment.bottomCenter,
      offset: const Offset(0, -10),
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width - 32,
            ),
            child: ValueListenableBuilder<double>(
              valueListenable: _preview,
              builder: (context, value, _) => _hintBody(context, value),
            ),
          ),
        ),
      ),
    ),
  );

  /// BKScrubberCalloutView look: opaque chrome-material fill (no blur, so no
  /// glass stacks on the capsule), continuous 16 corners, title over percent.
  Widget _hintBody(BuildContext context, double value) {
    final preset = widget.preset;
    final eink = preset.isEink;
    final dark = preset.hasDarkBackground;
    final contrast = MediaQuery.highContrastOf(context);
    final Color fill = eink
        ? Colors.white
        : dark
        ? const Color(0xFF2C2C2E)
        : (contrast ? const Color(0xFFF9F9F9) : const Color(0xF0F9F9F9));
    final outer = eink
        ? Colors.black
        : dark
        ? const Color(0x66000000)
        : Color(contrast ? 0x4D000000 : 0x1A000000);
    final outerWidth = eink ? 1.0 : (contrast ? 1.0 : 0.5);
    final muted = eink ? Colors.black : preset.mutedTextColor;
    final text = eink ? Colors.black : preset.textColor;
    return Container(
      key: const ValueKey('reader-progress-drag-hint'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: ShapeDecoration(
        color: fill,
        shape: AppleBooksShape.superellipse(
          16,
          side: BorderSide(color: outer, width: outerWidth),
        ),
        shadows: eink
            ? null
            : const [
                BoxShadow(
                  color: Color(0x40000000),
                  offset: Offset(0, 4),
                  blurRadius: 16,
                ),
              ],
      ),
      foregroundDecoration: dark && !eink
          ? ShapeDecoration(
              shape: AppleBooksShape.superellipse(
                16,
                side: BorderSide(
                  color: const Color(0x33FFFFFF),
                  width: contrast ? 1 : 0.5,
                ),
              ),
            )
          : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.chapterLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: muted,
              fontSize: 10,
              fontWeight: FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            widget.totalPages != null && widget.totalPages! > 0
                ? '第 ${((value * widget.totalPages!).floor() + 1).clamp(1, widget.totalPages!)} / ${widget.totalPages} 页'
                : '${(value * 100).round()}%',
            style: TextStyle(
              color: text,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _hint,
    overlayChildBuilder: _progressHint,
    child: CompositedTransformTarget(
      link: _hintLink,
      child: LiquidGlass(
        key: const ValueKey('reader-progress-capsule'),
        radius: 22,
        tintColor: widget.preset.panelColor,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Row(
          children: [
            GlassIconButton(
              key: const ValueKey('reader-previous-chapter'),
              icon: CupertinoIcons.backward_end,
              label: '上一章',
              liveGlass: false,
              transparent: true,
              haptic: HapticCue.pageTurn,
              onPressed: widget.onPrevious,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: ReaderValueSlider(
                sliderKey: const ValueKey('reader-chrome-progress-slider'),
                label: '本章进度',
                inline: true,
                scrubberStyle: true,
                showLabels: false,
                value: widget.fraction ?? 0,
                reconcileValue: true,
                preset: widget.preset,
                min: 0,
                max: 1,
                divisions: 500,
                hapticSteps: 100,
                format: (value) => '${(value * 100).round()}%',
                onPreview: (value) {
                  if (!mounted) return;
                  _preview.value = value;
                  widget.onPreview(value);
                },
                onCommitted: widget.fraction == null
                    ? null
                    : widget.onCommitted,
                onInteractionChanged: (active) {
                  if (!mounted) return;
                  if (active) {
                    _preview.value = widget.fraction ?? 0;
                    _hint.show();
                  } else {
                    _hint.hide();
                  }
                  widget.onPreviewChanged(active);
                },
              ),
            ),
            const SizedBox(width: 4),
            GlassIconButton(
              key: const ValueKey('reader-next-chapter'),
              icon: CupertinoIcons.forward_end,
              label: '下一章',
              liveGlass: false,
              transparent: true,
              haptic: HapticCue.pageTurn,
              onPressed: widget.onNext,
            ),
          ],
        ),
      ),
    ),
  );
}
