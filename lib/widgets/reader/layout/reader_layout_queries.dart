part of '../reader_chapter_layout.dart';

extension ReaderChapterLayoutQueries on ReaderChapterLayout {
  Map<int, List<(int, int)>> _dialogueRangesByBlock() {
    if (blocks.length <= 1) return const {};
    final precomputed = _precomputedDialogueRanges;
    if (precomputed != null) {
      if (precomputed.isEmpty) return const {};
      final byBlock = <int, List<(int, int)>>{};
      for (var i = 1; i < blocks.length; i++) {
        final sourceIndex = _sourceBlocks[i].sourceIndex;
        if (sourceIndex == null) continue;
        final ranges = precomputed[sourceIndex];
        if (ranges != null && ranges.isNotEmpty) {
          byBlock[blocks[i].index] = ranges;
        }
      }
      return Map.unmodifiable(byBlock);
    }
    final body = blocks.skip(1);
    final base = blocks[1].start;
    final ranges = readerDialogueRanges(
      body.map((block) => block.text).join('\n'),
    );
    if (ranges.isEmpty) return const {};
    final byBlock = <int, List<(int, int)>>{};
    var first = 0;
    for (final block in body) {
      if (block.isImage || block.text.isEmpty) continue;
      while (first < ranges.length && ranges[first].$2 + base <= block.start) {
        first++;
      }
      final local = <(int, int)>[];
      for (var index = first; index < ranges.length; index++) {
        final range = ranges[index];
        if (range.$1 + base >= block.end) break;
        local.add((
          math.max(range.$1 + base, block.start) - block.start,
          math.min(range.$2 + base, block.end) - block.start,
        ));
      }
      if (local.isNotEmpty) byBlock[block.index] = List.unmodifiable(local);
    }
    return Map.unmodifiable(byBlock);
  }

  /// Maps a final display offset to the AI canonical paragraph/requestText
  /// offset. The layout includes a synthetic title block and image blocks; the
  /// AI snapshot excludes both, so using sourceOffsetForDisplay directly would
  /// shift a selection by the title length or land on the wrong paragraph.
  ({int paragraph, int offset})? snapshotLocationForDisplayOffset(
    int offset,
    AiChapterSnapshot snapshot, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    final sourceOffset = sourceOffsetForDisplay(offset, bias: bias);
    final index = _floorIndex(
      _sourceBlocks.length,
      (i) => _sourceBlocks[i].start <= sourceOffset,
    );
    final block = _sourceBlocks[index];
    final sourceIndex = block.sourceIndex;
    if (sourceIndex == null) return null;
    final paragraph = snapshot.paragraphBlockIndices.indexOf(sourceIndex);
    if (paragraph < 0) return null;
    final local = (sourceOffset - block.start).clamp(0, block.text.length);
    return (
      paragraph: paragraph,
      offset: snapshot.paragraphStarts[paragraph] + local,
    );
  }

  int sourceOffsetForDisplay(
    int offset, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    final block =
        _sourceBlocks[_floorIndex(
          _sourceBlocks.length,
          (i) => _sourceBlocks[i].displayStart <= offset,
        )];
    final local = (offset - block.displayStart).clamp(0, block.displayLength);
    return (block.start + (block.map?.toSource(local, bias: bias) ?? local))
        .clamp(0, sourceTextLength);
  }

  int displayOffsetForSource(
    int offset, {
    TextBoundaryBias bias = TextBoundaryBias.start,
  }) {
    var index = _floorIndex(
      _sourceBlocks.length,
      (i) => _sourceBlocks[i].start <= offset,
    );
    final block = _sourceBlocks[index];
    if (block.displayLength == 0) {
      while (++index < blocks.length) {
        if (blocks[index].text.isNotEmpty) return blocks[index].start;
      }
      for (final previous in blocks.reversed) {
        if (previous.text.isNotEmpty) return previous.end;
      }
      return 0;
    }
    final local = (offset - block.start).clamp(0, block.text.length);
    return (block.displayStart +
            (block.map?.toDisplay(local, bias: bias) ?? local))
        .clamp(0, textLength);
  }

  String sourceTextInRange(int start, int end) {
    final out = StringBuffer();
    final first = _floorIndex(
      _sourceBlocks.length,
      (i) => _sourceBlocks[i].start <= start,
    );
    for (var i = first; i < _sourceBlocks.length; i++) {
      final block = _sourceBlocks[i];
      if (block.start >= end) break;
      final from = math.max(start, block.start) - block.start;
      final to = math.min(end, block.end) - block.start;
      if (to > from) {
        out.write(block.text.substring(from, to).replaceAll('\uFFFC', ''));
      }
    }
    return out.toString();
  }

