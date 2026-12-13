part of 'audio_control_rows.dart';

/// Apple Books variable-speed fine scrubbing sensitivity multiplier based
/// on vertical pointer offset while dragging horizontally.
double audioScrubSpeedMultiplier(double verticalDragDistance) {
  final dy = verticalDragDistance.abs();
  if (dy >= 120) return 0.1;
  if (dy >= 80) return 0.25;
  if (dy >= 40) return 0.5;
  return 1.0;
}

/// Human-readable scrub rate tag shown in the time pill when slowed down.
String? audioScrubSpeedLabel(double multiplier) {
  if (multiplier <= 0.15) return '精细';
  if (multiplier <= 0.3) return '1/4 速';
  if (multiplier <= 0.6) return '半速';
  return null;
}

/// `layout/bjg.xml` + `AudioLabelSeekBar`：`-15 s` / 轨道 / 时间药丸 / `+15 s`。
///
/// 官方在轨道的播放头位置挂一枚深色药丸显示 `08:01/11:40`（截图 2.jpg）。
class AudioTimeSeekRow extends StatefulWidget {
  /// 真人讲书模式的行高（样稿 `.seek { height: 44px }`）。
  static const realHeight = 44.0;

  /// 真人模式时间药丸：高 18dp、圆角 6dp、11sp、左右 6dp 内边距。
  static const realPillHeight = 18.0;
  static const realPillRadius = 6.0;
  static const realPillFontSize = 11.0;
  static const realPillPadding = 6.0;

  final Duration position;
  final Duration duration;
  final double? preview;
  final bool enabled;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final VoidCallback? onBack15;
  final VoidCallback? onForward15;

  /// 真人讲书模式（样稿 `.seek`）：44dp 行高、12sp ink 跳转文字、2dp 轨道、
  /// 18dp 药丸，药丸按播放头居中后再夹在轨道两端。
  final bool real;

  const AudioTimeSeekRow({
    super.key,
    required this.position,
    required this.duration,
    this.preview,
    this.enabled = true,
    this.onChanged,
    this.onChangeEnd,
    this.onBack15,
    this.onForward15,
    this.real = false,
  });

  @override
  State<AudioTimeSeekRow> createState() => _AudioTimeSeekRowState();
}

class _AudioTimeSeekRowState extends State<AudioTimeSeekRow> {
  double? _pointerStartY;
  double? _lastPointerX;
  double _scrubSpeed = 1.0;
  double? _fineValue;

