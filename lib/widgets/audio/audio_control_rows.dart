import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/audio_page_theme.dart';
import '../../services/audio_time_format.dart';
import '../../services/playback_format.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_design.dart';

export 'audio_cover_card.dart';

/// Sleek Apple Books sliding pill segment for switching between 智能朗读 and 真人讲书.
class AudioSegmentedModeSwitch extends StatelessWidget {
  final bool realSelected;
  final VoidCallback? onSelectTts;
  final VoidCallback? onSelectNarrator;

  const AudioSegmentedModeSwitch({
    super.key,
    required this.realSelected,
    required this.onSelectTts,
    required this.onSelectNarrator,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;
    final reduceMotion = eink || MediaQuery.disableAnimationsOf(context);
    final trackBorder = eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);
    final pillBorder = eink
        ? BorderSide.none
        : BorderSide(color: palette.separator, width: 0.5);

    return Center(
      child: SizedBox(
        width: 184,
        height: 34,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: eink ? Colors.white : palette.secondarySurface,
            shape: AppleBooksShape.superellipse(
              AppleBooksShape.pillRadius,
              side: trackBorder,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedAlign(
                    alignment: realSelected
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    child: FractionallySizedBox(
                      widthFactor: 0.5,
                      heightFactor: 1.0,
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: eink ? Colors.black : palette.surface,
                          shape: AppleBooksShape.superellipse(
                            AppleBooksShape.pillRadius,
                            side: pillBorder,
                          ),
                          shadows: eink || palette.dark
                              ? null
                              : const [
                                  BoxShadow(
                                    color: Color(0x14000000),
                                    offset: Offset(0, 1),
                                    blurRadius: 3,
                                  ),
                                ],
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: _segmentTab(
                        key: const Key('audio_mode_tts'),
                        label: '智能朗读',
                        selected: !realSelected,
                        eink: eink,
                        palette: palette,
                        onTap: onSelectTts,
                      ),
                    ),
                    Expanded(
                      child: _segmentTab(
                        key: const Key('audio_mode_narrator'),
                        label: '真人讲书',
                        selected: realSelected,
                        eink: eink,
                        palette: palette,
                        onTap: onSelectNarrator,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _segmentTab({
    required Key key,
    required String label,
    required bool selected,
    required bool eink,
    required AppleBooksPalette palette,
    required VoidCallback? onTap,
  }) {
    final Color labelColor;
    if (eink) {
      labelColor = selected ? Colors.white : Colors.black;
    } else if (selected) {
      labelColor = palette.ink;
    } else if (onTap == null) {
      labelColor = palette.tertiaryInk.withValues(alpha: 0.5);
    } else {
      labelColor = palette.secondaryInk;
    }

    return Semantics(
      label: label,
      selected: selected,
      enabled: onTap != null,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      child: IgnorePointer(
        ignoring: onTap == null,
        child: HomePressable(
          key: key,
          onTap: onTap ?? () {},
          borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: labelColor,
                  fontSize: 13,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Apple Books surface pill container for switching voice / narrator.
class AudioVoiceCardRow extends StatelessWidget {
  final String modeLabel;
  final String voiceLabel;
  final VoidCallback? onTap;

  const AudioVoiceCardRow({
    super.key,
    required this.modeLabel,
    required this.voiceLabel,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;
    final borderSide = eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);

    return Semantics(
      label: '选择音色',
      enabled: onTap != null,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      child: HomePressable(
        key: const Key('audio-voice'),
        semanticLabel: '选择音色',
        onTap: onTap ?? () {},
        borderRadius: BorderRadius.circular(14),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: eink ? Colors.white : palette.secondarySurface,
            shape: AppleBooksShape.superellipse(14, side: borderSide),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    CupertinoIcons.waveform,
                    size: 16,
                    color: eink ? Colors.black : palette.accentText,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    modeLabel,
                    style: TextStyle(
                      color: eink ? Colors.black : palette.accentText,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      voiceLabel.isEmpty ? '暂无可选音色' : voiceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: voiceLabel.isEmpty
                            ? palette.secondaryInk
                            : palette.ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '声音',
                    style: TextStyle(
                      color: palette.secondaryInk,
                      fontSize: 12.5,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    CupertinoIcons.chevron_forward,
                    size: 14,
                    color: palette.tertiaryInk,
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

class AudioIconRow extends StatelessWidget {
  final List<AudioIconAction> actions;

  /// 真人讲书模式（样稿 `.acts`）：紧凑排布图标与文字，保持高辨识度的表面容器。
  final bool real;

  const AudioIconRow({super.key, required this.actions, this.real = false});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;

    return Row(
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: _actionTile(
              action: actions[i],
              palette: palette,
              eink: eink,
            ),
          ),
        ],
      ],
    );
  }

  Widget _actionTile({
    required AudioIconAction action,
    required AppleBooksPalette palette,
    required bool eink,
  }) {
    final active = action.active;
    final Color fill;
    final BorderSide side;
    final Color iconColor;
    final Color textColor;

    if (eink) {
      fill = active ? Colors.black : Colors.white;
      side = const BorderSide(color: Colors.black, width: 1);
      iconColor = active ? Colors.white : Colors.black;
      textColor = active ? Colors.white : Colors.black;
    } else if (active) {
      fill = palette.accent.withValues(alpha: 0.14);
      side = BorderSide(
        color: palette.accent.withValues(alpha: 0.35),
        width: 0.5,
      );
      iconColor = palette.accentText;
      textColor = palette.accentText;
    } else {
      fill = palette.secondarySurface;
      side = BorderSide(color: palette.separator, width: 0.5);
      iconColor = palette.ink;
      textColor = palette.secondaryInk;
    }

    return HomePressable(
      key: ValueKey(action.key),
      semanticLabel: action.semanticLabel ?? action.label,
      onTap: action.onTap ?? () {},
      onLongPress: action.onLongPress,
      borderRadius: BorderRadius.circular(14),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: fill,
          shape: AppleBooksShape.superellipse(14, side: side),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 3, vertical: real ? 9 : 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(action.icon, size: 20, color: iconColor),
              const SizedBox(height: 5),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      action.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textColor,
                        fontSize: 11.5,
                        height: 1.2,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (action.badgeIcon case final badge?) ...[
                    const SizedBox(width: 2),
                    Icon(
                      badge,
                      size: 11,
                      color: eink ? iconColor : palette.accentText,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AudioIconAction {
  const AudioIconAction({
    required this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.active = false,
    this.badgeIcon,
  });

  final String key;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// 长按动作：倍速项用它做「锁定倍速」（官方 `a4g`）。
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final bool active;

  /// 标签旁的小徽标（例如倍速锁定时的锁图标）。
  final IconData? badgeIcon;
}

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

/// `layout/bin.xml`：目录 / 上一章 / 播放(60dp) / 下一章 / 定时。
class AudioTransportRow extends StatelessWidget {
  static const realSideWidth = 48.0;
  static const realChapterIconSize = 26.0;
  static const realPlayIconSize = 34.0;
  static const realMidGap = 40.0;
  static const realFixedWidth = 208.0;

  final VoidCallback? onCatalog;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onPlayPause;
  final VoidCallback? onSleepTimer;
  final bool playing;
  final bool loading;
  final bool ready;
  final String? sleepLabel;
  final bool real;
  final bool bare;

  const AudioTransportRow({
    super.key,
    this.onCatalog,
    this.onPrevious,
    this.onNext,
    this.onPlayPause,
    this.onSleepTimer,
    this.playing = false,
    this.loading = false,
    this.ready = false,
    this.sleepLabel,
    this.real = false,
    this.bare = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final palette = AppleBooksPalette.of(context);
    final eink = AudioPageThemeScope.einkOf(context) || palette.eink;

    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = _middleGap(constraints.maxWidth);
        final sideWidth = real ? realSideWidth : 56.0;
        final labelGap = real ? 4.0 : 2.0;
        final labelColor = real ? theme.ink : palette.secondaryInk;
        return Row(
          children: [
            _LabeledIcon(
              icon: LucideIcons.list,
              label: '目录',
              onTap: onCatalog,
              theme: theme,
              palette: palette,
              eink: eink,
              width: sideWidth,
              gap: labelGap,
              labelColor: labelColor,
              showLabel: !bare,
            ),
            const Spacer(),
            _BareIcon(
              icon: CupertinoIcons.backward_end_fill,
              tooltip: '上一章',
              onTap: onPrevious,
              theme: theme,
              iconSize: real ? realChapterIconSize : 24,
              tight: real,
            ),
            SizedBox(width: gap),
            _playButton(palette, eink),
            SizedBox(width: gap),
            _BareIcon(
              icon: CupertinoIcons.forward_end_fill,
              tooltip: '下一章',
              onTap: onNext,
              theme: theme,
              iconSize: real ? realChapterIconSize : 24,
              tight: real,
            ),
            const Spacer(),
            _LabeledIcon(
              key: const Key('audio_sleep'),
              icon: CupertinoIcons.timer,
              label: sleepLabel ?? '定时',
              onTap: onSleepTimer,
              theme: theme,
              palette: palette,
              eink: eink,
              active: sleepLabel != null,
              width: sideWidth,
              gap: labelGap,
              labelColor: labelColor,
              showLabel: !bare,
            ),
          ],
        );
      },
    );
  }

  /// 播放键两侧的间距。真人模式固定 40dp；320dp 窄屏放不下时按剩余宽度
  /// 均分，避免 Row 溢出。
  double _middleGap(double width) {
    if (real) {
      return math.min(realMidGap, math.max(0.0, (width - realFixedWidth) / 2));
    }
    return ((width - 252) / 3).clamp(8.0, 40.0);
  }

  Widget _playButton(AppleBooksPalette palette, bool eink) {
    final fill = eink
        ? (ready ? Colors.black : Colors.white)
        : (ready ? palette.ctaFill : palette.secondarySurface);
    final fg = eink
        ? (ready ? Colors.white : Colors.black)
        : (ready ? palette.ctaOnFill : palette.tertiaryInk);

    return Semantics(
      button: true,
      child: SizedBox(
        key: const Key('audio_play'),
        width: 60,
        height: 60,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: fill,
            shape: CircleBorder(
              side: eink
                  ? const BorderSide(color: Colors.black, width: 1)
                  : ready
                  ? BorderSide.none
                  : BorderSide(color: palette.separator, width: 0.5),
            ),
            shadows: eink || !ready || palette.dark
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x26000000),
                      offset: Offset(0, 4),
                      blurRadius: 12,
                    ),
                  ],
          ),
          child: IconButton(
            tooltip: playing ? '暂停' : '播放',
            onPressed: ready ? onPlayPause : null,
            padding: EdgeInsets.zero,
            iconSize: 26,
            style: IconButton.styleFrom(
              foregroundColor: fg,
              disabledForegroundColor: fg,
              shape: const CircleBorder(),
            ),
            icon: loading && !playing
                ? SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: fg,
                    ),
                  )
                : Padding(
                    padding: EdgeInsets.only(left: playing ? 0 : 2),
                    child: Icon(
                      playing
                          ? CupertinoIcons.pause_fill
                          : CupertinoIcons.play_fill,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _BareIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final AudioPageTheme theme;
  final double iconSize;

  /// 真人模式使用 26dp 的紧凑点击盒；智能朗读保持原来的 IconButton 尺寸。
  final bool tight;

  const _BareIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    required this.theme,
    this.iconSize = 24,
    this.tight = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!tight) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        visualDensity: VisualDensity.compact,
        iconSize: iconSize,
        style: IconButton.styleFrom(
          foregroundColor: theme.ink,
          disabledForegroundColor: theme.line,
        ),
        icon: Icon(icon),
      );
    }
    return Tooltip(
      message: tooltip,
      child: HomePressable(
        semanticLabel: tooltip,
        onTap: onTap ?? () {},
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: iconSize,
          height: iconSize,
          child: Icon(
            icon,
            size: iconSize,
            color: onTap == null ? theme.line : theme.ink,
          ),
        ),
      ),
    );
  }
}

class _LabeledIcon extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final AudioPageTheme theme;
  final AppleBooksPalette palette;
  final bool eink;
  final bool active;
  final double width;
  final double gap;
  final Color? labelColor;
  final bool showLabel;

  const _LabeledIcon({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.theme,
    required this.palette,
    required this.eink,
    this.active = false,
    this.width = 56,
    this.gap = 2,
    this.labelColor,
    this.showLabel = true,
  });

  @override
  Widget build(BuildContext context) {
    final activeColor = eink ? Colors.black : palette.accentText;
    return Tooltip(
      message: label,
      child: HomePressable(
        semanticLabel: label,
        onTap: onTap ?? () {},
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 23, color: active ? activeColor : theme.ink),
              if (showLabel) ...[
                SizedBox(height: gap),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: active
                        ? activeColor
                        : (labelColor ?? palette.secondaryInk),
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 官方封面卡的整体：12dp 圆角、正方形封面、底部渐变 + 两行页脚，
