// Ported from Wenku8_Flutter (revision ebcd7f1):
//   lib/reader_catalogue.dart -> ReaderCatalogue (header, search toggle, order
//                                   control, current/cached row labels)
//
// fqapp keeps its own sheet route, debounced filtering, reversed projection,
// fixed row extents (volume headers keep a shorter stride) and fast-scroll
// handle. Available Chapter.volumeName metadata now
// drives the upstream volume headers/collapse; a single unlabelled group stays
// flat. Display rows retain the original chapter indices in either order.
//
// Mechanical substitutions:
// - `app_ui.dart` AppText/GlassIconButton/GlassTextButton/JellyTapSurface ->
//   shared `lib/widgets/wenku` exports.
// - `AppSearchField` -> the already-ported shared widget.
// - `NovelMotion` -> `WenkuMotion`.
// - The upstream row layout (number column, title, 正在阅读 / 已缓存 labels)
//   is kept; fqapp renders it with ListTile so the existing selected-row
//   accessibility and tests continue to address the same semantics.
import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/chapter_directory_index.dart';
import '../../models/media_item.dart';
import '../../services/reader_preferences.dart';
import '../wenku/wenku_ui.dart';
import 'reader_directory_fast_scroll.dart';
import 'reader_theme.dart';
import 'settings/reader_settings_widgets.dart';
import '../apple_books/apple_books_design.dart';

// Keep the compact volume headers and find visible rows without walking the
// chapters before them on every scroll frame.
int _directoryRowAt(List<double> offsets, double offset) {
  var first = 0;
  var last = offsets.length - 1;
  while (first + 1 < last) {
    final mid = (first + last) ~/ 2;
    if (offsets[mid] <= offset) {
      first = mid;
    } else {
      last = mid;
    }
  }
  return first;
}

class _DirectoryRowsDelegate extends SliverGridDelegate {
  const _DirectoryRowsDelegate(this.offsets);

  final List<double> offsets;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) =>
      _DirectoryRowsLayout(offsets, constraints.crossAxisExtent);

  @override
  bool shouldRelayout(_DirectoryRowsDelegate oldDelegate) =>
      !identical(offsets, oldDelegate.offsets);
}

class _DirectoryRowsLayout extends SliverGridLayout {
  const _DirectoryRowsLayout(this.offsets, this.width);

  final List<double> offsets;
  final double width;

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) =>
      _directoryRowAt(offsets, scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) =>
      _directoryRowAt(offsets, scrollOffset);

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) => SliverGridGeometry(
    scrollOffset: offsets[index],
    crossAxisOffset: 0,
    mainAxisExtent:
        offsets[math.min(index + 1, offsets.length - 1)] - offsets[index],
    crossAxisExtent: width,
  );

  @override
  double computeMaxScrollOffset(int childCount) => offsets[childCount];
}

/// Searchable chapter directory using the current reading palette.
class ReaderDirectorySheet extends StatefulWidget {
  final List<Chapter> chapters;
  final int currentIndex;
  final Set<String> cachedIds;
  final String bookId;

  /// 阅读背景 preset：面板骨架、文字和控件配色都跟着它走。
  final ReaderThemePreset preset;

  const ReaderDirectorySheet({
    super.key,
    required this.chapters,
    required this.currentIndex,
    required this.cachedIds,
    required this.bookId,
    this.preset = ReaderThemePreset.light,
  });

  @override
  State<ReaderDirectorySheet> createState() => _ReaderDirectorySheetState();
}

