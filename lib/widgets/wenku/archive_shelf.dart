import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/app_theme.dart' show einkModeNotifier;
import '../apple_books/apple_books_design.dart';
import '../responsive_layout.dart';
import '../shelf/shelf_cover_image.dart';
import 'book_source_badge.dart';
import 'src/app_text.dart';
import 'src/archive_shelf_entry.dart';
import 'src/performance_preferences.dart';
import 'wenku_glass.dart' show AppHaptics, HapticCue, JellyTapSurface;
import 'wenku_theme.dart' show WenkuMotion;

part 'archive_shelf_controls.dart';

/// Apple Books / Lumi_Books 3D Cover Flow carousel for featured shelf books.
class ArchiveFileCarousel extends StatefulWidget {
  const ArchiveFileCarousel({
    super.key,
    required this.entries,
    required this.onOpen,
    required this.directReading,
    this.onLongPress,
    this.reduceMotion = false,
    this.animateEntrance = false,
    this.repeatFill = true,
    this.showChrome = true,
    this.initialIndex = 0,
    this.interactive = true,
    this.selecting = false,
    this.selected = const <String>{},
  });

  final List<ArchiveShelfEntry> entries;
  final ValueChanged<ArchiveShelfEntry> onOpen;
  final ValueChanged<ArchiveShelfEntry>? onLongPress;

  /// Whether shelf taps open directly into the reader.
  final bool directReading;
  final bool reduceMotion;
  final bool animateEntrance;
  final bool repeatFill;

  /// Keeps the cover flow while omitting browsing labels and actions.
  final bool showChrome;

  /// Applied when first mounted, clamped to the entry count.
  final int initialIndex;

  /// False in edit mode: dragging is disabled and taps forward directly to
  /// [onOpen] to toggle selection.
  final bool interactive;
  final bool selecting;

  /// Selected identities (`ArchiveShelfEntry.identity`).
  final Set<String> selected;

  @override
  ArchiveFileCarouselState createState() => ArchiveFileCarouselState();
}

class ArchiveFileCarouselState extends State<ArchiveFileCarousel> {
  static const int _loopCycles = 1000;

  late PageController _controller;
  late final ValueNotifier<int> _active;
  final List<PageController> _disposableControllers = [];

  int _rawPage = 0;
  double _viewportFraction = 0.44;
  double? _pendingFraction;
  bool _userDragging = false;
  bool _programmaticScroll = false;

  int get _count => widget.entries.length;
  bool get _looping => widget.repeatFill && _count >= 2;

  int _logicalIndex(int page) {
    if (_count <= 0) return 0;
    final mod = page % _count;
    return mod < 0 ? mod + _count : mod;
  }

  int _initialPageFor(int logicalIndex) {
    if (_count <= 0) return 0;
    final clamped = logicalIndex.clamp(0, _count - 1);
    return _looping ? _count * _loopCycles + clamped : clamped;
  }

  int _alignedPageFor(int targetLogical, int currentRawPage) {
    if (!_looping) return targetLogical.clamp(0, math.max(0, _count - 1));
    final cycles = ((currentRawPage - targetLogical) / _count).round();
    final candidate = targetLogical + cycles * _count;
    if (candidate < _count) {
      return _count * _loopCycles + targetLogical;
    }
    return candidate;
  }

  double _currentFractionalPage() {
    if (_controller.hasClients && _controller.position.hasContentDimensions) {
      return _controller.page ?? _rawPage.toDouble();
    }
    return _rawPage.toDouble();
  }

  @override
  void initState() {
    super.initState();
    final initial = _count == 0
        ? 0
        : widget.initialIndex.clamp(0, _count - 1).toInt();
    _rawPage = _initialPageFor(initial);
    _active = ValueNotifier<int>(initial);
    _controller = PageController(
      initialPage: _rawPage,
      viewportFraction: _viewportFraction,
      keepPage: false,
    );
  }

  @override
  void didUpdateWidget(ArchiveFileCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldCount = oldWidget.entries.length;
    final newCount = _count;
    final repeatChanged = oldWidget.repeatFill != widget.repeatFill;
    final oldLogical = oldCount == 0
        ? 0
        : (_active.value.clamp(0, oldCount - 1));
    final oldIdentity = oldCount == 0
        ? null
        : oldWidget.entries[oldLogical].identity;
    final matching = oldIdentity == null
        ? -1
        : widget.entries.indexWhere((e) => e.identity == oldIdentity);
    final nextLogical = matching < 0 ? 0 : matching;
    final countChanged = oldCount != newCount;
    final indexMoved =
        oldIdentity != null && matching >= 0 && nextLogical != oldLogical;

    if (repeatChanged || countChanged || indexMoved) {
      final nextRaw = _initialPageFor(nextLogical);
      _swapController(nextRaw, _viewportFraction);
      _active.value = nextLogical;
    }
  }

