// Upstream source: Wenku8_Flutter `lib/pages.dart`, revision
// ebcd7f1891b54a92fc045c372974d70ec829f10a:
//   `_DetailPageState._identity`, `_identityText`, `_tags`, `_resumeInformation`,
//   `_synopsis`, `_directory`, `_directoryHeading`, `_volumeRow`, `_chapterRow`,
//   `_footerActions`, `_directoryCountLabel`.
//
// Mechanical substitutions (same convention as
// `lib/widgets/wenku/ADAPTATIONS.md`):
// - `Novel`/`NovelChapter` -> fqapp `MediaItem` + `BookDetail`/`Chapter`.
// - `NovelCover` -> fqapp `StoryCover` (the vendored bytes/legacy cover cache is
//   not ported) clipped to `ArchiveDesign.coverRadius`; tapping it keeps
//   fqapp's `showDetailCover` viewer.
// - `AppText`, `ArchiveIcon`, `ArchiveSection`, `ArchiveCode`, `GlassTextButton`,
//   `GlassPillButton`, `JellyTapSurface`, `LoadingSkeleton` come from the
//   shared `lib/widgets/wenku` layer unchanged.
// - `NovelMotion` -> `WenkuMotion`; `showJellySheet` is not ported, so the
//   chapter-cache entry stays on fqapp's existing bottom sheet.
// - `NovelVolume.of` -> `detailArchiveVolumes` below, grouping fqapp chapters by
//   their `volumeName` (empty names render no volume header, as upstream).
// - `OfflineNovelRepository` cache checks -> fqapp `ChapterCache` ids passed by
//   the page; a missing set simply hides the marks.
// - Upstream's `BookCommunityActions` and `OfflineBookStatus` are intentionally
//   absent (upstream account/write surfaces are outside fqapp's product
//   boundary); fqapp's own 书评 and 下载 sheet stay.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/book_detail.dart';
import '../../models/media_item.dart';
import '../apple_books/apple_books_design.dart';
import '../copyable_text.dart';
import '../home/home_design.dart';
import '../home/home_media_card.dart';
import '../wenku/src/easy_glass.dart';
import '../wenku/wenku_ui.dart';
import 'detail_cover_tile.dart' show showDetailCover;
import 'detail_style.dart'
    show
        detailNumericFeatures,
        detailProgressFill,
        detailProgressTrack,
        detailRankFill,
        detailStarColor;

/// `WK-00123` — upstream `ArchiveDesign.fileCode`, kept string-safe because
/// fqapp book ids are longer than a 32-bit int.
String detailArchiveFileCode(String id) {
  final digits = id.replaceAll(RegExp(r'[^0-9]'), '');
  if (digits.isEmpty || digits.length > 18) return 'WK-$id';
  return 'WK-${digits.padLeft(5, '0')}';
}

/// Editorial book hero: cover in an [AppleBooksCoverFrame] beside the title,
/// author, category/source meta, update line, rank pill, and an aligned
/// Apple Books metadata metric bar beneath.
class DetailArchiveIdentity extends StatelessWidget {
  const DetailArchiveIdentity({
    super.key,
    required this.item,
    this.detail,
    this.onOpenAuthor,
    this.lastChapterTitle,
    this.sourceLabel,
    this.chapterCount,
  });

  final MediaItem item;
  final BookDetail? detail;

  /// Opens the author's works page; null when the payload carried no author id.
  final VoidCallback? onOpenAuthor;

  /// Newest chapter for the `更新于 …` line.
  final String? lastChapterTitle;

  /// Where this work comes from. Supplied by the page (书旗 uses 书旗小说);
  /// null hides the segment instead of guessing a source.
  final String? sourceLabel;

