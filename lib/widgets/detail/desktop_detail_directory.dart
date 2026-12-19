import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/chapter_directory_index.dart';
import '../../models/media_item.dart';
import '../apple_books/apple_books_design.dart';
import 'detail_chapter_row.dart';
import 'detail_states.dart';

/// Desktop 目录 card shown beside the synopsis on the wide Windows layout.
///
/// A display-only shell: the caller keeps the full catalogue, the saved order
/// and the navigation. Search and the 正序/倒序 toggle only reshape the visible
/// rows, so [onSelected] always reports an index into the unmodified
/// [chapters] list and the caller can reuse its own chapter lookup.
class DesktopDetailDirectory extends StatefulWidget {
  const DesktopDetailDirectory({
    super.key,
    required this.chapters,
    required this.countLabel,
    required this.reversed,
    required this.orderSaving,
    required this.onToggleOrder,
    required this.onSelected,
    required this.onOpenAll,
    this.currentIndex,
    this.error,
    this.onRetry,
    this.retrying = false,
  });

  /// Rows shown at once; the full catalogue stays behind [onOpenAll].
  static const int previewCount = 5;

  /// The untransformed catalogue that callback indexes refer to.
  final List<Chapter> chapters;

  /// Preformatted `5 卷 · 146 章` / `暂无目录` line owned by the page.
  final String countLabel;

  /// Persisted catalogue order; `true` lists the newest chapter first.
  final bool reversed;

  /// True while the page persists an order change; the toggle stays locked.
  final bool orderSaving;

  /// Index of the saved chapter in [chapters]; null when unread.
  final int? currentIndex;

  /// Directory load failure; null on success. [onRetry] drives the retry.
  final String? error;
  final VoidCallback? onRetry;
  final bool retrying;

  final VoidCallback onToggleOrder;

  /// Fires with the tapped chapter's index in [chapters].
  final ValueChanged<int> onSelected;

  /// Opens the existing searchable full-directory sheet.
  final VoidCallback onOpenAll;

  @override
  State<DesktopDetailDirectory> createState() => _DesktopDetailDirectoryState();
}

class _DesktopDetailDirectoryState extends State<DesktopDetailDirectory> {
  String _query = '';
  List<Chapter>? _cachedChapters;
  int _cachedLength = -1;
  bool _cachedReversed = false;
  int? _cachedCurrentIndex;
  String _cachedQuery = '';
  List<int>? _cachedVisible;