  void _swapController(int nextRawPage, double nextFraction) {
    final old = _controller;
    _rawPage = nextRawPage;
    _viewportFraction = nextFraction;
    _controller = PageController(
      initialPage: nextRawPage,
      viewportFraction: nextFraction,
      keepPage: false,
    );
    _disposableControllers.add(old);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final controller in _disposableControllers) {
        controller.dispose();
      }
      _disposableControllers.clear();
    });
  }

  void _scheduleViewportFractionUpdate(double targetFraction) {
    if ((_viewportFraction - targetFraction).abs() < 0.005 ||
        _pendingFraction == targetFraction) {
      return;
    }
    _pendingFraction = targetFraction;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final desired = _pendingFraction;
      _pendingFraction = null;
      if (desired == null || (_viewportFraction - desired).abs() < 0.005) {
        return;
      }
      setState(() {
        _swapController(_initialPageFor(_active.value), desired);
      });
    });
  }

  Future<void> _goToPage(int rawPage, {required bool flat}) async {
    if (_count < 2 || !_controller.hasClients) return;
    final target = _looping ? rawPage : rawPage.clamp(0, _count - 1);
    if (flat) {
      _controller.jumpToPage(target);
      return;
    }
    _programmaticScroll = true;
    try {
      await _controller.animateToPage(
        target,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
      );
    } finally {
      _programmaticScroll = false;
    }
  }

  void _goToLogical(int logicalIndex, {required bool flat}) {
    if (_count < 2) return;
    final target = _alignedPageFor(logicalIndex, _rawPage);
    unawaited(_goToPage(target, flat: flat));
  }

  void _jumpToLogicalDuringScrub(int logicalIndex) {
    if (_count < 2 || !_controller.hasClients) return;
    final target = _alignedPageFor(logicalIndex, _rawPage);
    if (target == _rawPage) return;
    _controller.jumpToPage(target);
  }

  void _step(int delta, {required bool flat}) {
    if (_count < 2) return;
    final nextRaw = _rawPage + delta;
    if (!_looping && (nextRaw < 0 || nextRaw >= _count)) return;
    AppHaptics.play(context, HapticCue.shelfStep);
    unawaited(_goToPage(nextRaw, flat: flat));
  }

  void _handleCoverTap(int pageIndex, ArchiveShelfEntry entry, bool flat) {
    if (widget.selecting || !widget.interactive) {
      AppHaptics.play(context, HapticCue.selection);
      widget.onOpen(entry);
      return;
    }
    final dist = (_currentFractionalPage() - pageIndex).abs();
    if (dist < 0.18 || _count == 1) {
      AppHaptics.play(context, HapticCue.action);
      widget.onOpen(entry);
    } else {
      AppHaptics.play(context, HapticCue.shelfStep);
      unawaited(_goToPage(pageIndex, flat: flat));
    }
  }

  void _handleActiveTap() {
    if (widget.entries.isEmpty) return;
    final index = _active.value.clamp(0, _count - 1);
    AppHaptics.play(context, HapticCue.action);
    widget.onOpen(widget.entries[index]);
  }

  void _handleLongPress(ArchiveShelfEntry entry) {
    if (widget.onLongPress == null) return;
    AppHaptics.play(context, HapticCue.longPress);
    widget.onLongPress!(entry);
  }

  @override
  void dispose() {
    _controller.dispose();
    for (final controller in _disposableControllers) {
      controller.dispose();
    }
    _disposableControllers.clear();
    _active.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) return const SizedBox.shrink();

    final eink = einkModeNotifier.value;
    final reduced =
        widget.reduceMotion || MediaQuery.disableAnimationsOf(context);
    final enable3d = !eink && !reduced && PerformanceScope.of(context).shelf3d;
    final flat = !enable3d;
    final palette = AppleBooksPalette.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            widget.showChrome &&
            constraints.maxWidth >= 820 &&
            MediaQuery.sizeOf(context).height >= kShortViewportHeight;
        final targetFraction = wide
            ? 0.34
            : (constraints.maxWidth < 400 ? 0.46 : 0.42);
        _scheduleViewportFractionUpdate(targetFraction);

        final coverWidth = wide
            ? 140.0
            : (constraints.maxWidth < 400 ? 130.0 : 138.0);
        final coverHeight = coverWidth / kAppleBooksBookAspectRatio;
        final stageHeight = coverHeight + 28;

        Widget buildStage() => SizedBox(
          height: stageHeight,
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _userDragging = true;
              } else if (notification is ScrollEndNotification) {
                _userDragging = false;
              }
              return false;
            },
            child: PageView.builder(
              key: ObjectKey(_controller),
              controller: _controller,
              physics: !widget.interactive || _count <= 1
                  ? const NeverScrollableScrollPhysics()
                  : const PageScrollPhysics(),
              itemCount: _looping ? null : _count,
              onPageChanged: (page) {
                _rawPage = page;
                final logical = _logicalIndex(page);
                if (_active.value != logical) {
                  _active.value = logical;
                }
                if (_userDragging && !_programmaticScroll) {
                  AppHaptics.play(context, HapticCue.shelfStep);
                }
              },
              itemBuilder: (context, pageIndex) {
                final entry = widget.entries[_logicalIndex(pageIndex)];
                final coverCard = _CoverFlowCard(
                  entry: entry,
                  coverWidth: coverWidth,
                  coverHeight: coverHeight,
                  elevated: !eink && !reduced,
                  selecting: widget.selecting,
                  selected: widget.selected.contains(entry.identity),
                  onTap: () => _handleCoverTap(pageIndex, entry, flat),
                  onLongPress: widget.onLongPress == null
                      ? null
                      : () => _handleLongPress(entry),
                );

                if (!enable3d) {
                  return Center(
                    child: FittedBox(fit: BoxFit.contain, child: coverCard),
                  );
                }

                return Center(
                  child: FittedBox(
                    fit: BoxFit.contain,
                    child: CoverFlowTransformLayer(
                      controller: _controller,
                      pageIndex: pageIndex,
                      initialPage: _rawPage.toDouble(),
                      scaleDrop: 0.20,
                      clampMinScale: 0.80,
                      rotationRadians: 0.56,
                      perspective: 0.0018,
                      fadeDrop: 0.34,
                      minOpacity: 0.45,
                      maxFadeDistance: 1.2,
                      opacityThreshold: 0.995,
                      child: RepaintBoundary(child: coverCard),
                    ),
                  ),
                );
              },
            ),
          ),
        );

        Widget buildScrubber() {
          if (!widget.showChrome || _count <= 1 || widget.selecting) {
            return const SizedBox.shrink();
          }
          return ValueListenableBuilder<int>(
            valueListenable: _active,
            builder: (context, index, _) => Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Center(
                child: _CoverFlowScrubber(
                  current: index.clamp(0, _count - 1),
                  total: _count,
                  looping: _looping,
                  palette: palette,
                  onStep: (delta) => _step(delta, flat: flat),
                  onScrubTo: (targetIndex) =>
                      _jumpToLogicalDuringScrub(targetIndex),
                  onSelect: (targetIndex) =>
                      _goToLogical(targetIndex, flat: flat),
                ),
              ),
            ),
          );
        }

        if (wide) {
          return Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1040),
                child: Material(
                  key: const ValueKey('archive-shelf-arrival'),
                  color: palette.eink ? Colors.white : palette.secondarySurface,
                  shape: AppleBooksShape.superellipse(
                    20,
                    side: palette.eink
                        ? const BorderSide(color: Colors.black, width: 1)
                        : BorderSide(color: palette.separator, width: 0.5),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 28, 22),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          flex: 5,
                          child: Column(
                            key: const ValueKey('archive-file-carousel'),
                            mainAxisSize: MainAxisSize.min,
                            children: [buildStage(), buildScrubber()],
                          ),
                        ),
                        const SizedBox(width: 28),
                        Expanded(
                          flex: 6,
                          child: KeyedSubtree(
                            key: const ValueKey('archive-shelf-wide'),
                            child: _wideInformation(
                              context,
                              palette: palette,
                              reduced: flat,
                            ),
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

        return Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 12),
          child: Column(
            key: const ValueKey('archive-shelf-arrival'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KeyedSubtree(
                key: const ValueKey('archive-file-carousel'),
                child: buildStage(),
              ),
              buildScrubber(),
              if (widget.showChrome)
                ValueListenableBuilder<int>(
                  valueListenable: _active,
                  builder: (context, index, _) => _narrowCaption(
                    context,
                    entry: widget.entries[index.clamp(0, _count - 1)],
                    palette: palette,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _narrowCaption(
    BuildContext context, {
    required ArchiveShelfEntry entry,
    required AppleBooksPalette palette,
  }) {
    final progress = entry.fraction?.clamp(0.0, 1.0);
    final author = entry.item.author.trim();
    final progressLabel = entry.chapterLabel?.trim().isNotEmpty == true
        ? entry.chapterLabel!.trim()
        : (entry.read && entry.progressText.isNotEmpty
              ? entry.progressText
              : entry.subtitleLine.trim());
    final metaParts = [
      if (author.isNotEmpty) author,
      if (progressLabel.isNotEmpty && progressLabel != author) progressLabel,
    ];
    final metaLine = metaParts.join(' · ');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: JellyTapSurface(
        key: const ValueKey('archive-shelf-open'),
        haptic: null,
        onTap: _handleActiveTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppText(
                entry.item.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: AppleBooksTypography.navBarTitleFor(context).copyWith(
                  fontSize: 19,
                  height: 1.25,
                  letterSpacing: -0.35,
                  color: palette.ink,
                ),
              ),
              if (metaLine.isNotEmpty) ...[
                const SizedBox(height: 4),
                AppText(
                  metaLine,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.35,
                    color: palette.secondaryInk,
                  ),
                ),
              ],
              if (entry.read && progress != null) ...[
                const SizedBox(height: 8),
                Center(
                  child: SizedBox(
                    width: 148,
                    child: AppleBooksClip(
                      radius: 2,
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        color: palette.eink
                            ? Colors.black
                            : palette.accentGraphic,
                        backgroundColor: palette.eink
                            ? Colors.black12
                            : palette.separator,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _wideInformation(
    BuildContext context, {
    required AppleBooksPalette palette,
    required bool reduced,
  }) => ValueListenableBuilder<int>(
    valueListenable: _active,
    builder: (context, index, _) {
      final safeIndex = index.clamp(0, _count - 1);
      final entry = widget.entries[safeIndex];
      final item = entry.item;
      final read = entry.read;
      final direct = widget.directReading;
      final progress = entry.fraction?.clamp(0.0, 1.0);
      final muted = palette.secondaryInk;
      final summary = item.intro.trim();
      final authorAndSource = [
        if (entry.subtitleLine.trim().isNotEmpty) entry.subtitleLine.trim(),
        ?entry.sourceLabel,
      ].join(' · ');

      return AnimatedSwitcher(
        key: const ValueKey('archive-shelf-information-switch'),
        duration: reduced ? Duration.zero : WenkuMotion.enter,
        reverseDuration: reduced ? Duration.zero : WenkuMotion.exit,
        switchInCurve: WenkuMotion.ease,
        switchOutCurve: WenkuMotion.retract,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (previous.isNotEmpty)
              IgnorePointer(child: ExcludeSemantics(child: previous.last)),
            ?current,
          ],
        ),
        transitionBuilder: (child, animation) => reduced
            ? child
            : FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: animation.drive(
                    Tween(begin: const Offset(0, .03), end: Offset.zero),
                  ),
                  child: child,
                ),
              ),
        child: Column(
          key: ValueKey(entry.identity),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            AppText(
              '第 ${safeIndex + 1} 本 / 共 $_count 本',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 10),
            AppText(
              item.title,
              key: const ValueKey('archive-shelf-wide-title'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppleBooksTypography.sectionHeaderFor(context).copyWith(
                fontSize: 24,
                height: 1.22,
                letterSpacing: -0.5,
                color: palette.ink,
              ),
            ),
            if (authorAndSource.isNotEmpty) ...[
              const SizedBox(height: 6),
              AppText(
                authorAndSource,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, height: 1.4, color: muted),
              ),
            ],
            if (summary.isNotEmpty) ...[
              const SizedBox(height: 10),
              AppText(
                summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, height: 1.55, color: muted),
              ),
            ],
            const SizedBox(height: 14),
            if (entry.progressText.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: _AccentProgressPill(
                  label: entry.progressText,
                  palette: palette,
                ),
              ),
            if (read && progress != null) ...[
              const SizedBox(height: 8),
              AppleBooksClip(
                radius: 2,
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  color: palette.eink ? Colors.black : palette.accentGraphic,
                  backgroundColor: palette.eink
                      ? Colors.black12
                      : palette.separator,
                ),
              ),
            ],
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                key: const ValueKey('archive-shelf-wide-open'),
                onPressed: _handleActiveTap,
                style: FilledButton.styleFrom(
                  backgroundColor: palette.ctaFill,
                  foregroundColor: palette.ctaOnFill,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                  shape: AppleBooksShape.superellipse(
                    AppleBooksShape.pillRadius,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: Icon(
                  direct
                      ? CupertinoIcons.play_fill
                      : CupertinoIcons.arrow_up_right,
                  size: 15,
                ),
                label: AppText(direct ? '继续阅读' : '查看详情'),
              ),
            ),
          ],
        ),
      );
    },
  );
}
