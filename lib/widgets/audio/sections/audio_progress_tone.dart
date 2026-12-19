part of '../audio_sections.dart';

/// `layout/bjg.xml`: 24dp 后退/前进图标夹一条 2dip 细轨。
///
/// 官方默认不在这行放时间文字——带左右时间的那套（`fud`）在 7.0.9.32 里是
/// `visibility="gone"` 的备用变体，时长信息由页头与拖动标签承担。
class AudioProgressRow extends StatelessWidget {
  final Duration position;
  final Duration duration;
  final double? preview;
  final bool enabled;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final VoidCallback? onBack15;
  final VoidCallback? onForward15;

  const AudioProgressRow({
    super.key,
    required this.position,
    required this.duration,
    this.preview,
    this.enabled = true,
    this.onChanged,
    this.onChangeEnd,
    this.onBack15,
    this.onForward15,
  });

  static String time(Duration value) => formatPlaybackTime(value);

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final maximum = duration.inMilliseconds.toDouble();
    final value = (preview ?? position.inMilliseconds.toDouble()).clamp(
      0.0,
      maximum > 0 ? maximum : 1.0,
    );
    final active = enabled && maximum > 0;
    return Row(
      children: [
        _SkipIcon(
          icon: LucideIcons.rotate_ccw,
          tooltip: '后退15秒',
          onTap: onBack15,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              activeTrackColor: palette.accentText,
              inactiveTrackColor: palette.separator,
              thumbColor: palette.accentText,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4.5),
            ),
            child: Slider(
              key: const ValueKey('audio-seek'),
              value: value,
              max: maximum > 0 ? maximum : 1,
              label: time(Duration(milliseconds: value.round())),
              onChanged: active ? onChanged : null,
              onChangeEnd: active ? onChangeEnd : null,
            ),
          ),
        ),
        _SkipIcon(
          icon: LucideIcons.rotate_cw,
          tooltip: '前进15秒',
          onTap: onForward15,
        ),
      ],
    );
  }
}

class _SkipIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  const _SkipIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      iconSize: 24,
      style: IconButton.styleFrom(
        foregroundColor: palette.secondaryInk,
        disabledForegroundColor: palette.separator,
      ),
      icon: Icon(icon),
    );
  }
}

/// Official two-card voice area: the left card lists the selectable voices
/// (智能朗读 / 真人讲书) and the right card is the 边听边读 entry.
class AudioToneSection extends StatelessWidget {
  final String title;
  final List<AudioTone> tones;
  final String selectedId;
  final String currentChapterTitle;
  final ValueChanged<AudioTone> onSelect;
  final VoidCallback onReadAlong;
  final VoidCallback? onShowVoices;

  const AudioToneSection({
    super.key,
    this.title = '智能朗读',
    required this.tones,
    required this.selectedId,
    required this.currentChapterTitle,
    required this.onSelect,
    required this.onReadAlong,
    this.onShowVoices,
  });

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final headerHeight = textScaler.scale(15) * 1.5 + 8;
    // 官方片内是 15sp 标题 + 12.5sp 副标题，外加 10/8 内边距与 4dp 间距。
    final chipHeight = math.max(
      64.0,
      textScaler.scale(15) * 1.3 + textScaler.scale(12.5) * 1.3 + 30,
    );
    // 左卡是「标题 + 音色片」，右卡是「标题 + 两行章节名」，两者都要装得下。
    final cardHeight = math.max(
      116.0,
      math.max(
        16 + headerHeight + 4 + chipHeight,
        16 + headerHeight + 8 + textScaler.scale(13) * 1.5 * 2,
      ),
    );
    final ordered = [...tones];
    // 选中的音色排最前，当前生效的选择一眼可见。
    ordered.sort((a, b) {
      if (a.id == selectedId) return -1;
      if (b.id == selectedId) return 1;
      return 0;
    });
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 237,
          child: _AudioSectionCard(
            height: cardHeight,
            headerKey: const Key('audio-voice'),
            semanticLabel: '选择音色',
            title: title,
            onHeader: onShowVoices,
            body: ordered.isEmpty
                ? const _EmptyTones()
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        for (var i = 0; i < ordered.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          AudioToneChip(
                            tone: ordered[i],
                            height: chipHeight,
                            selected: ordered[i].id == selectedId,
                            onTap: () => onSelect(ordered[i]),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          flex: 133,
          child: _AudioSectionCard(
            height: cardHeight,
            headerKey: const Key('audio_read_along'),
            semanticLabel: '边听边读',
            title: '边听边读',
            onHeader: onReadAlong,
            body: _ReadAlongBody(title: currentChapterTitle),
          ),
        ),
      ],
    );
  }
}

/// 音色区里两张并排卡片的共同外壳：卡面 `theme.card`、12dp 圆角、
/// 一行「标题 + chevron」表头。
class _AudioSectionCard extends StatelessWidget {
  final double height;
  final Key headerKey;
  final String semanticLabel;
  final String title;
  final VoidCallback? onHeader;
  final Widget body;

  const _AudioSectionCard({
    required this.height,
    required this.headerKey,
    required this.semanticLabel,
    required this.title,
    required this.onHeader,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      decoration: BoxDecoration(
        color: theme.card,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          HomePressable(
            key: headerKey,
            semanticLabel: semanticLabel,
            onTap: onHeader ?? () {},
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(LucideIcons.chevron_right, size: 13, color: theme.muted),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _EmptyTones extends StatelessWidget {
  const _EmptyTones();

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '暂无可选音色',
          style: TextStyle(color: theme.muted, fontSize: 12),
        ),
      ),
    );
  }
}

/// 「边听边读」卡里那两行章节名。
class _ReadAlongBody extends StatelessWidget {
  final String title;

  const _ReadAlongBody({required this.title});

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
      child: Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: theme.ink,
          fontSize: 13,
          height: 1.35,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
