import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart' show ClampedSimulation;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reader_preferences.dart';
import '../../services/reader_underline_store.dart';
import '../apple_books/apple_books_design.dart';
import 'reader_chapter_layout.dart';
import 'reader_page_curl.dart';
import 'reader_illustration.dart';
import 'reader_text_selection.dart';

part 'paged/reader_paged_render.dart';

/// One chapter boundary, animated instead of swapped.
///
/// Between chapters the reader rebuilds the whole pagination, so there is no
/// PageView transition to ride on: the surface used to jump straight from the
/// last page of one chapter to the first page of the next. The host captures
/// the page that was on screen here, and the view slides it away while the
/// incoming page (whatever the rebuilt pagination now shows) slides in.
class ReaderChapterTurn {
  /// `1` turns forward, `-1` turns backward.
  final int direction;

  /// The page on screen when the turn started.
  final ReaderTextPage page;
  final ReaderLayoutSpec spec;

  const ReaderChapterTurn({
    required this.direction,
    required this.page,
    required this.spec,
  });
}

class ReaderPagedView extends StatefulWidget {
  final ReaderChapterLayout layout;
  final int pageIndex;
  final bool hasPreviousChapter;
  final bool hasNextChapter;
  final ValueChanged<int> onPageChanged;
  final Future<void> Function(int) onBoundary;
  final VoidCallback onDragStart;
  final ReaderImageProviderFactory? imageProviderFactory;

  /// Long-press target for a text paragraph (复制 / 从本段听 / 划线). The offset is
  /// the touch point in global coordinates, for anchoring the action bar.
  final void Function(ReaderContentBlock block, Offset globalPosition)?
  onParagraphLongPress;

  /// 官方的不抬手拖动: moves and release while the finger stays down after a
  /// long press. Global coordinates.
  final void Function(Offset globalPosition)? onParagraphLongPressMoveUpdate;
  final void Function(Offset globalPosition)? onParagraphLongPressEnd;

  /// Selection plumbing: the shared scope (palette + hit-test registry), the
  /// live selection, and the chapter's saved range underlines. Handles are
  /// floated by the reader page above the whole content, so the paged view
  /// only needs to paint marks and register geometry.
  final ReaderSelectionScope? selectionScope;
  final ReaderTextSelection? selection;
  final List<ReaderRangeUnderline> rangeUnderlines;

  /// The sentence being narrated, in chapter display-text coordinates.
  final (int, int)? narrationRange;

  /// Page-turn animation; see [ReaderPageTurnStyle].
  final ReaderPageTurnStyle turnStyle;

  /// 滑动直翻：开启后 PageView 不跟随手指（无翻页过渡预览/动画），改为检测
  /// 水平滑动越过阈值时直接翻页（见 [_wrapSwipe]）。仅分页模式有意义。
  final bool instantSwipe;

  final Color backgroundColor;

  /// Optional stop after the final chapter only. Between chapters, turning
  /// past the last/first text page requests the next/previous chapter directly.
  // Note: .agents/notes/implemented/bug-fix/2026-10-15-reader-chapter-turn.md
  final Widget? endPage;
  final VoidCallback? onBookEnd;

  /// Non-null while a chapter boundary is being animated; see
  /// [ReaderChapterTurn]. The host sets it when it starts loading the
  /// neighbouring chapter and clears it from [onChapterTurnCompleted].
  final ReaderChapterTurn? chapterTurn;
  final VoidCallback? onChapterTurnCompleted;

  const ReaderPagedView({
    super.key,
    required this.layout,
    required this.pageIndex,
    required this.hasPreviousChapter,
    required this.hasNextChapter,
    required this.onPageChanged,
    required this.onBoundary,
    required this.onDragStart,
    required this.turnStyle,
    this.instantSwipe = false,
    required this.backgroundColor,
    this.endPage,
    this.onBookEnd,
    this.chapterTurn,
    this.onChapterTurnCompleted,
    this.imageProviderFactory,
    this.onParagraphLongPress,
    this.onParagraphLongPressMoveUpdate,
    this.onParagraphLongPressEnd,
    this.selectionScope,
    this.selection,
    this.rangeUnderlines = const [],
    this.narrationRange,
  });

  @override
  State<ReaderPagedView> createState() => ReaderPagedViewState();
}

/// One in-chapter curl turn: the pages the peel travels between. The
/// progress lives on [_curlAnimation] (animated turns) or is written to it
/// directly (drag turns), and the overlay reads it as-is.
class _CurlTurn {
  final int direction;
  final int fromIndex;
  final int toIndex;
  final Widget outgoing;
  final Widget incoming;

  const _CurlTurn({
    required this.direction,
    required this.fromIndex,
    required this.toIndex,
    required this.outgoing,
    required this.incoming,
  });
}

/// One tap/button turn waiting behind the running page-turn animation.
class _QueuedPageTurn {
  const _QueuedPageTurn(this.direction, {this.animate = true});

  final int direction;
  final bool animate;
}

class _ReaderPageScrollPhysics extends PageScrollPhysics {
  const _ReaderPageScrollPhysics({super.parent});

  @override
  _ReaderPageScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _ReaderPageScrollPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final width = position.viewportDimension;
    if (width <= 0) return null;
    final page = position.pixels / width;
    // A release at a page boundary has nowhere to settle. Running a spring
    // with identical clamp bounds can leave an invisible scroll activity.
    final aligned =
        (position.pixels - page.round() * width).abs() <=
        toleranceFor(position).distance;
    final simulation = super.createBallisticSimulation(
      position,
      aligned ? 0 : velocity,
    );
    if (simulation == null || aligned) return simulation;
    // A fast release can drive the spring past its target and reveal a third page.
    return ClampedSimulation(
      simulation,
      xMin: page.floorToDouble() * width,
      xMax: page.ceilToDouble() * width,
    );
  }
}

