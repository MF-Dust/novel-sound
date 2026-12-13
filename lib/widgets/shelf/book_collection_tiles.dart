// Ported from Wenku8_Flutter (revision ebcd7f1):
//   lib/pages.dart:1785-1866          -> ShelfNovelRow (NovelRow)
//   lib/book_collection_grid.dart:12-171  -> ShelfBookGridTile (BookGridTile)
//   lib/archive_wave.dart selection mark  -> ShelfSelectionMark
//   lib/book_source_badge.dart            -> ShelfCoverBadge
//
// Mechanical substitutions for dependencies fqapp does not carry:
// - `Novel` -> `MediaItem`; `NovelCover` -> `ShelfCoverImage` (fqapp's single
//   poster cache, file/svg covers and e-ink grayscale).
// - `LocalLibraryPreferences.authorName` -> the row's `meta` string, which the
//   page already composes; the tile never invents author text.
// - `app_ui.dart` AppText -> `src/app_text.dart`; ArchiveCode/ArchiveIcon ->
//   `wenku_archive.dart`/`wenku_icons.dart`; JellyTapSurface -> `wenku_glass.dart`.
// - `ArchiveDesign.fileCode` (WK-xxxxx) -> fqapp's FQ-/SQ- convention, matching
//   the search result tiles.
//
// fqapp additions:
// - `onLongPress` enters the page's edit mode (the upstream row has no long
//   press); the recognizer wraps the tap surface instead of replacing it.
// - `editing`/`selected` draw the shared selection mark and hide cover badges.
// - `cached`/`fanqieImported`/`badge`/`progress`/`meta` carry the page's
//   existing row facts without a service dependency.

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pull_down_button/pull_down_button.dart';

import '../../models/media_item.dart';
import '../../models/shuqi_book.dart';
import '../../services/app_theme.dart' show einkModeNotifier;
import '../apple_books/apple_books_design.dart';
import '../cover_tag_chip.dart';
import '../media_card.dart';
import '../home/home_design.dart';
import '../wenku/book_collection_layout.dart';
import '../wenku/src/app_text.dart';
import '../wenku/wenku_glass.dart';
import '../wenku/wenku_icons.dart';
import 'shelf_cover_image.dart';

/// FQ-/SQ- archive file code, matching the search result tiles.
///
/// The optional flags append the same markers the row can show, so a caller
/// that only has the code line still sees why the row is marked.
String archiveFileCode(
  MediaItem item, {
  bool cached = false,
  bool fanqieImported = false,
}) {
  final prefix = isShuqiItem(item) ? 'SQ' : 'FQ';
  final numeric = int.tryParse(item.id);
  final id = item.id.trim();
  final code = numeric != null
      ? '$prefix-${numeric.toString().padLeft(5, '0')}'
      : id.isEmpty
      ? '$prefix-UNFILED'
      : '$prefix-$id';
  final marks = [if (cached) '缓存', if (fanqieImported) '番茄导入'];
  return marks.isEmpty ? code : '$code · ${marks.join(' · ')}';
}

/// The shared selected-state check drawn over a cover.
class ShelfSelectionMark extends StatelessWidget {
  const ShelfSelectionMark({super.key, required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: const EdgeInsets.all(4),
      child: Semantics(
        selected: selected,
        child: Container(
          width: 20,
          height: 20,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected
                ? Theme.of(context).colorScheme.onSurface
                : Colors.black.withValues(alpha: .18),
            border: Border.all(
              color: selected
                  ? Theme.of(context).colorScheme.onSurface
                  : Colors.white.withValues(alpha: .9),
              width: 1.4,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check,
                  size: 13,
                  color: Theme.of(context).colorScheme.surface,
                )
              : null,
        ),
      ),
    ),
  );
}

