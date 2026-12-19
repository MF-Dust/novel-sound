import 'package:material_ui/material_ui.dart';
import '../../models/book_detail.dart';
import '../../models/media_item.dart';
import '../apple_books/apple_books_design.dart';
import '../copyable_text.dart';
import '../home/home_media_card.dart';
import 'detail_cover_tile.dart';
import 'detail_style.dart';

/// Detail-page masthead: the cover on the left with the title, the author /
/// category meta line, the Apple Books metric bar, the rank pill, the update
/// line and the tags stacked to its right.
class DetailHero extends StatelessWidget {
  final MediaItem item;
  final BookDetail? detail;

  /// Opens the author's home. Only called when the payload carried an id.
  final VoidCallback? onOpenAuthor;

  /// Last chapter title used by the `更新至 …` line; the page resolves it from
  /// `BookDetail.lastChapterTitle` or the directory.
  final String? lastChapterTitle;

  /// Chapter count from the loaded catalogue when available.
  final int? chapterCount;

  /// 桌面两栏布局：去掉顶部色块，封面放大并整体居中。
  final bool desktop;
  final bool compactDesktop;

  /// Keeps the desktop cover beside its metadata when the masthead has a
  /// separate statistics rail.
  final bool horizontalDesktop;

  /// 经典手机版排版:标签用整宽 Wrap 排在封面+元信息区下方,不再被元信息列
  /// 的 20.5dp 裁剪框切掉。默认 false,档案与桌面栏保持原样。
  final bool tagsBelowCover;

  const DetailHero({
    super.key,
    required this.item,
    this.detail,
    this.onOpenAuthor,
    this.lastChapterTitle,
    this.chapterCount,
    this.desktop = false,
    this.compactDesktop = false,
    this.horizontalDesktop = false,
    this.tagsBelowCover = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final title = detail?.title.isNotEmpty == true ? detail!.title : item.title;
    // A 3x accessibility scale cannot fit a cover beside the text on a narrow
    // phone, so the masthead stacks instead of squeezing both into one row.
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 26;
    final centered = desktop;
    final tags = detail?.tags ?? const <String>[];
    final rows = _rows(
      palette,
      centered: centered,
      includeTags: !tagsBelowCover,
    );
    // #477：书名与作者支持长按复制（具体交互与中文选区的取舍见 CopyableText）。
    final info = Column(
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2, bottom: 1),
          child: CopyableText(
            title,
            textKey: const Key('detail_book_title'),
            style: TextStyle(
              color: palette.ink,
              fontFamily: 'Home Serif',
              fontSize: horizontalDesktop
                  ? 24
                  : desktop
                  ? 22
                  : 19,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              height: 1.25,
            ),
          ),
        ),
        for (var i = 0; i < rows.length; i++) ...[
          SizedBox(height: i == rows.length - 1 ? 8 : 6),
          rows[i],
        ],
      ],
    );

    final coverWidth = desktop
        ? (compactDesktop
              ? 112.0
              : horizontalDesktop
              ? 142.0
              : 168.0)
        : 92.0;
    final coverHeight =
        coverWidth /
        (item.kind == 'audio'
            ? kAppleBooksAudiobookAspectRatio
            : kAppleBooksBookAspectRatio);
    final cover = SizedBox(
      width: coverWidth,
      height: coverHeight,
      child: HomePressable(
        pressedScale: AppleBooksMotion.coverPressedScale,
        key: const Key('detail_cover_button'),
        semanticLabel: '查看《${item.title}》封面',
        onTap: () => showDetailCover(context, item),
        borderRadius: BorderRadius.circular(AppleBooksShape.largeCoverRadius),
        child: ExcludeSemantics(
          child: AppleBooksCoverFrame(
            isAudiobook: item.kind == 'audio',
            radius: AppleBooksShape.largeCoverRadius,
            elevated: !false,
            child: SizedBox(
              width: coverWidth,
              height: coverHeight,
              child: StoryCover(item: item, cacheWidth: 320),
            ),
          ),
        ),
      ),
    );

    final masthead = (stacked || centered)
        ? Column(
            crossAxisAlignment: centered
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              Center(child: cover),
              const SizedBox(height: 18),
              info,
            ],
          )
        : Row(
            crossAxisAlignment: horizontalDesktop
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              cover,
              const SizedBox(width: 18),
              Expanded(child: info),
            ],
          );

    return Padding(
      padding: desktop
          ? horizontalDesktop
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(0, 16, 0, 0)
          : const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: tagsBelowCover
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                masthead,
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _HeroTags(tags: tags, centered: false, wrap: true),
                ],
              ],
            )
          : masthead,
    );
  }

  /// The optional meta / metric bar / rank / update / tags rows.
  List<Widget> _rows(
    AppleBooksPalette palette, {
    required bool centered,
    required bool includeTags,
  }) {
    final authorName = detail?.author.name.isNotEmpty == true
        ? detail!.author.name
        : item.author.trim();
    final category = detail?.category.trim() ?? '';
    final score = detail?.scoreLabel ?? '';
    final readers = detail?.readLabel ?? '';
    final wordLabel = detail?.wordLabel ?? '';
    final statusLabel = detail?.statusLabel ?? '';
    final effectiveChapters =
        chapterCount ??
        ((detail?.serialCount ?? 0) > 0 ? detail!.serialCount : 0);
    final rank = detail?.rankLabel ?? '';
    final latest = lastChapterTitle?.trim() ?? '';
    final updating = detail?.creationStatus == 1 && latest.isNotEmpty
        ? '更新至 $latest'
        : '';
    final tags = detail?.tags ?? const <String>[];
    final hasMetricBar =
        score.isNotEmpty ||
        readers.isNotEmpty ||
        wordLabel.isNotEmpty ||
        effectiveChapters > 0 ||
        statusLabel.isNotEmpty;
    // Keep `detail_meta_line` present whenever category or fallback meta exists.
    final metaTailParts = category.isNotEmpty
        ? <String>[category]
        : (!hasMetricBar
              ? (detail?.metaParts ?? const <String>[])
              : <String>[]);
    final emitMetaKeyOnMetricBar =
        metaTailParts.isEmpty && (detail?.metaParts.isNotEmpty ?? false);

    return [
      if (authorName.isNotEmpty || metaTailParts.isNotEmpty)
        _MetaLine(
          palette: palette,
          author: detail?.author,
          fallbackAuthor: item.author,
          parts: metaTailParts,
          onOpenAuthor: onOpenAuthor,
          centered: centered,
        ),
      if (hasMetricBar)
        _HeroMetricBar(
          key: emitMetaKeyOnMetricBar ? const Key('detail_meta_line') : null,
          palette: palette,
          score: score,
          readers: readers,
          wordLabel: wordLabel,
          chapterCount: effectiveChapters,
          statusLabel: statusLabel,
          centered: centered,
        ),
      if (rank.isNotEmpty)
        _RankPill(palette: palette, label: rank, centered: centered),
      if (updating.isNotEmpty)
        Text(
          updating,
          key: const Key('detail_update_line'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: centered ? TextAlign.center : TextAlign.start,
          style: TextStyle(
            color: palette.secondaryInk,
            fontSize: 12,
            height: 1.5,
          ),
        ),
      if (includeTags && tags.isNotEmpty)
        _HeroTags(tags: tags, centered: centered),
    ];
  }
}