class _ReaderDirectorySheetState extends State<ReaderDirectorySheet> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _searchFocus = FocusNode();
  late List<int> _indexes;
  double _itemExtent = 60;
  double _volumeExtent = 48;
  int _scrollRevision = 0;
  bool _reversed = false;
  bool _searchOpen = false;
  String _query = '';
  final Set<String> _expandedVolumes = {};
  List<({String volume, int? chapter})> _rows = const [];
  List<double> _rowOffsets = const [0];

  /// One anchor chapter index per [_rows] entry for the fast-scroll handle.
  /// Kept as a stable field (not rebuilt per frame) so the handle keeps a drag
  /// alive across rebuilds of the sheet.
  List<int> _rowAnchors = const [];

  void _resetGroups() {
    _expandedVolumes.clear();
    if (widget.currentIndex >= 0 &&
        widget.currentIndex < widget.chapters.length) {
      _expandedVolumes.add(widget.chapters[widget.currentIndex].volumeName);
    }
    _rebuildRows();
  }

  void _rebuildRows() {
    final indexMeta = ChapterDirectoryIndex.of(widget.chapters)
      ..ensureVolumeMeta();
    final grouped = indexMeta.grouped;
    final firstChapterInVolume = indexMeta.firstChapterInVolume;
    final rows = <({String volume, int? chapter})>[];
    String? previous;
    for (final index in _indexes) {
      final volume = widget.chapters[index].volumeName;
      if (grouped && volume.isNotEmpty && volume != previous) {
        rows.add((volume: volume, chapter: null));
      }
      if (!grouped ||
          volume.isEmpty ||
          _query.isNotEmpty ||
          _expandedVolumes.contains(volume)) {
        rows.add((volume: volume, chapter: index));
      }
      previous = volume;
    }
    _rows = rows;
    _updateRowOffsets();
    _rowAnchors = [
      for (final row in rows) row.chapter ?? firstChapterInVolume[row.volume]!,
    ];
  }

  // The directory can hold thousands of chapters; filtering on every keystroke
  // re-scans them all and rebuilds the sheet. Coalesce the input instead.
  Timer? _searchDebounce;

  @override
  void initState() {
    super.initState();
    _indexes = _visibleIndexes;
    _resetGroups();
    _schedulePosition(current: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scaler = MediaQuery.textScalerOf(context);
    final titleBudget = scaler.scale(15) * 1.35 * 2 + 16;
    final extent = math.max(60.0, titleBudget);
    final volumePainter = TextPainter(
      text: TextSpan(
        text: '卷名',
        style: DefaultTextStyle.of(context).style.merge(
          const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ),
      textScaler: scaler,
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final volumeLabel = volumePainter.size.height;
    volumePainter.dispose();
    final volumeExtent = math.max(48.0, volumeLabel + 18);
    if (_itemExtent != extent || _volumeExtent != volumeExtent) {
      // Keep the same row and its residual offset: the new strides are only
      // known after the fields below change, so re-anchor the saved remainder.
      int? row;
      double? residual;
      if (_scrollController.hasClients) {
        final before = _scrollController.offset;
        row = _rowIndexAt(before);
        residual = before - _rowOffset(row);
      }
      _itemExtent = extent;
      _volumeExtent = volumeExtent;
      _updateRowOffsets();
      _schedulePosition(
        current: row == null,
        position: row,
        residual: residual,
      );
    }
  }

  @override
  void didUpdateWidget(ReaderDirectorySheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapters != widget.chapters ||
        oldWidget.currentIndex != widget.currentIndex) {
      _indexes = _visibleIndexes;
      _resetGroups();
      _schedulePosition(current: true);
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      _applyQuery(value);
    });
  }

  void _applyQuery(String value) {
    _searchDebounce?.cancel();
    setState(() {
      _query = value.trim();
      _indexes = _visibleIndexes;
      _rebuildRows();
    });
    _schedulePosition(current: _query.isEmpty);
  }

  void _locateCurrent() {
    _searchFocus.unfocus();
    _searchController.clear();
    if (widget.currentIndex >= 0 &&
        widget.currentIndex < widget.chapters.length) {
      _expandedVolumes.add(widget.chapters[widget.currentIndex].volumeName);
    }
    _applyQuery('');
  }

  void _toggleSearch() {
    setState(() => _searchOpen = !_searchOpen);
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchOpen) _searchFocus.requestFocus();
      });
    } else {
      _searchFocus.unfocus();
      _searchController.clear();
      _applyQuery('');
    }
  }

  void _schedulePosition({
    bool current = false,
    int? position,
    double? residual,
  }) {
    final revision = ++_scrollRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          revision != _scrollRevision ||
          !_scrollController.hasClients) {
        return;
      }
      final scroll = _scrollController.position;
      final index =
          position ??
          (current
              ? _rows.indexWhere((row) => row.chapter == widget.currentIndex)
              : 0);
      final anchored = math.max(0, index);
      final offset =
          _rowOffset(anchored) +
          (current ? 8 : 0) +
          (residual ?? 0) -
          (current
              ? math.max(0, (scroll.viewportDimension - _itemExtent) / 2)
              : 0);
      _scrollController.jumpTo(offset.clamp(0.0, scroll.maxScrollExtent));
    });
  }

  void _updateRowOffsets() {
    var offset = 0.0;
    _rowOffsets = [
      offset,
      for (final row in _rows)
        offset += row.chapter == null ? _volumeExtent : _itemExtent,
    ];
  }

  double _rowOffset(int index) => _rowOffsets[index.clamp(0, _rows.length)];

  int _rowIndexAt(double offset) => _directoryRowAt(_rowOffsets, offset);

  List<int> get _visibleIndexes =>
      ChapterDirectoryIndex.of(widget.chapters).filter(
        query: _query.trim(),
        reversed: _reversed,
        caseInsensitive: true,
        includeVolume: true,
        matchOrdinalSubstring: true,
      );

  void _toggleOrder() {
    setState(() {
      _reversed = !_reversed;
      _indexes = _visibleIndexes;
      _rebuildRows();
    });
    _schedulePosition(current: _query.isEmpty);
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final currentValid =
        widget.currentIndex >= 0 &&
        widget.currentIndex < widget.chapters.length;
    final body = Column(
      children: [
        if (MediaQuery.disableAnimationsOf(context) || false)
          _searchField()
        else
          AnimatedSize(
            duration: AppleBooksMotion.enter,
            alignment: Alignment.topCenter,
            child: _searchField(),
          ),
        if (currentValid && _query.isEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 2),
              child: TextButton.icon(
                onPressed: _locateCurrent,
                icon: const ArchiveIcon(CupertinoIcons.location_fill, size: 16),
                label: const Text(
                  '定位当前章',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: preset.accentTextColor,
                ),
              ),
            ),
          ),
        Expanded(
          child: _indexes.isEmpty
              ? Center(
                  child: Text(
                    widget.chapters.isEmpty ? '暂无章节' : '没有匹配的章节',
                    style: TextStyle(color: preset.mutedTextColor),
                  ),
                )
              : ReaderDirectoryFastScroll(
                  controller: _scrollController,
                  chapters: widget.chapters,
                  indexes: _rowAnchors,
                  preset: preset,
                  child: CustomScrollView(
                    key: const ValueKey('reader-directory-scroll'),
                    controller: _scrollController,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    semanticChildCount: _rows.length,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                        sliver: SliverGrid.builder(
                          gridDelegate: _DirectoryRowsDelegate(_rowOffsets),
                          itemCount: _rows.length,
                          itemBuilder: (context, position) {
                            final row = _rows[position];
                            if (row.chapter case final index?) {
                              return _row(context, index, preset);
                            }
                            return _volumeRow(row.volume, preset);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
    return ReaderSettingsSheetFrame(
      preset: preset,
      title: '目录',
      closeTooltip: '关闭',
      scrollKey: const ValueKey('reader-directory-scroll'),
      maxHeightFactor: MediaQuery.viewInsetsOf(context).bottom > 0 ? 1 : .86,
      actions: [
        GlassIconButton(
          key: const ValueKey('reader-catalogue-search-toggle'),
          icon: CupertinoIcons.search,
          label: _searchOpen ? '收起搜索' : '搜索目录',
          onPressed: _toggleSearch,
        ),
        _orderButton(),
      ],
      body: body,
    );
  }

  Widget _orderButton() => Tooltip(
    message: _reversed ? '切换为正序' : '切换为倒序',
    child: GlassTextButton(
      key: const ValueKey('reader-catalogue-order'),
      compact: true,
      selected: _reversed,
      onPressed: _toggleOrder,
      child: Text(_reversed ? '倒序' : '正序'),
    ),
  );

  Widget _searchField() => _searchOpen
      ? Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
          child: AppSearchField(
            inputKey: const ValueKey('reader-chapter-search'),
            controller: _searchController,
            focusNode: _searchFocus,
            hint: '搜索章节名、卷名或章序',
            clearTooltip: '清空',
            onChanged: _onSearchChanged,
            onSubmitted: _applyQuery,
          ),
        )
      : const SizedBox.shrink();

  Widget _volumeRow(String name, ReaderThemePreset preset) {
    final expanded = _query.isNotEmpty || _expandedVolumes.contains(name);
    final indexMeta = ChapterDirectoryIndex.of(widget.chapters)
      ..ensureVolumeMeta();
    final count = indexMeta.volumeCounts[name] ?? 0;
    return Semantics(
      expanded: expanded,
      child: JellyTapSurface(
        key: ValueKey('reader-volume-$name'),
        onTap: _query.isNotEmpty
            ? null
            : () => setState(() {
                if (!_expandedVolumes.add(name)) _expandedVolumes.remove(name);
                _rebuildRows();
              }),
        // The row keeps its own (shorter) extent; bottom-aligning the header
        // contents moves the spare height above the group instead of leaving a
        // gap between the volume header and its first chapter.
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: preset.textColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '$count 章',
                    style: TextStyle(
                      fontSize: 11,
                      color: preset.mutedTextColor,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Icon(
                    expanded
                        ? CupertinoIcons.chevron_down
                        : CupertinoIcons.chevron_right,
                    size: 12,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _trailingFor(
    ReaderThemePreset preset,
    Chapter chapter,
    bool current,
    bool cached,
  ) {
    final lines = <Widget>[
      if (current) const Text('正在阅读', style: TextStyle(fontSize: 11)),
      if (cached) const Text('已缓存', style: TextStyle(fontSize: 11)),
    ];
    if (lines.isEmpty) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: lines,
    );
  }

  Widget _row(BuildContext context, int index, ReaderThemePreset preset) {
    final chapter = widget.chapters[index];
    final current = index == widget.currentIndex;
    final cached = widget.cachedIds.contains(chapter.itemId);
    return ListTile(
      key: ValueKey('reader-directory-row-$index'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
      minLeadingWidth: 38,
      horizontalTitleGap: 8,
      minTileHeight: _itemExtent - 4,
      titleAlignment: ListTileTitleAlignment.center,
      selected: current,
      selectedColor: preset.accentTextColor,
      selectedTileColor: preset.textColor.withValues(alpha: 0.06),
      textColor: preset.textColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppleBooksShape.cardRadius),
      ),
      onTap: () => Navigator.pop(context, index),
      leading: SizedBox(
        width: 38,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text('${index + 1}', style: const TextStyle(fontSize: 12)),
        ),
      ),
      title: Text(
        chapter.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14, height: 1.45),
      ),
      trailing: _trailingFor(preset, chapter, current, cached),
    );
  }
}