  /// Total chapter count from the loaded catalogue when available.
  final int? chapterCount;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final wide = constraints.maxWidth >= 650;
        final coverWidth = wide ? 148.0 : 114.0;
        final cover = _cover(context, coverWidth);
        final metadata = _metadata(context, wide: wide);
        final metricBar = _metricBar(context, stackedScale: scale >= 1.45);
        final top = (scale >= 1.45 && !wide)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [cover, const SizedBox(height: 20), metadata],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  cover,
                  SizedBox(width: wide ? 28 : 18),
                  Expanded(child: metadata),
                ],
              );
        if (metricBar == null) return top;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [top, const SizedBox(height: 20), metricBar],
        );
      },
    );
  }

  Widget _cover(BuildContext context, double width) {
    final applePalette = AppleBooksPalette.of(context);
    final height = width * 1.4;
    final fallback = ColoredBox(
      key: const ValueKey('detail-cover-placeholder'),
      color: applePalette.secondarySurface,
    );
    return Semantics(
      button: true,
      label: '查看小说封面',
      child: GestureDetector(
        key: const Key('detail_cover_button'),
        // fqapp's viewer also shows the generated fallback artwork, so the
        // cover stays tappable even when the payload has no image URL.
        onTap: () => showDetailCover(context, item),
        child: AppleBooksCoverFrame(
          radius: AppleBooksShape.largeCoverRadius,
          elevated: !applePalette.eink,
          child: SizedBox(
            width: width,
            height: height,
            child: item.cover.isEmpty
                ? fallback
                : StoryCover(
                    item: item,
                    cacheWidth: (width * 3).round().clamp(1, 1200),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _metadata(BuildContext context, {required bool wide}) {
    final applePalette = AppleBooksPalette.of(context);
    final title = detail?.title.isNotEmpty == true ? detail!.title : item.title;
    final author = detail?.author.name.isNotEmpty == true
        ? detail!.author.name
        : item.author.trim();
    final authorId = detail?.author.id ?? '';
    final canOpenAuthor = author.isNotEmpty && authorId.isNotEmpty;
    final meta = _metaParts();
    final updated = _updateLabel;
    final rank = detail?.rankLabel ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // #477：书名与作者可长按复制（交互取舍见 CopyableText）。
        CopyableText(
          title,
          textKey: const Key('detail_book_title'),
          style: TextStyle(
            color: applePalette.ink,
            fontWeight: FontWeight.w700,
            fontSize: wide ? 28 : 23,
            height: 1.22,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 6),
        if (author.isNotEmpty)
          Semantics(
            button: canOpenAuthor && onOpenAuthor != null,
            label: canOpenAuthor ? '查看$author的作品' : null,
            child: JellyTapSurface(
              key: const Key('detail_author_works'),
              onTap: canOpenAuthor ? onOpenAuthor : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      // 点按落在文字上时由 CopyableText 转给作者主页：选区比
                      // 外层 surface 更深，不这么接就会被选区长按/点按吞掉。
                      child: CopyableText(
                        author,
                        textKey: const Key('detail_author_name'),
                        style: TextStyle(
                          color: canOpenAuthor
                              ? applePalette.ink
                              : applePalette.secondaryInk,
                          fontSize: 15,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                        onTap: canOpenAuthor ? onOpenAuthor : null,
                        pressFeedback: canOpenAuthor,
                      ),
                    ),
                    if (canOpenAuthor) ...[
                      const SizedBox(width: 4),
                      ArchiveIcon(
                        CupertinoIcons.chevron_right,
                        size: 12,
                        color: applePalette.secondaryInk,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 8),
          AppText(
            meta,
            key: const Key('detail_meta_line'),
            style: TextStyle(
              color: applePalette.secondaryInk,
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ],
        if (updated != null) ...[
          const SizedBox(height: 4),
          AppText(
            updated,
            key: const Key('detail_update_line'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: applePalette.secondaryInk,
            ),
          ),
        ],
        if (rank.isNotEmpty) ...[
          const SizedBox(height: 10),
          _RankLabel(label: rank),
        ],
      ],
    );
  }

  /// `分类 · 番茄小说` (or full fallback parts if category and source are absent).
  String _metaParts() {
    final info = detail;
    final source = sourceLabel?.trim() ?? '';
    final primary = <String>[
      if (info != null && info.category.isNotEmpty) info.category,
      if (source.isNotEmpty) source,
    ];
    if (primary.isNotEmpty) return primary.join(' · ');
    final fallback = <String>[
      if (info != null && info.statusLabel.isNotEmpty) info.statusLabel,
      if (info != null && info.wordLabel.isNotEmpty) info.wordLabel,
    ];
    return fallback.join(' · ');
  }

  String? get _updateLabel {
    final info = detail;
    if (info == null) return null;
    final latest = lastChapterTitle?.trim() ?? '';
    if (info.creationStatus == 1 && latest.isNotEmpty) {
      return '更新至 $latest';
    }
    return null;
  }

  /// Apple Books style aligned metadata metric bar separated by 0.5dp hairlines.
  Widget? _metricBar(BuildContext context, {required bool stackedScale}) {
    final info = detail;
    final applePalette = AppleBooksPalette.of(context);
    final homePalette = HomePalette.of(context);
    final score = info?.score.trim() ?? '';
    final readers = info?.readLabel.trim() ?? '';
    final readLabel = readers.isEmpty
        ? ''
        : (readers.endsWith('在读') ? readers : '$readers人在读');
    final wordLabel = info?.wordLabel.trim() ?? '';
    final statusLabel = info?.statusLabel.trim() ?? '';
    final effectiveChapters =
        chapterCount ?? ((info?.serialCount ?? 0) > 0 ? info!.serialCount : 0);

    final segments = <Widget>[
      if (score.isNotEmpty || readLabel.isNotEmpty)
        _MetricSegment(
          key: const Key('detail_rating_line'),
          palette: applePalette,
          primary: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (score.isNotEmpty) ...[
                Text(
                  '★',
                  style: TextStyle(
                    color: detailStarColor(homePalette),
                    fontSize: 13,
                    height: 1.25,
                  ),
                ),
                const SizedBox(width: 4),
                Text(
                  score,
                  style: TextStyle(
                    color: applePalette.ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    fontFeatures: detailNumericFeatures,
                  ),
                ),
              ] else
                Flexible(
                  child: Text(
                    readLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: applePalette.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                    ),
                  ),
                ),
            ],
          ),
          caption: score.isNotEmpty
              ? (readLabel.isNotEmpty ? readLabel : '评分')
              : '在读',
        ),
      if (wordLabel.isNotEmpty || effectiveChapters > 0)
        _MetricSegment(
          palette: applePalette,
          primary: Text(
            wordLabel.isNotEmpty ? wordLabel : '$effectiveChapters章',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: applePalette.ink,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              height: 1.25,
              fontFeatures: detailNumericFeatures,
            ),
          ),
          caption: wordLabel.isNotEmpty && effectiveChapters > 0
              ? '共$effectiveChapters章'
              : (wordLabel.isNotEmpty ? '总字数' : '章节'),
        ),
      if (statusLabel.isNotEmpty)
        _MetricSegment(
          palette: applePalette,
          primary: Text(
            statusLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: applePalette.ink,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
          caption: '状态',
        ),
    ];

    if (segments.isEmpty) return null;

    final hairlineThickness = applePalette.eink ? 1.0 : 0.5;
    final hairline = Divider(
      height: hairlineThickness,
      thickness: hairlineThickness,
      color: applePalette.separator,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        hairline,
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: stackedScale
              ? Wrap(spacing: 18, runSpacing: 12, children: segments)
              : IntrinsicHeight(
                  child: Row(
                    children: [
                      for (var i = 0; i < segments.length; i++) ...[
                        if (i > 0)
                          Container(
                            width: hairlineThickness,
                            margin: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 2,
                            ),
                            color: applePalette.separator,
                          ),
                        Expanded(child: segments[i]),
                      ],
                    ],
                  ),
                ),
        ),
        hairline,
      ],
    );
  }
}

class _MetricSegment extends StatelessWidget {
  const _MetricSegment({
    super.key,
    required this.palette,
    required this.primary,
    required this.caption,
  });

  final AppleBooksPalette palette;
  final Widget primary;
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        primary,
        const SizedBox(height: 3),
        Text(
          caption,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: palette.secondaryInk,
            fontSize: 11.5,
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

/// Apple Books soft superellipse tag pills.
class DetailArchiveTags extends StatelessWidget {
  const DetailArchiveTags({super.key, required this.tags});

  final List<String> tags;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Wrap(
      key: const Key('detail_hero_tags'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final tag in tags)
          DecoratedBox(
            decoration: ShapeDecoration(
              color: palette.eink ? Colors.white : palette.secondarySurface,
              shape: AppleBooksShape.superellipse(
                AppleBooksShape.pillRadius,
                side: palette.eink
                    ? const BorderSide(color: Colors.black, width: 1)
                    : BorderSide.none,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
              child: AppText(
                tag,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.25,
                  fontWeight: FontWeight.w500,
                  color: palette.eink ? Colors.black : palette.secondaryInk,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Synopsis block with [AppleBooksSectionHeader] and a 16dp superellipse card.
class DetailArchiveSynopsis extends StatefulWidget {
  const DetailArchiveSynopsis({
    super.key,
    required this.text,
    this.expanded,
    this.onExpandedChanged,
  });

  final String text;

  /// Controlled expansion when non-null: the detail page owns the value so a
  /// layout swap (经典 ⇄ 档案) cannot fold the synopsis back to three lines.
  final bool? expanded;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<DetailArchiveSynopsis> createState() => _DetailArchiveSynopsisState();
}

class _DetailArchiveSynopsisState extends State<DetailArchiveSynopsis> {
  bool _expanded = false;

  bool get _isExpanded => widget.expanded ?? _expanded;

  @override
  void didUpdateWidget(DetailArchiveSynopsis oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Uncontrolled callers keep the original reset-on-new-text behaviour.
    if (widget.expanded == null && oldWidget.text != widget.text) {
      _expanded = false;
    }
  }

  void _toggle() {
    final next = !_isExpanded;
    if (widget.expanded == null) setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    const style = TextStyle(fontSize: 15, height: 1.75);
    final cardColor = palette.eink
        ? Colors.white
        : (palette.dark ? palette.surface : palette.secondarySurface);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : (palette.dark
              ? BorderSide(color: palette.separator, width: 0.5)
              : BorderSide.none);
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = (constraints.maxWidth - 32).clamp(
          1.0,
          double.infinity,
        );
        final painter = TextPainter(
          text: TextSpan(
            text: appText(context, widget.text),
            style: DefaultTextStyle.of(context).style.merge(style),
          ),
          maxLines: 3,
          ellipsis: '…',
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: contentWidth);
        final expandable = painter.didExceedMaxLines;
        painter.dispose();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppleBooksSectionHeader(title: '简介'),
            const SizedBox(height: 12),
            Material(
              color: cardColor,
              shape: AppleBooksShape.superellipse(
                AppleBooksShape.cardRadius,
                side: borderSide,
              ),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedSize(
                      duration: reduceMotion
                          ? Duration.zero
                          : WenkuMotion.enter,
                      reverseDuration: reduceMotion
                          ? Duration.zero
                          : WenkuMotion.exit,
                      alignment: Alignment.topLeft,
                      curve: WenkuMotion.ease,
                      child: CopyableText(
                        widget.text,
                        textKey: const Key('detail_description_text'),
                        maxLines: _isExpanded ? null : 3,
                        overflow: _isExpanded
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        style: style.copyWith(color: palette.ink),
                      ),
                    ),
                    if (expandable)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: JellyTapSurface(
                          key: const Key('detail_description_toggle'),
                          onTap: _toggle,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AppText(
                                  _isExpanded ? '收起' : '展开全部',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: palette.accentText,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                AnimatedRotation(
                                  turns: _isExpanded ? .5 : 0,
                                  duration: reduceMotion
                                      ? Duration.zero
                                      : WenkuMotion.enter,
                                  curve: WenkuMotion.ease,
                                  child: ArchiveIcon(
                                    CupertinoIcons.chevron_down,
                                    size: 12,
                                    color: palette.accentText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One row of the inline catalogue: either a volume header or a chapter.
class DetailContentsEntry {
  const DetailContentsEntry.volume(this.volume) : chapterIndex = null;
  const DetailContentsEntry.chapter(int this.chapterIndex) : volume = null;

  final DetailVolumeGroup? volume;
  final int? chapterIndex;
}

/// Consecutive chapters sharing a non-empty `volumeName` form one volume.
class DetailVolumeGroup {
  const DetailVolumeGroup({
    required this.title,
    required this.start,
    required this.length,
  });

  final String title;
  final int start;
  final int length;

  String get key => '$title#$start';

  Iterable<int> get indexes => Iterable<int>.generate(length, (i) => start + i);
}

List<DetailVolumeGroup> detailArchiveVolumes(List<Chapter> chapters) {
  final groups = <DetailVolumeGroup>[];
  for (var i = 0; i < chapters.length; i++) {
    final name = chapters[i].volumeName.trim();
    final current = groups.isEmpty ? null : groups.last;
    // A name change starts a new volume; non-consecutive repeats stay apart,
    // matching upstream's directory order.
    final continues =
        current != null &&
        current.start + current.length == i &&
        current.title == name;
    if (!continues) {
      groups.add(DetailVolumeGroup(title: name, start: i, length: 1));
    } else {
      groups[groups.length - 1] = DetailVolumeGroup(
        title: name,
        start: current.start,
        length: current.length + 1,
      );
    }
  }
  return groups;
}

/// Upstream `_directory` flattening: volume headers followed by the chapters
/// of every expanded volume; `reversed` flips both levels.
List<DetailContentsEntry> detailArchiveContents({
  required List<Chapter> chapters,
  required List<DetailVolumeGroup> volumes,
  required Set<String> expandedVolumes,
  required bool reversed,
}) {
  final ordered = reversed ? volumes.reversed : volumes;
  final entries = <DetailContentsEntry>[];
  for (final volume in ordered) {
    if (volume.title.isNotEmpty) {
      entries.add(DetailContentsEntry.volume(volume));
    }
    final indexes = volume.indexes.toList(growable: false);
    if (reversed) indexes.setAll(0, indexes.reversed.toList(growable: false));
    if (volume.title.isEmpty || expandedVolumes.contains(volume.key)) {
      for (final index in indexes) {
        entries.add(DetailContentsEntry.chapter(index));
      }
    }
  }
  return entries;
}

/// Volume containing [index], or null when the index is out of range.
DetailVolumeGroup? detailArchiveVolumeFor(
  List<DetailVolumeGroup> volumes,
  int? index,
) {
  if (index == null) return null;
  for (final volume in volumes) {
    if (index >= volume.start && index < volume.start + volume.length) {
      return volume;
    }
  }
  return null;
}

/// Directory heading with [AppleBooksSectionHeader] and order/sheet actions.
class DetailArchiveContentsHeading extends StatelessWidget {
  const DetailArchiveContentsHeading({
    super.key,
    required this.countLabel,
    required this.reversed,
    this.onToggleOrder,
    this.onOpenSheet,
    this.orderSaving = false,
    this.progress,
  });

  final String countLabel;
  final bool reversed;
  final VoidCallback? onToggleOrder;

  /// fqapp's searchable/sortable directory sheet stays one tap away.
  final VoidCallback? onOpenSheet;
  final bool orderSaving;

  /// `已读 16% · 3 天前` block; null when the reader has no saved place.
  final Widget? progress;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppleBooksSectionHeader(
          title: '目录',
          subtitle: countLabel,
          showTopDivider: true,
          action: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (onOpenSheet != null)
                GlassTextButton(
                  key: const Key('detail_directory_button'),
                  compact: true,
                  onPressed: onOpenSheet,
                  child: const AppText('全部'),
                ),
              const SizedBox(width: 4),
              GlassTextButton(
                key: const Key('detail-catalogue-order'),
                compact: true,
                selected: reversed,
                onPressed: orderSaving ? null : onToggleOrder,
                child: AppText(reversed ? '倒序' : '正序'),
              ),
            ],
          ),
        ),
        if (progress != null) ...[const SizedBox(height: 12), progress!],
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Upstream `_volumeRow` with the signed-in cache marks.
class DetailArchiveVolumeRow extends StatelessWidget {
  const DetailArchiveVolumeRow({
    super.key,
    required this.volume,
    required this.expanded,
    required this.chapterCount,
    required this.cacheLabel,
    required this.onTap,
  });

  final DetailVolumeGroup volume;
  final bool expanded;
  final int chapterCount;
  final String? cacheLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      expanded: expanded,
      button: true,
      child: JellyTapSurface(
        key: ValueKey('detail-volume-${volume.key}'),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: palette.separator,
                width: palette.eink ? 1 : 0.5,
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      volume.title,
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 4),
                    AppText(
                      '$chapterCount 章${cacheLabel == null ? '' : ' · $cacheLabel'}',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.45,
                        color: palette.secondaryInk,
                      ),
                    ),
                  ],
                ),
              ),
              if (cacheLabel == '已缓存') ...[
                const SizedBox(width: 12),
                ArchiveIcon(
                  CupertinoIcons.check_mark,
                  key: ValueKey('detail-volume-cached-${volume.key}'),
                  size: 16,
                  color: palette.secondaryInk,
                ),
              ],
              const SizedBox(width: 14),
              AnimatedRotation(
                turns: expanded ? .25 : 0,
                duration: reduceMotion ? Duration.zero : WenkuMotion.enter,
                curve: WenkuMotion.ease,
                child: ArchiveIcon(
                  CupertinoIcons.chevron_right,
                  size: 13,
                  color: palette.secondaryInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Upstream `_chapterRow`: ordinal, title, `上次阅读` and the cache check.
class DetailArchiveChapterRow extends StatelessWidget {
  const DetailArchiveChapterRow({
    super.key,
    required this.index,
    required this.title,
    required this.current,
    required this.cached,
    required this.onTap,
  });

  /// Zero-based global ordinal; null when only a standalone video is known.
  final int? index;
  final String title;
  final bool current;
  final bool cached;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return JellyTapSurface(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 15),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: palette.separator,
              width: palette.eink ? 1 : 0.5,
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 36,
              child: AppText(
                index == null ? '--' : (index! + 1).toString().padLeft(2, '0'),
                style: TextStyle(
                  fontSize: 12,
                  color: palette.secondaryInk,
                  fontFeatures: detailNumericFeatures,
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    title,
                    style: TextStyle(
                      color: current ? palette.accentText : palette.ink,
                      fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                      fontSize: 14.5,
                      height: 1.45,
                    ),
                  ),
                  if (current) ...[
                    const SizedBox(height: 3),
                    AppText(
                      '上次阅读',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: palette.accentText,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (cached) ...[
              const SizedBox(width: 10),
              ArchiveIcon(
                CupertinoIcons.check_mark,
                key: ValueKey('detail-chapter-cached-$index'),
                size: 16,
                color: palette.secondaryInk,
              ),
            ],
            const SizedBox(width: 12),
            ArchiveIcon(
              CupertinoIcons.chevron_right,
              size: 13,
              color: palette.tertiaryInk,
            ),
          ],
        ),
      ),
    );
  }
}

/// fqapp's catalogue progress strip (the app predates the upstream port and
/// keeps its `23 / 146` + `已读 16%` readout).
class DetailArchiveProgress extends StatelessWidget {
  const DetailArchiveProgress({
    super.key,
    required this.number,
    required this.total,
    required this.percent,
    required this.label,
  });

  final int number;
  final int total;
  final int percent;
  final String label;

  @override
  Widget build(BuildContext context) {
    final homePalette = HomePalette.of(context);
    final applePalette = AppleBooksPalette.of(context);
    final style = TextStyle(
      color: applePalette.secondaryInk,
      fontSize: 12,
      height: 1.5,
      fontFeatures: detailNumericFeatures,
    );
    final track = detailProgressTrack(homePalette);
    final fill = detailProgressFill(homePalette);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          key: const Key('detail_progress_line'),
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '$number / $total',
              key: const Key('detail_progress_count'),
              style: style,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          key: const Key('detail_progress_bar'),
          height: homePalette.eink ? 5 : 4,
          decoration: ShapeDecoration(
            color: track,
            shape: AppleBooksShape.superellipse(
              AppleBooksShape.pillRadius,
              side: homePalette.eink
                  ? const BorderSide(color: Colors.black)
                  : BorderSide.none,
            ),
          ),
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: (percent / 100).clamp(0.0, 1.0),
                heightFactor: 1,
                child: ColoredBox(
                  key: const Key('detail_progress_fill'),
                  color: fill,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

/// Bottom dock: upstream `_footerActions` (two glass pills) over the same
/// scroll-edge underlay the shell dock uses.
class DetailArchiveDock extends StatelessWidget {
  const DetailArchiveDock({
    super.key,
    required this.primaryLabel,
    required this.primaryIcon,
    required this.onPrimary,
    this.secondaryLabel,
    this.secondaryIcon,
    this.onSecondary,
    this.primaryLoading = false,
  });

  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback? onPrimary;

  /// Read-only sources (书旗) have no shelf entry; the dock then shows the
  /// primary action alone.
  final String? secondaryLabel;
  final IconData? secondaryIcon;
  final VoidCallback? onSecondary;

  final bool primaryLoading;

  @override
  Widget build(BuildContext context) {
    final secondaryLabel = this.secondaryLabel;
    final geometry = glassActionDockGeometry(
      context,
      primary: primaryLabel,
      secondary: secondaryLabel ?? '',
    );
    final primary = GlassPillButton(
      key: const Key('detail_read_button'),
      icon: primaryIcon,
      label: primaryLabel,
      onPressed: onPrimary,
      loading: primaryLoading,
      height: DockLayout.heightOf(context),
      iconSize: DockLayout.iconSize,
      fontSize: DockLayout.labelFontSize,
    );
    final secondary = secondaryLabel == null
        ? null
        : GlassPillButton(
            key: const Key('detail_shelf_button'),
            icon: secondaryIcon ?? CupertinoIcons.bookmark,
            label: secondaryLabel,
            onPressed: onSecondary,
            height: DockLayout.heightOf(context),
            iconSize: DockLayout.iconSize,
            fontSize: DockLayout.labelFontSize,
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: geometry.height,
          child: secondary == null
              ? primary
              : geometry.stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    primary,
                    const SizedBox(height: DockLayout.actionGap),
                    secondary,
                  ],
                )
              : Row(
                  children: [
                    Expanded(flex: 5, child: secondary),
                    const SizedBox(width: DockLayout.actionGap),
                    Expanded(flex: 7, child: primary),
                  ],
                ),
        ),
      ],
    );
  }
}

/// Scroll-edge blur and black falloff behind the [DetailArchiveDock].
class DetailArchiveDockUnderlay extends StatelessWidget {
  const DetailArchiveDockUnderlay({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final plain =
        WenkuTheme.isEinkOf(context) ||
        media.highContrast ||
        !PerformanceScope.of(context).edgeBlur;
    final plateau = DockLayout.bottomPaddingOf(context, viewPadding: true);
    return SizedBox(
      height: height,
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!plain)
              EasyScrollEdge(
                blur: GlassAppearance.of(context).blur,
                plateau: plateau,
                fromBottom: true,
                child: const SizedBox.expand(),
              ),
            if (!plain && DockLayout.edgeShadeOpacity > 0)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(
                        alpha: DockLayout.edgeShadeOpacity,
                      ),
                      Colors.black.withValues(
                        alpha: DockLayout.edgeShadeOpacity,
                      ),
                      Colors.transparent,
                    ],
                    stops: [0, (plateau / height).clamp(0.0, 1.0), 1],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RankLabel extends StatelessWidget {
  const _RankLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const Key('detail_rank_pill'),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
        decoration: ShapeDecoration(
          color: detailRankFill(palette),
          shape: AppleBooksShape.superellipse(
            AppleBooksShape.pillRadius,
            side: palette.eink
                ? BorderSide(color: palette.ink, width: 1)
                : BorderSide.none,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.accentText,
            fontSize: 11,
            fontWeight: FontWeight.w500,
            height: 1.5,
          ),
        ),
      ),
    );
  }
}