/// Apple Books style metadata metric strip separated by 0.5dp vertical hairlines.
class _HeroMetricBar extends StatelessWidget {
  final AppleBooksPalette palette;
  final String score;
  final String readers;
  final String wordLabel;
  final int chapterCount;
  final String statusLabel;
  final bool centered;

  const _HeroMetricBar({
    super.key,
    required this.palette,
    required this.score,
    required this.readers,
    required this.wordLabel,
    required this.chapterCount,
    required this.statusLabel,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    final readLabel = readers.isEmpty
        ? ''
        : (readers.endsWith('在读') ? readers : '$readers人在读');
    final items = <Widget>[
      if (score.isNotEmpty || readLabel.isNotEmpty)
        _MetricItem(
          key: const Key('detail_rating_line'),
          palette: palette,
          centered: centered,
          primary: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (score.isNotEmpty) ...[
                Text(
                  '★',
                  style: TextStyle(
                    color: detailStarColor(palette),
                    fontSize: 12,
                    height: 1.3,
                  ),
                ),
                const SizedBox(width: 3),
                Text(
                  score,
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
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
                      color: palette.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
            ],
          ),
          caption: score.isNotEmpty
              ? (readLabel.isNotEmpty ? readLabel : '评分')
              : '在读',
        ),
      if (wordLabel.isNotEmpty || chapterCount > 0)
        _MetricItem(
          palette: palette,
          centered: centered,
          primary: Text(
            wordLabel.isNotEmpty ? wordLabel : '$chapterCount章',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.ink,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.3,
              fontFeatures: detailNumericFeatures,
            ),
          ),
          caption: wordLabel.isNotEmpty && chapterCount > 0
              ? '共$chapterCount章'
              : (wordLabel.isNotEmpty ? '总字数' : '章节'),
        ),
      if (statusLabel.isNotEmpty)
        _MetricItem(
          palette: palette,
          centered: centered,
          primary: Text(
            statusLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.ink,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          caption: '状态',
        ),
    ];

    if (items.isEmpty) return const SizedBox.shrink();

    final dividerColor = palette.separator;
    final dividerWidth = 0.5;

    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: IntrinsicHeight(
        child: Row(
          mainAxisSize: centered ? MainAxisSize.min : MainAxisSize.max,
          mainAxisAlignment: centered
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Container(
                    width: dividerWidth,
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    color: dividerColor,
                  ),
                ),
              Flexible(child: items[i]),
            ],
          ],
        ),
      ),
    );
  }
}

