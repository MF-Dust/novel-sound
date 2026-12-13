import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/chapter_ideas.dart';
import '../../services/ai_reading/ai_controller.dart';
import '../../services/chapter_text_formatter.dart';
import '../../services/reader_underline_store.dart';
import '../../services/reader_preferences.dart';
import '../../services/text_replacement_engine.dart';
import 'reader_chapter_layout.dart';
import 'reader_scroll_anchor.dart';
import 'reader_joined_chapter_end.dart';

class JoinedReaderChapter {
  const JoinedReaderChapter(
    this.chapterId,
    this.text,
    this.content,
    this.replacement,
    this.layout, {
    this.ideas = ChapterIdeas.empty,
    this.underlines = const {},
    this.rangeUnderlines = const [],
    this.displayRevision = -1,
    this.aiView,
  });

  /// Catalog identity. A catalog refresh can insert, remove or reorder
  /// chapters, so index alone cannot tell whether a cached window entry still
  /// belongs where it is.
  final String chapterId;
  final String text;
  final ChapterContent content;
  final TextReplacementResult? replacement;
  final ReaderChapterLayout layout;
  final ChapterIdeas ideas;
  final Map<int, ReaderHighlightStyle> underlines;
  final List<ReaderRangeUnderline> rangeUnderlines;

  /// Content-derived AI display revision (mode + formal result + protection +
  /// custom rules). Used to decide whether a cached neighbor layout is stale.
  final int displayRevision;

  /// Travels with the content/layout so adopting a neighbor also adopts its
  /// chapter-specific snapshot, rather than reusing the previously read one.
  final AiChapterView? aiView;
}

class JoinedReaderPosition {
  const JoinedReaderPosition(this.index, this.chapter, this.scroll, this.start);
  final int index;
  final JoinedReaderChapter chapter;
  final double scroll;
  final double start;
}

/// A bounded window of measured chapters. Extending either end preserves the
/// visible text; positions exposed to history always remain chapter-relative.
class ReaderJoinedScroll extends StatefulWidget {
  const ReaderJoinedScroll({
    super.key,
    required this.controller,
    required this.index,
    required this.chapter,
    required this.chapterCount,
    required this.catalogRevision,
    required this.chapterIndexById,
    required this.loader,
    required this.onPosition,
    required this.onDragStart,
    required this.blockBuilder,
    this.showParagraphBubbles = true,
    this.onChapterComments,
    this.decorate,
  });

  final ScrollController controller;
  final int index;
  final JoinedReaderChapter chapter;
  final int chapterCount;

  /// Bumped by the host whenever the catalog list is replaced. A changed
  /// catalog invalidates the index-keyed window and any in-flight loads.
  final int catalogRevision;

  /// Chapter id → position in the current catalog. Used to carry measured
  /// chapters across insertions/removals/reorders by identity, not old index.
  final Map<String, int> chapterIndexById;
  final Future<JoinedReaderChapter> Function(int, ReaderLayoutSpec) loader;
  final Future<JoinedReaderChapter?> Function(int, JoinedReaderChapter)?
  decorate;
  final ValueChanged<JoinedReaderPosition> onPosition;
  final VoidCallback onDragStart;
  final bool showParagraphBubbles;
  final void Function(int, JoinedReaderChapter)? onChapterComments;
  final Widget Function(int, ReaderChapterLayout, ReaderContentBlock)
  blockBuilder;

  @override
  State<ReaderJoinedScroll> createState() => ReaderJoinedScrollState();
}

class ReaderJoinedScrollState extends State<ReaderJoinedScroll> {
  static const _dividerHeight = 56.0;
  final _chapters = <int, JoinedReaderChapter>{};
  final _pending = <int>{};
  final _errors = <int>{};
  int _generation = 0;
  bool _adjusting = false;
  bool _scheduled = false;
  double? _pendingOffset;
  int _restoreRevision = 0;
  double _pendingCorrection = 0;
  bool _refreshing = false;

  List<int>? _sortedIndices;
  List<double>? _chapterStarts;
  List<({int index, ReaderContentBlock? block, double height})>? _cachedRows;
  double? _cachedExtent;
  ReaderLayoutSpec? _cachedSpec;