  double get maxScroll => math.max(
    0,
    contentHeight +
        spec.verticalPadding * 2 +
        spec.footerHeight +
        32 -
        spec.viewport.height,
  );

  int pageForOffset(int offset) =>
      _floorIndex(pages.length, (index) => pages[index].start <= offset);

  /// Repage on the saved line without changing text offsets or line layout.
  ReaderChapterLayout withPageStartAt(int offset) {
    if (offset <= 0 || offset >= textLength || pages.isEmpty) return this;
    final block =
        blocks[_floorIndex(blocks.length, (i) => blocks[i].start <= offset)];
    if (block.lines.isEmpty) return this;
    final line =
        block.lines[_floorIndex(
          block.lines.length,
          (i) => block.start + block.lines[i].start <= offset,
        )];
    final start = block.start + line.start;
    if (pages[pageForOffset(start)].start == start) return this;
    return ReaderChapterLayout._(
      spec,
      blocks,
      List.unmodifiable(
        ReaderChapterLayout._paginate(blocks, spec, pageStart: start),
      ),
      textLength,
      contentHeight,
      _sourceBlocks,
      sourceTextLength,
      _title,
      _bodyLegacyText,
      _precomputedDialogueRanges,
    );
  }

  int offsetFromLegacyText(int offset) {
    if (offset <= 0) return 0;
    final starts = _legacyMapping.starts;
    final target = offset.clamp(0, legacyTextLength);
    var block = blocks.first;
    for (final candidate in blocks) {
      if (candidate.isImage || candidate.text.isEmpty) continue;
      if (starts[candidate.index] > target) break;
      block = candidate;
    }
    final raw = _sourceBlocks[block.index];
    return displayOffsetForSource(
      raw.start + (target - starts[block.index]).clamp(0, raw.text.length),
    );
  }

  int legacyOffsetForText(int offset) {
    if (offset <= 0) return 0;
    final starts = _legacyMapping.starts;
    final block =
        blocks[_floorIndex(blocks.length, (i) => blocks[i].start <= offset)];
    return (starts[block.index] +
            (block.isImage
                ? 0
                : (sourceOffsetForDisplay(offset) -
                          _sourceBlocks[block.index].start)
                      .clamp(0, _sourceBlocks[block.index].text.length)))
        .clamp(0, legacyTextLength);
  }

  /// The first visible line is the anchor, even when its top is partly clipped.
  int textOffsetAtScroll(double scroll) {
    if (scroll <= spec.verticalPadding) return 0;
    var index = _floorIndex(
      blocks.length,
      (index) => spec.verticalPadding + blocks[index].top <= scroll,
    );
    var block = blocks[index];
    final top = spec.verticalPadding + block.top;
    if (scroll >= top + block.height) {
      if (++index >= blocks.length) return textLength;
      block = blocks[index];
      return block.start;
    }
    final line = _floorIndex(
      block.lines.length,
      // Match scrollForTextOffset's additions; subtraction can round down
      // across an exact line boundary.
      (index) => top + block.lines[index].top <= scroll,
    );
    return block.start + block.lines[line].start;
  }

  /// Positions the line below [leadingInset] when the scroll extent allows it.
  double scrollForTextOffset(int offset, {double leadingInset = 0}) {
    if (offset <= 0) return 0;
    if (offset >= textLength) return maxScroll;
    final block =
        blocks[_floorIndex(
          blocks.length,
          (index) => blocks[index].start <= offset,
        )];
    if (block.lines.isEmpty) {
      final visible = blocks.where(
        (b) => b.lines.isNotEmpty && b.start >= offset,
      );
      return visible.isEmpty
          ? maxScroll
          : (spec.verticalPadding + visible.first.top - leadingInset).clamp(
              0,
              maxScroll,
            );
    }
    final line =
        block.lines[_floorIndex(
          block.lines.length,
          (index) => block.start + block.lines[index].start <= offset,
        )];
    return (spec.verticalPadding + block.top + line.top - leadingInset).clamp(
      0,
      maxScroll,
    );
  }