class _MetricItem extends StatelessWidget {
  final AppleBooksPalette palette;
  final Widget primary;
  final String caption;
  final bool centered;

  const _MetricItem({
    super.key,
    required this.palette,
    required this.primary,
    required this.caption,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        primary,
        const SizedBox(height: 2),
        Text(
          caption,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.secondaryInk,
            fontSize: 11,
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

/// `科幻热榜 第3名` — rank pill in the hero's right column.
class _RankPill extends StatelessWidget {
  final AppleBooksPalette palette;
  final String label;
  final bool centered;

  const _RankPill({
    required this.palette,
    required this.label,
    this.centered = false,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: centered ? Alignment.center : Alignment.centerLeft,
      child: Container(
        key: const Key('detail_rank_pill'),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
        decoration: ShapeDecoration(
          color: detailRankFill(palette),
          shape: AppleBooksShape.superellipse(
            AppleBooksShape.pillRadius,
            side: BorderSide.none,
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

/// Genre tags in the hero: one clipped line on phones, a centred wrap on the
/// wide desktop masthead.
///
/// [wrap] is the 经典 phone variant: pills keep their own height, so scaled
/// glyphs are neither clipped vertically nor pushed past the right edge.
class _HeroTags extends StatelessWidget {
  final List<String> tags;
  final bool centered;
  final bool wrap;

  const _HeroTags({
    required this.tags,
    required this.centered,
    this.wrap = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    Widget pill(String tag) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
      decoration: ShapeDecoration(
        color: palette.secondarySurface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: BorderSide.none,
        ),
      ),
      child: Text(
        tag,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: palette.secondaryInk,
          fontSize: 11,
          height: 1.5,
        ),
      ),
    );
    if (wrap) {
      return Wrap(
        key: const Key('detail_hero_tags'),
        spacing: 6,
        runSpacing: 6,
        children: [for (final tag in tags) pill(tag)],
      );
    }
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < tags.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          pill(tags[i]),
        ],
      ],
    );
    return SizedBox(
      key: const Key('detail_hero_tags'),
      child: centered
          ? Center(child: row)
          : ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                maxWidth: double.infinity,
                child: row,
              ),
            ),
    );
  }
}

/// `作者 › · 分类`. The author is the only tappable part.
class _MetaLine extends StatelessWidget {
  final AppleBooksPalette palette;
  final BookAuthor? author;
  final String fallbackAuthor;
  final List<String> parts;
  final VoidCallback? onOpenAuthor;
  final bool centered;

  const _MetaLine({
    required this.palette,
    required this.author,
    required this.fallbackAuthor,
    required this.parts,
    required this.onOpenAuthor,
    required this.centered,
  });

  @override
  Widget build(BuildContext context) {
    final name = author?.name.isNotEmpty == true
        ? author!.name
        : fallbackAuthor.trim();
    final tail = parts.join(' · ');
    if (name.isEmpty && tail.isEmpty) return const SizedBox.shrink();
    final canOpen =
        name.isNotEmpty &&
        author?.id.isNotEmpty == true &&
        onOpenAuthor != null;
    final style = TextStyle(
      color: palette.secondaryInk,
      fontSize: 13,
      height: 1.45,
    );
    final children = <Widget>[
      if (name.isNotEmpty)
        canOpen
            ? HomePressable(
                semanticLabel: '查看 $name 的主页',
                onTap: onOpenAuthor!,
                borderRadius: BorderRadius.circular(4),
                // 点按必须由 CopyableText 自己接：选区区比这里的按钮更深，
                // 否则跳作者主页会被它抢走（见 CopyableText.onTap）。
                child: CopyableText(
                  '$name ›',
                  textKey: const Key('detail_author_name'),
                  style: style.copyWith(
                    color: palette.ink,
                    fontWeight: FontWeight.w500,
                  ),
                  onTap: onOpenAuthor,
                  // 作者行看着像按钮，保留按下回弹（拖动/长按都不影响）。
                  pressFeedback: true,
                ),
              )
            : CopyableText(name, style: style),
      if (tail.isNotEmpty)
        Text(
          '${name.isEmpty ? '' : ' · '}$tail',
          key: const Key('detail_meta_line'),
          style: style,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 0),
      child: centered
          ? Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            )
          : Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: children,
            ),
    );
  }
}