  void _invalidateGeometryCache() {
    _sortedIndices = null;
    _chapterStarts = null;
    _cachedRows = null;
    _cachedExtent = null;
    _cachedSpec = null;
  }

  void _ensureGeometryCache() {
    final spec = widget.chapter.layout.spec;
    if (_sortedIndices != null && _cachedSpec == spec) return;
    final indices = _chapters.keys.toList()..sort();
    final starts = List<double>.filled(indices.length, 0.0);
    final rows = <({int index, ReaderContentBlock? block, double height})>[];
    var start = 0.0;
    var extent = _dividerHeight;
    for (var k = 0; k < indices.length; k++) {
      final index = indices[k];
      starts[k] = start;
      final chapter = _chapters[index]!;
      final layout = chapter.layout;
      rows.add((index: index, block: null, height: spec.verticalPadding));
      extent += spec.verticalPadding;
      for (final block in layout.blocks) {
        final rowHeight = block.lines.isEmpty
            ? 0.0
            : block.height + spec.paragraphSpacing;
        rows.add((index: index, block: block, height: rowHeight));
        extent += rowHeight;
      }
      final endHeight = spec.verticalPadding + _endHeight(chapter);
      rows.add((index: index, block: null, height: endHeight));
      extent += endHeight;
      start += _height(chapter);
    }
    _sortedIndices = indices;
    _chapterStarts = starts;
    _cachedRows = rows;
    _cachedExtent = extent;
    _cachedSpec = spec;
  }

  List<int> get _indices {
    _ensureGeometryCache();
    return _sortedIndices!;
  }

  JoinedReaderChapter? chapterAt(int index) => _chapters[index];

  double _height(JoinedReaderChapter chapter) =>
      chapter.layout.contentHeight +
      chapter.layout.spec.verticalPadding * 2 +
      _endHeight(chapter);

  double _endHeight(JoinedReaderChapter chapter) =>
      ReaderJoinedChapterEnd.height(
        chapter.layout.spec.textScaler,
        chapter.ideas.isNotEmpty,
      );

