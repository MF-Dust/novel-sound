part of 'audio_control_rows.dart';

/// `layout/bjg.xml` + `AudioLabelSeekBar`：`-15 s` / 轨道 / 时间药丸 / `+15 s`。
///
/// 官方在轨道的播放头位置挂一枚深色药丸显示 `08:01/11:40`（截图 2.jpg）。
class AudioTimeSeekRow extends StatelessWidget {
  /// 真人讲书模式的行高（样稿 `.seek { height: 44px }`）。
  static const realHeight = 44.0;

  /// 真人模式时间药丸：高 18dp、圆角 6dp、10.5sp、左右 6dp 内边距。
  static const realPillHeight = 18.0;
  static const realPillRadius = 6.0;
  static const realPillFontSize = 10.5;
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
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;
    final maximum = duration.inMilliseconds.toDouble();
    final value = (preview ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      maximum > 0 ? maximum : 1.0,
    );
    final active = enabled && maximum > 0;
    final row = Row(
      children: [
        _SkipLabel(
          text: '-15 s',
          onTap: onBack15,
          theme: theme,
          palette: palette,
          real: real,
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
          onTap: onForward15,
          theme: theme,
          palette: palette,
          real: real,
        ),
      ],
    );
    return real ? SizedBox(height: realHeight, child: row) : row;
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
        return Stack(
          alignment: Alignment.center,
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: real ? 2 : 2.5,
                activeTrackColor: eink ? Colors.black : theme.accent,
                inactiveTrackColor: eink ? Colors.black26 : theme.line,
                thumbColor: eink ? Colors.black : theme.accent,
                // 官方把播放头画成药丸，滑块本身不可见。
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 0,
                  disabledThumbRadius: 0,
                ),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                key: const ValueKey('audio-seek'),
                value: value,
                max: maximum > 0 ? maximum : 1,
                label: real
                    ? formatAudioProgress(
                        Duration(milliseconds: value.round()),
                        duration,
                      )
                    : _time(value),
                onChanged: active ? onChanged : null,
                onChangeEnd: active ? onChangeEnd : null,
              ),
            ),
            // 药丸压在滑轨上、跟着进度走。IgnorePointer 保证拖拽仍然落在 Slider。
            if (real)
              _realPill(context, palette, eink, ratio, width, value)
            else
              IgnorePointer(
                child: _legacyPill(palette, eink, ratio, width, value, maximum),
              ),
          ],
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
    final text = formatAudioProgress(
      Duration(milliseconds: value.round()),
      duration,
    );
    final pillWidth = _measurePillWidth(context, text);
    final left = (ratio * width - pillWidth / 2)
        .clamp(0.0, math.max(0.0, width - pillWidth))
        .toDouble();
    return Positioned(
      left: left,
      top: (realHeight - realPillHeight) / 2,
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
    final pillWidth = math.min(112.0, width * 0.4);
    // Align 自身会把子项宽度算进可用行程，所以 -1..1 正好
    // 覆盖「左端贴边 → 右端贴边」，不用另算 travel。
    return Align(
      alignment: Alignment(math.min(1.0, ratio) * 2 - 1, 0),
      child: SizedBox(
        width: pillWidth,
        height: 24,
        child: Center(
          child: _TimePill(
            text: '${_time(value)}/${_time(maximum.toInt().toDouble())}',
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
    final width = painter.width + realPillPadding * 2;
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
