part of '../reader_chapter_layout.dart';

/// Layout inputs exclude brightness and page mode, which do not change text.
@immutable
class ReaderLayoutSpec {
  final Size viewport;
  final ReaderThemePreset preset;
  final Color? customBackground;
  final TextScaler textScaler;
  final TextStyle bodyStyle;
  final TextStyle titleStyle;
  final TextAlign titleAlign;
  final double horizontalPadding;
  final double verticalPadding;
  final double paragraphSpacing;
  final bool firstLineIndent;
  final bool justifyText;
  final int columns;

  ReaderLayoutSpec({
    required this.viewport,
    required this.textScaler,
    required ReaderPreferences preferences,
    required String? fontFamily,
  }) : preset = preferences.themePreset,
       customBackground = preferences.customBackgroundColor == null
           ? null
           : Color(preferences.customBackgroundColor!),
       horizontalPadding = preferences.horizontalPadding,
       verticalPadding = preferences.verticalPadding,
       paragraphSpacing = preferences.paragraphSpacing,
       firstLineIndent = preferences.firstLineIndent,
       justifyText = preferences.justifyText,
       columns = preferences.pageMode == ReaderPageMode.paged
           ? preferences.columnMode.resolveColumns(viewport)
           : 1,
       titleAlign = preferences.titleAlignment == ReaderTitleAlignment.center
           ? TextAlign.center
           : TextAlign.start,
       bodyStyle = TextStyle(
         inherit: false,
         color: preferences.effectiveTextColor,
         fontFamily: fontFamily,
         fontSize: preferences.fontSize,
         fontWeight: FontWeight.values[preferences.fontWeight ~/ 100 - 1],
         height: preferences.effectiveLineHeight,
         letterSpacing: preferences.letterSpacing,
         textBaseline: TextBaseline.alphabetic,
       ),
       titleStyle = TextStyle(
         inherit: false,
         color: preferences.effectiveTextColor,
         fontFamily: fontFamily,
         fontSize: preferences.titleSize,
         fontWeight: FontWeight.w600,
         height: 1.55,
         letterSpacing: 0,
         textBaseline: TextBaseline.alphabetic,
       );

  double get pageWidth => math.max(1, viewport.width - horizontalPadding * 2);
  double get columnGap => columns > 1
      ? math.min(math.max(24.0, horizontalPadding * 2), pageWidth * 0.25)
      : 0;
  double get width => columns > 1
      ? math.max(1, (pageWidth - columnGap * (columns - 1)) / columns)
      : pageWidth;
  double get pagePadding => math.min(verticalPadding, viewport.height / 4);
  double get pageHeight => math.max(1, viewport.height - pagePadding * 2);
  double get navigationHeight => math.max(48, textScaler.scale(14) * 1.4 + 24);
  double get footerHeight => navigationHeight + 12;

  @override
  bool operator ==(Object other) =>
      other is ReaderLayoutSpec &&
      viewport == other.viewport &&
      preset == other.preset &&
      customBackground == other.customBackground &&
      textScaler == other.textScaler &&
      bodyStyle == other.bodyStyle &&
      titleStyle == other.titleStyle &&
      titleAlign == other.titleAlign &&
      horizontalPadding == other.horizontalPadding &&
      verticalPadding == other.verticalPadding &&
      paragraphSpacing == other.paragraphSpacing &&
      firstLineIndent == other.firstLineIndent &&
      justifyText == other.justifyText &&
      columns == other.columns;

  @override
  int get hashCode => Object.hash(
    viewport,
    preset,
    customBackground,
    textScaler,
    bodyStyle,
    titleStyle,
    titleAlign,
    horizontalPadding,
    verticalPadding,
    paragraphSpacing,
    firstLineIndent,
    justifyText,
    columns,
  );
}

@immutable
class ReaderTextLine {
  final int start;
  final int end;
  final double top;
  final double bottom;

  const ReaderTextLine(this.start, this.end, this.top, this.bottom);

  double get height => bottom - top;
}

@immutable
class ReaderContentBlock {
  final int index;
  final String text;
  final int start;
  final int legacyStart;
  final double top;
  final double height;
  final TextSpan span;
  final TextAlign align;
  final List<ReaderTextLine> lines;
  final ChapterImage? illustration;

  /// Upstream paragraph id, when the source carried one. Paragraph-comment
  /// bubbles are keyed by this, not by the block's ordinal position.
  ///
  /// The 听书 timeline addresses text by this id too, so listen-along
  /// highlighting resolves through it rather than through [index].
  final int? paraIndex;

  /// Inline `<blk>` boundaries of this paragraph, in reading order.
  ///
  /// `positionV2` from the audio timeline addresses text as
  /// `(element index, offset inside that element)`, so turning it into a
  /// paragraph offset needs these. Empty when the markup had no `<blk>` or the
  /// paragraph was rewritten while parsing; callers then use the paragraph-level
  /// offsets, which every point carries as well.
  final List<ChapterBlkSpan> blkSpans;