/// The archive list row: cover, file code, title and one metadata line.
class ShelfNovelRow extends StatelessWidget {
  const ShelfNovelRow({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.trailing,
    this.badge,
    this.progress,
    this.meta,
    this.cached = false,
    this.fanqieImported = false,
    this.finished = false,
    this.editing = false,
    this.selected = false,
  });
  final MediaItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget? trailing;
  final String? badge, progress, meta;
  final bool cached, fanqieImported, editing, selected, finished;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppleBooksPalette.of(context);
    final eink = palette.eink;
    final small = MediaQuery.sizeOf(context).width < 380;
    final width = small ? 52.0 : 65.0;
    final metaText = joinMetaSegments([
      if (cached) '缓存',
      if (meta != null && meta!.isNotEmpty) meta!,
      if (fanqieImported) '番茄导入',
    ]);
    return Semantics(
      button: true,
      selected: editing ? selected : null,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: JellyTapSurface(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: palette.separator,
                  width: eink ? 1 : 0.5,
                ),
              ),
            ),
            child: Row(
              children: [
                Stack(
                  children: [
                    Semantics(
                      label: item.title,
                      image: true,
                      child: AppleBooksCoverFrame(
                        isAudiobook: item.kind == 'audio',
                        radius: 7,
                        elevated: !eink,
                        child: ShelfCoverImage(
                          item: item,
                          width: width,
                          height: item.kind == 'audio'
                              ? width
                              : small
                              ? 78
                              : 97,
                          radius: 0,
                          decodeWidth: shelfCoverDecodeWidth(
                            width,
                            MediaQuery.devicePixelRatioOf(context),
                          ),
                        ),
                      ),
                    ),
                    if (!editing && badge != null && badge!.isNotEmpty)
                      Positioned(
                        top: 3,
                        right: 3,
                        child: ShelfCoverBadge(text: badge!),
                      ),
                    if (!editing && finished)
                      const Positioned(
                        left: 3,
                        bottom: 3,
                        child: AppleBooksFinishedBadge(),
                      ),
                    if (editing)
                      Positioned.fill(
                        child: ShelfSelectionMark(selected: selected),
                      ),
                  ],
                ),
                const SizedBox(width: 15),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15.5,
                          height: 1.35,
                          color: palette.ink,
                        ),
                      ),
                      if (metaText.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        AppText(
                          metaText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            color: eink
                                ? Colors.black
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (progress != null && progress!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        AppText(
                          progress!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: eink ? Colors.black : scheme.primary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                trailing ??
                    ArchiveIcon(
                      CupertinoIcons.chevron_right,
                      size: 15,
                      color: palette.tertiaryInk,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The archive grid tile: cover, title and a metadata/action footer.
class ShelfBookGridTile extends StatelessWidget {
  const ShelfBookGridTile({
    super.key,
    required this.item,
    required this.onTap,
    this.trailing,
    this.onLongPress,
    this.badge,
    this.progress,
    this.meta,
    this.cached = false,
    this.fanqieImported = false,
    this.finished = false,
    this.editing = false,
    this.selected = false,
  });
  final MediaItem item;
  final VoidCallback onTap;
  final Widget? trailing;
  final VoidCallback? onLongPress;
  final String? badge, progress, meta;
  final bool cached, fanqieImported, editing, selected, finished;

  String? _progressBadgeLabel() {
    final raw = progress?.trim();
    if (raw == null || raw.isEmpty) return null;
    final pct = RegExp(r'\d+%').firstMatch(raw);
    if (pct != null) return pct.group(0)!;
    if (raw.contains('完')) return '已读完';
    final chapter = RegExp(r'第\d+章').firstMatch(raw);
    if (chapter != null) return chapter.group(0)!;
    return raw.length <= 6 ? raw : '${raw.substring(0, 6)}…';
  }

  Widget _cover(BuildContext context, double width, double height) {
    final eink = einkModeNotifier.value;
    final badgeLabel = !editing && !finished ? _progressBadgeLabel() : null;
    if (item.kind == 'audio') height = width;
    return SizedBox(
      height: height,
      child: Center(
        child: SizedBox(
          width: width,
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Semantics(
                label: item.title,
                image: true,
                child: AppleBooksCoverFrame(
                  isAudiobook: item.kind == 'audio',
                  radius: AppleBooksShape.coverRadius,
                  elevated: !eink,
                  child: ShelfCoverImage(
                    item: item,
                    width: width,
                    height: height,
                    radius: 0,
                    decodeWidth: shelfCoverDecodeWidth(
                      width,
                      MediaQuery.devicePixelRatioOf(context),
                    ),
                  ),
                ),
              ),
              if (!editing && badge != null && badge!.isNotEmpty)
                Positioned(
                  top: 4,
                  right: 4,
                  child: ShelfCoverBadge(text: badge!),
                ),
              if (!editing && finished)
                const Positioned(
                  left: 4,
                  bottom: 4,
                  child: AppleBooksFinishedBadge(),
                ),
              if (badgeLabel != null)
                Positioned(
                  left: 5,
                  bottom: 5,
                  child: AppleBooksProgressBadge(label: badgeLabel),
                ),
              if (editing) ShelfSelectionMark(selected: selected),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openEinkActions(BuildContext context) async {
    await showAppleBooksSheet<void>(
      context: context,
      title: item.title,
      showGrabber: false,
      builder: (sheetContext) {
        final palette = AppleBooksPalette.of(sheetContext);
        Widget row({
          required IconData icon,
          required String label,
          required VoidCallback action,
        }) => InkWell(
          onTap: () {
            Navigator.of(sheetContext).pop();
            action();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 18, color: palette.ink),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: AppleBooksGroupedCard(
            children: [
              row(icon: CupertinoIcons.book, label: '打开详情', action: onTap),
              if (onLongPress != null)
                row(
                  icon: CupertinoIcons.checkmark_circle,
                  label: '多选整理',
                  action: onLongPress!,
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _tileMoreButton(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final icon = SizedBox(
      width: 24,
      height: 24,
      child: Center(
        child: Icon(
          CupertinoIcons.ellipsis,
          size: 15,
          color: palette.secondaryInk,
        ),
      ),
    );
    if (palette.eink) {
      return Semantics(
        label: '更多操作',
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openEinkActions(context),
          child: icon,
        ),
      );
    }
    return PullDownButton(
      itemBuilder: (context) => [
        PullDownMenuItem(
          title: '打开详情',
          icon: CupertinoIcons.book,
          onTap: onTap,
        ),
        if (onLongPress != null)
          PullDownMenuItem(
            title: '多选整理',
            icon: CupertinoIcons.checkmark_circle,
            onTap: onLongPress,
          ),
      ],
      buttonBuilder: (context, showMenu) => Semantics(
        label: '更多操作',
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: showMenu,
          child: icon,
        ),
      ),
    );
  }

  Widget _metadata(BuildContext context, {double? height}) {
    // The grid footer carries the same facts as the list row's meta line, so
    // the 番茄导入 marker never disappears when the user switches to a grid.
    final metaText = joinMetaSegments([
      if (cached) '缓存',
      if (meta != null && meta!.isNotEmpty) meta!,
      if (fanqieImported) '番茄导入',
    ]);
    return SizedBox(
      key: ValueKey('grid-metadata-${item.id}'),
      height: height,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onLongPress: onLongPress,
              child: JellyTapSurface(
                onTap: onTap,
                child: SizedBox(
                  height: height,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (metaText.isNotEmpty)
                        AppText(
                          metaText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      if (progress != null && progress!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        AppText(
                          progress!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          // This sibling is never inside the cover's open-book gesture target.
          trailing ??
              (!editing ? _tileMoreButton(context) : const SizedBox.shrink()),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required double coverWidth,
    required double coverHeight,
    BookGridGeometry? geometry,
  }) => SizedBox(
    height: geometry?.rowHeight,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onLongPress: onLongPress,
          child: HomePressable(
            pressedScale: AppleBooksMotion.coverPressedScale,
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _cover(context, coverWidth, coverHeight),
                const SizedBox(height: 10),
                SizedBox(
                  height: geometry?.viewport.titleHeight,
                  child: AppText(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        _metadata(context, height: geometry?.viewport.footerHeight),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final geometry = BookGridScope.of(context);
    if (geometry?.fixed == true) {
      return _tile(
        context,
        coverWidth: geometry!.coverWidth,
        coverHeight: geometry.coverHeight,
        geometry: geometry,
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) => _tile(
        context,
        coverWidth: constraints.maxWidth,
        coverHeight:
            constraints.maxWidth / BookCollectionLayout.gridCoverAspectRatio,
      ),
    );
  }
}