class ReaderPagedViewState extends State<ReaderPagedView>
    with TickerProviderStateMixin {
  late PageController _controller = _newController();
  bool _turning = false;
  bool _boundaryPending = false;
  bool _edgeNotified = false;
  double _overscroll = 0;
  int? _dragStartItem;
  double _swipeStartDx = 0;
  double _swipeLastDx = 0;
  Drag? _pageDrag;
  int _pageDragFrom = 0;
  int? _pageDragDirection;

  /// 起手瞬间的手指位置与页面位移。滑动翻页的位移量按「起手以来的手指
  /// 位移」计算，这样下一页总是从屏幕边沿滑进来，而不是在按下的一瞬间
  /// 就把接缝钉到触点位置（触点不在边沿时会凭空跳一大段）。
  double _pageDragAnchorDx = 0;
  double _pageDragStartPixels = 0;

  bool get _followsFinger =>
      !widget.instantSwipe &&
      (widget.turnStyle == ReaderPageTurnStyle.slide ||
          widget.turnStyle == ReaderPageTurnStyle.cover);

  /// Drives the chapter-boundary slide. Short and not interruptible: the host
  /// commits the chapter switch when it finishes.
  late final AnimationController _chapterTurnAnimation;

  /// Drives the 仿真卷页 turn. Point/keys/auto-turn animate it 0 -> 1,
  /// linear like Legado's Scroller; a drag writes the finger position into
  /// it directly and the overlay paints it as-is — no easing, so the fold
  /// follows the finger 1:1. Release completes unless the last drag move
  /// retreated (Legado's isCancel): no distance threshold, no fling.
  late final AnimationController _curlAnimation;
  _CurlTurn? _curlTurn;

  /// What the curl overlay paints. Linear for finger-driven turns (1:1), eased
  /// with [AppleBooksMotion.flipCurve] for tap/key/auto turns; the curve is
  /// swapped without rebuilding the overlay's children.
  late final CurvedAnimation _curlProgress;

  /// 快速淡入淡出: the outgoing page painted above the already-jumped pager,
  /// fading 1 -> 0.
  late final AnimationController _fadeAnimation;
  Widget? _fadeOutgoing;
  bool _curlDragging = false;
  double _curlDragStartDx = 0;
  double _curlDragLastDx = 0;
  bool _curlDragLocked = false;
  int? _curlDragEdge;

  /// Legado's isCancel, recomputed on every drag move: true when the last
  /// move retreated, false when it advanced.
  bool _curlDragCancelled = false;

  /// Rapid taps shorten the running animation instead of queueing a full one
  /// each. [_turnEpoch] names the task that currently owns [_turning]; a
  /// restarted animation bumps it so the superseded await leaves the state
  /// alone. [_turnCascadeBudgetMs] is the total budget spread over the turns
  /// still waiting in the queue.
  static const _maxQueuedTurns = 3;
  static const _turnCascadeBudgetMs = 150;
  static const _pageTurnDurationMs = 220;
  static const _curlTurnDurationMs = 300;
  int _turnEpoch = 0;
  int? _activePageTurnTarget;
  final _queuedTurns = <_QueuedPageTurn>[];
  int _queuedTurnGeneration = 0;
  bool _queuedDrainScheduled = false;
  bool _queuedSwipeActive = false;
  double _queuedSwipeStartDx = 0;
  double _queuedSwipeLastDx = 0;

  /// Directions of taps/keys still waiting behind the active turn.
  List<int> get pendingTurnDirections => [
    for (final turn in _queuedTurns) turn.direction,
  ];

  ReaderChapterTurn? _cachedTurn;
  ReaderChapterLayout? _cachedTurnLayout;
  int? _cachedTurnPageIndex;
  Color? _cachedTurnBackgroundColor;
  Widget? _cachedOutgoingPage;
  Widget? _cachedIncomingPage;

  void _clearChapterTurnCache() {
    _cachedTurn = null;
    _cachedTurnLayout = null;
    _cachedTurnPageIndex = null;
    _cachedTurnBackgroundColor = null;
    _cachedOutgoingPage = null;
    _cachedIncomingPage = null;
  }

  bool get _animatesChapterTurn =>
      widget.chapterTurn != null &&
      widget.turnStyle != ReaderPageTurnStyle.none;

  @override
  void initState() {
    super.initState();
    _chapterTurnAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addStatusListener(_onChapterTurnStatus);
    _curlAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    )..addStatusListener(_onCurlStatus);
    _curlProgress = CurvedAnimation(
      parent: _curlAnimation,
      curve: Curves.linear,
    );
    _fadeAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
    )..addStatusListener(_onFadeStatus);

    // The chapter load swaps the whole content subtree, so a boundary turn
    // usually arrives as a fresh mount and never reaches didUpdateWidget.
    if (_animatesChapterTurn) {
      _chapterTurnAnimation.forward(from: 0);
    } else if (widget.chapterTurn != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_animatesChapterTurn) {
          widget.onChapterTurnCompleted?.call();
        }
      });
    }
  }

  void _onChapterTurnStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      widget.onChapterTurnCompleted?.call();
    }
  }

  void _onFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _fadeOutgoing != null) {
      _fadeOutgoing = null;
      if (mounted) setState(() {});
    }
  }

  /// Drops a running fade immediately (new turn, restyle, dispose).
  void _finishFade() {
    _fadeAnimation.stop();
    _fadeAnimation.value = 0;
    _fadeOutgoing = null;
  }

  /// Ends an animated curl turn. The status listener runs before the
  /// `forward`/`animateTo` future completes, so by the time [turnPage]
  /// resumes the pager has already jumped and the overlay is gone.
  void _onCurlStatus(AnimationStatus status) {
    final turn = _curlTurn;
    if (turn == null || _curlDragging) return;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      // Decide by VALUE, not by status: the controller's terminal status
      // follows its sticky `_direction` (last forward/reverse), not the
      // value it settled at. Drags only write `.value`, so `_direction`
      // stays forward forever and a cancel `animateTo(0)` still reports
      // `completed` — jumping on status alone turned the page even when
      // the curl visibly settled back to 0.
      _finishCurlTurn(turn);
    }
  }

  void _finishCurlTurn(_CurlTurn turn) {
    if (!mounted || !identical(turn, _curlTurn) || _curlDragging) return;
    if (_curlAnimation.value > 0.5) {
      _controller.jumpToPage(turn.toIndex);
    }
    // Settled at 1: the jump already tells the host to rebuild;
    // settled at 0: a cancelled drag curl, nothing else rebuilds, so
    // the overlay is dropped here.
    _curlTurn = null;
    _turning = false;
    _activePageTurnTarget = null;
    setState(() {});
    _drainQueuedTurns();
  }

  /// The controller can be briefly attached to two PageViews during a
  /// chapter-cross rebuild (the old pager unmounts while the new one
  /// mounts). [ScrollController.position] and [PageController.page] assert
  /// a single client, so every read below goes through [positions].
  ScrollPosition? get _attachedPosition {
    for (final position in _controller.positions) {
      if (position.haveDimensions) return position;
    }
    return _controller.positions.firstOrNull;
  }

  double? get _attachedPage {
    final position = _attachedPosition;
    if (position == null || !position.haveDimensions) return null;
    return position.pixels / position.viewportDimension;
  }

  /// True while a tap/drag/curl/boundary turn is still committing. The host
  /// must not replace the layout under an in-flight PageView animation.
  bool get isTurning =>
      _turning ||
      _boundaryPending ||
      _pageDrag != null ||
      _queuedTurns.isNotEmpty ||
      _queuedDrainScheduled ||
      _queuedSwipeActive ||
      (_attachedPosition?.isScrollingNotifier.value ?? false) ||
      _chapterTurnAnimation.isAnimating ||
      _curlAnimation.isAnimating;

  bool get _hasEndPage => !widget.hasNextChapter && widget.endPage != null;
  int get _itemCount => widget.layout.pages.length + (_hasEndPage ? 1 : 0);

  bool get isAtEndPage =>
      _controller.hasClients &&
      (_attachedPage ?? _controller.initialPage.toDouble()) >=
          widget.layout.pages.length - .01;

  PageController _newController() =>
      PageController(initialPage: widget.pageIndex, keepPage: false);

  @override
  void didUpdateWidget(covariant ReaderPagedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.layout, widget.layout) ||
        oldWidget.hasPreviousChapter != widget.hasPreviousChapter ||
        oldWidget.hasNextChapter != widget.hasNextChapter ||
        (oldWidget.endPage == null) != (widget.endPage == null) ||
        oldWidget.turnStyle != widget.turnStyle ||
        oldWidget.instantSwipe != widget.instantSwipe) {
      _cancelPageDrag();
      final oldController = _controller;
      _controller = _newController();
      _turning = false;
      _activePageTurnTarget = null;
      _turnEpoch++;
      _boundaryPending = false;
      _dragStartItem = null;
      _queuedTurnGeneration++;
      _queuedTurns.clear();
      _queuedDrainScheduled = false;
      _queuedSwipeActive = false;
      // A chapter rebuild invalidates the curl overlay's pages.
      _curlTurn = null;
      _curlDragging = false;
      _curlAnimation.reset();
      _finishFade();
      _clearChapterTurnCache();
      oldController.dispose();
    }

    // Start the boundary slide as soon as the host hands over the outgoing
    // page; the host commits the chapter switch when it finishes.
    if (_animatesChapterTurn && oldWidget.chapterTurn == null) {
      _chapterTurnAnimation.forward(from: 0);
    } else if (widget.chapterTurn == null) {
      _chapterTurnAnimation.value = 0;
      _clearChapterTurnCache();
    } else if (oldWidget.chapterTurn == null) {
      // turnStyle is `none`: nothing is painted, so the host must not wait.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_animatesChapterTurn) {
          widget.onChapterTurnCompleted?.call();
        }
      });
    }
  }

  @override
  void dispose() {
    _cancelPageDrag();
    _queuedTurnGeneration++;
    _queuedTurns.clear();
    _queuedDrainScheduled = false;
    _queuedSwipeActive = false;
    _chapterTurnAnimation.dispose();
    _curlProgress.dispose();
    _curlAnimation.dispose();
    _fadeAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> turnPage(
    int direction, {
    bool animate = true,
    Duration? duration,
  }) async {
    if (direction == 0) return;
    if (_turning) {
      if (!_curlDragging) _queueTurn(direction, animate: animate);
      _accelerateActiveTurn();
      return;
    }
    if (_boundaryPending || _pageDrag != null || !_controller.hasClients) {
      return;
    }
    final current = _attachedPage ?? _controller.initialPage.toDouble();
    // A tap during an unfinished drag must not enqueue another page turn.
    if ((current - current.round()).abs() > .01) return;
    final target = current.round() + direction;
    if (target < 0 || target >= _itemCount) {
      _queuedTurns.clear();
      _queuedTurnGeneration++;
      _queuedDrainScheduled = false;
      await _requestBoundary(direction);
      return;
    }
    final controller = _controller;
    final style = animate ? widget.turnStyle : ReaderPageTurnStyle.none;
    final epoch = ++_turnEpoch;
    _turning = true;
    _activePageTurnTarget = target;
    try {
      if (style == ReaderPageTurnStyle.none) {
        controller.jumpToPage(target);
      } else if (style == ReaderPageTurnStyle.fastFade) {
        if (MediaQuery.disableAnimationsOf(context)) {
          controller.jumpToPage(target);
        } else {
          // The pager jumps at once; the old page fades out above it. Not
          // awaited, so the host never treats the fade as an in-flight turn.
          _finishFade();
          final outgoing = RepaintBoundary(
            child: ColoredBox(
              color: widget.backgroundColor,
              child: _pageWidget(current.round()),
            ),
          );
          setState(() => _fadeOutgoing = outgoing);
          controller.jumpToPage(target);
          unawaited(
            _fadeAnimation.forward(from: 0).orCancel.catchError((_) {}),
          );
        }
      } else if (style == ReaderPageTurnStyle.curl) {
        // Reset before assigning the new turn so dismissed cannot clear it.
        _curlAnimation.reset();
        _curlAnimation.duration =
            duration ?? const Duration(milliseconds: _curlTurnDurationMs);
        _curlProgress.curve = AppleBooksMotion.flipCurve;
        // 卷页：PageView 本身不滑动，覆盖层把去页卷到目标页上；动画跑完
        // 时状态回调完成跳页与清理。
        final fromIndex = current.round();
        final turn = _CurlTurn(
          direction: direction,
          fromIndex: fromIndex,
          toIndex: target,
          outgoing: _pageWidget(fromIndex),
          incoming: _pageWidget(target),
        );
        setState(() => _curlTurn = turn);
        await _curlAnimation.forward(from: 0).orCancel;
        _finishCurlTurn(turn);
      } else {
        await controller.animateToPage(
          target,
          duration:
              duration ?? const Duration(milliseconds: _pageTurnDurationMs),
          curve: AppleBooksMotion.pushCurve,
        );
      }
    } on TickerCanceled {
      // Changing the turn style or leaving the reader cancels the old curl.
      // Complete its caller instead of leaving an awaited TickerFuture pending.
    } finally {
      if (identical(controller, _controller) && epoch == _turnEpoch) {
        _turning = false;
        _activePageTurnTarget = null;
        _drainQueuedTurns();
      }
    }
  }

  /// A new tap arrived while an animation was already running. Shorten what
  /// is left of it so rapid taps catch up instead of waiting out one full
  /// animation each.
  void _accelerateActiveTurn() {
    if (!mounted) return;
    final curlTurn = _curlTurn;
    if (curlTurn != null && !_curlDragging) {
      final remaining = (1 - _curlAnimation.value).clamp(0.0, 1.0);
      if (remaining <= 0) return;
      // The status listener calls _finishCurlTurn when this lands, so bump
      // the epoch: the superseded await must not also clear `_turning`.
      _turnEpoch++;
      final ms = math.max(60, (remaining * _curlTurnDurationMs * 0.35).round());
      _curlAnimation.duration = Duration(milliseconds: ms);
      unawaited(_curlAnimation.animateTo(1));
      return;
    }
    final target = _activePageTurnTarget;
    final controller = _controller;
    final page = _attachedPage;
    if (target == null || page == null || _curlDragging) return;
    final remaining = (target - page).abs().clamp(0.0, 1.0);
    if (remaining <= 0.001) return;
    final ms = math.max(60, (remaining * _pageTurnDurationMs * 0.35).round());
    // Replacing the scroll activity completes the superseded await; the epoch
    // bump makes its finally leave `_turning` to this new owner.
    final epoch = ++_turnEpoch;
    unawaited(() async {
      try {
        await controller.animateToPage(
          target,
          duration: Duration(milliseconds: ms),
          curve: AppleBooksMotion.pushCurve,
        );
      } on TickerCanceled {
        return;
      }
      if (!mounted ||
          !identical(controller, _controller) ||
          epoch != _turnEpoch) {
        return;
      }
      _turning = false;
      _activePageTurnTarget = null;
      _drainQueuedTurns();
    }());
  }

  void _queueTurn(int direction, {bool animate = true}) {
    if (direction == 0) return;
    final normalized = direction.sign;
    if (_queuedTurns.length < _maxQueuedTurns) {
      _queuedTurns.add(_QueuedPageTurn(normalized, animate: animate));
    }
  }

  void _drainQueuedTurns() {
    if (!mounted ||
        _turning ||
        _boundaryPending ||
        _pageDrag != null ||
        _curlDragging ||
        _queuedDrainScheduled ||
        _queuedTurns.isEmpty) {
      return;
    }
    final turn = _queuedTurns.first;
    final generation = _queuedTurnGeneration;
    final controller = _controller;
    _queuedDrainScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _queuedDrainScheduled = false;
      if (generation != _queuedTurnGeneration) return;
      if (!identical(controller, _controller)) return;
      if (_turning ||
          _boundaryPending ||
          _pageDrag != null ||
          _curlDragging ||
          (_attachedPosition?.isScrollingNotifier.value ?? false)) {
        // The active gesture, scroll settle or turn will resume the queue.
        return;
      }
      if (_queuedTurns.isEmpty || !identical(_queuedTurns.first, turn)) {
        _drainQueuedTurns();
        return;
      }
      _queuedTurns.removeAt(0);
      // Still more taps waiting: spend the cascade budget over what is left
      // so the last one lands soon after the user stops pressing.
      final waiting = _queuedTurns.length;
      final budget = waiting == 0
          ? null
          : Duration(
              milliseconds: math.max(
                50,
                (_turnCascadeBudgetMs / (waiting + 1)).round(),
              ),
            );
      unawaited(
        turnPage(turn.direction, animate: turn.animate, duration: budget),
      );
    });
    // A held swipe can finish after the previous animation stopped producing
    // frames. A post-frame callback alone would then wait for unrelated UI work.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 听书跟随翻页: lands on the page holding the estimated narration
  /// position. Jumps without animation — the narration keeps moving, an
  /// animated chase would lag behind forever.
  void followProgress(double progress) {
    final pages = widget.layout.pages.length;
    if (pages == 0) return;
    followPage((progress * pages).floor());
  }

  /// 听书跟随翻页（精确）: lands on the page holding [offset].
  ///
  /// [followProgress] can only approximate this: the progress ratio is "read
  /// characters / chapter characters", and page count is not a linear function
  /// of it (titles, illustrations and paragraph spacing make pages hold
  /// different amounts of text), so a proportional jump parks the reader a page
  /// or two away from the sentence being read.
  void followPage(int page) {
    if (_turning || _boundaryPending || !_controller.hasClients) return;
    final pages = widget.layout.pages.length;
    if (pages == 0) return;
    final target = page.clamp(0, pages - 1);
    final current = _attachedPage ?? _controller.initialPage.toDouble();
    if ((current - target).abs() < 1) return;
    _controller.jumpToPage(target);
  }

  /// 把页面寻址到正文字符 [offset] 所在的那一页，供听书跟随使用。
  ///
  /// 这是「寻址」而不是「逐页推进」：offset 就是正在读的那个字，它属于哪一页
  /// 就停在哪一页，前后都允许。此前的「每 tick 最多进一页 / 只跟随前进」都是
  /// 在补偿位置算错；位置准了就该拿掉 —— 拿掉之后，双击跳读跳到很远的一句，
  /// 页面也能一步跟过去。
  ///
  /// [followProgress] 拿时间比例乘页数，隐含「每页字数一样多」，长段落章节里
  /// 会提前翻；这里用排版阶段算出来的真实区间，没有那个假设。
  void followOffset(int offset) {
    if (_turning || _boundaryPending || !_controller.hasClients) return;
    final pages = widget.layout.pages;
    if (pages.isEmpty) return;
    final target = widget.layout.pageForOffset(offset);
    if (target < 0 || target >= pages.length) return;
    final current = (_attachedPage ?? _controller.initialPage.toDouble())
        .round()
        .clamp(0, pages.length - 1);
    if (target == current) return;
    // 每 200ms 一次 tick，同一个目标不重复下发，否则 jumpToPage 会连着打断
    // 翻页过程，内容是旧的、页码已经在跳。
    final now = DateTime.now();
    if (_lastFollowTarget == target &&
        _lastFollowAt != null &&
        now.difference(_lastFollowAt!) < const Duration(milliseconds: 600)) {
      return;
    }
    _lastFollowTarget = target;
    _lastFollowAt = now;
    final page = _attachedPage ?? _controller.initialPage.toDouble();
    if ((page - target).abs() < 1) return;
    _controller.jumpToPage(target);
  }

  int? _lastFollowTarget;
  DateTime? _lastFollowAt;

  Future<void> _requestBoundary(int direction) async {
    if (_boundaryPending) return;
    // The final chapter's comments page is a stable stop, with no next chapter
    // to request and no text page to bounce back to.
    if (direction > 0 && _hasEndPage) {
      return;
    }
    setState(() => _boundaryPending = true);
    final layout = widget.layout;
    try {
      await widget.onBoundary(direction);
    } finally {
      if (mounted && identical(layout, widget.layout)) {
        if (_controller.hasClients) {
          _controller.jumpToPage(widget.pageIndex);
        }
        setState(() => _boundaryPending = false);
        _drainQueuedTurns();
      }
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollEndNotification) {
      _drainQueuedTurns();
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _overscroll = 0;
      _edgeNotified = false;
      _dragStartItem = _controller.hasClients ? _attachedPage?.round() : null;
      widget.onDragStart();
    }
    if (notification is OverscrollNotification &&
        notification.dragDetails != null &&
        !_edgeNotified) {
      // A gesture starting on another text page may reach the edge, but must
      // not also skip that page and cross a chapter within the same swipe.
      final direction = notification.overscroll < 0 ? -1 : 1;
      if (_dragStartItem != (direction < 0 ? 0 : _itemCount - 1)) return false;
      _overscroll += notification.overscroll;
      if (_overscroll.abs() > 32) {
        _edgeNotified = true;
        unawaited(_requestBoundary(_overscroll < 0 ? -1 : 1));
      }
    }
    return false;
  }

  void _cancelPageDrag() {
    _pageDrag?.cancel();
    _pageDrag = null;
  }

  void _beginQueuedSwipe(Offset position) {
    _queuedSwipeActive = true;
    _queuedSwipeStartDx = position.dx;
    _queuedSwipeLastDx = position.dx;
  }

  void _updateQueuedSwipe(Offset position) {
    if (!_queuedSwipeActive) return;
    _queuedSwipeLastDx = position.dx;
  }

  void _finishQueuedSwipe() {
    if (!_queuedSwipeActive) return;
    _queuedSwipeActive = false;
    final delta = _queuedSwipeLastDx - _queuedSwipeStartDx;
    final threshold = MediaQuery.sizeOf(context).width * 0.2;
    if (delta.abs() >= threshold) {
      _queueTurn(delta < 0 ? 1 : -1);
      _accelerateActiveTurn();
    }
  }

  void _cancelQueuedSwipe() {
    _queuedSwipeActive = false;
  }

  Widget _wrapPageDrag(Widget child) {
    if (!_followsFinger) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) {
        if (_turning) {
          if (!_curlDragging) _beginQueuedSwipe(details.globalPosition);
          return;
        }
        if (_boundaryPending) return;
        final position = _attachedPosition;
        if (position == null ||
            !position.haveDimensions ||
            position.viewportDimension <= 0) {
          return;
        }
        _pageDragDirection = null;
        _pageDragAnchorDx = details.globalPosition.dx;
        _pageDragStartPixels = position.pixels;
        _pageDrag = position.drag(details, () => _pageDrag = null);
      },
      onHorizontalDragUpdate: (details) {
        if (_queuedSwipeActive) {
          _updateQueuedSwipe(details.globalPosition);
          return;
        }
        final drag = _pageDrag;
        final position = _attachedPosition;
        if (drag == null || position == null) return;
        final delta = details.primaryDelta ?? 0;
        if (delta == 0) return;
        if (_pageDragDirection == null) {
          final direction = delta < 0 ? 1 : -1;
          final start = _pageDragStartPixels / position.viewportDimension;
          // An interrupted settle already lies between two pages. Reuse
          // that pair even if the next swipe reverses before the midpoint.
          final nearest = start.round();
          _pageDragFrom = (start - nearest).abs() < .000001
              ? nearest
              : direction > 0
              ? start.floor()
              : start.ceil();
          _pageDragDirection = direction;
        }
        final direction = _pageDragDirection!;
        final target = _pageDragFrom + direction;
        if (target < 0 || target >= _itemCount) {
          drag.update(details);
          return;
        }
        // 位移量取「起手点以来的手指位移」，页面从屏幕边沿滑进来：下一页的
        // 左缘从右缘进入、上一页的右缘从左缘进入，跨屏时可 1:1 跟手。不要
        // 把接缝钉在手指下方——那样按下的瞬间接缝就跳到触点位置，看起来像
        // 下一页凭空从屏幕中间冒出来。位移只允许移动到相邻页，一次手势翻
        // 不了一页以上。
        final width = position.viewportDimension;
        final advance =
            ((_pageDragAnchorDx - details.globalPosition.dx) * direction).clamp(
              0.0,
              width,
            );
        final limit = target * width;
        var pixels = direction > 0
            ? _pageDragStartPixels + advance
            : _pageDragStartPixels - advance;
        pixels = direction > 0
            ? (pixels > limit ? limit : pixels)
            : (pixels < limit ? limit : pixels);
        final offset = position.pixels - pixels;
        drag.update(
          DragUpdateDetails(
            sourceTimeStamp: details.sourceTimeStamp,
            delta: Offset(offset, 0),
            primaryDelta: offset,
            globalPosition: details.globalPosition,
            localPosition: details.localPosition,
          ),
        );
      },
      onHorizontalDragEnd: (details) {
        if (_queuedSwipeActive) {
          _finishQueuedSwipe();
          return;
        }
        final page = _attachedPage;
        final direction = _pageDragDirection;
        final velocity = details.primaryVelocity ?? 0;
        if (page != null && direction != null) {
          final first = _pageDragFrom + (direction < 0 ? -1 : 0);
          final last = _pageDragFrom + (direction > 0 ? 1 : 0);
          // Reaching the edge already completes the turn; inertia must not
          // advance beyond the two pages held by this gesture.
          if ((velocity < 0 && page >= last) ||
              (velocity > 0 && page <= first)) {
            details = DragEndDetails(primaryVelocity: 0);
          }
        }
        _pageDrag?.end(details);
        _pageDrag = null;
        _drainQueuedTurns();
      },
      onHorizontalDragCancel: () {
        _cancelQueuedSwipe();
        _cancelPageDrag();
      },
      child: child,
    );
  }

  /// 滑动直翻：把页面内容包一层水平拖拽识别。越过阈值（屏宽 20%）时直接
  /// 翻页，不显示 PageView 的滑动预览/动画。它位于页面内容（PageView 子节点）
  /// 之上，比 PageView 自身的拖拽识别器更深，从而在手势竞技场中获胜。
  Widget _wrapSwipe(Widget child) {
    if (!widget.instantSwipe &&
        widget.turnStyle != ReaderPageTurnStyle.fastFade) {
      return child;
    }
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (details) {
        widget.onDragStart();
        _swipeStartDx = details.globalPosition.dx;
        _swipeLastDx = details.globalPosition.dx;
      },
      onHorizontalDragUpdate: (details) {
        _swipeLastDx = details.globalPosition.dx;
      },
      onHorizontalDragEnd: (_) {
        final delta = _swipeLastDx - _swipeStartDx;
        final threshold = MediaQuery.sizeOf(context).width * 0.2;
        if (delta.abs() > threshold) {
          unawaited(turnPage(delta < 0 ? 1 : -1));
        }
      },
      child: child,
    );
  }

  /// 拖拽卷页：把页面内容包一层水平拖拽识别，与 [_wrapSwipe] 同理位于
  /// PageView 子节点之上。方向锁定后把手指位置写进 [_curlAnimation]，
  /// 覆盖层 1:1 跟手卷；松手时按最后一次移动方向决定：往回退了就卷
  /// 回，否则翻完（Legado 的 isCancel，无距离阈值、无甩动速度判定）。
  Widget _wrapCurl(Widget child) {
    if (widget.turnStyle != ReaderPageTurnStyle.curl) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (details) {
        if (_turning || _boundaryPending) return;
        _curlDragStartDx = details.globalPosition.dx;
        _curlDragLastDx = details.globalPosition.dx;
        _curlDragLocked = false;
        _curlDragEdge = null;
        _curlDragCancelled = false;
      },
      onHorizontalDragUpdate: (details) {
        if (_boundaryPending) return;
        // 动画中的点按卷页不接受拖拽转向。
        if (_curlTurn != null && !_curlDragging) return;
        final dx = details.globalPosition.dx;
        final prevDx = _curlDragLastDx;
        _curlDragLastDx = dx;
        final delta = dx - _curlDragStartDx;
        if (!_curlDragLocked) {
          if (delta.abs() < 6) return;
          final direction = delta < 0 ? 1 : -1;
          final current = (_attachedPage ?? widget.pageIndex.toDouble())
              .round();
          final target = current + direction;
          _curlDragLocked = true;
          if (target < 0 || target >= _itemCount) {
            // 章节边缘：不卷页，松手够远时走章节边界。
            _curlDragEdge = direction;
            widget.onDragStart();
            return;
          }
          _curlDragging = true;
          _turning = true;
          _curlProgress.curve = Curves.linear;
          setState(() {
            _curlTurn = _CurlTurn(
              direction: direction,
              fromIndex: current,
              toIndex: target,
              outgoing: _pageWidget(current),
              incoming: _pageWidget(target),
            );
          });
          widget.onDragStart();
        }
        if (_curlTurn == null) return;
        final width = MediaQuery.sizeOf(context).width;
        final progress = (delta.abs() / width).clamp(0.0, 1.0);
        // Legado's isCancel, recomputed on every move from the finger's
        // absolute x: forward turns retreat when dx grows, backward turns
        // when dx shrinks. A retreat flips it on, a renewed advance flips
        // it back off. Comparing dx (not |delta|) keeps the verdict right
        // when the finger crosses back past the drag start. The 2px
        // deadband absorbs touch jitter.
        final direction = _curlTurn!.direction;
        final retreated = direction > 0 ? dx > prevDx + 2 : dx < prevDx - 2;
        final advanced = direction > 0 ? dx < prevDx - 2 : dx > prevDx + 2;
        if (retreated) {
          _curlDragCancelled = true;
        } else if (advanced) {
          _curlDragCancelled = false;
        }
        // Painted as-is: no easing between the finger and the fold.
        _curlAnimation.value = progress;
      },
      onHorizontalDragEnd: (details) {
        final edge = _curlDragEdge;
        _curlDragEdge = null;
        if (edge != null) {
          final delta = _curlDragLastDx - _curlDragStartDx;
          if (delta.abs() > 32) unawaited(_requestBoundary(edge));
          return;
        }
        final turn = _curlTurn;
        if (turn == null || !_curlDragging) return;
        _curlDragging = false;
        // Legado (Simulation.onAnimStart): no distance threshold, no fling
        // velocity — the release completes unless the last move retreated.
        final complete = !_curlDragCancelled;
        final progress = _curlAnimation.value;
        final remaining = complete ? 1 - progress : progress;
        // Legado scales the Scroller duration by the remaining distance
        // (animationSpeed * |dx| / viewWidth, animationSpeed = 300ms).
        final duration = Duration(
          milliseconds: (remaining * 300).round().clamp(60, 300),
        );
        unawaited(
          _curlAnimation.animateTo(
            complete ? 1 : 0,
            duration: duration,
            curve: Curves.linear,
          ),
        );
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final turn = widget.chapterTurn;
    // Keep the pager mounted when overlays appear or disappear, preserving its page.
    // 章节内卷页覆盖层：IgnorePointer，不拦截跟手拖拽；覆盖层内的
    // AnimatedBuilder 只重建卷页子树，不重建整个 PageView。
    return Stack(
      fit: StackFit.expand,
      children: [
        _wrapPageDrag(_buildPager()),
        if (_fadeOutgoing != null)
          Positioned.fill(
            child: IgnorePointer(
              child: FadeTransition(
                opacity: ReverseAnimation(_fadeAnimation),
                child: _fadeOutgoing,
              ),
            ),
          ),
        if (_curlTurn != null)
          Positioned.fill(child: IgnorePointer(child: _buildCurlOverlay())),
        if (turn != null && _animatesChapterTurn)
          Positioned.fill(
            child: IgnorePointer(child: _buildChapterTurnOverlay(turn)),
          ),
      ],
    );
  }

  /// 章节内卷页的覆盖层：去页卷到目标页上。
  Widget _buildCurlOverlay() {
    final turn = _curlTurn;
    if (turn == null) return const SizedBox.shrink();
    return ReaderPageCurl(
      outgoing: turn.outgoing,
      incoming: turn.incoming,
      progressListenable: _curlProgress,
      forward: turn.direction >= 0,
      backgroundColor: widget.backgroundColor,
    );
  }

  /// 覆盖层里的一页：正文页用无手势的 [ReaderPageContent]，末尾评论页
  /// 直接用 host 的 endPage。
  Widget _pageWidget(int index) {
    final pages = widget.layout.pages;
    if (index >= pages.length) {
      return widget.endPage ?? const SizedBox.shrink();
    }
    return ReaderPageContent(
      page: pages[index],
      spec: widget.layout.spec,
      imageProviderFactory: widget.imageProviderFactory,
    );
  }

  Widget _buildPager() => Semantics(
    onScrollLeft: () => unawaited(turnPage(1)),
    onScrollRight: () => unawaited(turnPage(-1)),
    child: NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: PageView.builder(
        key: ObjectKey(_controller),
        controller: _controller,
        // Prepare the adjacent text pages before a horizontal turn exposes
        // them. Keep the cache bounded to one viewport on either side.
        allowImplicitScrolling:
            widget.turnStyle == ReaderPageTurnStyle.slide ||
            widget.turnStyle == ReaderPageTurnStyle.cover,
        pageSnapping: !_followsFinger,
        physics:
            (_boundaryPending ||
                widget.instantSwipe ||
                _followsFinger ||
                widget.turnStyle == ReaderPageTurnStyle.curl ||
                widget.turnStyle == ReaderPageTurnStyle.fastFade)
            ? NeverScrollableScrollPhysics(
                parent: _followsFinger
                    ? const _ReaderPageScrollPhysics(
                        parent: ClampingScrollPhysics(),
                      )
                    : const ClampingScrollPhysics(),
              )
            : const ClampingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
        itemCount: _itemCount,
        onPageChanged: (index) {
          if (index >= widget.layout.pages.length) {
            widget.onBookEnd?.call();
            return;
          }
          widget.onPageChanged(index);
        },
        itemBuilder: (context, index) {
          final page = index;
          if (page >= widget.layout.pages.length) {
            return widget.endPage!;
          }
          Widget content = ReaderPageContent(
            key: ValueKey('reader-text-page-$page'),
            page: widget.layout.pages[page],
            spec: widget.layout.spec,
            imageProviderFactory: widget.imageProviderFactory,
            // Paged mode has to forward this too: without it the inner
            // GestureDetector has a null onLongPress and a long press does
            // nothing at all — which is exactly how 翻页 readers saw it, since
            // scroll mode was the only path that passed it down.
            onParagraphLongPress: widget.onParagraphLongPress,
            onParagraphLongPressMoveUpdate:
                widget.onParagraphLongPressMoveUpdate,
            onParagraphLongPressEnd: widget.onParagraphLongPressEnd,
            selectionScope: widget.selectionScope,
            selection: widget.selection,
            rangeUnderlines: widget.rangeUnderlines,
            narrationRange: widget.narrationRange,
          );
          if (widget.turnStyle == ReaderPageTurnStyle.cover) {
            // 覆盖: the outgoing page stays pinned while the incoming one
            // slides over it. PageView already slides the incoming page in
            // from the right, so only the page *behind* the fractional
            // position is translated to cancel its own slide.
            content = _CoverPagePin(
              controller: _controller,
              page: page,
              child: RepaintBoundary(
                child: ColoredBox(
                  color: widget.backgroundColor,
                  child: content,
                ),
              ),
            );
          } else if (widget.turnStyle == ReaderPageTurnStyle.slide) {
            content = RepaintBoundary(child: content);
          }
          return _wrapCurl(_wrapSwipe(content));
        },
      ),
    ),
  );

  /// Paints the animated chapter boundary: the outgoing page slides away while
  /// the incoming page — whatever the rebuilt pagination now shows — slides in.
  ///
  /// Both pages are painted here instead of by the PageView because the turn
  /// crosses a rebuild: the pager underneath has already been re-created for
  /// the new chapter, so only an overlay can show both chapters at once.
  Widget _buildChapterTurnOverlay(ReaderChapterTurn turn) {
    final layout = widget.layout;
    final pages = layout.pages;
    if (pages.isEmpty) return const SizedBox.shrink();
    final incomingIndex = widget.pageIndex.clamp(0, pages.length - 1);
    if (!identical(_cachedTurn, turn) ||
        !identical(_cachedTurnLayout, layout) ||
        _cachedTurnPageIndex != incomingIndex ||
        _cachedTurnBackgroundColor != widget.backgroundColor ||
        _cachedOutgoingPage == null ||
        _cachedIncomingPage == null) {
      final incoming = pages[incomingIndex];
      _cachedTurn = turn;
      _cachedTurnLayout = layout;
      _cachedTurnPageIndex = incomingIndex;
      _cachedTurnBackgroundColor = widget.backgroundColor;
      _cachedOutgoingPage = _buildTurnPage(turn.page, turn.spec);
      _cachedIncomingPage = _buildTurnPage(incoming, layout.spec);
    }
    final outgoingPage = _cachedOutgoingPage!;
    final incomingPage = _cachedIncomingPage!;
    final forward = turn.direction >= 0;
    // 卷页：章节边界也卷过去，与章节内翻页一致（线性，与 Legado
    // 的 Scroller 一样；缓动只用于覆盖/平移两种翻页方式）。
    if (widget.turnStyle == ReaderPageTurnStyle.curl) {
      return ReaderPageCurl(
        outgoing: outgoingPage,
        incoming: incomingPage,
        progressListenable: _chapterTurnAnimation,
        forward: forward,
        backgroundColor: widget.backgroundColor,
      );
    }
    // 快速淡入淡出: the outgoing page fades out over the incoming one.
    if (widget.turnStyle == ReaderPageTurnStyle.fastFade) {
      if (MediaQuery.disableAnimationsOf(context)) {
        return const SizedBox.shrink();
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: widget.backgroundColor),
          incomingPage,
          FadeTransition(
            opacity: ReverseAnimation(_chapterTurnAnimation),
            child: outgoingPage,
          ),
        ],
      );
    }
    // 覆盖 keeps the outgoing page pinned and slides the new one over it;
    // the slide style moves both.
    final cover = widget.turnStyle == ReaderPageTurnStyle.cover;
    final curved = _chapterTurnAnimation.drive(
      CurveTween(curve: AppleBooksMotion.pushCurve),
    );
    final outgoingPosition = cover
        ? const AlwaysStoppedAnimation<Offset>(Offset.zero)
        : curved.drive(
            Tween<Offset>(begin: Offset.zero, end: Offset(forward ? -1 : 1, 0)),
          );
    final incomingPosition = curved.drive(
      Tween<Offset>(begin: Offset(forward ? 1 : -1, 0), end: Offset.zero),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: widget.backgroundColor),
        SlideTransition(position: outgoingPosition, child: outgoingPage),
        SlideTransition(position: incomingPosition, child: incomingPage),
      ],
    );
  }

  Widget _buildTurnPage(ReaderTextPage page, ReaderLayoutSpec spec) =>
      RepaintBoundary(
        child: ColoredBox(
          color: widget.backgroundColor,
          child: ReaderPageContent(
            page: page,
            spec: spec,
            imageProviderFactory: widget.imageProviderFactory,
          ),
        ),
      );
}
