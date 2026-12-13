part of 'reader_text_selection.dart';

/// The official selection caret (`yd5.j.I()`): a 1dp vertical bar running the
/// full height of the selected line at the glyph edge, with a 3dp circle
/// tangent to the line edge (centre 3dp outside it) — start above, end below.
/// The ink never leaves the line's own row by more than the 6dp dot, so it
/// never covers the neighbouring lines' text. The touch area is far larger
/// than the ink, with the spare space on the far side of the line.
class ReaderSelectionHandle extends StatelessWidget {
  final bool isStart;
  final Color color;

  /// The selected line's measured height — the bar runs exactly this tall.
  final double lineHeight;

  final VoidCallback onDragStart;
  final void Function(Offset globalPosition) onDragUpdate;
  final void Function(Offset globalPosition) onDragEnd;

  const ReaderSelectionHandle({
    super.key,
    required this.isStart,
    required this.color,
    required this.lineHeight,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  static const _circleRadius = 3.0;
  static const _caretWidth = 1.0;

  /// Horizontal touch/ink span; the overlay positions the widget by this.
  static const touchWidth = 24.0;
  static const touchMargin = 16.0;

  /// The dot protrudes 6dp beyond the line edge (centre 3dp out, radius 3).
  static const dotOverhang = _circleRadius * 2;

  double get height => lineHeight + dotOverhang + touchMargin;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    onPanStart: (_) => onDragStart(),
    onPanUpdate: (details) => onDragUpdate(details.globalPosition),
    onPanEnd: (details) => onDragEnd(details.globalPosition),
    child: CustomPaint(
      size: Size(touchWidth, height),
      painter: _CaretPainter(
        isStart: isStart,
        color: color,
        lineHeight: lineHeight,
      ),
    ),
  );
}

class _CaretPainter extends CustomPainter {
  final bool isStart;
  final Color color;
  final double lineHeight;

  static const _circleRadius = ReaderSelectionHandle._circleRadius;
  static const touchMargin = ReaderSelectionHandle.touchMargin;

  const _CaretPainter({
    required this.isStart,
    required this.color,
    required this.lineHeight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    // Bar: 1dp wide along the selected line's full height. Start ink hugs the
    // top of the widget (dot above the line, touch margin below); end ink
    // hugs the bottom (touch margin above, dot below).
    final barTop = isStart ? _circleRadius * 2 : touchMargin;
    final barBottom = barTop + lineHeight;
    canvas.drawLine(
      Offset(size.width / 2, barTop),
      Offset(size.width / 2, barBottom),
      paint..strokeWidth = ReaderSelectionHandle._caretWidth,
    );
    // Dot: centre 3dp outside the line edge, tangent to it.
    final dotCentre = isStart
        ? barTop - _circleRadius
        : barBottom + _circleRadius;
    canvas.drawCircle(Offset(size.width / 2, dotCentre), _circleRadius, paint);
  }

  @override
  bool shouldRepaint(_CaretPainter old) =>
      old.color != color ||
      old.isStart != isStart ||
      old.lineHeight != lineHeight;
}

/// Paints, behind the text: the selection wash (per-line rounded rects around
/// the selected glyphs) and straight range underlines. Line vertical extents
/// come from the measured [ReaderTextLine]s, horizontal extents from glyph
/// boxes of the shared hit-test painter — the same painter the drag uses, so
/// marks and hit-testing can never disagree about the geometry.
class ReaderBlockMarkPainter extends CustomPainter {
  final ReaderContentBlock block;
  final TextPainter painter;
  final (int, int)? selectionRange;
  final List<ReaderRangeUnderline> rangeUnderlines;
  final Color washColor;
  final Color underlineColor;
  final ReaderThemePreset preset;
  final Color? customBackground;
  final (int, int)? narrationRange;
  final Color narrationColor;
  final bool narrationUnderline;
  final List<(int, int)> dialogueRanges;
  final Color dialogueColor;
  final bool dialogueUnderline;
  final List<Rect>? dialogueRects;
  final List<Rect>? narrationRects;
  final List<Rect>? selectionRects;
  final List<List<Rect>>? underlineRects;

  const ReaderBlockMarkPainter({
    required this.block,
    required this.painter,
    required this.selectionRange,
    required this.rangeUnderlines,
    required this.washColor,
    required this.underlineColor,
    this.preset = ReaderThemePreset.light,
    this.customBackground,
    required this.narrationRange,
    required this.narrationColor,
    this.narrationUnderline = false,
    this.dialogueRanges = const [],
    this.dialogueColor = Colors.transparent,
    this.dialogueUnderline = false,
    this.dialogueRects,
    this.narrationRects,
    this.selectionRects,
    this.underlineRects,
  });

  /// Per-line glyph rects for a block-text range: the vertical span of the
  /// measured line, the horizontal span of the glyphs.
  List<Rect> _lineRects(int from, int to) {
    if (to <= from) return const [];
    final leading = block.isTitle ? 0 : 1;
    final rects = <Rect>[];
    for (final line in block.lines) {
      final lineStart = math.max(from, line.start);
      final lineEnd = math.min(to, line.end);
      if (lineEnd <= lineStart) continue;
      final boxes = painter.getBoxesForSelection(
        TextSelection(
          baseOffset: lineStart + leading,
          extentOffset: lineEnd + leading,
        ),
        boxHeightStyle: BoxHeightStyle.tight,
      );
      for (final TextBox box in boxes) {
        if (box.right <= box.left) continue;
        rects.add(Rect.fromLTRB(box.left, line.top, box.right, line.bottom));
      }
    }
    return rects;
  }

