part of '../audio_sections.dart';

/// Large cover card mirroring the official listening page: the chapter title
/// and the book title sit on the cover, the whole card opens the catalog, and
/// the top-right button switches the voice.
///
/// 真人讲书 uses the official 7.0.9.32 header instead of that plain cover:
/// `layout/bio.xml` is 72% of the screen wide, its gradient footer carries the
/// episode title, the book title and a `真人讲书・{主播}` row, and the card
/// flips over to the book intro card (`layout/bhi.xml`). All of it is opt-in —
/// a caller that passes neither [realAudio] nor [intro] keeps the original
/// single-sided card.
class AudioBookCard extends StatefulWidget {
  final String cover;
  final String bookTitle;
  final String chapterTitle;
  final VoidCallback? onSwitch;
  final VoidCallback? onOpenBook;

  /// Official 真人讲书 proportions: 72% of the screen, 12dip corners and a
  /// three-line gradient footer.
  final bool realAudio;

  /// Third footer line, e.g. `真人讲书・第 3 集`. Tapping it flips the card.
  final String? modeLabel;

  /// Flip side. Supplying it makes the card two-sided.
  final Widget? intro;

  const AudioBookCard({
    super.key,
    this.cover = '',
    required this.bookTitle,
    required this.chapterTitle,
    this.onSwitch,
    this.onOpenBook,
    this.realAudio = false,
    this.modeLabel,
    this.intro,
  });

  @override
  State<AudioBookCard> createState() => _AudioBookCardState();
}

class _AudioBookCardState extends State<AudioBookCard> {
  bool _showIntro = false;

