import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/chapter_text_formatter.dart';
import '../../services/reader_preferences.dart';
import '../../services/text_replacement_engine.dart';
import '../../services/reader_underline_store.dart';
import '../../src/rust/api.dart' as rust;
import '../../src/rust/frb_generated.dart';
import 'reader_bubble.dart';
import 'reader_illustration.dart';
import '../../models/chapter_ideas.dart';
import 'reader_text_selection.dart';
import 'reader_theme.dart';

part 'layout/reader_layout_queries.dart';
part 'layout/reader_layout_types.dart';
part 'layout/reader_layout_widgets.dart';

/// Resumable counterpart of the [ReaderChapterLayout] factory.
///
/// The synchronous factory measures every paragraph in one pass. This builder
/// performs the same steps in the same order, but [step] stops after a caller
/// chosen number of source elements so background pre-building can be spread
/// over frames without blocking the active chapter.
class ReaderChapterLayoutBuilder {
  ReaderChapterLayoutBuilder({
    required this.title,
    required ChapterContent content,
    required this.spec,
    TextReplacementResult? replacement,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Map<int, ReaderHighlightStyle> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
    this.precomputedDialogueRanges,
  }) : _prepared = ReaderChapterLayout._prepareInputs(
         title: title,
         content: content,
         replacement: replacement,
         paragraphBubbles: paragraphBubbles,
         paragraphBubbleVariants: paragraphBubbleVariants,
         underlinedParagraphs: underlinedParagraphs,
         bubbleBuilder: bubbleBuilder,
       ) {
    _scratch = _MeasureScratch(spec);
  }

  final String title;
  final ReaderLayoutSpec spec;
  final _PreparedLayoutInputs _prepared;
  final Map<int, List<(int, int)>>? precomputedDialogueRanges;
  final List<ReaderContentBlock> _blocks = <ReaderContentBlock>[];
  double _height = 0;
  _MeasureScratch? _scratch;
  ReaderChapterLayout? _result;

  bool get isDone => _result != null;

  ReaderChapterLayout? get result => _result;

  void measureAll() {
    while (!step(maxElements: 1 << 30)) {
      // Keep running until the whole chapter is measured.
    }
  }

  /// Measures at most [maxElements] source elements.
  ///
  /// Returns true once the layout is complete and [result] is available.
  bool step({int maxElements = 4}) {
    if (_result != null) return true;
    if (maxElements <= 0) return false;
    _height = ReaderChapterLayout._measureBlocks(
      _prepared.inputs,
      _blocks,
      _height,
      spec,
      scratch: _scratch,
      maxNewBlocks: maxElements,
    );
    if (_blocks.length < _prepared.inputs.length) return false;
    _result = ReaderChapterLayout._finishLayout(
      _prepared,
      _blocks,
      _height,
      spec,
      title,
      precomputedDialogueRanges,
    );
    dispose();
    return true;
  }

  void dispose() {
    _scratch?.dispose();
    _scratch = null;
  }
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