  /// Up to [DesktopDetailDirectory.previewCount] matches, in supplied order.
  ///
  /// Computes empty-query windows in O(1) without materializing all chapters,
  /// and caches query windows across parent rebuilds.
  List<int> get _visibleIndexes {
    final chapters = widget.chapters;
    final total = chapters.length;
    final reversed = widget.reversed;
    final currentIndex = widget.currentIndex;
    final query = _query;
    if (_cachedVisible != null &&
        identical(_cachedChapters, chapters) &&
        _cachedLength == total &&
        _cachedReversed == reversed &&
        _cachedCurrentIndex == currentIndex &&
        _cachedQuery == query) {
      return _cachedVisible!;
    }
    const count = DesktopDetailDirectory.previewCount;
    final List<int> result;
    if (query.isEmpty) {
      if (total == 0) {
        result = const <int>[];
      } else {
        final position = currentIndex == null
            ? -1
            : (reversed ? total - 1 - currentIndex : currentIndex);
        final windowLen = total < count ? total : count;
        final start = (total <= count || position < count)
            ? 0
            : (position - count ~/ 2).clamp(0, total - count);
        result = List<int>.generate(
          windowLen,
          (offset) => reversed ? total - 1 - (start + offset) : start + offset,
          growable: false,
        );
      }
    } else {
      final matches = ChapterDirectoryIndex.of(
        chapters,
      ).filter(query: query, reversed: reversed, caseInsensitive: false);
      if (matches.length <= count) {
        result = matches;
      } else {
        final position = currentIndex == null
            ? -1
            : matches.indexOf(currentIndex);
        if (position < count) {
          result = matches.sublist(0, count);
        } else {
          final start = (position - count ~/ 2)
              .clamp(0, matches.length - count)
              .toInt();
          result = matches.sublist(start, start + count);
        }
      }
    }
    _cachedChapters = chapters;
    _cachedLength = total;
    _cachedReversed = reversed;
    _cachedCurrentIndex = currentIndex;
    _cachedQuery = query;
    _cachedVisible = result;
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Material(
      key: const Key('desktop_detail_directory'),
      color: palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.separator),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(palette),
            const SizedBox(height: 12),
            _searchField(palette),
            const SizedBox(height: 8),
            _body(palette),
            const SizedBox(height: 12),
            _openAll(palette),
          ],
        ),
      ),
    );
  }

  Widget _header(AppleBooksPalette palette) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '目录',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 15,
                  height: 1.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                widget.countLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.secondaryInk,
                  fontSize: 12,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _orderToggle(palette),
      ],
    );
  }

  Widget _orderToggle(AppleBooksPalette palette) {
    final enabled = !widget.orderSaving && widget.chapters.length >= 2;
    final color = enabled ? palette.ink : palette.secondaryInk;
    return _control(
      key: const Key('desktop_detail_directory_order'),
      semanticLabel: '目录顺序',
      semanticValue: widget.reversed ? '倒序' : '正序',
      enabled: enabled,
      onTap: widget.onToggleOrder,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.separator),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.arrow_up_down, size: 14, color: color),
            const SizedBox(width: 4),
            Text(
              widget.reversed ? '倒序' : '正序',
              style: TextStyle(color: color, fontSize: 12, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchField(AppleBooksPalette palette) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: palette.separator),
    );
    return TextField(
      key: const Key('desktop_detail_directory_search'),
      onChanged: (value) => setState(() => _query = value.trim()),
      style: TextStyle(color: palette.ink, fontSize: 13, height: 1.5),
      decoration: InputDecoration(
        labelText: '搜索目录',
        hintText: '搜索目录',
        hintStyle: TextStyle(color: palette.secondaryInk, fontSize: 13),
        prefixIcon: Icon(
          LucideIcons.search,
          size: 18,
          color: palette.secondaryInk,
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 38,
          minHeight: 36,
        ),
        isDense: true,
        filled: true,
        fillColor: palette.secondarySurface,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: palette.ink, width: 1.4),
        ),
      ),
    );
  }

  Widget _body(AppleBooksPalette palette) {
    final error = widget.error;
    if (error != null) {
      if (widget.retrying) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _message(palette, error),
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
        );
      }
      return widget.onRetry == null
          ? _message(palette, error)
          : DetailInlineError(message: error, onRetry: widget.onRetry!);
    }
    if (widget.chapters.isEmpty) return _message(palette, '暂无目录');
    final indexes = _visibleIndexes;
    if (indexes.isEmpty) return _message(palette, '没有匹配的章节');
    final currentIndex = widget.currentIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var row = 0; row < indexes.length; row++)
          DetailChapterRow(
            key: Key('desktop_detail_directory_row_${indexes[row]}'),
            chapter: widget.chapters[indexes[row]],
            current: indexes[row] == currentIndex,
            read: currentIndex != null && indexes[row] < currentIndex,
            divider: row < indexes.length - 1,
            onTap: () => widget.onSelected(indexes[row]),
          ),
      ],
    );
  }

  Widget _message(AppleBooksPalette palette, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Text(
        text,
        style: TextStyle(
          color: palette.secondaryInk,
          fontSize: 13,
          height: 1.5,
        ),
      ),
    );
  }

  Widget _openAll(AppleBooksPalette palette) {
    final enabled = widget.chapters.isNotEmpty && widget.error == null;
    final color = enabled ? palette.ink : palette.secondaryInk;
    return _control(
      key: const Key('desktop_detail_directory_all'),
      semanticLabel: '查看完整目录',
      enabled: enabled,
      onTap: widget.onOpenAll,
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.separator),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '查看完整目录',
              style: TextStyle(color: color, fontSize: 13, height: 1.5),
            ),
            const SizedBox(width: 4),
            Icon(LucideIcons.chevron_right, size: 15, color: color),
          ],
        ),
      ),
    );
  }

  /// A capsule control that carries its disabled state in both hit testing and
  /// the semantics tree, so a locked control is not announced as actionable.
  Widget _control({
    required Key key,
    required String semanticLabel,
    String? semanticValue,
    required bool enabled,
    required VoidCallback onTap,
    required Widget child,
  }) {
    return Semantics(
      key: key,
      enabled: enabled,
      button: true,
      label: semanticLabel,
      value: semanticValue,
      onTap: enabled ? onTap : null,
      child: ExcludeSemantics(
        child: IgnorePointer(
          ignoring: !enabled,
          child: HomePressable(
            onTap: onTap,
            borderRadius: BorderRadius.circular(999),
            child: child,
          ),
        ),
      ),
    );
  }
}
