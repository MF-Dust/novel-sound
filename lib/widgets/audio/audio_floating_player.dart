import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/app_theme.dart';
import '../../services/audio_page_theme.dart';
import '../../services/poster_cache.dart';
import '../apple_books/apple_books_design.dart';
import 'audio_floating_glyphs.dart';

/// Apple Books style floating audio capsule; experimental edge folding stays
/// disabled and layout insets respect [AudioFloatingRoutes].
class AudioFloatingPlayer extends StatefulWidget {
  const AudioFloatingPlayer({
    super.key,
    required this.title,
    required this.cover,
    required this.progress,
    required this.readProgress,
    required this.playing,
    required this.loading,
    required this.canToggle,
    required this.visible,
    required this.bottomInset,
    required this.onOpen,
    required this.onToggle,
    required this.onClose,
    this.onMore,
    this.canMore = true,
    this.inReaderMenu = false,
    this.monochrome = false,
    this.keyPrefix = 'audio-floating',
  });

  final String title;
  final String cover;

  /// Notifies when [readProgress] changes, without rebuilding the capsule.
  final Listenable progress;

  /// Played fraction of the current item, 0..1 (official `fa3/a` ring).
  final double Function() readProgress;
  final bool playing;
  final bool loading;
  final bool canToggle;
  final bool visible;
  final double bottomInset;
  final VoidCallback onOpen;
  final VoidCallback onToggle;
  final VoidCallback onClose;

  /// 阅读菜单内那颗三点的动作。
  ///
  /// 语义随胶囊状态变：未播放是「选择播放引擎」，官方播放中是音色面板，
  /// 系统朗读中是朗读设置。桌面悬浮胶囊不传，那里没有菜单上下文。
  final VoidCallback? onMore;

  /// Keeps [onMore] visible but disabled while the action is in flight.
  final bool canMore;
  final bool inReaderMenu;
  final bool monochrome;

  /// 前缀给按钮的 key。悬浮胶囊与阅读菜单内那颗是同一个控件，同时存在时
  /// key 必须能区分，否则自动化只能靠出现顺序猜。
  final String keyPrefix;

  @override
  State<AudioFloatingPlayer> createState() => _AudioFloatingPlayerState();
}

class _AudioFloatingPlayerState extends State<AudioFloatingPlayer> {
  static const _readerMenuWidth = 162.0;
  static const _height = 50.0;
  // 悬浮迷你条（C1）：64dp 高，宽度随可用宽度在 [min, max] 间取值。
  static const _miniBarHeight = 64.0;
  static const _miniBarMaxWidth = 398.0;
  // 内容最小需求：封面 28.2 + 书名间距 10 + 播放 44 + 关闭 44 + 间隙 10
  // + 内边距 26 = 162.2；162 会在窄屏把书名挤成 0 并溢出 0.2dp。
  static const _miniBarMinWidth = 168.0;
  static const _miniBarSideMargin = 16.0;
  static const _miniBarCoverHeight = 44.0;
  static const _miniBarControlWidth = 44.0;
  // 官方 `audiobooksPreviewPlayer` 的暂停键是 `44×44`，与封面同高。
  static const _miniBarToggleSize = 44.0;

  double get _barHeight => widget.inReaderMenu ? _height : _miniBarHeight;
  double? _coverHue;
  bool _right = false;
  double _vertical = 1;
  Offset? _drag;
  bool _closing = false;
  Timer? _closeTimer;
  bool _systemReducedMotion = false;
  bool get _eink => widget.monochrome || einkModeNotifier.value;
  bool get _reducedMotion => _systemReducedMotion || _eink;

  @override
  void initState() {
    super.initState();
    einkModeNotifier.addListener(_motionChanged);
    unawaited(_loadColor());
  }

  void _motionChanged() {
    setState(() {});
  }

  Future<void> _loadColor() async {
    final cover = widget.cover;
    if (cover.isEmpty) return;
    final hue = await fetchCoverPaletteHue(cover);
    if (!mounted || widget.cover != cover) return;
    setState(() => _coverHue = hue);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _systemReducedMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
  }

