import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/media_item.dart';
import '../../services/poster_cache.dart';
import '../apple_books/apple_books_design.dart';
import '../cover_tag_chip.dart';
import '../media_card.dart' show mediaLengthLabel;
import 'home_cover_gradient.dart';
import 'home_archive.dart';
import 'home_design.dart';

String homeKindLabel(String kind) => switch (kind) {
  'video' => '短剧',
  'manju' => '漫剧',
  'audio' => '听书',
  _ => '小说',
};

IconData homeKindIcon(String kind) => switch (kind) {
  'video' => LucideIcons.clapperboard,
  'manju' => LucideIcons.film,
  'audio' => LucideIcons.headphones,
  _ => LucideIcons.book_open,
};

/// 评分文案：整数不带小数位（`9.3分` / `9分`）。
String homeScoreText(double score) => score == score.roundToDouble()
    ? '${score.toStringAsFixed(0)}分'
    : '${score.toStringAsFixed(1)}分';

class StoryCover extends StatelessWidget {
  final MediaItem item;
  final int cacheWidth;
  final Alignment alignment;

  /// How the poster fills its box.
  ///
  /// `cover` is the default: the grid cell itself is a tall 5:7 card, so
  /// cropping a little is fine. A desktop feed card is a landscape window
  /// instead — the same 9:16 poster laid out by width overflows several
  /// times, leaving only the top slice visible. Pass [BoxFit.contain] there
  /// so the whole poster fits (letterboxed black, matching the desktop
  /// video's `VideoFit.contain`).
  final BoxFit fit;

