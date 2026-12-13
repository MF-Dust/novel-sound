import 'package:flutter/foundation.dart';

import '../../../models/media_item.dart';
import '../../../models/shelf_identity.dart';

/// The immutable row model the archive carousel renders.
///
/// Upstream `ArchiveFileCarousel` reads `Novel` plus `LibraryState`
/// (`W/lib/archive_wave.dart:467-633`). fqapp keeps the same visual grammar
/// but flattens all reading state into this one value so the carousel has no
/// service dependency.
@immutable
class ArchiveShelfEntry {
  const ArchiveShelfEntry({
    required this.item,
    this.read = false,
    this.finished = false,
    this.fraction,
    this.chapterLabel,
    this.totalChapters,
    this.sourceLabel,
    this.local = false,
    this.cached = false,
    this.updated = false,
  });

  final MediaItem item;
  final bool read;
  final bool finished;

  /// Whole-book progress 0..1, taken directly from `_ShelfEntry.progress`.
  /// This is *not* an in-chapter fraction: fqapp already folds the chapter
  /// position into it (`F/lib/pages/reader/reader_page_progress.dart`).
  final double? fraction;

  /// `_ShelfEntry.readingText`, e.g. `第12章 · 共84章`.
  final String? chapterLabel;

  final int? totalChapters;

  /// 番茄 / 本地 / …
  final String? sourceLabel;
  final bool local;
  final bool cached;
  final bool updated;

  String get contentKey => shelfContentKeyOf(item);

  /// Compatibility alias; equal to [contentKey].
  String get identity => contentKey;

  /// 已完结 / 连载中 / null.
  String? get statusLabel {
    return switch (item.creationStatus) {
      0 => '已完结',
      1 => '连载中',
      _ => null,
    };
  }

  /// `作者 · 状态`.
  String get subtitleLine {
    final author = item.author.trim();
    final status = statusLabel;
    if (author.isEmpty) return status ?? '';
    return status == null ? author : '$author · $status';
  }

  /// The narrow caption's second line. Always carries reading progress.
  String get detailLine => chapterLabel ?? subtitleLine;

  /// FQ- file code, matching the search result tiles' convention.
  String get fileCode {
    final id = item.id.trim();
    final numeric = int.tryParse(id);
    if (numeric != null) {
      return 'FQ-${numeric.toString().padLeft(5, '0')}';
    }
    return id.isEmpty ? 'FQ-UNFILED' : 'FQ-$id';
  }

  /// 尚未开始阅读 / 已读完 / chapterLabel / 共 N 章.
  ///
  /// A read entry with neither a chapter label nor a chapter total has no
  /// progress to report; it returns '' rather than inventing a fifth state.
  String get progressText {
    if (!read) return '尚未开始阅读';
    if (finished) return '已读完';
    final label = chapterLabel;
    if (label != null && label.isNotEmpty) return label;
    final total = totalChapters;
    if (total != null && total > 0) return '共$total章';
    return '';
  }
}

/// The source/kinds label shown on the cover and in the wide information pane.
String? archiveSourceLabel(MediaItem item, {required bool local}) {
  if (local) return '本地';
  return switch (item.kind) {
    'audio' => '听书',
    _ => '番茄',
  };
}