  /// New positions are independent of font, page count and viewport size.
  /// Old records remain readable; pixel ratios are used only for migration.
  ({int textOffset, double scroll}) restore(
    Map<String, dynamic>? saved, {
    required String chapterId,
    required bool startAtEnd,
    required bool paged,
  }) {
    if (startAtEnd) {
      return (
        textOffset: paged ? pages.last.start : textOffsetAtScroll(maxScroll),
        scroll: maxScroll,
      );
    }
    if (saved?['chapterId']?.toString() != chapterId ||
        (saved?['kind'] != null && saved?['kind'] != 'book')) {
      return (textOffset: 0, scroll: 0);
    }
    final rawOffset = saved?['textOffset'];
    if ((saved?['positionVersion'] == 1 || saved?['positionVersion'] == 2) &&
        rawOffset is num &&
        rawOffset.isFinite &&
        rawOffset >= 0 &&
        rawOffset == rawOffset.truncateToDouble()) {
      final offset = saved?['positionVersion'] == 1
          ? offsetFromLegacyText(rawOffset.clamp(0, legacyTextLength).toInt())
          : displayOffsetForSource(
              rawOffset.clamp(0, sourceTextLength).toInt(),
            );
      return (textOffset: offset, scroll: scrollForTextOffset(offset));
    }
    final rawPosition = saved?['position'];
    final rawMax = saved?['maxScroll'];
    var scroll = 0.0;
    if (rawPosition is num && rawPosition.isFinite && rawPosition > 0) {
      scroll = rawMax is num && rawMax.isFinite && rawMax > 0
          ? maxScroll * (rawPosition / rawMax).clamp(0, 1)
          : rawPosition.toDouble().clamp(0, maxScroll);
    }
    return (textOffset: textOffsetAtScroll(scroll), scroll: scroll);
  }

  /// Chapter display text inside [start]..[end], assembled block by block.
  /// Image placeholders (`\uFFFC`, one per illustration for offset math only)
  /// are dropped so copied or underlined text is what a reader would quote.
  String textInRange(int start, int end) {
    final buffer = StringBuffer();
    for (var i = _blockIndexAtOrBefore(start); i < blocks.length; i++) {
      final block = blocks[i];
      if (block.start >= end) break;
      if (block.end <= start) continue;
      final from = math.max(start, block.start) - block.start;
      final to = math.min(end, block.end) - block.start;
      if (to <= from) continue;
      buffer.write(block.text.substring(from, to).replaceAll('\uFFFC', ''));
    }
    return buffer.toString();
  }

  /// Bounds a selection may move within: the first editable text block's
  /// start through the last one's end (the title and image-only chapters are
  /// excluded — a selection cannot begin on a title).
  (int, int)? get selectableTextRange {
    for (final block in blocks) {
      if (block.isTitle || block.isImage || block.lines.isEmpty) continue;
      var last = block;
      for (final candidate in blocks.reversed) {
        if (candidate.isTitle || candidate.isImage || candidate.lines.isEmpty) {
          continue;
        }
        last = candidate;
        break;
      }
      return (block.start, last.end);
    }
    return null;
  }

  // The empty title can share offset zero with the first paragraph. Prefer
  // the last matching start, and check the end separately for separators.
  int _blockIndexAtOrBefore(int offset) =>
      _floorIndex(blocks.length, (i) => blocks[i].start <= offset);

  /// The text block holding [offset], or null past the last block.
  ReaderContentBlock? blockAtOffset(int offset) {
    final block = blocks[_blockIndexAtOrBefore(offset)];
    return block.start <= offset && offset < block.end ? block : null;
  }

  /// The text block a selection bound at [offset] anchors its handle to: the
  /// block holding [offset], or — when [offset] sits on the '\n' separator
  /// between two blocks — the next block for a start bound, the previous one
  /// for an end bound.
  ReaderContentBlock? blockForAnchor(int offset, {required bool isStart}) {
    final index = _blockIndexAtOrBefore(offset);
    final holding = blocks[index];
    if (holding.start <= offset && offset < holding.end) return holding;
    final next = holding.start >= offset ? index : index + 1;
    if (isStart) {
      for (var i = next; i < blocks.length; i++) {
        final block = blocks[i];
        if (!block.isTitle && !block.isImage && block.lines.isNotEmpty) {
          return block;
        }
      }
    }
    // A start beyond the last selectable paragraph also anchors to the left.
    for (var i = next - 1; i >= 0; i--) {
      final block = blocks[i];
      if (!block.isTitle && !block.isImage && block.lines.isNotEmpty) {
        return block;
      }
    }
    return null;
  }
}
