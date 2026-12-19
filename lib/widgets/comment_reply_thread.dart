import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/comment_reply.dart';
import 'comment_emoji.dart';
import 'comment_images.dart';
import 'copyable_text.dart';
import 'heif_image_provider.dart';

/// Where a reply thread is rendered; each variant keeps its original look.
enum CommentReplyVariant { detail, reader }

/// Shared reply list for book reviews (detail page) and paragraph ideas
/// (reader sheet). Visuals are pixel-identical to the former private copies.
class CommentReplyThread extends StatelessWidget {
  final CommentReplyPage page;
  final CommentReplyVariant variant;
  final Color textColor;
  final Color mutedColor;

  /// Detail page only: list background, border and avatar fill.
  final Color? surfaceColor;
  final Color? softColor;
  final Color? lineColor;

  const CommentReplyThread({
    super.key,
    required this.page,
    required this.variant,
    required this.textColor,
    required this.mutedColor,
    this.surfaceColor,
    this.softColor,
    this.lineColor,
  });

  bool get _detail => variant == CommentReplyVariant.detail;

  @override
  Widget build(BuildContext context) {
    if (page.isEmpty) {
      if (!_detail) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '暂无回复',
          style: TextStyle(color: mutedColor, fontSize: 11.5),
        ),
      );
    }
    final more = page.hasMore
        ? Padding(
            padding: EdgeInsets.only(top: _detail ? 6 : 4),
            child: Text(
              '仅显示部分回复',
              style: TextStyle(
                color: mutedColor,
                fontSize: _detail ? 11 : 11.5,
              ),
            ),
          )
        : null;
    return Container(
      margin: _detail ? const EdgeInsets.only(top: 10) : null,
      padding: _detail
          ? const EdgeInsets.fromLTRB(12, 4, 12, 10)
          : const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: _detail ? softColor : mutedColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(_detail ? 10 : 8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_detail) const SizedBox(height: 6),
          for (final reply in page.replies)
            _ReplyTile(thread: this, reply: reply),
          ?more,
        ],
      ),
    );
  }
}

class _ReplyTile extends StatelessWidget {
  final CommentReplyThread thread;
  final CommentReply reply;
  final bool nested;

  const _ReplyTile({
    required this.thread,
    required this.reply,
    this.nested = false,
  });

  @override
  Widget build(BuildContext context) {
    final detail = thread._detail;
    final muted = thread.mutedColor;
    final time = reply.relativeTime();
    final name = reply.userName.isEmpty ? '读者' : reply.userName;
    final bodyText = reply.replyToUserName.isNotEmpty
        ? '回复 @${reply.replyToUserName}：${reply.text}'
        : reply.text;
    final size = nested ? 18.0 : 22.0;

    final avatar = detail
        ? CommentAvatar(
            url: reply.userAvatar,
            size: size,
            decodeSize: 48,
            background: thread.surfaceColor ?? muted.withValues(alpha: 0.12),
            iconColor: muted,
            iconSize: nested ? 10 : 11,
          )
        : CommentAvatar(
            key: ValueKey('reader_reply_avatar_${reply.id}'),
            url: reply.userAvatar,
            size: size,
            background: muted.withValues(alpha: 0.12),
            iconColor: muted,
            iconSize: size * 0.56,
            lowFilter: true,
          );

    final List<Widget> content;
    if (detail) {
      content = [
        Row(
          children: [
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: muted,
                  fontSize: nested ? 11 : 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (time.isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(time, style: TextStyle(color: muted, fontSize: 11)),
            ],
          ],
        ),
        const SizedBox(height: 3),
        if (bodyText.isNotEmpty)
          CopyableText(
            bodyText,
            child: CommentEmojiText(
              key: ValueKey('detail_reply_text_${reply.id}'),
              text: bodyText,
              style: TextStyle(
                color: thread.textColor,
                fontSize: nested ? 12 : 12.5,
                height: 1.55,
              ),
            ),
          ),
      ];
    } else {
      final fontSize = nested ? 12.5 : 13.5;
      content = [
        RichText(
          text: TextSpan(
            style: TextStyle(
              color: thread.textColor,
              fontSize: fontSize,
              height: 1.4,
            ),
            children: [
              TextSpan(
                text: name,
                style: TextStyle(color: muted, fontWeight: FontWeight.w600),
              ),
              if (time.isNotEmpty)
                TextSpan(
                  text: '  $time',
                  style: TextStyle(color: muted, fontSize: 11.5),
                ),
              // Image-only replies would otherwise leave a blank line.
              if (bodyText.isNotEmpty)
                ...commentEmojiSpans('\n$bodyText', fontSize: fontSize),
            ],
          ),
        ),
      ];
    }

    return Padding(
      padding: EdgeInsets.only(
        top: detail ? (nested ? 5 : 6) : (nested ? 3 : 4),
        bottom: nested ? 2 : (detail ? 6 : 4),
        left: nested ? (detail ? 10 : 12) : 0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          avatar,
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ...content,
                if (reply.imageUrls.isNotEmpty) ...[
                  if (!detail)
                    const SizedBox(height: 6)
                  else if (bodyText.isNotEmpty)
                    const SizedBox(height: 8),
                  CommentImages(imageUrls: reply.imageUrls),
                ],
                for (final sub in reply.subReplies)
                  _ReplyTile(thread: thread, reply: sub, nested: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Round network avatar with a person-glyph fallback.
class CommentAvatar extends StatelessWidget {
  final String url;
  final double size;

  /// Fixed decode size; null decodes at size × devicePixelRatio.
  final int? decodeSize;
  final Color background;
  final Color iconColor;
  final double iconSize;
  final bool lowFilter;

  const CommentAvatar({
    super.key,
    required this.url,
    required this.size,
    this.decodeSize,
    required this.background,
    required this.iconColor,
    required this.iconSize,
    this.lowFilter = false,
  });

  Widget _fallback() => ColoredBox(
    color: background,
    child: Icon(LucideIcons.user, size: iconSize, color: iconColor),
  );

  @override
  Widget build(BuildContext context) {
    final decode =
        decodeSize ?? (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipOval(
      child: SizedBox.square(
        dimension: size,
        child: url.isEmpty
            ? _fallback()
            : Image(
                image: cachedNetworkImageProvider(
                  url,
                  maxWidth: decode,
                  maxHeight: decode,
                ),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                filterQuality: lowFilter
                    ? FilterQuality.low
                    : FilterQuality.medium,
                frameBuilder: (context, child, frame, _) =>
                    frame == null ? _fallback() : child,
                errorBuilder: (context, _, _) => _fallback(),
              ),
      ),
    );
  }
}

/// Shows a reply composer dialog for a book review or paragraph comment and
/// properly disposes its [TextEditingController] when the dialog closes.
Future<String?> showCommentReplyDialog(
  BuildContext context, {
  required String title,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _CommentReplyDialog(title: title),
  );
}

class _CommentReplyDialog extends StatefulWidget {
  const _CommentReplyDialog({required this.title});

  final String title;

  @override
  State<_CommentReplyDialog> createState() => _CommentReplyDialogState();
}

class _CommentReplyDialogState extends State<_CommentReplyDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 2000,
        maxLines: 4,
        decoration: const InputDecoration(hintText: '写下你的回复'),
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('发表'),
        ),
      ],
    );
  }
}