  const StoryCover({
    super.key,
    required this.item,
    required this.cacheWidth,
    this.alignment = Alignment.center,
    this.fit = BoxFit.cover,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final fallback = CustomPaint(painter: _CoverArtwork(item));
    final Widget art;
    if (item.cover.isEmpty) {
      art = fallback;
    } else {
      final quantizedWidth = (((cacheWidth.clamp(1, 1200) + 63) ~/ 64) * 64)
          .clamp(64, 1200);
      art = CachedNetworkImage(
        cacheManager: PosterCache.instance,
        imageUrl: item.cover,
        fit: fit,
        alignment: alignment,
        memCacheWidth: quantizedWidth,
        fadeInDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 120),
        placeholder: (_, _) => fallback,
        errorWidget: (_, _, _) => fallback,
      );
    }
    if (!palette.eink) return art;
    // 墨水屏：封面转灰阶，再压一圈 1dp 黑线（官方墨水屏模式的口径）。
    return ColorFiltered(
      colorFilter: einkCoverFilter,
      child: Stack(
        fit: StackFit.expand,
        children: [
          art,
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.black, width: 1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 没有封面图时的 Apple Books 编排风布面/纸面兜底：渐变底色 + 细线 + 衬线书名 + 底部作者标。
class _CoverArtwork extends CustomPainter {
  _CoverArtwork(this.item);

  final MediaItem item;

  static final Paint _bgPaint = Paint();
  static final Paint _spinePaint = Paint()
    ..color = const Color(0x1CFFFFFF)
    ..strokeWidth = 1;
  static final Paint _rulePaint = Paint()
    ..color = const Color(0x5CFFFFFF)
    ..strokeWidth = 1;
  static final Paint _scrimPaint = Paint();
  static final Paint _authorRulePaint = Paint()
    ..color = const Color(0x40FFFFFF)
    ..strokeWidth = 0.8;

  static Size? _lastScrimSize;
  static Shader? _lastScrimShader;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final colors = homeFallbackCoverGradient(item.kind);
    canvas.drawRect(
      rect,
      _bgPaint
        ..shader = LinearGradient(
          begin: const Alignment(-0.4, -1.0),
          end: const Alignment(0.4, 1.0),
          colors: colors,
        ).createShader(rect),
    );

    // Subtle cloth-book spine highlight near the left edge.
    canvas.drawLine(
      Offset(size.width * 0.055, 0),
      Offset(size.width * 0.055, size.height),
      _spinePaint,
    );

    final padX = size.width * 0.14;
    final contentWidth = (size.width - padX * 2).clamp(16.0, size.width);

    // Top editorial hairline rule.
    final topRuleY = size.height * 0.13;
    canvas.drawLine(
      Offset(padX, topRuleY),
      Offset(padX + contentWidth * 0.34, topRuleY),
      _rulePaint,
    );

    // Top-aligned serif title.
    final titleSize = (size.width * 0.125).clamp(11.0, 20.0);
    final titlePainter = TextPainter(
      text: TextSpan(
        text: item.title,
        style: homeSerifStyle(
          size: titleSize,
          color: const Color(0xF2FFFFFF),
          height: 1.28,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 3,
      ellipsis: '…',
    )..layout(maxWidth: contentWidth);
    try {
      titlePainter.paint(canvas, Offset(padX, size.height * 0.18));
    } finally {
      titlePainter.dispose();
    }

    final scrim = Rect.fromLTWH(
      0,
      size.height * 0.72,
      size.width,
      size.height * 0.28,
    );
    if (_lastScrimSize != size || _lastScrimShader == null) {
      _lastScrimSize = size;
      _lastScrimShader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00000000), Color(0x28000000)],
      ).createShader(scrim);
    }
    canvas.drawRect(scrim, _scrimPaint..shader = _lastScrimShader);

    // Subtle author mark at bottom.
    final author = item.author.trim();
    if (author.isNotEmpty) {
      final authorSize = (size.width * 0.075).clamp(8.5, 11.5);
      final authorPainter = TextPainter(
        text: TextSpan(
          text: author,
          style: TextStyle(
            fontSize: authorSize,
            height: 1.2,
            fontWeight: FontWeight.w500,
            color: const Color(0xC7FFFFFF),
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: contentWidth);
      try {
        final authorY = size.height * 0.88 - authorPainter.height;
        canvas.drawLine(
          Offset(padX, authorY - 6),
          Offset(padX + contentWidth * 0.22, authorY - 6),
          _authorRulePaint,
        );
        authorPainter.paint(canvas, Offset(padX, authorY));
      } finally {
        authorPainter.dispose();
      }
    }
  }

  @override
  bool shouldRepaint(_CoverArtwork oldDelegate) =>
      oldDelegate.item.title != item.title ||
      oldDelegate.item.author != item.author ||
      oldDelegate.item.kind != item.kind;
}

/// The one book card on the shelf.
///
/// 旧版是「白卡 + 阴影 + 评分角标 + 两行简介 + 彩色 chip 行」的模板卡，信息
/// 密度高但每一层都在抢注意力。新版把封面直接铺在画布上、只留三行字：
/// 书名、作者/评分/一句推荐理由。封面自己就是卡片，阴影和描边都不要——
/// 画布是 #F4F3EF，封面的色块已经足够把它和背景分开。
///
/// 简介不进网格：网格负责扫，主视觉负责读。
class HomeMediaCard extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;

  /// Laid-out cell width. The feed already knows it (it sized the grid
  /// delegate with it), and passing it in avoids a [LayoutBuilder] per card.
  final double? coverWidth;

  /// 副标题里带作品长度（「200万字」「共103集」）。首页的推荐卡不需要它，
  /// 搜索结果需要——长度是判断一本书能不能读下去的关键信息。
  final bool showLength;

  /// 封面圆角。首页传入主题 token；其他页面可保留自己的圆角。
  final double radius;

  /// 书名字号。首页 14.5，其他页面保持原来的 15。
  final double titleSize;

  /// 书名下面的一行等宽档案编号；已弃用（保留参数以兼容调用方）。
  final String? archiveCode;

  const HomeMediaCard({
    super.key,
    required this.item,
    required this.onTap,
    this.coverWidth,
    this.showLength = false,
    this.radius = homeCoverRadius,
    this.titleSize = 15,
    this.archiveCode,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final meta = _metaText(item, showLength: showLength);
    return _CardWidth(
      width: coverWidth,
      builder: (width) => HomePressable(
        pressedScale: AppleBooksMotion.coverPressedScale,
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        semanticLabel: item.title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: item.kind == 'audio'
                  ? kAppleBooksAudiobookAspectRatio
                  : kAppleBooksBookAspectRatio,
              child: RepaintBoundary(
                child: AppleBooksCoverFrame(
                  isAudiobook: item.kind == 'audio',
                  radius: radius,
                  elevated: !palette.eink,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      StoryCover(
                        item: item,
                        cacheWidth: (width * pixelRatio).ceil(),
                      ),
                      // 只有带配色的角标才是促销标签；没有颜色的 tag 是
                      // 搜索结果里的分类文字，不在封面上重复。
                      if (item.tag case final MediaTag tag when tag.hasColors)
                        Positioned(
                          left: 8,
                          top: 8,
                          right: 8,
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: CoverTagChip(
                              key: const Key('home_card_tag'),
                              label: tag.text,
                              colors: tag.colorsFor(dark: palette.dark),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: scaler.scale(titleSize) * 1.35 * 2,
              child: Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: titleSize,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  color: palette.ink,
                ),
              ),
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: homeCardMetaSize,
                  height: 1.3,
                  color: palette.muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 作者 · 第一条推荐理由 · 评分。都是 11sp 的一行灰字，不抢书名。
  static String _metaText(MediaItem item, {bool showLength = false}) {
    final score = item.score;
    final length = showLength ? mediaLengthLabel(item) : '';
    return [
      if (item.author.isNotEmpty) item.author,
      if (item.recTags.isNotEmpty) item.recTags.first.text,
      if (length.isNotEmpty) length,
      if (score != null) homeScoreText(score),
      if (item.author.isEmpty &&
          item.recTags.isEmpty &&
          score == null &&
          item.kind != 'book')
        homeKindLabel(item.kind),
    ].join(' · ');
  }
}

/// Hands the child its available width, either measured here or supplied by a
/// caller that already knows it.
class _CardWidth extends StatelessWidget {
  final double? width;
  final Widget Function(double width) builder;

  const _CardWidth({required this.width, required this.builder});

  @override
  Widget build(BuildContext context) {
    final known = width;
    if (known != null) return builder(known);
    return LayoutBuilder(
      builder: (context, constraints) => builder(constraints.maxWidth),
    );
  }
}
