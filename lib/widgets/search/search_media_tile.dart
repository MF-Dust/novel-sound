import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../models/media_item.dart';
import '../../models/shuqi_book.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_media_card.dart';
import '../media_card.dart';
import '../home/home_design.dart';

String searchMediaMeta(MediaItem item) => joinMetaSegments([
  if (item.author.isNotEmpty) item.author,
  kindLabels[item.kind] ?? item.kind,
  mediaLengthLabel(item),
  if (item.score != null)
    '${item.score!.toStringAsFixed(1)}分'
  else if (!isShuqiItem(item))
    '暂无评分',
]);

/// MediaItem adapter for the Apple Books search result row.
class SearchNovelRow extends StatelessWidget {
  const SearchNovelRow({super.key, required this.item, required this.onTap});

  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return Semantics(
      button: true,
      label: item.title,
      child: HomePressable(
        pressedScale: AppleBooksMotion.coverPressedScale,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 13),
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
              SizedBox(
                width: 52,
                height: item.kind == 'audio' ? 52 : 78,
                child: AppleBooksCoverFrame(
                  isAudiobook: item.kind == 'audio',
                  radius: 8,
                  elevated: !palette.eink,
                  child: StoryCover(
                    item: item,
                    cacheWidth: math.max(1, (52 * pixelRatio).ceil()),
                  ),
                ),
              ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      searchMediaMeta(item),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: palette.secondaryInk,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                CupertinoIcons.chevron_right,
                size: 15,
                color: palette.tertiaryInk,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// MediaItem adapter for the Apple Books search result grid tile.
class SearchBookGridTile extends StatelessWidget {
  const SearchBookGridTile({
    super.key,
    required this.item,
    required this.onTap,
  });

  final MediaItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Semantics(
      button: true,
      label: item.title,
      child: HomePressable(
        pressedScale: AppleBooksMotion.coverPressedScale,
        onTap: onTap,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final coverHeight =
                width /
                (item.kind == 'audio'
                    ? kAppleBooksAudiobookAspectRatio
                    : kAppleBooksBookAspectRatio);
            final pixelRatio = MediaQuery.devicePixelRatioOf(context);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: coverHeight,
                  child: AppleBooksCoverFrame(
                    isAudiobook: item.kind == 'audio',
                    radius: 8,
                    elevated: !palette.eink,
                    child: StoryCover(
                      item: item,
                      cacheWidth: math.max(1, (width * pixelRatio).ceil()),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  searchMediaMeta(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: palette.secondaryInk,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
