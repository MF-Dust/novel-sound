part of '../audio_sections.dart';

/// Book details sheet: thumbnail, title, author, summary and a related work.
class AudioIntroCard extends StatefulWidget {
  final String cover;
  final String title;
  final String author;
  final List<String> meta;
  final String summary;
  final RelatedWork? related;
  final void Function(RelatedWork work)? onOpenRelated;

  const AudioIntroCard({
    super.key,
    this.cover = '',
    required this.title,
    this.author = '',
    this.meta = const [],
    this.summary = '',
    this.related,
    this.onOpenRelated,
  });

  @override
  State<AudioIntroCard> createState() => _AudioIntroCardState();
}

class _AudioIntroCardState extends State<AudioIntroCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = AudioPageThemeScope.of(context);
    final related = widget.related;
    final summary = widget.summary.isEmpty ? '暂无简介' : widget.summary;
    return ColoredBox(
      color: theme.card,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _header(theme),
            const SizedBox(height: 10),
            Divider(height: 1, color: theme.line.withValues(alpha: 0.7)),
            const SizedBox(height: 10),
            Text(
              '简介',
              style: TextStyle(
                color: theme.muted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              summary,
              key: const Key('audio_intro_summary'),
              maxLines: _expanded ? 40 : 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.ink, fontSize: 13, height: 1.6),
            ),
            if (summary.length > 60)
              GestureDetector(
                key: const Key('audio_intro_more'),
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _expanded ? '收起' : '展开',
                    style: TextStyle(
                      color: theme.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            if (related != null) ...[
              const SizedBox(height: 10),
              HomePressable(
                key: const Key('audio_intro_related'),
                semanticLabel: '${related.label}：${related.title}',
                onTap: () => widget.onOpenRelated?.call(related),
                borderRadius: BorderRadius.circular(8),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: SizedBox(
                        width: 28,
                        height: 40,
                        child: related.cover.isEmpty
                            ? ColoredBox(
                                color: theme.card,
                                child: Icon(
                                  LucideIcons.book,
                                  size: 14,
                                  color: theme.muted,
                                ),
                              )
                            : Image.network(
                                related.cover,
                                fit: BoxFit.cover,
                                cacheWidth: 64,
                                errorBuilder: (context, _, _) => ColoredBox(
                                  color: theme.card,
                                  child: Icon(
                                    LucideIcons.book,
                                    size: 14,
                                    color: theme.muted,
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            related.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: theme.ink,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            related.label,
                            style: TextStyle(color: theme.muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      LucideIcons.chevron_right,
                      size: 14,
                      color: theme.muted,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 简介卡的头部：缩略图 + 书名 + 作者 + 元信息。
  Widget _header(AudioPageTheme theme) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            width: 36,
            height: 54,
            child: _CoverImage(
              url: widget.cover,
              placeholder: theme.card,
              iconColor: theme.muted,
            ),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                key: const Key('audio_intro_title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
              if (widget.author.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  widget.author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.muted, fontSize: 12),
                ),
              ],
              if (widget.meta.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  widget.meta.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: theme.muted, fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
