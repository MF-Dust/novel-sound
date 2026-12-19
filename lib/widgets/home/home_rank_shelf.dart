import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/book_detail.dart' show formatCounter;
import '../../models/media_item.dart';
import '../../services/app_theme.dart';
import '../apple_books/apple_books_design.dart';
import 'home_design.dart';
import 'home_media_card.dart';

const double _wideRankBreakpoint = 820;
const double _wideRankMaxWidth = 1080;
const double _narrowCarouselHeight = 224;
const double _wideCarouselHeight = 268;
const double _coverFlowViewportFraction = 0.46;

/// Apple Books 3D Cover Flow 排行榜书架。
class HomeRankShelf extends StatefulWidget {
  const HomeRankShelf({
    super.key,
    required this.books,
    required this.onOpen,
    this.stepped = false,
  });

  final List<MediaItem> books;
  final ValueChanged<MediaItem> onOpen;

  /// 墨水屏 / 减少动效：不做 3D 透视倾斜，保持平面齐整切换。
  final bool stepped;

  /// 保留进程级降级标记以兼容外部调用方。
  static bool degraded = false;

  static double loadingHeight(BuildContext context, double width) =>
      width >= _wideRankBreakpoint ? 304.0 : 356.0;

  @override
  State<HomeRankShelf> createState() => _HomeRankShelfState();
}

