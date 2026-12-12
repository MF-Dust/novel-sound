part of '../reader_chapter_layout.dart';

class _MeasureScratch {
  _MeasureScratch(this.spec)
    : bodyAlign = spec.justifyText ? TextAlign.justify : TextAlign.start,
      indentDim = ReaderChapterLayout._indentPlaceholder(spec.bodyStyle, spec),
      indentSpan = WidgetSpan(
        child: SizedBox(
          width: ReaderChapterLayout._indentWidth(spec.bodyStyle, spec),
          height: 0,
        ),
      ) {
    indentOnlyDims = List<PlaceholderDimensions>.filled(
      1,
      indentDim,
      growable: false,
    );
  }

  final ReaderLayoutSpec spec;
  final TextAlign bodyAlign;
  final PlaceholderDimensions indentDim;
  final WidgetSpan indentSpan;
  late final List<PlaceholderDimensions> indentOnlyDims;

  late final TextStyle underlinedBodyStyle = spec.bodyStyle.copyWith(
    decoration: TextDecoration.underline,
    decorationColor: spec.bodyStyle.color,
    decorationStyle: TextDecorationStyle.solid,
    decorationThickness: 1.6,
  );

  void dispose() {}
}

int _floorIndex(int length, bool Function(int) atOrBefore) {
  var low = 0;
  var high = length - 1;
  while (low < high) {
    final middle = (low + high + 1) ~/ 2;
    if (atOrBefore(middle)) {
      low = middle;
    } else {
      high = middle - 1;
    }
  }
  return low;
}

/// Shared by the scroll list and clipped page fragments.
class ReaderBlockContent extends StatelessWidget {
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;
  final ReaderImageProviderFactory? imageProviderFactory;

  /// Long-press target for a text paragraph (复制 / 从本段听 / 划线). The offset is
  /// the touch point in global coordinates, which the floating action bar
  /// anchors itself to.
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;

  /// 官方的不抬手拖动: while the finger stays down after a long press these
  /// deliver its moves and release, so the selection reshapes without ever
  /// grabbing a handle. Global coordinates.
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;

  /// Selection plumbing. Null = no selection support (marks layer skipped).
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;
  final bool underlinesPreFiltered;

  /// The sentence being narrated, in chapter display-text coordinates.
  final (int, int)? narrationRange;

  const ReaderBlockContent({
    super.key,
    required this.block,
    required this.spec,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.underlinesPreFiltered = false,
    this.narrationRange,
  });

  @override
  Widget build(BuildContext context) {
    final image = block.illustration;
    if (image != null) {
      return ReaderIllustration(
        key: ValueKey('reader-illustration-${block.index}'),
        image: image,
        providerFactory: imageProviderFactory,
      );
    }
    Widget text = ReaderBlockText(block: block, spec: spec);
    // Marks live in the block's own coordinate space, so they scroll with the
    // text; the title never takes part in a selection.
    if (selectionScope != null && !block.isTitle && block.lines.isNotEmpty) {
      text = ReaderBlockMarkLayer(
        key: ValueKey('reader-block-marks-${block.index}'),
        block: block,
        spec: spec,
        scope: selectionScope!,
        selection: selection,
        rangeUnderlines: rangeUnderlines,
        underlinesPreFiltered: underlinesPreFiltered,
        narrationRange: narrationRange,
        child: text,
      );
    }
    if (block.isTitle || onParagraphLongPress == null) return text;
    return GestureDetector(
      key: ValueKey('reader-paragraph-press-${block.index - 1}'),
      behavior: HitTestBehavior.translucent,
      onLongPressStart: (details) =>
          onParagraphLongPress!(block, details.globalPosition),
      onLongPressMoveUpdate: onParagraphLongPressMoveUpdate == null
          ? null
          : (details) =>
                onParagraphLongPressMoveUpdate!(details.globalPosition),
      onLongPressEnd: onParagraphLongPressEnd == null
          ? null
          : (details) => onParagraphLongPressEnd!(details.globalPosition),
      child: text,
    );
  }
}

class ReaderBlockText extends StatelessWidget {
  final ReaderContentBlock block;
  final ReaderLayoutSpec spec;

  const ReaderBlockText({super.key, required this.block, required this.spec});

  @override
  Widget build(BuildContext context) {
    final key = block.isTitle
        ? const ValueKey('reader-chapter-title')
        : ValueKey('reader-paragraph-${block.index - 1}');
    return block.isTitle
        ? Text(
            block.text,
            key: key,
            style: block.span.style,
            textAlign: block.align,
            textScaler: spec.textScaler,
            textDirection: TextDirection.ltr,
            locale: const Locale('zh', 'CN'),
          )
        : Text.rich(
            block.span,
            key: key,
            style: block.span.style,
            textAlign: block.align,
            textScaler: spec.textScaler,
            textDirection: TextDirection.ltr,
            locale: const Locale('zh', 'CN'),
            semanticsLabel: block.text,
          );
  }
}