  static final Paint _dialoguePaint = Paint()..strokeWidth = 1.2;
  static final Paint _narrationLinePaint = Paint()..strokeWidth = 3;
  static final Paint _fillPaint = Paint();
  static final Paint _solidUnderlinePaint = Paint()..strokeWidth = 1.6;
  static final Paint _dashedUnderlinePaint = Paint()
    ..strokeWidth = 1.4
    ..strokeCap = StrokeCap.round;
  static final Paint _deletionPaint = Paint()..strokeCap = StrokeCap.round;

  @override
  void paint(Canvas canvas, Size size) {
    // Dialogue sits below playback and selection marks, without changing the
    // spans that pagination, comments and selection offsets address.
    final resolvedDialogueRects =
        dialogueRects ??
        [for (final range in dialogueRanges) ..._lineRects(range.$1, range.$2)];
    if (resolvedDialogueRects.isNotEmpty) {
      final dialoguePaint = _dialoguePaint..color = dialogueColor;
      for (final rect in resolvedDialogueRects) {
        if (dialogueUnderline) {
          _strokeRow(canvas, rect, dialoguePaint);
        } else {
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(2)),
            dialoguePaint,
          );
        }
      }
    }
    // A user selection must stay visible over the narrated sentence.
    final narration = narrationRange;
    final resolvedNarrationRects =
        narrationRects ??
        (narration == null
            ? const <Rect>[]
            : _lineRects(narration.$1, narration.$2));
    if (resolvedNarrationRects.isNotEmpty) {
      if (narrationUnderline) {
        // 墨水屏走下划线：色块会整屏拖影，线只刷几行。线要够粗才看得见
        // （2px 在高 dpi 上仍嫌细），颜色由调用方保证是深色/不透明。
        final line = _narrationLinePaint..color = narrationColor;
        for (final rect in resolvedNarrationRects) {
          _strokeRow(canvas, rect, line);
        }
      } else {
        final paint = _fillPaint..color = narrationColor;
        for (final rect in resolvedNarrationRects) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(2)),
            paint,
          );
        }
      }
    }
    final selection = selectionRange;
    final resolvedSelectionRects =
        selectionRects ??
        (selection == null
            ? const <Rect>[]
            : _lineRects(selection.$1, selection.$2));
    if (resolvedSelectionRects.isNotEmpty) {
      final wash = _fillPaint..color = washColor;
      for (final rect in resolvedSelectionRects) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)),
          wash,
        );
      }
    }
    if (rangeUnderlines.isNotEmpty) {
      final line = _solidUnderlinePaint..color = underlineColor;
      final dashed = _dashedUnderlinePaint..color = underlineColor;
      final precomputedUnderlines = underlineRects;
      for (var i = 0; i < rangeUnderlines.length; i++) {
        final underline = rangeUnderlines[i];
        if (underline.deletion) {
          _paintDeletionCaret(canvas, underline);
          continue;
        }
        final List<Rect> rects;
        if (precomputedUnderlines != null && i < precomputedUnderlines.length) {
          rects = precomputedUnderlines[i];
        } else {
          final range = blockSelectionRange(
            block,
            underline.start,
            underline.end,
          );
          rects = range == null ? const [] : _lineRects(range.$1, range.$2);
        }
        for (final rect in rects) {
          if (!underline.dashed &&
              !preset.isEink &&
              underline.style != ReaderHighlightStyle.underline) {
            canvas.drawRect(
              rect,
              _fillPaint
                ..color = AppleBooksHighlightColors.resolve(
                  underline.style,
                  preset,
                  customBackground: customBackground,
                ),
            );
          } else if (underline.dashed) {
            _strokeDashedRow(canvas, rect, dashed);
          } else {
            _strokeRow(canvas, rect, line);
          }
        }
      }
    }
  }

  void _paintDeletionCaret(Canvas canvas, ReaderRangeUnderline underline) {
    final local = (underline.start - block.start).clamp(0, block.text.length);
    final line = lineForOffset(block, local);
    final leading = block.isTitle ? 0 : 1;
    final caret = painter.getOffsetForCaret(
      TextPosition(offset: local + leading),
      Rect.zero,
    );
    final paint = _deletionPaint
      ..color = underlineColor
      ..strokeWidth = underline.dashed ? 1.4 : 1.8;
    canvas.drawLine(
      Offset(caret.dx, line.top + 2),
      Offset(caret.dx, line.bottom - 2),
      paint,
    );
  }

  /// 描一条贴着字形底边的横线（选区下划线与朗读句下划线共用）。
  void _strokeRow(Canvas canvas, Rect rect, Paint line) {
    // Sit the stroke just under the glyphs, inside the line box.
    final y = rect.bottom - .5;
    canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), line);
  }

  /// Low-contrast dotted mark used for AI edits; user underlines stay solid.
  void _strokeDashedRow(Canvas canvas, Rect rect, Paint line) {
    final y = rect.bottom - .5;
    const dash = 2.2;
    const gap = 3.0;
    var x = rect.left;
    while (x < rect.right) {
      final end = math.min(x + dash, rect.right);
      canvas.drawLine(Offset(x, y), Offset(end, y), line);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(ReaderBlockMarkPainter old) =>
      !identical(old.block, block) ||
      !identical(old.painter, painter) ||
      !listEquals(old.dialogueRanges, dialogueRanges) ||
      old.dialogueColor != dialogueColor ||
      old.dialogueUnderline != dialogueUnderline ||
      old.selectionRange != selectionRange ||
      !listEquals(old.rangeUnderlines, rangeUnderlines) ||
      old.washColor != washColor ||
      old.underlineColor != underlineColor ||
      old.preset != preset ||
      old.customBackground != customBackground ||
      old.narrationRange != narrationRange ||
      old.narrationColor != narrationColor ||
      old.narrationUnderline != narrationUnderline;
}
