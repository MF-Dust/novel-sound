import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/chapter_text_formatter.dart';
import '../../services/reader_preferences.dart';
import '../../services/reader_dialogue.dart';
import '../../services/ai_reading/ai_models.dart';
import '../../services/text_replacement_engine.dart';
import '../../services/reader_underline_store.dart';
import 'reader_bubble.dart';
import 'reader_illustration.dart';
import '../../models/chapter_ideas.dart';
import 'reader_text_selection.dart';
import 'reader_theme.dart';

part 'layout/reader_layout_queries.dart';

/// Layout inputs exclude brightness and page mode, which do not change text.
@immutable
class ReaderLayoutSpec {
  final Size viewport;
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
  }) : horizontalPadding = preferences.horizontalPadding,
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
         height: preferences.lineHeight,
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
/// TTS text is the body paragraphs (title stripped, images excluded) joined
/// by '\n'; the layout blocks are `[title, ...body]` with image blocks
/// consuming layout space only (placeholder + separator). Walking the
/// blocks while tracking the TTS cursor aligns the two spaces exactly,
/// including chapters with illustrations. A range landing on a paragraph
/// separator clamps to the previous paragraph's end; a range with no
/// overlap returns null.
({int start, int end})? narrationLayoutRange(
  ReaderChapterLayout layout,
  ({int start, int end}) ttsRange,
) {
  var ttsCursor = 0;
  var layoutStart = -1;
  var layoutEnd = -1;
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
  final from = _blockByParaId(layout, startPara);
  final to = endPara == startPara ? from : _blockByParaId(layout, endPara);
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

/// The block whose upstream paragraph id is [paraId], if this layout renders it.
ReaderContentBlock? _blockByParaId(ReaderChapterLayout layout, int paraId) {
  for (final block in layout.blocks) {
    if (block.isImage) continue;
    if (block.paraIndex == paraId) return block;
  }
  return null;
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
  final bool underlined;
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

class ReaderChapterLayout {
  final ReaderLayoutSpec spec;
  final List<ReaderContentBlock> blocks;
  final List<ReaderTextPage> pages;
  final int textLength;
  final double contentHeight;
  final List<_SourceBlock> _sourceBlocks;
  final int sourceTextLength;
  final String _title;
  final String _bodyLegacyText;
  final Map<int, List<(int, int)>>? _precomputedDialogueRanges;

  late final ({int length, List<int> starts}) _legacyMapping =
      _computeLegacyMapping();

  int get legacyTextLength => _legacyMapping.length;

  /// Lazy, presentation-only ranges: toggling marks never reflows the text.
  late final Map<int, List<(int, int)>> dialogueRangesByBlock =
      _dialogueRangesByBlock();

  ReaderChapterLayout._(
    this.spec,
    this.blocks,
    this.pages,
    this.textLength,
    this.contentHeight,
    this._sourceBlocks,
    this.sourceTextLength,
    this._title,
    this._bodyLegacyText,
    this._precomputedDialogueRanges,
  );

  static _PreparedLayoutInputs _prepareInputs({
    required String title,
    required ChapterContent content,
    TextReplacementResult? replacement,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Set<int> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
  }) {
    final source = replacement?.source ?? content;
    final body = source.withoutLeadingTitle(title);
    final bodyCount = body.blocks.length;
    final sourceBlocks = <_SourceBlock>[];
    final inputs = <_PreparedBlockInput>[];
    var sourceOffset = 0;
    var offset = 0;
    var srcCursor = 0;
    final replacedBlocks = replacement?.content.blocks;
    final paragraphMaps = replacement?.paragraphMaps;

    for (var i = 0; i <= bodyCount; i++) {
      final isTitleBlock = i == 0;
      final element = isTitleBlock
          ? ChapterParagraph(title)
          : body.blocks[i - 1];
      final blockIndex = i;
      final sourceText = element is ChapterParagraph ? element.text : '\uFFFC';
      int? originalIndex;
      if (!isTitleBlock) {
        while (srcCursor < source.blocks.length &&
            !identical(source.blocks[srcCursor], element)) {
          srcCursor++;
        }
        if (srcCursor < source.blocks.length) {
          originalIndex = srcCursor;
          srcCursor++;
        }
      }
      final transformed = originalIndex == null || replacedBlocks == null
          ? element
          : replacedBlocks[originalIndex];
      final text = transformed is ChapterParagraph
          ? transformed.text
          : '\uFFFC';
      sourceBlocks.add(
        _SourceBlock(
          sourceOffset,
          sourceText,
          offset,
          text.length,
          originalIndex == null || paragraphMaps == null
              ? null
              : paragraphMaps[originalIndex],
          originalIndex,
        ),
      );
      sourceOffset +=
          sourceText.length + (blockIndex == 0 && sourceText.isEmpty ? 0 : 1);
      final paraIndex = element is ChapterParagraph ? element.paraIndex : null;
      final startMs = element is ChapterParagraph ? element.startMs : null;
      final blkSpans = element is ChapterParagraph
          ? element.blkSpans
          : const <ChapterBlkSpan>[];
      final bubbleCount = paraIndex == null
          ? null
          : paragraphBubbles[paraIndex];
      final bubbleVariant = paraIndex == null
          ? ParagraphBubbleVariant.plain
          : paragraphBubbleVariants[paraIndex] ?? ParagraphBubbleVariant.plain;
      final bubble = bubbleCount == null || bubbleBuilder == null
          ? null
          : bubbleBuilder(paraIndex!, bubbleCount, bubbleVariant);
      // The title is block 0 and is not an editable paragraph, so the ordinal
      // used for identity starts at the first body paragraph. The title itself
      // must not take a textId: its ordinal fallback would be -(-1 + 1) = 0,
      // colliding with an upstream idx="0" on the first body paragraph.
      final textId = element is ChapterParagraph && blockIndex > 0
          ? paragraphUnderlineId(
              paraIndex: paraIndex,
              blockIndex: blockIndex - 1,
            )
          : null;
      final underlined =
          textId != null && underlinedParagraphs.contains(textId);
      inputs.add(
        _PreparedBlockInput(
          element: element,
          index: blockIndex,
          text: text,
          offset: offset,
          paraIndex: paraIndex,
          textId: textId,
          startMs: startMs,
          blkSpans: blkSpans,
          bubbleCount: bubbleCount,
          bubbleVariant: bubbleVariant,
          bubble: bubble,
          underlined: underlined,
        ),
      );
      // An absent title contributes neither text nor a leading newline.
      offset += text.length + (blockIndex == 0 && text.isEmpty ? 0 : 1);
    }
    return _PreparedLayoutInputs(
      bodyLegacyText: body.legacyText,
      sourceBlocks: sourceBlocks,
      inputs: inputs,
      textLength: math.max(0, offset - 1),
      sourceTextLength: math.max(0, sourceOffset - 1),
    );
  }

  static ReaderContentBlock _measureInput(
    _PreparedBlockInput input,
    double top,
    ReaderLayoutSpec spec, [
    _MeasureScratch? scratch,
  ]) {
    final element = input.element;
    if (element is ChapterImage) {
      return _measureImage(
        element,
        index: input.index,
        start: input.offset,
        top: top,
        spec: spec,
      );
    }
    return _measureBlock(
      input.text,
      index: input.index,
      start: input.offset,
      top: top,
      spec: spec,
      paraIndex: input.paraIndex,
      textId: input.textId,
      startMs: input.startMs,
      blkSpans: input.blkSpans,
      bubbleCount: input.bubbleCount,
      bubbleVariant: input.bubbleVariant,
      bubble: input.bubble,
      underlined: input.underlined,
      scratch: scratch,
    );
  }

  static double _measureBlocks(
    List<_PreparedBlockInput> inputs,
    List<ReaderContentBlock> blocks,
    double top,
    ReaderLayoutSpec spec, {
    Stopwatch? stopwatch,
    Duration frameBudget = Duration.zero,
    _MeasureScratch? scratch,
  }) {
    final ownsScratch = scratch == null;
    final activeScratch = scratch ?? _MeasureScratch(spec);
    try {
      while (blocks.length < inputs.length) {
        final block = _measureInput(
          inputs[blocks.length],
          top,
          spec,
          activeScratch,
        );
        blocks.add(block);
        if (block.lines.isNotEmpty) {
          top += block.height + spec.paragraphSpacing;
        }
        if (stopwatch != null &&
            blocks.length < inputs.length &&
            stopwatch.elapsed >= frameBudget) {
          break;
        }
      }
      return top;
    } finally {
      if (ownsScratch) activeScratch.dispose();
    }
  }

  static ReaderChapterLayout _finishLayout(
    _PreparedLayoutInputs prepared,
    List<ReaderContentBlock> blocks,
    double height,
    ReaderLayoutSpec spec,
    String title,
    Map<int, List<(int, int)>>? precomputedDialogueRanges,
  ) => ReaderChapterLayout._(
    spec,
    List.unmodifiable(blocks),
    List.unmodifiable(_paginate(blocks, spec)),
    prepared.textLength,
    height,
    List.unmodifiable(prepared.sourceBlocks),
    prepared.sourceTextLength,
    title,
    prepared.bodyLegacyText,
    precomputedDialogueRanges,
  );

  factory ReaderChapterLayout({
    required String title,
    required ChapterContent content,
    required ReaderLayoutSpec spec,
    TextReplacementResult? replacement,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Set<int> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
    Map<int, List<(int, int)>>? precomputedDialogueRanges,
  }) {
    final prepared = _prepareInputs(
      title: title,
      content: content,
      replacement: replacement,
      paragraphBubbles: paragraphBubbles,
      paragraphBubbleVariants: paragraphBubbleVariants,
      underlinedParagraphs: underlinedParagraphs,
      bubbleBuilder: bubbleBuilder,
    );
    final blocks = <ReaderContentBlock>[];
    final scratch = _MeasureScratch(spec);
    try {
      final height = _measureBlocks(
        prepared.inputs,
        blocks,
        0,
        spec,
        scratch: scratch,
      );
      return _finishLayout(
        prepared,
        blocks,
        height,
        spec,
        title,
        precomputedDialogueRanges,
      );
    } finally {
      scratch.dispose();
    }
  }

  static Future<ReaderChapterLayout> buildAsync({
    required String title,
    required ChapterContent content,
    required ReaderLayoutSpec spec,
    TextReplacementResult? replacement,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Set<int> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
    Map<int, List<(int, int)>>? precomputedDialogueRanges,
    bool Function()? isCancelled,
    Duration frameBudget = const Duration(milliseconds: 4),
  }) async {
    if (isCancelled?.call() == true) {
      throw const ReaderLayoutCancelledException();
    }
    final prepared = _prepareInputs(
      title: title,
      content: content,
      replacement: replacement,
      paragraphBubbles: paragraphBubbles,
      paragraphBubbleVariants: paragraphBubbleVariants,
      underlinedParagraphs: underlinedParagraphs,
      bubbleBuilder: bubbleBuilder,
    );
    final blocks = <ReaderContentBlock>[];
    var height = 0.0;
    final stopwatch = Stopwatch()..start();
    final scratch = _MeasureScratch(spec);
    try {
      while (blocks.length < prepared.inputs.length) {
        height = _measureBlocks(
          prepared.inputs,
          blocks,
          height,
          spec,
          stopwatch: stopwatch,
          frameBudget: frameBudget,
          scratch: scratch,
        );
        if (blocks.length == prepared.inputs.length) break;
        await _yieldFrame();
        if (isCancelled?.call() == true) {
          throw const ReaderLayoutCancelledException();
        }
        stopwatch.reset();
      }
    } finally {
      scratch.dispose();
    }
    if (isCancelled?.call() == true) {
      throw const ReaderLayoutCancelledException();
    }
    return _finishLayout(
      prepared,
      blocks,
      height,
      spec,
      title,
      precomputedDialogueRanges,
    );
  }

  static Future<void> _yieldFrame() async {
    try {
      await SchedulerBinding.instance.scheduleTask(() {}, Priority.animation);
    } catch (_) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  ({int length, List<int> starts}) _computeLegacyMapping() {
    final legacyText = [
      if (_title.isNotEmpty) _title,
      ...splitChapterParagraphs(_bodyLegacyText),
    ].join('\n');
    final starts = List<int>.filled(blocks.length, 0);
    var legacyCursor = 0;
    for (var i = 0; i < blocks.length; i++) {
      final block = blocks[i];
      final sourceText = _sourceBlocks[i].text;
      var legacyStart = legacyCursor;
      if (!block.isImage) {
        final found = legacyText.indexOf(sourceText, legacyCursor);
        if (found >= 0) legacyStart = found;
        legacyCursor = (legacyStart + sourceText.length).clamp(
          0,
          legacyText.length,
        );
      }
      starts[i] = legacyStart;
    }
    return (length: legacyText.length, starts: starts);
  }

  /// First-line indent width. Shared by [_measureBlock] and [blockPainter] so
  /// hit-testing and glyph boxes wrap exactly like the rendered text.
  static double _indentWidth(TextStyle style, ReaderLayoutSpec spec) {
    if (!spec.firstLineIndent) return 0;
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    return math.min(
      (style.fontSize! + (style.letterSpacing ?? 0)) * 2,
      math.max(0.0, spec.width / scale - style.fontSize!),
    );
  }

  /// The indent placeholder: one per body block, bottom-aligned with zero
  /// height (the indent only eats width).
  static PlaceholderDimensions _indentPlaceholder(
    TextStyle style,
    ReaderLayoutSpec spec,
  ) {
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    return PlaceholderDimensions(
      size: Size(_indentWidth(style, spec) * scale, 0),
      alignment: PlaceholderAlignment.bottom,
    );
  }

  /// The bubble placeholder sized so the trailing glyph and the bubble never
  /// overlap; null when the block carries no bubble.
  static PlaceholderDimensions? _bubblePlaceholder({
    required TextStyle style,
    required ReaderLayoutSpec spec,
    required ParagraphBubbleVariant? variant,
    required int? count,
  }) {
    if (count == null) return null;
    final scale = spec.textScaler.scale(style.fontSize!) / style.fontSize!;
    final metrics = ReaderBubbleMetrics.forFontSize(
      spec.textScaler.scale(style.fontSize!),
      variant: variant ?? ParagraphBubbleVariant.plain,
    ).forCount(count);
    // The bubble's own left gap is inside the widget, so its placeholder
    // width has to include it. RenderParagraph wraps the WidgetSpan child in
    // an auto-scaling box (the same `scale` the indent placeholder uses), so
    // the measured box must be scaled too or the last line is measured short
    // and the bubble is clipped.
    return PlaceholderDimensions(
      size: Size(
        (metrics.width + ReaderBubbleMetrics.gap) * scale,
        metrics.height * scale,
      ),
      alignment: PlaceholderAlignment.middle,
    );
  }

  /// A laid-out painter matching what [ReaderBlockText] renders, for
  /// selection hit-testing and per-glyph boxes. Placeholders mirror the
  /// measured span exactly (indent, plus the bubble when the block carries
  /// one) — [TextPainter.setPlaceholderDimensions] asserts the counts match.
  /// The caller owns and disposes the painter.
  static TextPainter blockPainter(
    ReaderContentBlock block,
    ReaderLayoutSpec spec,
  ) {
    final title = block.isTitle;
    final style = title ? spec.titleStyle : spec.bodyStyle;
    var placeholders = 0;
    block.span.visitChildren((span) {
      if (span is PlaceholderSpan) placeholders++;
      return true;
    });
    final painter = TextPainter(
      text: block.span,
      textAlign: block.align,
      textDirection: TextDirection.ltr,
      textScaler: spec.textScaler,
      locale: const Locale('zh', 'CN'),
    );
    if (!title) {
      painter.setPlaceholderDimensions([
        _indentPlaceholder(style, spec),
        if (placeholders >= 2)
          ?_bubblePlaceholder(
            style: style,
            spec: spec,
            variant: block.bubbleVariant,
            count: block.bubbleCount,
          ),
      ]);
    }
    painter.layout(minWidth: spec.width, maxWidth: spec.width);
    return painter;
  }

  static bool _isSafeBmpUnit(int unit) {
    if (unit >= 0xD800 && unit <= 0xDFFF) return false;
    if (unit == 0x200C || unit == 0x200D) return false;
    if (unit >= 0xFE00 && unit <= 0xFE0F) return false;
    if (unit >= 0x0300 && unit <= 0x036F) return false;
    if (unit >= 0x1AB0 && unit <= 0x1AFF) return false;
    if (unit >= 0x1DC0 && unit <= 0x1DFF) return false;
    if (unit >= 0x20D0 && unit <= 0x20FF) return false;
    if (unit >= 0xFE20 && unit <= 0xFE2F) return false;
    if (unit == 0x000A || unit == 0x000D) return false;
    if (unit >= 0x302A && unit <= 0x302F) return false;
    if (unit == 0x3099 || unit == 0x309A) return false;
    return true;
  }

  static bool _isSafeBmpCut(String text, int offset) =>
      offset > 0 &&
      offset < text.length &&
      _isSafeBmpUnit(text.codeUnitAt(offset - 1)) &&
      _isSafeBmpUnit(text.codeUnitAt(offset));

  static Set<int> _characterBoundaries(String text) {
    final boundaries = <int>{0};
    var characterOffset = 0;
    for (final character in text.characters) {
      boundaries.add(characterOffset += character.length);
    }
    return boundaries;
  }

  static ReaderContentBlock _measureBlock(
    String text, {
    required int index,
    required int start,
    int legacyStart = 0,
    required double top,
    required ReaderLayoutSpec spec,
    int? paraIndex,
    int? textId,
    int? startMs,
    List<ChapterBlkSpan> blkSpans = const [],
    int? bubbleCount,
    ParagraphBubbleVariant? bubbleVariant,
    Widget? bubble,
    bool underlined = false,
    _MeasureScratch? scratch,
  }) {
    final title = index == 0;
    final style = title ? spec.titleStyle : spec.bodyStyle;
    final effectiveStyle = underlined && !title
        ? (scratch != null
              ? scratch.underlinedBodyStyle
              : style.copyWith(
                  decoration: TextDecoration.underline,
                  decorationColor: style.color,
                  decorationStyle: TextDecorationStyle.solid,
                  decorationThickness: 1.6,
                ))
        : style;
    final align = title
        ? spec.titleAlign
        : (scratch?.bodyAlign ??
              (spec.justifyText ? TextAlign.justify : TextAlign.start));
    final bubbleSpan = bubble == null || bubbleCount == null
        ? null
        : WidgetSpan(alignment: PlaceholderAlignment.middle, child: bubble);
    final indentSpan = title
        ? null
        : (scratch?.indentSpan ??
              WidgetSpan(
                child: SizedBox(width: _indentWidth(style, spec), height: 0),
              ));
    final span = TextSpan(
      style: effectiveStyle,
      children: [
        ?indentSpan,
        TextSpan(text: text),
        ?bubbleSpan,
      ],
    );
    if (text.isEmpty) {
      return ReaderContentBlock(
        index: index,
        text: text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        height: 0,
        span: span,
        align: align,
        lines: const [],
        paraIndex: paraIndex,
        textId: textId,
        startMs: startMs,
        blkSpans: blkSpans,
        bubbleCount: bubbleCount,
        bubbleVariant: bubbleVariant,
        underlined: underlined,
      );
    }
    final ownsPainter = true;
    final painter = TextPainter(
      text: span,
      textAlign: align,
      textDirection: TextDirection.ltr,
      textScaler: spec.textScaler,
      locale: const Locale('zh', 'CN'),
    );
    try {
      if (!title) {
        if (bubbleSpan == null && scratch != null) {
          painter.setPlaceholderDimensions(scratch.indentOnlyDims);
        } else {
          final indentDim =
              scratch?.indentDim ?? _indentPlaceholder(style, spec);
          painter.setPlaceholderDimensions([
            indentDim,
            ?_bubblePlaceholder(
              style: style,
              spec: spec,
              variant: bubbleVariant,
              count: bubbleCount,
            ),
          ]);
        }
      }
      painter.layout(minWidth: spec.width, maxWidth: spec.width);
      final metricsList = painter.computeLineMetrics();
      if (metricsList.length == 1) {
        return ReaderContentBlock(
          index: index,
          text: text,
          start: start,
          legacyStart: legacyStart,
          top: top,
          height: painter.height,
          span: span,
          align: align,
          lines: List.unmodifiable([
            ReaderTextLine(0, text.length, 0, painter.height),
          ]),
          paraIndex: paraIndex,
          textId: textId,
          startMs: startMs,
          blkSpans: blkSpans,
          bubbleCount: bubbleCount,
          bubbleVariant: bubbleVariant,
        );
      }
      final lineCount = metricsList.length;
      final starts = List<int>.filled(lineCount, 0, growable: false);
      final tops = List<double>.filled(lineCount, 0, growable: false);
      final leading = title ? 0 : 1;
      final plainLength = leading + text.length + (bubbleSpan == null ? 0 : 1);
      var cursor = 0;
      var written = 0;
      for (final line in metricsList) {
        // Hit-testing by y can jump into another line's emoji/RTL glyph box.
        // Walking logical line boundaries keeps offsets ordered in all fonts.
        var range = painter.getLineBoundary(TextPosition(offset: cursor));
        if (range.end <= cursor && cursor < plainLength) {
          range = painter.getLineBoundary(TextPosition(offset: ++cursor));
        }
        starts[written] = (range.start - leading).clamp(0, text.length);
        tops[written] = written == 0 ? 0 : line.baseline - line.ascent;
        written++;
        cursor = range.end;
        final textOffset = cursor - leading;
        if (cursor < plainLength &&
            textOffset >= 0 &&
            textOffset < text.length &&
            text.codeUnitAt(textOffset) == 10) {
          cursor++;
        }
      }
      if (written == 0) {
        return ReaderContentBlock(
          index: index,
          text: text,
          start: start,
          legacyStart: legacyStart,
          top: top,
          height: painter.height,
          span: span,
          align: align,
          lines: List.unmodifiable([
            ReaderTextLine(0, text.length, 0, painter.height),
          ]),
          paraIndex: paraIndex,
          textId: textId,
          startMs: startMs,
          blkSpans: blkSpans,
          bubbleCount: bubbleCount,
          bubbleVariant: bubbleVariant,
        );
      }
      // Some fallback fonts wrap a multi-codepoint emoji onto several lines.
      // Such a cluster, and any indent-only line, must stay on the same page.
      // A line holding only the bubble also has no cut of its own: it keeps
      // riding with the previous line so the bubble never lands alone.
      final cuts = <int>[0];
      if (written > 1) {
        Set<int>? boundaries;
        for (var i = 1; i < written; i++) {
          final cutOffset = starts[i];
          if (cutOffset <= starts[cuts.last] || cutOffset >= text.length) {
            continue;
          }
          if (_isSafeBmpCut(text, cutOffset)) {
            cuts.add(i);
            continue;
          }
          boundaries ??= _characterBoundaries(text);
          if (boundaries.contains(cutOffset)) {
            cuts.add(i);
          }
        }
      }
      return ReaderContentBlock(
        index: index,
        text: text,
        start: start,
        legacyStart: legacyStart,
        top: top,
        height: painter.height,
        span: span,
        align: align,
        lines: List.unmodifiable([
          for (var i = 0; i < cuts.length; i++)
            ReaderTextLine(
              starts[cuts[i]],
              i + 1 < cuts.length ? starts[cuts[i + 1]] : text.length,
              tops[cuts[i]],
              i + 1 < cuts.length ? tops[cuts[i + 1]] : painter.height,
            ),
        ]),
        paraIndex: paraIndex,
        textId: textId,
        startMs: startMs,
        blkSpans: blkSpans,
        bubbleCount: bubbleCount,
        bubbleVariant: bubbleVariant,
      );
    } finally {
      if (ownsPainter) painter.dispose();
    }
  }

  static ReaderContentBlock _measureImage(
    ChapterImage image, {
    required int index,
    required int start,
    int legacyStart = 0,
    required double top,
    required ReaderLayoutSpec spec,
  }) {
    final ratio = image.aspectRatio;
    final usableRatio = ratio != null && ratio.isFinite && ratio > 0
        ? ratio
        : 3 / 4;
    // Reserve the full slot before loading. A decoded image never repaginates
    // the chapter or shifts saved text, and a tall image stays on one page.
    final height = math.min(spec.pageHeight, spec.width / usableRatio);
    return ReaderContentBlock(
      index: index,
      text: '\uFFFC',
      start: start,
      legacyStart: legacyStart,
      top: top,
      height: height,
      span: const TextSpan(),
      align: TextAlign.center,
      lines: [ReaderTextLine(0, 1, 0, height)],
      illustration: image,
    );
  }

  static List<ReaderTextPage> _paginate(
    List<ReaderContentBlock> blocks,
    ReaderLayoutSpec spec, {
    int? pageStart,
  }) {
    final pages = <ReaderTextPage>[];
    var fragments = <ReaderPageFragment>[];
    var column = 0;
    var used = 0.0;
    void finishPage() {
      if (fragments.isEmpty) return;
      pages.add(ReaderTextPage(List.unmodifiable(fragments)));
      fragments = [];
      column = 0;
      used = 0;
    }

    for (final block in blocks) {
      if (block.lines.isEmpty) continue;
      for (var i = 0; i < block.lines.length; i++) {
        final line = block.lines[i];
        if (block.start + line.start == pageStart) finishPage();
        if (fragments.isNotEmpty &&
            used + line.height > spec.pageHeight + .001) {
          if (column + 1 < spec.columns) {
            column++;
            used = 0;
          } else {
            finishPage();
          }
        }
        if (fragments.isNotEmpty &&
            identical(fragments.last.block, block) &&
            fragments.last.column == column) {
          final previous = fragments.removeLast();
          fragments.add(
            ReaderPageFragment(
              block: block,
              firstLine: previous.firstLine,
              lastLine: i,
              top: previous.top,
              column: column,
            ),
          );
        } else {
          fragments.add(
            ReaderPageFragment(
              block: block,
              firstLine: i,
              lastLine: i,
              top: used,
              column: column,
            ),
          );
        }
        used += line.height;
      }
      used += spec.paragraphSpacing;
    }
    finishPage();
    return pages;
  }
}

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