  void _flip() => setState(() => _showIntro = !_showIntro);

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    if (!widget.realAudio) {
      // Original single-sided card; the width stays capped so narrow screens
      // still shrink it instead of overflowing.
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 293),
          child: _cover(palette),
        ),
      );
    }
    final width = (MediaQuery.sizeOf(context).width * 0.72).clamp(220.0, 420.0);
    final intro = widget.intro;
    if (intro == null) {
      return Center(
        child: SizedBox(width: width, child: _cover(palette)),
      );
    }
    // 翻转的两面必须同尺寸：背面是填充式卡片，没有固有高度，所以由外层
    // 给出封面的确定尺寸，避免 AnimatedSwitcher 在无界高度下排版失败。
    // 高度必须与 [_cover] 的画幅一致，否则翻面时两面尺寸不等会跳。
    final height = width * _coverAspect;
    return Center(
      child: SizedBox(
        width: width,
        height: height,
        child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          child: KeyedSubtree(
            key: ValueKey<bool>(_showIntro),
            child: _showIntro
                ? _IntroSide(onBack: _flip, child: intro)
                : _cover(palette),
          ),
        ),
      ),
    );
  }

  /// 封面画幅：书封本身就是竖版，框也用竖版，`BoxFit.cover` 才不裁图。
  ///
  /// 所有调用方传的都是同一张竖版 `MediaItem.cover`（仓库里没有单独的方形
  /// 听书图），而详情页封面 3:4、信息流 5:7 用的也是这张图。原先的
  /// 293/313 近正方形框把竖版图上下裁掉约两成，对应 issue #85
  /// 「书籍封面显示不完整」。
  static const double _coverAspect = kAppleBooksBookAspectRatio;

  Widget _cover(AppleBooksPalette palette) {
    final real = widget.realAudio;
    return AspectRatio(
      aspectRatio: _coverAspect,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(real ? 12 : 10),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            fit: StackFit.expand,
            children: [
              _CoverImage(
                url: widget.cover,
                placeholder: palette.secondarySurface,
                iconColor: palette.secondaryInk,
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: real ? math.max(96, constraints.maxWidth * 0.37) : 150,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black.withValues(alpha: 0.72),
                      ],
                    ),
                  ),
                ),
              ),
              if (real)
                Positioned(left: 0, right: 0, bottom: 0, child: _realFooter())
              else ...[
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: 58,
                  child: Text(
                    widget.chapterTitle,
                    key: const Key('audio_chapter_title'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppleBooksTypography.navBarTitleFor(
                      context,
                    ).copyWith(color: Colors.white, fontSize: 15, height: 1.3),
                  ),
                ),
                // Keep the full-cover catalog target below the two buttons.
                // See .agents/notes/implemented/bug-fix/2026-09-16-cross-review-boundaries.md.
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: widget.onOpenBook,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 15,
                  height: 35,
                  child: HomePressable(
                    key: const Key('audio_book_bar'),
                    semanticLabel: '查看目录',
                    onTap: widget.onOpenBook ?? () {},
                    borderRadius: BorderRadius.zero,
                    child: Container(
                      color: Colors.black.withValues(alpha: 0.3),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              widget.bookTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Icon(
                            LucideIcons.chevron_right,
                            size: 13,
                            color: Colors.white70,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
              Positioned(
                top: 8,
                right: 8,
                child: HomePressable(
                  key: const Key('audio_cover_switch'),
                  semanticLabel: '切换音色',
                  onTap: widget.onSwitch ?? () {},
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.28),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      LucideIcons.repeat,
                      size: 13,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// `bio.xml` footer: 集标题 (18sp) / 书名 (18sp bold) / 副行 (14sp + chevron).
  /// The rows sit above the catalog tap target so each keeps its own action.
  Widget _realFooter() {
    final label = widget.modeLabel;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.chapterTitle,
            key: const Key('audio_chapter_title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppleBooksTypography.navBarTitleFor(context).copyWith(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 2),
          HomePressable(
            key: const Key('audio_book_bar'),
            semanticLabel: '查看目录',
            onTap: widget.onOpenBook ?? () {},
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              width: double.infinity,
              child: Text(
                widget.bookTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppleBooksTypography.navBarTitleFor(
                  context,
                ).copyWith(color: Colors.white, fontSize: 18, height: 1.3),
              ),
            ),
          ),
          if (label != null && label.isNotEmpty) ...[
            const SizedBox(height: 8),
            HomePressable(
              key: const Key('audio_mode_row'),
              semanticLabel: label,
              onTap: widget.intro == null ? () {} : _flip,
              borderRadius: BorderRadius.circular(6),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xB3FFFFFF),
                        fontSize: 14,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    LucideIcons.chevron_right,
                    size: 13,
                    color: Color(0xB3FFFFFF),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Back side of the cover card: the intro plus the way back.
class _IntroSide extends StatelessWidget {
  final VoidCallback onBack;
  final Widget child;

  const _IntroSide({required this.onBack, required this.child});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          Positioned(
            top: 6,
            right: 6,
            child: HomePressable(
              key: const Key('audio_cover_back'),
              semanticLabel: '返回封面',
              onTap: onBack,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: palette.secondarySurface,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.chevron_down,
                  size: 13,
                  color: palette.secondaryInk,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CoverImage extends StatelessWidget {
  final String url;

  /// 占位底色与图标色由调用方给：旧卡片用 AppleBooksPalette，简介卡用取色主题。
  final Color placeholder;
  final Color iconColor;

  const _CoverImage({
    required this.url,
    required this.placeholder,
    required this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) {
      return Container(
        color: placeholder,
        alignment: Alignment.center,
        child: Icon(LucideIcons.book_open, color: iconColor, size: 36),
      );
    }
    return CachedNetworkImage(
      cacheManager: PosterCache.instance,
      imageUrl: url,
      fit: BoxFit.cover,
      // The big cover renders at ~293 logical px; decode at 2× instead of the
      // original resolution (typically 600-1000px wide).
      memCacheWidth: 640,
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholder: (context, _) => Container(color: placeholder),
      errorWidget: (context, _, _) => Container(
        color: placeholder,
        alignment: Alignment.center,
        child: Icon(LucideIcons.book_open, color: iconColor, size: 36),
      ),
    );
  }
}

/// Two-line opening excerpt of the current chapter.
class AudioExcerpt extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;

  const AudioExcerpt({super.key, required this.text, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    return HomePressable(
      semanticLabel: '章节试读',
      onTap: onTap ?? () {},
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
        child: ExcludeSemantics(
          child: Text(
            text,
            key: const Key('audio_excerpt'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.ink.withValues(alpha: 0.82),
              fontSize: 15,
              height: 1.5,
            ),
          ),
        ),
      ),
    );
  }
}
