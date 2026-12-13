import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/media_item.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';
import '../apple_books/apple_books_design.dart';
import 'home_archive.dart';
import 'home_design.dart';
import 'home_media_card.dart';

// 「继续阅读」——推荐页顶上的一张档案条，不是卡片。
//
// 用户 2026-10-30 拍板首屏密度优先、主视觉大图整个去掉；2026-11 重做时
// 这条保留，只是换成档案版式：等宽编号行 + 书名 + 2dp 进度线 + 百分比。

/// 阅读史里的「在读」一本书，这一条要用的文案在这里一次算好。
class ReadingNow {
  final MediaItem item;

  /// 「继续阅读」/「继续收听」。
  final String verb;

  /// 「读到 第32章」/「已读 78%」/「上次阅读」。
  final String detail;

  final double progress;

  /// The fallback detail already contains the percentage when no chapter is saved.
  final bool detailIsProgress;

  const ReadingNow({
    required this.item,
    required this.verb,
    required this.detail,
    required this.progress,
    this.detailIsProgress = false,
  });

  factory ReadingNow.fromHistory(Map<String, dynamic> entry) {
    final audio = entry['kind']?.toString() == 'audio';
    final value = ((entry['progress'] as num?)?.toDouble() ?? 0.0).clamp(
      0.0,
      1.0,
    );
    final chapter =
        (entry['lastChapterTitle'] ?? entry['chapterTitle'])?.toString() ?? '';
    final String detail;
    if (chapter.isNotEmpty) {
      detail = '${audio ? '听到' : '读到'} $chapter';
    } else if (value > 0) {
      detail = '${audio ? '已听' : '已读'} ${(value * 100).toInt()}%';
    } else {
      detail = audio ? '上次收听' : '上次阅读';
    }
    return ReadingNow(
      item: mediaItemFromHistory(
        entry,
        title: entry['title']?.toString() ?? '未知作品',
        ep: entry['ep']?.toString() ?? '',
      ),
      verb: audio ? '继续收听' : '继续阅读',
      detail: detail,
      progress: value,
      detailIsProgress: chapter.isEmpty && value > 0,
    );
  }
}

/// The most recent book (or audiobook) in history. 推荐页以书为主，最近看过
/// 的其它媒介不会顶掉这一条——直接跳过，取下一本书。
Map<String, dynamic>? latestHistoryBook() {
  final store = LibraryStore.instance;
  if (!store.isInitialized) return null;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind == 'book' || kind == 'audio') return entry;
  }
  return null;
}

/// The book to put on the continue row, or null when there is none.
ReadingNow? latestReadingNow() {
  final entry = latestHistoryBook();
  return entry == null ? null : ReadingNow.fromHistory(entry);
}

/// Apple Books 「在读」浮卡：封面缩略图 + 状态行 + 书名作者 + 圆角进度条，
/// 右端百分比与关闭按钮。
///
/// 右端的关闭只关掉「这一本」：点它不再显示这一条，换书后重新出现。
class HomeContinueRow extends StatelessWidget {
  final ReadingNow now;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;
  final double gutter;

  const HomeContinueRow({
    super.key,
    required this.now,
    required this.onOpen,
    required this.onDismiss,
    this.gutter = 16,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final panelRadius = BorderRadius.circular(homePanelRadius);
    final percent = (now.progress * 100).round();
    final cardShape = AppleBooksShape.superellipse(
      homePanelRadius,
      side: palette.eink
          ? const BorderSide(color: Colors.black, width: 1)
          : BorderSide(color: palette.line, width: 0.5),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 4),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: palette.surface,
          shape: cardShape,
          shadows: palette.eink
              ? null
              : [
                  BoxShadow(
                    color: Color(palette.dark ? 0x33000000 : 0x12000000),
                    offset: const Offset(0, 4),
                    blurRadius: 14,
                    spreadRadius: -2,
                  ),
                ],
        ),
        child: Row(
          children: [
            Expanded(
              child: HomePressable(
                onTap: onOpen,
                borderRadius: panelRadius,
                semanticLabel: '${now.verb} ${now.item.title}',
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
                  child: Row(
                    children: [
                      SizedBox(
                        width: now.item.kind == 'audio' ? 56 : 46,
                        height: now.item.kind == 'audio' ? 56 : 72,
                        child: AppleBooksCoverFrame(
                          isAudiobook: now.item.kind == 'audio',
                          radius: 6,
                          showSpineCrease: true,
                          elevated: false,
                          child: StoryCover(item: now.item, cacheWidth: 168),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${now.verb} · ${now.detail}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.25,
                                fontWeight: FontWeight.w600,
                                color: palette.accentText,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                Flexible(
                                  child: Text(
                                    now.item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 15,
                                      height: 1.25,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: -0.2,
                                      color: palette.ink,
                                    ),
                                  ),
                                ),
                                if (now.item.author.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      now.item.author,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 1.25,
                                        color: palette.muted,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 10),
                            _ProgressBar(
                              progress: now.progress,
                              palette: palette,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (percent > 0)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Text(
                  '$percent%',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: palette.muted,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            GestureDetector(
              onTap: onDismiss,
              behavior: HitTestBehavior.opaque,
              child: SizedBox(
                width: 40,
                height: 48,
                child: Center(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: palette.eink ? Colors.white : palette.soft,
                      shape: AppleBooksShape.superellipse(
                        AppleBooksShape.pillRadius,
                        side: palette.eink
                            ? const BorderSide(color: Colors.black, width: 1)
                            : BorderSide.none,
                      ),
                    ),
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Icon(
                        CupertinoIcons.xmark,
                        size: 12,
                        color: palette.muted,
                        semanticLabel: '隐藏继续阅读',
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.progress, required this.palette});

  final double progress;
  final HomePalette palette;

  @override
  Widget build(BuildContext context) {
    final value = progress.clamp(0.0, 1.0);
    if (palette.eink) {
      return SizedBox(
        height: 4,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: Colors.white,
            shape: AppleBooksShape.superellipse(
              AppleBooksShape.pillRadius,
              side: const BorderSide(color: Colors.black, width: 1),
            ),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: value,
              heightFactor: 1,
              child: const DecoratedBox(
                decoration: ShapeDecoration(
                  color: Colors.black,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.all(Radius.circular(999)),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(999),
      child: LinearProgressIndicator(
        value: value,
        minHeight: 4,
        backgroundColor: palette.soft,
        valueColor: AlwaysStoppedAnimation(palette.accentText),
      ),
    );
  }
}