  /// Identity of this paragraph for local features (划线, the long-press menu):
  /// [paraIndex] when the markup carried one, else an ordinal-derived id. The
  /// title block has none — it is not a paragraph the user edits.
  final int? textId;

  /// Start of this paragraph's audio in the chapter, in milliseconds, when the
  /// chapter shipped a spoken timeline. 从本段听 seeks to this.
  final int? startMs;

  /// Paragraph-comment count rendered as a bubble at the end of the last line;
  /// null when the paragraph has none or the upstream gate did not pass.
  final int? bubbleCount;

  /// Which official mask the bubble uses; see [bubbleCount].
  final ParagraphBubbleVariant? bubbleVariant;

  /// Whether this paragraph carries a locally saved 划线.
  final bool underlined;

  const ReaderContentBlock({
    required this.index,
    required this.text,
    required this.start,
    this.legacyStart = 0,
    required this.top,
    required this.height,
    required this.span,
    required this.align,
    required this.lines,
    this.illustration,
    this.paraIndex,
    this.textId,
    this.startMs,
    this.bubbleCount,
    this.bubbleVariant,
    this.underlined = false,
    this.blkSpans = const [],
  });

  int get end => start + text.length;
  bool get isTitle => index == 0;
  bool get isImage => illustration != null;
}

/// Translates a TTS sentence range into layout display-text coordinates.
///
/// TTS text is the chapter title (when [spokenTitleLength] > 0) and the body
/// paragraphs (title stripped, images excluded) joined by '\n'; the layout
/// blocks are `[title, ...body]` with image blocks consuming layout space
/// only (placeholder + separator). Walking the blocks while tracking the TTS
/// cursor aligns the two spaces exactly, including chapters with
/// illustrations. A range landing on a paragraph separator clamps to the
/// previous paragraph's end; a range with no overlap returns null.
({int start, int end})? narrationLayoutRange(
  ReaderChapterLayout layout,
  ({int start, int end}) ttsRange, {
  int spokenTitleLength = 0,
}) {
  var ttsCursor = 0;
  var layoutStart = -1;
  var layoutEnd = -1;
  if (spokenTitleLength > 0 && layout.blocks.isNotEmpty) {
    final titleBlock = layout.blocks[0];
    final from = math.max(ttsRange.start, 0);
    final to = math.min(ttsRange.end, spokenTitleLength);
    if (to > from) {
      final localStart = from.clamp(0, titleBlock.text.length);
      final localEnd = to.clamp(localStart, titleBlock.text.length);
      if (localEnd > localStart) {
        layoutStart = titleBlock.start + localStart;
        layoutEnd = titleBlock.start + localEnd;
      }
    }
    ttsCursor = spokenTitleLength + 1; // '\n' separator after the title.
  }
  for (var i = 1; i < layout.blocks.length; i++) {
    final block = layout.blocks[i];
    if (block.isImage) continue;
    final ttsStart = ttsCursor;
    final ttsEnd = ttsCursor + block.text.length;
    final from = math.max(ttsRange.start, ttsStart) - ttsStart;
    final to = math.min(ttsRange.end, ttsEnd) - ttsStart;
    if (to > from) {
      final start = block.start + from;
      final end = block.start + to;
      if (layoutStart < 0) layoutStart = start;
      layoutEnd = end;
    }
    ttsCursor = ttsEnd + 1; // '\n' separator in TTS text.
  }
  if (layoutStart < 0) return null;
  return (start: layoutStart, end: layoutEnd);
}

/// Maps a 听书 time-point range onto the layout's absolute character offsets.
///
/// The upstream addresses text by **paragraph id** (`<p idx="N">`, which the
/// official client calls `IDragonParagraph.getId()`), not by display order, so
/// the match goes through [ReaderContentBlock.paraIndex]. Display order and id
/// order disagree whenever the markup holds marker-only or empty paragraphs —
/// which is why counting paragraphs here lit the wrong text.
/// Replacement maps translate the original paragraph offsets into display text.
///
/// Offsets are half-open here: the caller passes `endOffset + 1` because the
/// upstream end offset is inclusive (official `toTargetTextBlock` does the same
/// `+1`).
///
/// When [startElementIndex]/[startElementOffset] are supplied and the paragraph
/// recorded its `<blk>` spans, the start is narrowed to that element:
/// `positionV2` addresses text one level deeper than the paragraph.
///
/// Returns `null` when the point addresses nothing in this layout — a stale
/// timeline, a title-only point, or a paragraph this chapter does not render.
/// Callers treat that as "no highlight": a wrong highlight is worse than none.
({int start, int end})? audioTimePointLayoutRange(
  ReaderChapterLayout layout,
  int startPara,
  int startParaOff,
  int endPara,
  int endParaOff, {
  int? startElementIndex,
  int? startElementOffset,
}) {
  final from = layout._audioParagraphs[startPara];
  final to = endPara == startPara ? from : layout._audioParagraphs[endPara];
  if (from == null || to == null) return null;

  final fromSource = layout._sourceBlocks[from.index];
  final toSource = layout._sourceBlocks[to.index];
  final startInPara = _paraOffset(
    from,
    startParaOff,
    startElementIndex,
    startElementOffset,
  ).clamp(0, fromSource.text.length);
  // A range that spans paragraphs lights from this paragraph's start offset to
  // the last one's end offset; the single absolute span covers everything
  // between them, which is what the reader paints.
  final endInPara = endParaOff.clamp(0, toSource.text.length);

  final start =
      from.start +
      (fromSource.map?.toDisplay(startInPara, bias: TextBoundaryBias.start) ??
          startInPara);
  final end =
      to.start +
      (toSource.map?.toDisplay(endInPara, bias: TextBoundaryBias.end) ??
          endInPara);
  if (end <= start) return null;
  return (start: start, end: end);
}

