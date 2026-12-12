part of 'detail_archive.dart';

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