  double chapterStart(int index) {
    _ensureGeometryCache();
    final indices = _sortedIndices!;
    final starts = _chapterStarts!;
    if (indices.isEmpty) return 0.0;
    var lo = 0;
    var hi = indices.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (indices[mid] < index) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo < starts.length) return starts[lo];
    return starts.last + _height(_chapters[indices.last]!);
  }

  JoinedReaderPosition? get position {
    if (!widget.controller.hasClients || _chapters.isEmpty) return null;
    _ensureGeometryCache();
    final indices = _sortedIndices!;
    final starts = _chapterStarts!;
    if (indices.isEmpty) return null;
    final pixels =
        _pendingOffset ?? widget.controller.offset + _pendingCorrection;
    var lo = 0;
    var hi = starts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (starts[mid] <= pixels) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final index = indices[lo];
    final start = starts[lo];
    final chapter = _chapters[index]!;
    return JoinedReaderPosition(
      index,
      chapter,
      math.max(0, pixels - start),
      start,
    );
  }

  @override
  void initState() {
    super.initState();
    _chapters[widget.index] = widget.chapter;
    widget.controller.addListener(_schedulePosition);
    _schedulePosition();
  }

  @override
  void dispose() {
    ++_generation;
    widget.controller.removeListener(_schedulePosition);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ReaderJoinedScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    final spec = widget.chapter.layout.spec;
    final before = position;
    // A directory refresh usually rebuilds the list without moving anything.
    // Only a changed id → index map makes the cached indices stale; a new list
    // identity with the same mapping must not reset the window on every resume.
    final catalogChanged =
        oldWidget.catalogRevision != widget.catalogRevision &&
        !_sameCatalogIndex(oldWidget.chapterIndexById, widget.chapterIndexById);
    final textChanged =
        oldWidget.index == widget.index &&
        oldWidget.chapter.text != widget.chapter.text;
    if (catalogChanged ||
        oldWidget.chapter.layout.spec != spec ||
        oldWidget.showParagraphBubbles != widget.showParagraphBubbles ||
        textChanged) {
      // A font/width/text/catalog change invalidates adjacent measurements. An
      // AI replacement on the current chapter does NOT: keep the measured
      // neighbors and only swap the current chapter's layout.
      ++_generation;
      _pending.clear();
      _errors.clear();
      _pendingCorrection = 0;
      if (catalogChanged &&
          oldWidget.chapter.layout.spec == spec &&
          !textChanged) {
        _remapCatalogChapters();
      } else {
        _chapters.clear();
      }
      _chapters[widget.index] = widget.chapter;
      _invalidateGeometryCache();
      if (catalogChanged && before != null) {
        // The catalog moved chapters under our feet. Follow the chapter that
        // was under the eye to its new position, keeping the same text offset;
        // stale entries and callbacks were dropped above.
        _restoreCatalogAnchor(before);
      } else if (oldWidget.chapter.layout.spec == spec &&
          before?.index == widget.index) {
        final textOffset = before!.chapter.layout.textOffsetAtScroll(
          before.scroll,
        );
        _correctBy(
          widget.chapter.layout.scrollForTextOffset(textOffset) +
              before.scroll -
              before.chapter.layout.scrollForTextOffset(textOffset) -
              widget.controller.offset,
        );
      }
    } else {
      // Keep outgoing bubbles and measurements: changing the active chapter
      // or applying an AI result to only that chapter must not change the
      // geometry of neighbors already on screen.
      final oldCurrent = _chapters[widget.index];
      _chapters[widget.index] = widget.chapter;
      _invalidateGeometryCache();
      if (before != null && _chapters.containsKey(before.index)) {
        final layoutChanged =
            oldCurrent == null ||
            !identical(oldCurrent.layout, widget.chapter.layout);
        final replacementChanged =
            oldWidget.chapter.replacement != widget.chapter.replacement;
        if (oldWidget.index != widget.index ||
            layoutChanged ||
            replacementChanged) {
          final textOffset = before.chapter.layout.textOffsetAtScroll(
            before.scroll,
          );
          _correctBy(
            chapterStart(before.index) +
                _chapters[before.index]!.layout.scrollForTextOffset(
                  textOffset,
                ) +
                before.scroll -
                before.chapter.layout.scrollForTextOffset(textOffset) -
                (before.start + before.scroll),
          );
        }
      }
    }
    _schedulePosition();
  }

  static bool _sameCatalogIndex(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  /// Carries already-measured chapters to their new catalog positions. Entries
  /// whose chapter id disappeared are dropped with the rest of the window.
  void _remapCatalogChapters() {
    final retained = <int, JoinedReaderChapter>{};
    for (final chapter in _chapters.values) {
      final index = widget.chapterIndexById[chapter.chapterId];
      if (index != null) retained[index] = chapter;
    }
    _chapters
      ..clear()
      ..addAll(retained);
  }

  void _restoreCatalogAnchor(JoinedReaderPosition before) {
    final index = widget.chapterIndexById[before.chapter.chapterId];
    if (index == null) return;
    final chapter = _chapters[index];
    if (chapter == null) return;
    final textOffset = before.chapter.layout.textOffsetAtScroll(before.scroll);
    _restoreAfterLayout(
      chapterStart(index) + chapter.layout.scrollForTextOffset(textOffset),
    );
  }

  /// Loads already-cached neighboring chapters again and swaps only those
  /// whose AI display revision changed. The visible chapter is owned by the
  /// host through `didUpdateWidget`; this method never replaces it.
  Future<void> refreshChapters() async {
    if (!mounted || _chapters.isEmpty || _refreshing) return;
    _refreshing = true;
    try {
      final generation = _generation;
      final indices = _chapters.keys
          .where((index) => index != widget.index)
          .toList(growable: false);
      for (final index in indices) {
        final old = _chapters[index];
        if (old == null) continue;
        JoinedReaderChapter fresh;
        try {
          fresh = await widget.loader(index, old.layout.spec);
        } catch (_) {
          continue;
        }
        if (!mounted ||
            generation != _generation ||
            !_chapters.containsKey(index)) {
          return;
        }
        if (index == widget.index || !identical(old, _chapters[index])) {
          continue;
        }
        if (fresh.displayRevision == old.displayRevision) continue;
        _replaceChapter(index, fresh);
        unawaited(_decorate(index, fresh));
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _decorate(int index, JoinedReaderChapter base) async {
    final decorate = widget.decorate;
    if (decorate == null) return;
    try {
      final fresh = await decorate(index, base);
      if (!mounted || fresh == null) return;
      // A catalog refresh may have moved the chapter since the load started.
      // Follow its identity instead of trusting the old index.
      final current = widget.chapterIndexById[base.chapterId];
      if (current == null || !identical(_chapters[current], base)) return;
      _replaceChapter(current, fresh);
    } catch (_) {
      // Missing annotations must never turn readable text into a load error.
    }
  }

  void _replaceChapter(int index, JoinedReaderChapter chapter) {
    if (!mounted) return;
    final old = _chapters[index];
    if (old == null) return;
    final before = position;
    final oldHeight = _height(old);
    setState(() {
      _chapters[index] = chapter;
      _invalidateGeometryCache();
    });
    final newHeight = _height(chapter);
    if (before != null) {
      if (index < before.index) {
        // Everything before the visible chapter got taller/shorter. Move the
        // scroll offset by the delta so the same text stays under the eye.
        _correctBy(newHeight - oldHeight);
      } else if (index == before.index) {
        final textOffset = before.chapter.layout.textOffsetAtScroll(
          before.scroll,
        );
        _correctBy(
          chapter.layout.scrollForTextOffset(textOffset) -
              before.chapter.layout.scrollForTextOffset(textOffset),
        );
      }
    }
    _schedulePosition();
  }

  void jumpToChapterOffset(int index, double offset) {
    if (!widget.controller.hasClients) return;
    if (_adjusting || _pendingCorrection != 0) {
      _restoreAfterLayout(chapterStart(index) + offset);
      return;
    }
    widget.controller.jumpTo(
      (chapterStart(index) + offset).clamp(
        0,
        widget.controller.position.maxScrollExtent,
      ),
    );
  }

  void _correctBy(double delta) {
    if (delta.abs() < .001) return;
    _pendingCorrection += delta;
    if (_pendingOffset != null) _pendingOffset = _pendingOffset! + delta;
  }

  double _takeCorrection() {
    final delta = _pendingCorrection;
    _pendingCorrection = 0;
    return delta;
  }

  void _restoreAfterLayout(double offset) {
    _adjusting = true;
    _pendingOffset = offset;
    final revision = ++_restoreRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _restoreRevision) return;
      final target = _pendingOffset!;
      _pendingOffset = null;
      if (widget.controller.hasClients) {
        widget.controller.jumpTo(
          target.clamp(0, widget.controller.position.maxScrollExtent),
        );
      }
      _adjusting = false;
      _schedulePosition();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _schedulePosition() {
    if (_scheduled || _adjusting) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || _adjusting) return;
      final current = position;
      if (current == null) return;
      widget.onPosition(current);
      final indices = _indices;
      final viewport = widget.controller.position.viewportDimension;
      final offset = widget.controller.offset;
      if (indices.first == current.index ||
          offset - chapterStart(indices.first) < viewport * 2) {
        unawaited(_load(indices.first - 1));
      }
      if (indices.last == current.index ||
          widget.controller.position.extentAfter < viewport * 2) {
        unawaited(_load(indices.last + 1));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _load(int index) async {
    final active = position?.index ?? widget.index;
    final needsMoreText =
        widget.controller.hasClients &&
        widget.controller.position.extentAfter <
            widget.controller.position.viewportDimension * 2;
    if (index < 0 ||
        index >= widget.chapterCount ||
        (index < active - 2 || index > active + 2 && !needsMoreText) ||
        _chapters.containsKey(index) ||
        _pending.contains(index) ||
        _errors.contains(index)) {
      return;
    }
    final generation = _generation;
    final spec = widget.chapter.layout.spec;
    setState(() => _pending.add(index));
    try {
      final chapter = await widget.loader(index, spec);
      if (!mounted || generation != _generation) return;
      final before = position;
      final oldStart = before?.start ?? 0;
      setState(() {
        _pending.remove(index);
        _chapters[index] = chapter;
        _invalidateGeometryCache();
        // Keep two neighbours plus enough short chapters to fill the viewport.
        if (before != null) {
          final end =
              chapterStart(before.index) +
              before.scroll +
              widget.controller.position.viewportDimension * 3;
          final remove = _indices
              .where(
                (i) =>
                    i < before.index - 2 ||
                    i > before.index + 2 && chapterStart(i) > end,
              )
              .toList();
          for (final i in remove) {
            _chapters.remove(i);
          }
          if (remove.isNotEmpty) _invalidateGeometryCache();
        }
      });
      final delta = before == null ? 0 : chapterStart(before.index) - oldStart;
      _correctBy(delta.toDouble());
      _schedulePosition();
      unawaited(_decorate(index, chapter));
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _pending.remove(index);
        _errors.add(index);
      });
    }
  }

  Widget _boundary(int index) {
    if (index < 0 || index >= widget.chapterCount) {
      return Center(child: Text(index < 0 ? '全书开始' : '全书完'));
    }
    if (_pending.contains(index)) {
      return const Center(
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return Center(
      child: TextButton(
        onPressed: () {
          _errors.remove(index);
          unawaited(_load(index));
        },
        child: Text(_errors.contains(index) ? '章节加载失败，点击重试' : '加载相邻章节'),
      ),
    );
  }

  Widget _buildRow(
    ({int index, ReaderContentBlock? block, double height}) row,
    ReaderLayoutSpec spec,
  ) {
    if (row.height == 0) return const SizedBox.shrink();
    if (row.block case final block?) {
      return Padding(
        padding: EdgeInsets.only(bottom: spec.paragraphSpacing),
        child: widget.blockBuilder(
          row.index,
          _chapters[row.index]!.layout,
          block,
        ),
      );
    }
    if (row.height == spec.verticalPadding) return const SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: spec.verticalPadding),
      child: ReaderJoinedChapterEnd(
        key: ValueKey('reader-chapter-divider-${row.index}'),
        index: row.index,
        ideas: _chapters[row.index]!.ideas,
        onComments: () =>
            widget.onChapterComments?.call(row.index, _chapters[row.index]!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureGeometryCache();
    final indices = _sortedIndices!;
    final spec = widget.chapter.layout.spec;
    final rows = _cachedRows!;
    final extent = _cachedExtent!;
    return NotificationListener<ScrollStartNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 && notification.dragDetails != null) {
          widget.onDragStart();
        }
        return false;
      },
      child: Stack(
        children: [
          CustomScrollView(
            key: const ValueKey('reader-joined-paragraph-list'),
            controller: widget.controller,
            slivers: [
              ReaderScrollAnchor(
                takeCorrection: _takeCorrection,
                hasCorrection: _pendingCorrection != 0,
                sliver: SliverPadding(
                  padding: EdgeInsets.symmetric(
                    horizontal: spec.horizontalPadding,
                  ),
                  sliver: SliverVariedExtentList(
                    itemExtentBuilder: (i, _) =>
                        i < rows.length ? rows[i].height : _dividerHeight,
                    delegate: _MeasuredChapterDelegate(
                      (context, i) {
                        if (i == rows.length) {
                          return _boundary(indices.last + 1);
                        }
                        return _buildRow(rows[i], spec);
                      },
                      childCount: rows.length + 1,
                      extent: extent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_errors.contains(indices.first - 1) ||
              _pending.contains(indices.first - 1))
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: _dividerHeight,
              child: _boundary(indices.first - 1),
            ),
        ],
      ),
    );
  }
}

// Exact bounds are essential when prepending chapters or restoring a distant
// position. Flutter's default delegate extrapolates from only visible rows.
class _MeasuredChapterDelegate extends SliverChildBuilderDelegate {
  _MeasuredChapterDelegate(
    super.builder, {
    required super.childCount,
    required this.extent,
  });
  final double extent;
  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}