  // Only synchronized listening needs the index. Earlier blocks win when
  // upstream repeats an ID, just as in a forward scan.
  late final Map<int, ReaderContentBlock> _audioParagraphs = {
    for (final block in blocks.reversed)
      if (!block.isImage && block.paraIndex != null) block.paraIndex!: block,
  };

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
    Map<int, ReaderHighlightStyle> underlinedParagraphs = const {},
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
      final underlined = underlinedParagraphs[textId];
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
    int? maxNewBlocks,
  }) {
    final ownsScratch = scratch == null;
    final activeScratch = scratch ?? _MeasureScratch(spec);
    final start = blocks.length;
    try {
      while (blocks.length < inputs.length) {
        if (maxNewBlocks != null && blocks.length >= start + maxNewBlocks) {
          break;
        }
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
        if (maxNewBlocks == null &&
            stopwatch != null &&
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
    Map<int, ReaderHighlightStyle> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
    Map<int, List<(int, int)>>? precomputedDialogueRanges,
  }) {
    final builder = ReaderChapterLayoutBuilder(
      title: title,
      content: content,
      spec: spec,
      replacement: replacement,
      paragraphBubbles: paragraphBubbles,
      paragraphBubbleVariants: paragraphBubbleVariants,
      underlinedParagraphs: underlinedParagraphs,
      bubbleBuilder: bubbleBuilder,
      precomputedDialogueRanges: precomputedDialogueRanges,
    );
    try {
      builder.measureAll();
      return builder.result!;
    } finally {
      builder.dispose();
    }
  }

  static Future<ReaderChapterLayout> buildAsync({
    required String title,
    required ChapterContent content,
    required ReaderLayoutSpec spec,
    TextReplacementResult? replacement,
    Map<int, int> paragraphBubbles = const {},
    Map<int, ParagraphBubbleVariant> paragraphBubbleVariants = const {},
    Map<int, ReaderHighlightStyle> underlinedParagraphs = const {},
    Widget Function(int paraIndex, int count, ParagraphBubbleVariant variant)?
    bubbleBuilder,
    Map<int, List<(int, int)>>? precomputedDialogueRanges,
    bool Function()? isCancelled,
    Duration frameBudget = const Duration(milliseconds: 4),
  }) async {
    if (isCancelled?.call() == true) {
      throw const ReaderLayoutCancelledException();
    }
    final builder = ReaderChapterLayoutBuilder(
      title: title,
      content: content,
      spec: spec,
      replacement: replacement,
      paragraphBubbles: paragraphBubbles,
      paragraphBubbleVariants: paragraphBubbleVariants,
      underlinedParagraphs: underlinedParagraphs,
      bubbleBuilder: bubbleBuilder,
      precomputedDialogueRanges: precomputedDialogueRanges,
    );
    try {
      final stopwatch = Stopwatch()..start();
      while (!builder.isDone) {
        builder.step(maxElements: 1);
        if (builder.isDone) break;
        if (stopwatch.elapsed < frameBudget) continue;
        await _yieldFrame();
        if (isCancelled?.call() == true) {
          throw const ReaderLayoutCancelledException();
        }
        stopwatch.reset();
      }
      if (isCancelled?.call() == true) {
        throw const ReaderLayoutCancelledException();
      }
      return builder.result!;
    } finally {
      builder.dispose();
    }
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
    ReaderHighlightStyle? underlined,
    _MeasureScratch? scratch,
  }) {
    final title = index == 0;
    final style = title ? spec.titleStyle : spec.bodyStyle;
    final effectiveStyle = underlined == null || title
        ? style
        : underlined == ReaderHighlightStyle.underline
        ? style.copyWith(
            decoration: TextDecoration.underline,
            decorationColor: spec.preset.selectionUnderlineColor,
            decorationThickness: 1.6,
          )
        : style.copyWith(
            backgroundColor: AppleBooksHighlightColors.resolve(
              underlined,
              spec.preset,
              customBackground: spec.customBackground,
            ),
          );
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
        underlined: underlined != null,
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

    final limit = spec.pageHeight + .001;
    for (final block in blocks) {
      final lines = block.lines;
      if (lines.isEmpty) continue;
      var i = 0;
      while (i < lines.length) {
        if (block.start + lines[i].start == pageStart) finishPage();
        if (fragments.isNotEmpty && used + lines[i].height > limit) {
          if (column + 1 < spec.columns) {
            column++;
            used = 0;
          } else {
            finishPage();
          }
        }

        // Emit one fragment per run, rather than replacing it on every line.
        // Always consume the first line, even if it exceeds an empty column.
        final first = i;
        final top = used;
        do {
          used += lines[i++].height;
        } while (i < lines.length &&
            block.start + lines[i].start != pageStart &&
            used + lines[i].height <= limit);
        fragments.add(
          ReaderPageFragment(
            block: block,
            firstLine: first,
            lastLine: i - 1,
            top: top,
            column: column,
          ),
        );
      }
      used += spec.paragraphSpacing;
    }
    finishPage();
    return pages;
  }
}