/// Paragraph offset for a point, preferring the `positionV2` element when the
/// paragraph recorded its `<blk>` boundaries.
int _paraOffset(
  ReaderContentBlock block,
  int paraOffset,
  int? elementIndex,
  int? elementOffset,
) {
  final spans = block.blkSpans;
  // element_index < 0 means the upstream sent no element coordinate, and in that
  // case element_offset already is the paragraph offset (official `S(-1, x)`
  // returns x unchanged).
  if (spans.isEmpty || elementIndex == null || elementIndex < 0) {
    return paraOffset;
  }
  final offset = elementOffset ?? 0;
  for (final span in spans) {
    if (span.elementIndex < elementIndex) continue;
    if (span.elementIndex == elementIndex) {
      return span.start + offset.clamp(0, span.length);
    }
    break;
  }
  // The element is not in this paragraph: trust the paragraph-level offset,
  // which the upstream sends alongside every positionV2.
  return paraOffset;
}

/// A slice retains its original paragraph layout, including justification.
/// Reflowing a substring here would change line breaks and repeat indentation.
@immutable
class ReaderPageFragment {
  final ReaderContentBlock block;
  final int firstLine;
  final int lastLine;
  final double top;
  final int column;

  const ReaderPageFragment({
    required this.block,
    required this.firstLine,
    required this.lastLine,
    required this.top,
    this.column = 0,
  });

  double get sourceTop => block.lines[firstLine].top;
  double get height => block.lines[lastLine].bottom - sourceTop;
  int get start => block.start + block.lines[firstLine].start;
  int get end => block.start + block.lines[lastLine].end;
  String get text =>
      block.text.substring(start - block.start, end - block.start);
}

@immutable
class ReaderTextPage {
  final List<ReaderPageFragment> fragments;

  const ReaderTextPage(this.fragments);

  int get start => fragments.first.start;
  int get end => fragments.last.end;
  double get height {
    var maxBottom = 0.0;
    for (final fragment in fragments) {
      final bottom = fragment.top + fragment.height;
      if (bottom > maxBottom) maxBottom = bottom;
    }
    return maxBottom;
  }
}

// Note: 两种阅读方式共用行测量，进度保存规范化正文的文字偏移；见
// .agents/notes/implemented/feature/2026-09-10-reader-pagination.md
class _SourceBlock {
  const _SourceBlock(
    this.start,
    this.text,
    this.displayStart,
    this.displayLength,
    this.map,
    this.sourceIndex,
  );
  final int start, displayStart, displayLength;
  final String text;
  final int? sourceIndex;
  final TextOffsetMap? map;
  int get end => start + text.length;
}

class ReaderLayoutCancelledException implements Exception {
  const ReaderLayoutCancelledException();

  @override
  String toString() => 'Layout cancelled';
}

class _PreparedBlockInput {
  const _PreparedBlockInput({
    required this.element,
    required this.index,
    required this.text,
    required this.offset,
    required this.paraIndex,
    required this.textId,
    required this.startMs,
    required this.blkSpans,
    required this.bubbleCount,
    required this.bubbleVariant,
    required this.bubble,
    required this.underlined,
  });

  final ChapterBlock element;
  final int index;
  final String text;
  final int offset;
  final int? paraIndex;
  final int? textId;
  final int? startMs;
  final List<ChapterBlkSpan> blkSpans;
  final int? bubbleCount;
  final ParagraphBubbleVariant bubbleVariant;
  final Widget? bubble;
  final ReaderHighlightStyle? underlined;
}

class _PreparedLayoutInputs {
  const _PreparedLayoutInputs({
    required this.bodyLegacyText,
    required this.sourceBlocks,
    required this.inputs,
    required this.textLength,
    required this.sourceTextLength,
  });

  final String bodyLegacyText;
  final List<_SourceBlock> sourceBlocks;
  final List<_PreparedBlockInput> inputs;
  final int textLength;
  final int sourceTextLength;
}