  @override
  void didUpdateWidget(AudioFloatingPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cover != widget.cover) {
      _coverHue = null;
      unawaited(_loadColor());
    }
  }

  void _close() {
    if (_closing) return;
    if (_reducedMotion) {
      widget.onClose();
      return;
    }
    setState(() => _closing = true);
    // A route may hide/mute the widget during the dismissal animation.
    _closeTimer = Timer(const Duration(milliseconds: 300), () {
      _closeTimer = null;
      widget.onClose();
    });
  }

  @override
  void dispose() {
    einkModeNotifier.removeListener(_motionChanged);
    if (_closeTimer != null) {
      _closeTimer!.cancel();
      // Returning the menu's borrowed view must not cancel a requested stop.
      widget.onClose();
    }
    super.dispose();
  }

  // Plain click targets: no Material ripple, no tooltip.
  Widget _button({
    required Key key,
    required String label,
    double? width,
    required VoidCallback? onTap,
    required Widget child,
  }) => Semantics(
    key: key,
    container: true,
    button: true,
    enabled: onTap != null,
    label: label,
    onTap: onTap,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: onTap,
      child: SizedBox(
        width: width,
        height: _barHeight,
        child: Center(child: ExcludeSemantics(child: child)),
      ),
    ),
  );

  Widget _capsule(BuildContext context, {double closeProgress = 0}) {
    final eink = _eink;
    final basePalette = AppleBooksPalette.of(context);
    final palette = eink
        ? const AppleBooksPalette(false, eink: true)
        : basePalette;
    final more = widget.inReaderMenu ? widget.onMore : null;
    // Background and cover fade linearly across the 300ms dismissal; the
    // play/close icons finish their 200ms fade earlier.
    final fade = (1 - closeProgress).clamp(0.0, 1.0);
    final controlFade =
        (1 -
                const Cubic(
                  0.25,
                  1,
                  0.25,
                  1,
                ).transform((closeProgress * 1.5).clamp(0.0, 1.0)))
            .clamp(0.0, 1.0);

    final Color background;
    if (eink) {
      background = Colors.white;
    } else if (palette.dark) {
      background = palette.secondarySurface;
    } else if (_coverHue case final hue?) {
      background = Color.lerp(
        Colors.white,
        HSLColor.fromAHSL(1, hue, 0.36, 0.48).toColor(),
        0.06,
      )!;
    } else {
      background = Colors.white;
    }

    final ink = palette.ink;
    final secondaryInk = palette.secondaryInk;
    final cornerRadius = widget.inReaderMenu ? 24.0 : 12.0;
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(cornerRadius),
      side: eink
          ? const BorderSide(color: Colors.black, width: 1)
          : BorderSide(color: palette.separator, width: 0.5),
    );
    final shadows = eink || fade < 0.05
        ? null
        : palette.dark
        ? [
            BoxShadow(
              color: const Color(0x52000000).withValues(alpha: 0.32 * fade),
              offset: const Offset(0, 4),
              blurRadius: 14,
            ),
          ]
        : widget.inReaderMenu
        ? [
            BoxShadow(
              color: const Color(0x14000000).withValues(alpha: 0.08 * fade),
              offset: const Offset(0, 2),
              blurRadius: 6,
            ),
            BoxShadow(
              color: const Color(0x1F000000).withValues(alpha: 0.12 * fade),
              offset: const Offset(0, 8),
              blurRadius: 18,
              spreadRadius: -2,
            ),
          ]
        : [
            // 迷你条的两层阴影：近投影 + 远投影，整体随 fade 淡出。
            BoxShadow(
              color: const Color(
                0x14000000,
              ).withValues(alpha: 0x14 / 0xFF * fade),
              offset: const Offset(0, 2),
              blurRadius: 4,
            ),
            BoxShadow(
              color: const Color(
                0x4D000000,
              ).withValues(alpha: 0x4D / 0xFF * fade),
              offset: const Offset(0, 8),
              blurRadius: 8,
            ),
          ];

    // 迷你条里封面是 44 高的书脊比例竖版；阅读菜单内保持 38 方形。
    final coverRadius = widget.inReaderMenu ? AppleBooksShape.coverRadius : 5.0;
    final coverHeight = widget.inReaderMenu ? 38.0 : _miniBarCoverHeight;
    final coverWidth = widget.inReaderMenu
        ? 38.0
        : coverHeight * kAppleBooksBookAspectRatio;
    final decodeW = (coverHeight * MediaQuery.devicePixelRatioOf(context))
        .ceil();
    final placeholder = ColoredBox(color: palette.secondarySurface);
    final coverArt = widget.cover.isEmpty
        ? placeholder
        : CachedNetworkImage(
            imageUrl: widget.cover,
            cacheManager: PosterCache.instance,
            fit: BoxFit.cover,
            memCacheWidth: decodeW,
            fadeInDuration: Duration.zero,
            placeholder: (_, _) => placeholder,
            errorWidget: (_, _, _) => placeholder,
            color: palette.dark && !eink ? const Color(0x1A000000) : null,
            colorBlendMode: BlendMode.darken,
          );
    final cover = DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(
          coverRadius,
          side: eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide(color: palette.separator, width: 0.5),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(coverRadius),
        child: SizedBox(
          width: coverWidth,
          height: coverHeight,
          child: eink
              ? ColorFiltered(
                  colorFilter: const ColorFilter.matrix(<double>[
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0, 0, 0, 1, 0, //
                  ]),
                  child: coverArt,
                )
              : coverArt,
        ),
      ),
    );

    final openContent = widget.inReaderMenu
        ? Opacity(opacity: fade, child: cover)
        : Opacity(
            opacity: fade,
            child: Row(
              children: [
                cover,
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.title.isEmpty ? '正在收听' : widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      height: 1.25,
                      color: ink,
                    ),
                  ),
                ),
              ],
            ),
          );

    final openButton = _button(
      key: ValueKey('${widget.keyPrefix}-open'),
      label: '\u6253\u5f00\u542c\u4e66\uff1a${widget.title}',
      width: widget.inReaderMenu ? 42 : null,
      onTap: widget.onOpen,
      child: openContent,
    );

    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: background),
      duration: _reducedMotion || palette.dark
          ? Duration.zero
          : const Duration(milliseconds: 300),
      builder: (context, color, child) {
        final tint = color ?? background;
        return DecoratedBox(
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(cornerRadius),
            ),
            shadows: shadows,
          ),
          child: Material(
            color: tint.withValues(alpha: tint.a * fade),
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        );
      },
      child: Padding(
        padding: widget.inReaderMenu
            ? EdgeInsets.zero
            // 迷你条左 10 / 右 16 内边距；上下留白由 64dp 行高与 44dp 封面共同给出。
            : const EdgeInsets.fromLTRB(10, 0, 16, 0),
        child: Row(
          children: [
            if (widget.inReaderMenu) const SizedBox(width: 6),
            if (widget.inReaderMenu)
              openButton
            else
              Expanded(child: openButton),
            SizedBox(width: more == null ? 6 : 4),
            _button(
              key: ValueKey('${widget.keyPrefix}-toggle'),
              label: widget.loading
                  ? '正在加载'
                  : widget.playing
                  ? '暂停播放'
                  : '继续播放',
              width: widget.inReaderMenu ? 32 : _miniBarControlWidth,
              // Buffering keeps the button live, as on the listening page.
              onTap: widget.canToggle ? widget.onToggle : null,
              child: widget.inReaderMenu
                  ? SizedBox.square(
                      dimension: 32,
                      child: _playButtonStack(
                        ink: ink,
                        controlFade: controlFade,
                        ringSize: 32,
                      ),
                    )
                  // 迷你条：官方 `44×44` 暂停键，2dp 墨色描边，进度环收在描边内侧。
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: ink, width: 2),
                      ),
                      child: SizedBox.square(
                        dimension: _miniBarToggleSize,
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: _playButtonStack(
                            ink: ink,
                            controlFade: controlFade,
                            ringSize: _miniBarToggleSize - 10,
                          ),
                        ),
                      ),
                    ),
            ),
            if (more != null) ...[
              const SizedBox(width: 2),
              _button(
                key: ValueKey('${widget.keyPrefix}-more'),
                label: '更多选项',
                width: 26,
                onTap: widget.canMore ? more : null,
                child: Opacity(
                  opacity: controlFade * (widget.canMore ? 1 : 0.45),
                  child: Icon(
                    CupertinoIcons.ellipsis,
                    size: 16,
                    color: secondaryInk,
                  ),
                ),
              ),
              const SizedBox(width: 2),
            ] else
              const SizedBox(width: 4),
            _button(
              key: ValueKey('${widget.keyPrefix}-close'),
              label: '关闭播放',
              width: widget.inReaderMenu ? 26 : _miniBarControlWidth,
              onTap: _close,
              child: Opacity(
                opacity: controlFade,
                child: Icon(
                  CupertinoIcons.xmark,
                  size: 14,
                  color: secondaryInk,
                ),
              ),
            ),
            if (widget.inReaderMenu) SizedBox(width: more == null ? 6 : 2),
          ],
        ),
      ),
    );
  }

  /// 播放 / 暂停图标与进度环（加载中为转圈）。
  Widget _playButtonStack({
    required Color ink,
    required double controlFade,
    required double ringSize,
  }) => Stack(
    alignment: Alignment.center,
    children: [
      if (widget.loading)
        RepaintBoundary(
          child: LoadingRing(color: ink, animate: !_reducedMotion),
        )
      else
        RepaintBoundary(
          child: ListenableBuilder(
            listenable: widget.progress,
            builder: (context, _) {
              final value = widget.readProgress();
              return CustomPaint(
                size: Size.square(ringSize),
                painter: RingPainter(
                  progress: value.isFinite ? value.clamp(0.0, 1.0) : 0,
                  color: ink,
                ),
              );
            },
          ),
        ),
      Opacity(
        opacity: controlFade,
        child: Icon(
          widget.playing ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
          size: 14,
          color: ink,
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (widget.inReaderMenu) return _readerMenuPlayer();
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final capsuleWidth = math.max(
          _miniBarMinWidth,
          math.min(_miniBarMaxWidth, width - _miniBarSideMargin),
        );
        // Rest rect: 1dp inset on each side (still respecting safe areas),
        // 142dp from the top, bottom margin = 18 + bottom safe area / IME.
        final left = math.max(1.0, viewPadding.left);
        final right = width - math.max(1.0, viewPadding.right) - capsuleWidth;
        const top = 142.0;
        final barHeight = _barHeight;
        final bottom =
            height -
            barHeight -
            18 -
            math.max(viewPadding.bottom + widget.bottomInset, viewInsetsBottom);
        if (right < left || bottom < top) return const SizedBox.shrink();
        // Near full width there is no side to snap to: centre the bar.
        final centred = right - left <= 32;
        final restX = centred ? (left + right) / 2 : (_right ? right : left);
        final rest = Offset(restX, top + (bottom - top) * _vertical);
        // While dragging the capsule may leave the rest rect: horizontally
        // -12dp..width+12dp (folding is off) and vertically the whole container.
        const dragLeft = -12.0;
        final dragRight = math.max(dragLeft, width + 12 - capsuleWidth);
        final dragBottom = math.max(0.0, height - barHeight);
        Offset dragBounded(Offset value) => Offset(
          value.dx.clamp(dragLeft, dragRight),
          value.dy.clamp(0.0, dragBottom),
        );
        final position = _drag == null ? rest : dragBounded(_drag!);
        void snap() {
          final released = _drag ?? position;
          setState(() {
            _right = released.dx + capsuleWidth / 2 >= width / 2;
            _vertical = bottom == top
                ? 1
                : ((released.dy - top) / (bottom - top)).clamp(0.0, 1.0);
            _drag = null;
          });
        }

        return Visibility(
          visible: widget.visible,
          maintainState: true,
          child: Stack(
            children: [
              AnimatedPositioned(
                duration: _drag != null || _reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                curve: const Cubic(0.445, 0.05, 0.55, 0.95),
                left: position.dx,
                top: position.dy,
                width: capsuleWidth,
                height: barHeight,
                child: IgnorePointer(
                  ignoring: _closing,
                  child: GestureDetector(
                    onPanStart: (_) => setState(() => _drag = position),
                    onPanUpdate: (details) => setState(() {
                      _drag = dragBounded((_drag ?? position) + details.delta);
                    }),
                    onPanEnd: (_) => snap(),
                    onPanCancel: snap,
                    child: _dismissal(capsuleWidth),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _readerMenuPlayer() => Visibility(
    visible: widget.visible,
    maintainState: true,
    maintainSize: true,
    maintainAnimation: true,
    child: SizedBox(
      width: _readerMenuWidth,
      height: _height,
      child: IgnorePointer(
        ignoring: _closing,
        child: _dismissal(_readerMenuWidth),
      ),
    ),
  );

  /// Shrinks horizontally toward the left edge on dismissal over 300ms.
  Widget _dismissal(double capsuleWidth) => TweenAnimationBuilder<double>(
    tween: Tween(end: _closing ? 1 : 0),
    duration: _reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 300),
    builder: (context, value, child) {
      final shrink = const Cubic(0.25, 0.1, 0.25, 1.0).transform(value);
      return Align(
        alignment: Alignment.centerLeft,
        child: ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1 - shrink * (capsuleWidth - 74) / capsuleWidth,
            child: RepaintBoundary(
              child: Padding(
                // Keeps the outer 12dp horizontal padding around the capsule.
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: _capsule(context, closeProgress: value),
              ),
            ),
          ),
        ),
      );
    },
  );
}