class _HomeRankShelfState extends State<HomeRankShelf> {
  late PageController _pageController;
  final ValueNotifier<int> _focus = ValueNotifier<int>(0);
  int? _targetIndex;
  bool? _wasWide;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(
      viewportFraction: _coverFlowViewportFraction,
      initialPage: _focus.value,
    );
  }

  @override
  void didUpdateWidget(covariant HomeRankShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameBooks(oldWidget.books, widget.books)) {
      _focus.value = 0;
      _targetIndex = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(0);
        }
      });
    } else if (widget.books.isNotEmpty && _focus.value >= widget.books.length) {
      _focus.value = widget.books.length - 1;
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _pageController.dispose();
    super.dispose();
  }

  static bool _sameBooks(List<MediaItem> a, List<MediaItem> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].kind != b[i].kind) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final books = widget.books;
    if (books.isEmpty) return const SizedBox.shrink();
    final flat = widget.stepped || palette.eink;

    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _wideRankMaxWidth),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= _wideRankBreakpoint;
            if (_wasWide != null && _wasWide != wide) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _pageController.hasClients) {
                  _pageController.jumpToPage(
                    _focus.value.clamp(0, widget.books.length - 1),
                  );
                }
              });
            }
            _wasWide = wide;

            if (wide) {
              return _buildWideShowcase(
                context,
                palette: palette,
                books: books,
                flat: flat,
              );
            }
            return _buildNarrowShowcase(
              context,
              palette: palette,
              books: books,
              flat: flat,
            );
          },
        ),
      ),
    );
  }

  Widget _buildNarrowShowcase(
    BuildContext context, {
    required AppleBooksPalette palette,
    required List<MediaItem> books,
    required bool flat,
  }) {
    final coverFlow = _buildCoverFlow(
      context,
      books: books,
      palette: palette,
      height: _narrowCarouselHeight,
      flat: flat,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        coverFlow,
        const SizedBox(height: 12),
        ValueListenableBuilder<int>(
          valueListenable: _focus,
          builder: (context, rawIndex, _) {
            final index = rawIndex.clamp(0, books.length - 1);
            final book = books[index];
            final meta = _narrowMetaText(book);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: HomePressable(
                    onTap: () => _open(index),
                    semanticLabel: '打开 ${book.title}',
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: 'Home Serif',
                              fontSize: 18,
                              height: 1.25,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.35,
                              color: palette.ink,
                            ),
                          ),
                          if (meta.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                color: palette.secondaryInk,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _NarrowPager(
                  index: index,
                  count: books.length,
                  onPrevious: () => _step(-1),
                  onNext: () => _step(1),
                  palette: palette,
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildWideShowcase(
    BuildContext context, {
    required AppleBooksPalette palette,
    required List<MediaItem> books,
    required bool flat,
  }) {
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);
    final coverFlow = _buildCoverFlow(
      context,
      books: books,
      palette: palette,
      height: _wideCarouselHeight,
      flat: flat,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: palette.secondarySurface,
          shape: AppleBooksShape.superellipse(20, side: borderSide),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 304),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  flex: 11,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      coverFlow,
                      Positioned(
                        left: 4,
                        child: ValueListenableBuilder<int>(
                          valueListenable: _focus,
                          builder: (context, rawIndex, _) {
                            final index = rawIndex.clamp(0, books.length - 1);
                            return _FloatingCircleButton(
                              key: const Key('home_rank_previous'),
                              icon: LucideIcons.chevron_left,
                              label: '上一本',
                              onTap: index > 0 ? () => _step(-1) : null,
                              palette: palette,
                            );
                          },
                        ),
                      ),
                      Positioned(
                        right: 4,
                        child: ValueListenableBuilder<int>(
                          valueListenable: _focus,
                          builder: (context, rawIndex, _) {
                            final index = rawIndex.clamp(0, books.length - 1);
                            return _FloatingCircleButton(
                              key: const Key('home_rank_next'),
                              icon: LucideIcons.chevron_right,
                              label: '下一本',
                              onTap: index < books.length - 1
                                  ? () => _step(1)
                                  : null,
                              palette: palette,
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  flex: 10,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _focus,
                    builder: (context, rawIndex, _) {
                      final index = rawIndex.clamp(0, books.length - 1);
                      final book = books[index];
                      final meta = _wideMetaText(book);
                      final intro = book.intro
                          .replaceAll(RegExp(r'\s+'), ' ')
                          .trim();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              _RankPill(
                                index: index,
                                label: '#${index + 1} 排行榜',
                                palette: palette,
                                compact: true,
                              ),
                              const Spacer(),
                              Semantics(
                                label: '第 ${index + 1} 本，共 ${books.length} 本',
                                excludeSemantics: true,
                                child: Text(
                                  '${_pad(index + 1)} / ${_pad(books.length)}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: palette.secondaryInk,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'Home Serif',
                              fontSize: 22,
                              height: 1.25,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.4,
                              color: palette.ink,
                            ),
                          ),
                          if (meta.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.4,
                                color: palette.secondaryInk,
                              ),
                            ),
                          ],
                          if (intro.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              intro,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.5,
                                color: palette.secondaryInk,
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () => _open(index),
                            style: FilledButton.styleFrom(
                              foregroundColor: palette.ctaOnFill,
                              backgroundColor: palette.ctaFill,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 10,
                              ),
                              minimumSize: const Size(0, 38),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: AppleBooksShape.superellipse(
                                AppleBooksShape.pillRadius,
                              ),
                            ),
                            child: const Text(
                              '查看详情',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCoverFlow(
    BuildContext context, {
    required List<MediaItem> books,
    required AppleBooksPalette palette,
    required double height,
    required bool flat,
  }) {
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final coverHeight = height - 24;
    final coverCacheWidth =
        ((coverHeight * kAppleBooksBookAspectRatio) * pixelRatio).ceil();

    return SizedBox(
      height: height,
      child: PageView.builder(
        controller: _pageController,
        itemCount: books.length,
        physics: flat
            ? const PageScrollPhysics(parent: ClampingScrollPhysics())
            : const BouncingScrollPhysics(parent: PageScrollPhysics()),
        onPageChanged: (page) {
          if (_focus.value != page) _focus.value = page;
        },
        itemBuilder: (context, index) {
          final book = books[index];
          final card = _CoverFlowCard(
            key: ValueKey('rank-cover-${book.kind}-${book.id}'),
            book: book,
            index: index,
            cacheWidth: coverCacheWidth,
            palette: palette,
            onTap: () {
              if (_focus.value == index) {
                _open(index);
              } else {
                unawaited(_animateTo(index));
              }
            },
          );

          return CoverFlowTransformLayer(
            controller: _pageController,
            pageIndex: index,
            initialPage: _focus.value.toDouble(),
            scaleDrop: flat ? 0.12 : 0.18,
            rotationRadians: flat ? 0.0 : -0.38,
            perspective: flat ? 0.0 : 0.0016,
            fadeDrop: flat ? 0.0 : 0.28,
            minOpacity: flat ? 1.0 : 0.62,
            maxFadeDistance: 1.0,
            opacityThreshold: 0.999,
            child: RepaintBoundary(child: card),
          );
        },
      ),
    );
  }

  void _step(int delta) {
    if (widget.books.isEmpty) return;
    final current = _targetIndex ?? _focus.value;
    final next = (current + delta).clamp(0, widget.books.length - 1);
    if (next == current && !_pageController.hasClients) return;
    unawaited(_animateTo(next));
  }

  void _open(int index) {
    if (widget.books.isEmpty) return;
    final next = index.clamp(0, widget.books.length - 1);
    widget.onOpen(widget.books[next]);
  }

  Future<void> _animateTo(int index) async {
    if (widget.books.isEmpty) return;
    final next = index.clamp(0, widget.books.length - 1);
    _targetIndex = next;
    if (!_pageController.hasClients) {
      if (_focus.value != next) _focus.value = next;
      _targetIndex = null;
      return;
    }
    final stepped = widget.stepped || einkModeNotifier.value;
    if (stepped) {
      _pageController.jumpToPage(next);
      if (_focus.value != next) _focus.value = next;
      _targetIndex = null;
      return;
    }
    await _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 320),
      curve: const Cubic(0.2, 1.06, 0.35, 1),
    );
    if (mounted && _targetIndex == next) _targetIndex = null;
  }

  static String _pad(int value) => value.toString().padLeft(2, '0');
}

class _CoverFlowCard extends StatelessWidget {
  const _CoverFlowCard({
    super.key,
    required this.book,
    required this.index,
    required this.cacheWidth,
    required this.palette,
    required this.onTap,
  });

  final MediaItem book;
  final int index;
  final int cacheWidth;
  final AppleBooksPalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: HomePressable(
          pressedScale: AppleBooksMotion.coverPressedScale,
          onTap: onTap,
          semanticLabel: '打开 ${book.title}',
          borderRadius: BorderRadius.circular(AppleBooksShape.largeCoverRadius),
          child: AspectRatio(
            aspectRatio: book.kind == 'audio'
                ? kAppleBooksAudiobookAspectRatio
                : kAppleBooksBookAspectRatio,
            child: AppleBooksCoverFrame(
              isAudiobook: book.kind == 'audio',
              radius: AppleBooksShape.largeCoverRadius,
              elevated: !palette.eink,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  StoryCover(item: book, cacheWidth: cacheWidth),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: _RankPill(
                      index: index,
                      label: '#${index + 1}',
                      palette: palette,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RankPill extends StatelessWidget {
  const _RankPill({
    required this.index,
    required this.label,
    required this.palette,
    this.compact = false,
  });

  final int index;
  final String label;
  final AppleBooksPalette palette;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final top3 = index < 3;
    final fill = palette.eink
        ? Colors.white
        : (top3 ? palette.accentGraphic : palette.ctaFill);
    final textColor = palette.eink
        ? Colors.black
        : (top3
              ? (palette.dark ? const Color(0xFF1C1C1E) : Colors.white)
              : palette.ctaOnFill);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill,
        shape: AppleBooksShape.superellipse(
          8,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 8,
          vertical: compact ? 3 : 3.5,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: compact
              ? TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  color: textColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                )
              : AppleBooksTypography.chartNumberFor(context).copyWith(
                  height: 1.15,
                  color: textColor,
                ),
        ),
      ),
    );
  }
}

class _NarrowPager extends StatelessWidget {
  const _NarrowPager({
    required this.index,
    required this.count,
    required this.onPrevious,
    required this.onNext,
    required this.palette,
  });

  final int index;
  final int count;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _pagerButton(
            key: const Key('home_rank_previous'),
            icon: LucideIcons.chevron_left,
            label: '上一本',
            onTap: index > 0 ? onPrevious : null,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: _CompactDots(index: index, count: count, palette: palette),
          ),
          _pagerButton(
            key: const Key('home_rank_next'),
            icon: LucideIcons.chevron_right,
            label: '下一本',
            onTap: index < count - 1 ? onNext : null,
          ),
        ],
      ),
    );
  }

  Widget _pagerButton({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    return IconButton(
      key: key,
      onPressed: onTap,
      tooltip: label,
      style: IconButton.styleFrom(
        foregroundColor: palette.ink,
        disabledForegroundColor: palette.tertiaryInk.withValues(alpha: 0.45),
        backgroundColor: palette.eink
            ? Colors.white
            : (enabled ? palette.secondarySurface : Colors.transparent),
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink && enabled
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
        fixedSize: const Size.square(32),
        minimumSize: const Size.square(32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, size: 15),
    );
  }
}

class _CompactDots extends StatelessWidget {
  const _CompactDots({
    required this.index,
    required this.count,
    required this.palette,
  });

  final int index;
  final int count;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    const maxDots = 5;
    final visible = count.clamp(1, maxDots);
    final start = count <= maxDots
        ? 0
        : (index - maxDots ~/ 2).clamp(0, count - maxDots);
    return Semantics(
      label: '第 ${index + 1} 本，共 $count 本',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < visible; i++) ...[
            if (i > 0) const SizedBox(width: 5),
            _dot(active: start + i == index),
          ],
          if (count > maxDots) ...[
            const SizedBox(width: 8),
            Text(
              '${index + 1}/$count',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: palette.secondaryInk,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dot({required bool active}) {
    return Container(
      width: active ? 14 : 5,
      height: 5,
      decoration: ShapeDecoration(
        color: active
            ? (palette.eink ? Colors.black : palette.ink)
            : (palette.eink
                  ? Colors.black.withValues(alpha: 0.25)
                  : palette.tertiaryInk.withValues(alpha: 0.4)),
        shape: AppleBooksShape.superellipse(AppleBooksShape.pillRadius),
      ),
    );
  }
}

class _FloatingCircleButton extends StatelessWidget {
  const _FloatingCircleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.palette,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return IconButton(
      onPressed: onTap,
      tooltip: label,
      style: IconButton.styleFrom(
        foregroundColor: palette.ink,
        disabledForegroundColor: palette.tertiaryInk.withValues(alpha: 0.35),
        backgroundColor: palette.eink
            ? Colors.white
            : palette.surface.withValues(alpha: enabled ? 0.92 : 0.45),
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide(color: palette.separator, width: 0.5),
        ),
        fixedSize: const Size.square(34),
        minimumSize: const Size.square(34),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(icon, size: 16),
    );
  }
}

String _readLabel(MediaItem book) {
  final raw = book.readCount.trim();
  if (raw.isEmpty) return '';
  final text = formatCounter(raw);
  return text.endsWith('在读') ? text : '$text人在读';
}

String _narrowMetaText(MediaItem book) {
  final readLabel = _readLabel(book);
  return [
    if (book.author.isNotEmpty) book.author,
    if (book.score != null) homeScoreText(book.score!),
    if (readLabel.isNotEmpty) readLabel,
  ].join(' · ');
}

String _wideMetaText(MediaItem book) {
  final status = switch (book.creationStatus) {
    0 => '完结',
    1 => '连载中',
    4 => '停更',
    _ => '',
  };
  final readLabel = _readLabel(book);
  return [
    if (book.author.isNotEmpty) book.author,
    if (status.isNotEmpty) status,
    if (book.score != null) homeScoreText(book.score!),
    if (readLabel.isNotEmpty) readLabel,
  ].join(' · ');
}