  void _resetScrub() {
    if (_pointerStartY == null && _scrubSpeed == 1.0 && _fineValue == null) {
      return;
    }
    setState(() {
      _pointerStartY = null;
      _lastPointerX = null;
      _scrubSpeed = 1.0;
      _fineValue = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;
    final maximum = widget.duration.inMilliseconds.toDouble();
    final value = (_fineValue ?? widget.preview ?? widget.position.inMilliseconds.toDouble())
        .clamp(0.0, maximum > 0 ? maximum : 1.0);
    final active = widget.enabled && maximum > 0;
    final row = Row(
      children: [
        _SkipLabel(
          text: '-15 s',
          onTap: widget.onBack15,
          theme: theme,
          palette: palette,
          real: widget.real,
        ),
        Expanded(
          child: _buildTrack(
            context,
            theme,
            palette,
            eink,
            value,
            maximum,
            active,
          ),
        ),
        _SkipLabel(
          text: '+15 s',
          onTap: widget.onForward15,
          theme: theme,
          palette: palette,
          real: widget.real,
        ),
      ],
    );
    return widget.real ? SizedBox(height: AudioTimeSeekRow.realHeight, child: row) : row;
  }

  Widget _buildTrack(
    BuildContext context,
    AudioPageTheme theme,
    AppleBooksPalette palette,
    bool eink,
    double value,
    double maximum,
    bool active,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final max = maximum > 0 ? maximum : 1.0;
        final ratio = (value / max).clamp(0.0, 1.0);
        return Listener(
          onPointerDown: active
              ? (event) {
                  _pointerStartY = event.position.dy;
                  _lastPointerX = event.position.dx;
                  _scrubSpeed = 1.0;
                  _fineValue = null;
                }
              : null,
          onPointerMove: active
              ? (event) {
                  final startY = _pointerStartY;
                  if (startY == null) return;
                  final nextSpeed = audioScrubSpeedMultiplier(
                    event.position.dy - startY,
                  );
                  final prevX = _lastPointerX ?? event.position.dx;
                  final dx = event.position.dx - prevX;
                  _lastPointerX = event.position.dx;
                  if (nextSpeed != _scrubSpeed) {
                    setState(() {
                      _scrubSpeed = nextSpeed;
                      _fineValue ??= value;
                    });
                  }
                  if (nextSpeed < 1.0 && width > 0) {
                    final base = _fineValue ?? value;
                    final nextVal = (base + (dx / width) * max * nextSpeed)
                        .clamp(0.0, max);
                    _fineValue = nextVal;
                    widget.onChanged?.call(nextVal);
                  } else if (nextSpeed >= 1.0 && _fineValue != null) {
                    _fineValue = null;
                  }
                }
              : null,
          onPointerUp: (_) => _resetScrub(),
          onPointerCancel: (_) => _resetScrub(),
          child: Stack(
            alignment: Alignment.center,
            children: [
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: widget.real ? 2 : 2.5,
                  activeTrackColor: eink ? Colors.black : theme.accent,
                  inactiveTrackColor: eink ? Colors.black : theme.line,
                  thumbColor: eink ? Colors.black : theme.accent,
                  // 官方把播放头画成药丸，滑块本身不可见。
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 0,
                    disabledThumbRadius: 0,
                  ),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 14),
                ),
                child: Slider(
                  key: const ValueKey('audio-seek'),
                  value: value,
                  max: maximum > 0 ? maximum : 1,
                  label: widget.real
                      ? formatAudioProgress(
                          Duration(milliseconds: value.round()),
                          widget.duration,
                        )
                      : _time(value),
                  onChanged: active
                      ? (next) {
                          if (_scrubSpeed < 1.0) return;
                          widget.onChanged?.call(next);
                        }
                      : null,
                  onChangeEnd: active
                      ? (next) {
                          final committed = _fineValue ?? next;
                          _resetScrub();
                          widget.onChangeEnd?.call(committed);
                        }
                      : null,
                ),
              ),
              // 药丸压在滑轨上、跟着进度走。IgnorePointer 保证拖拽仍然落在 Slider。
              if (widget.real)
                _realPill(context, palette, eink, ratio, width, value)
              else
                IgnorePointer(
                  child: _legacyPill(
                    palette,
                    eink,
                    ratio,
                    width,
                    value,
                    maximum,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 样稿：药丸中心对准播放头，左右两侧再夹回轨道内。
  Widget _realPill(
    BuildContext context,
    AppleBooksPalette palette,
    bool eink,
    double ratio,
    double width,
    double value,
  ) {
    final baseText = formatAudioProgress(
      Duration(milliseconds: value.round()),
      widget.duration,
    );
    final rateTag = audioScrubSpeedLabel(_scrubSpeed);
    final text = rateTag == null ? baseText : '$baseText · $rateTag';
    final pillWidth = _measurePillWidth(context, text);
    final left = (ratio * width - pillWidth / 2)
        .clamp(0.0, math.max(0.0, width - pillWidth))
        .toDouble();
    return Positioned(
      left: left,
      top: (AudioTimeSeekRow.realHeight - AudioTimeSeekRow.realPillHeight) / 2,
      child: IgnorePointer(
        child: _TimePill(text: text, palette: palette, eink: eink, real: true),
      ),
    );
  }

  /// 智能朗读沿用旧行为：药丸宽度按轨道 40% 取档、两端按比例对齐。
  Widget _legacyPill(
    AppleBooksPalette palette,
    bool eink,
    double ratio,
    double width,
    double value,
    double maximum,
  ) {
    final pillWidth = math.min(128.0, width * 0.45);
    final baseText = '${_time(value)}/${_time(maximum.toInt().toDouble())}';
    final rateTag = audioScrubSpeedLabel(_scrubSpeed);
    final text = rateTag == null ? baseText : '$baseText · $rateTag';
    // Align 自身会把子项宽度算进可用行程，所以 -1..1 正好
    // 覆盖「左端贴边 → 右端贴边」，不用另算 travel。
    return Align(
      alignment: Alignment(math.min(1.0, ratio) * 2 - 1, 0),
      child: SizedBox(
        width: pillWidth,
        height: 24,
        child: Center(
          child: _TimePill(
            text: text,
            palette: palette,
            eink: eink,
          ),
        ),
      ),
    );
  }

  static double _measurePillWidth(BuildContext context, String text) {
    // Text 会把显式样式合到 DefaultTextStyle 上（Material 3 的默认字体会带
    // letterSpacing），这里用同一份合并结果量宽，否则药丸会偏离播放头。
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(_TimePill.realTextStyle);
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width + AudioTimeSeekRow.realPillPadding * 2;
    painter.dispose();
    return width;
  }

  static String _time(double ms) =>
      formatPlaybackTime(Duration(milliseconds: ms.round()));
}

class _SkipLabel extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final AudioPageTheme theme;
  final AppleBooksPalette palette;
  final bool real;

  const _SkipLabel({
    required this.text,
    this.onTap,
    required this.theme,
    required this.palette,
    this.real = false,
  });

  @override
  Widget build(BuildContext context) {
    return HomePressable(
      semanticLabel: text.replaceAll(' ', ''),
      onTap: onTap ?? () {},
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: real ? 4 : 8, vertical: 10),
        child: Text(
          text,
          style: TextStyle(
            color: onTap == null
                ? palette.tertiaryInk.withValues(alpha: 0.45)
                : (real ? theme.ink : palette.secondaryInk),
            fontSize: real ? 12 : 14,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _TimePill extends StatelessWidget {
  static const realTextStyle = TextStyle(
    fontSize: AudioTimeSeekRow.realPillFontSize,
    fontWeight: FontWeight.w600,
    height: 1,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  final String text;
  final AppleBooksPalette palette;
  final bool eink;
  final bool real;

  const _TimePill({
    required this.text,
    required this.palette,
    required this.eink,
    this.real = false,
  });

  @override
  Widget build(BuildContext context) {
    final radius = real ? AudioTimeSeekRow.realPillRadius : 8.0;
    return Container(
      key: const Key('audio-time-pill'),
      height: real ? AudioTimeSeekRow.realPillHeight : null,
      alignment: real ? Alignment.center : null,
      padding: real
          ? const EdgeInsets.symmetric(
              horizontal: AudioTimeSeekRow.realPillPadding,
            )
          : const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: ShapeDecoration(
        color: eink ? Colors.black : palette.ctaFill,
        shape: AppleBooksShape.superellipse(radius),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: real
            ? realTextStyle.copyWith(
                color: eink ? Colors.white : palette.ctaOnFill,
              )
            : TextStyle(
                color: eink ? Colors.white : palette.ctaOnFill,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
      ),
    );
  }
}
