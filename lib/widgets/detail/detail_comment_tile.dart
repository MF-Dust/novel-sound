import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/book_comment.dart';
import '../../models/comment_reply.dart';
import '../comment_emoji.dart';
import '../comment_images.dart';
import '../copyable_text.dart';
import '../heif_image_provider.dart';
import '../home/home_design.dart';
import 'detail_sections.dart';

/// Loads the replies to one review.
///
/// Note: 回复体在大写 `Common` 下、三个 id 均必填，且按需懒加载 — 见
/// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
typedef ReviewReplyLoader = Future<CommentReplyPage> Function(String commentId);

/// 点赞回调：返回是否提交成功。null 时点赞只显示计数（离线/测试注入）。
typedef CommentLikeHandler =
    Future<bool> Function(String objectId, {required bool liked});

/// 回复发表回调：返回是否提交成功。
typedef CommentReplyHandler = Future<bool> Function(String text);

class DetailCommentTile extends StatefulWidget {
  final BookComment comment;
  final ReviewReplyLoader? replyLoader;
  final CommentLikeHandler? likeHandler;
  final CommentReplyHandler? replyHandler;

  const DetailCommentTile({
    super.key,
    required this.comment,
    this.replyLoader,
    this.likeHandler,
    this.replyHandler,
  });

  @override
  State<DetailCommentTile> createState() => _DetailCommentTileState();
}

class _DetailCommentTileState extends State<DetailCommentTile> {
  CommentReplyPage? _replies;
  bool _loading = false;
  bool _failed = false;
  bool _liked = false;
  bool _liking = false;

  Future<void> _toggleLike() async {
    final handler = widget.likeHandler;
    if (handler == null || _liking || widget.comment.id.isEmpty) return;
    setState(() => _liking = true);
    final ok = await handler(widget.comment.id, liked: !_liked);
    if (!mounted) return;
    setState(() {
      _liking = false;
      if (ok) _liked = !_liked;
    });
    if (!ok) _toast('点赞失败，请确认已登录番茄账号');
  }

  Future<void> _askReply() async {
    final handler = widget.replyHandler;
    if (handler == null) return;
    final text = await showDialog<String>(
      context: context,
      builder: (context) {
        final controller = TextEditingController();
        return AlertDialog(
          title: const Text('回复这条书评'),
          content: TextField(
            controller: controller,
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
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('发表'),
            ),
          ],
        );
      },
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    final ok = await handler(text.trim());
    if (!mounted) return;
    _toast(ok ? '回复已发表' : '发表失败，请确认已登录番茄账号');
    if (ok) {
      setState(() => _replies = null);
      await _toggle();
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  /// Replies load on first tap: a review list is long, and most reviews are
  /// never expanded.
  Future<void> _toggle() async {
    if (_loading) return;
    if (_replies != null) {
      setState(() => _replies = null);
      return;
    }
    final loader = widget.replyLoader;
    if (loader == null) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await loader(widget.comment.id);
      if (!mounted) return;
      // 上游在错误命名空间里回的是 200 + 空列表 + total 0。这时把「回复」数改写成 0
      // 会让人以为这条书评没有回复，所以保留列表自带的计数，并按失败处理（可重试）。
      final emptyButClaimed = page.isEmpty && widget.comment.replyCount > 0;
      setState(() {
        _replies = emptyButClaimed ? null : page;
        _failed = emptyButClaimed;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final comment = widget.comment;
    final time = comment.relativeTime();
    final readLabel = comment.readDurationLabel;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _avatar(palette),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            comment.userName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.ink,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (comment.score > 0) ...[
                          const SizedBox(width: 8),
                          DetailStarRow(stars: comment.stars, size: 10),
                        ],
                      ],
                    ),
                    if (time.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        time,
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: 11,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (readLabel.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              readLabel,
              style: TextStyle(color: palette.muted, fontSize: 11, height: 1.3),
            ),
          ],
          const SizedBox(height: 6),
          if (comment.text.isNotEmpty)
            // #477：书评正文可长按选中复制；表情句仍交给 CommentEmojiText 渲染。
            CopyableText(
              comment.text,
              child: CommentEmojiText(
                key: ValueKey('detail_review_text_${comment.id}'),
                text: comment.text,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 13.5,
                  height: 1.65,
                ),
              ),
            ),
          if (comment.imageUrls.isNotEmpty) ...[
            if (comment.text.isNotEmpty) const SizedBox(height: 8),
            CommentImages(imageUrls: comment.imageUrls),
          ],
          if (comment.diggCount > 0 ||
              comment.replyCount > 0 ||
              widget.likeHandler != null ||
              widget.replyHandler != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                _likeButton(palette, comment),
                if (comment.diggCount > 0 && comment.replyCount > 0)
                  const SizedBox(width: 16),
                if (comment.replyCount > 0) _replyToggle(palette, comment),
                if (widget.replyHandler != null) ...[
                  const SizedBox(width: 16),
                  HomePressable(
                    key: ValueKey('detail_reply_write_${comment.id}'),
                    semanticLabel: '回复这条书评',
                    onTap: () => unawaited(_askReply()),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.reply,
                            size: 13,
                            color: palette.muted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '回复',
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
          if (_failed) ...[
            const SizedBox(height: 8),
            Text(
              '回复加载失败',
              key: ValueKey('detail_reply_error_${comment.id}'),
              style: TextStyle(color: palette.muted, fontSize: 11.5),
            ),
          ],
          if (_replies case final CommentReplyPage loaded)
            _ReplyList(
              key: ValueKey('detail_replies_${comment.id}'),
              page: loaded,
            ),
        ],
      ),
    );
  }

  Widget _likeButton(HomePalette palette, BookComment comment) {
    final canLike = widget.likeHandler != null && comment.id.isNotEmpty;
    final count = comment.diggCount + (_liked ? 1 : 0);
    final color = _liked ? palette.accentText : palette.muted;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          LucideIcons.thumbs_up,
          size: 13,
          color: color,
        ),
        const SizedBox(width: 4),
        Text(
          count > 0 ? '$count' : '点赞',
          style: TextStyle(color: color, fontSize: 11.5),
        ),
      ],
    );
    if (!canLike && comment.diggCount == 0) return const SizedBox.shrink();
    if (!canLike) return row;
    return HomePressable(
      key: ValueKey('detail_like_${comment.id}'),
      semanticLabel: _liked ? '取消点赞' : '点赞',
      onTap: () => unawaited(_toggleLike()),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: _liking
            ? SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.muted,
                ),
              )
            : row,
      ),
    );
  }

  /// 26dp reviewer avatar; falls back to a neutral person glyph.
  Widget _avatar(HomePalette palette) => _CommentAvatar(
    url: widget.comment.userAvatar,
    dimension: 26,
    decodeSize: 56,
    backgroundColor: palette.soft,
    iconColor: palette.muted,
    iconSize: 14,
  );

  /// `回复 N` doubles as the expand/collapse control, so the count the official
  /// page shows becomes the way to read them.
  Widget _replyToggle(HomePalette palette, BookComment comment) {
    final open = _replies != null;
    final canOpen = widget.replyLoader != null;
    final label = _replies?.totalCount ?? comment.replyCount;
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(LucideIcons.message_circle, size: 13, color: palette.muted),
        const SizedBox(width: 4),
        Text(
          canOpen ? '回复 $label' : '$label',
          style: TextStyle(color: palette.muted, fontSize: 11.5),
        ),
        if (canOpen) ...[
          const SizedBox(width: 2),
          Icon(
            open ? LucideIcons.chevron_up : LucideIcons.chevron_down,
            size: 13,
            color: palette.muted,
          ),
        ],
      ],
    );
    if (!canOpen) return row;
    return HomePressable(
      key: ValueKey('detail_reply_toggle_${comment.id}'),
      semanticLabel: open ? '收起回复' : '查看 $label 条回复',
      onTap: () => unawaited(_toggle()),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: _loading
            ? SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.muted,
                ),
              )
            : row,
      ),
    );
  }
}

/// Replies to one review, indented under it.
class _ReplyList extends StatelessWidget {
  final CommentReplyPage page;

  const _ReplyList({super.key, required this.page});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    if (page.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          '暂无回复',
          style: TextStyle(color: palette.muted, fontSize: 11.5),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      decoration: BoxDecoration(
        color: palette.soft,
        borderRadius: BorderRadius.circular(10),
        border: palette.eink ? Border.all(color: palette.line) : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 6),
          for (final reply in page.replies) _ReplyTile(reply: reply),
          if (page.hasMore)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '仅显示部分回复',
                style: TextStyle(color: palette.muted, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

class _CommentAvatar extends StatelessWidget {
  final String url;
  final double dimension;
  final int decodeSize;
  final Color backgroundColor;
  final Color iconColor;
  final double iconSize;

  const _CommentAvatar({
    required this.url,
    required this.dimension,
    required this.decodeSize,
    required this.backgroundColor,
    required this.iconColor,
    required this.iconSize,
  });

  Widget _fallback() => ColoredBox(
    color: backgroundColor,
    child: Icon(LucideIcons.user, size: iconSize, color: iconColor),
  );

  @override
  Widget build(BuildContext context) => ClipOval(
    child: SizedBox.square(
      dimension: dimension,
      child: url.isEmpty
          ? _fallback()
          : Image(
              image: cachedNetworkImageProvider(
                url,
                maxWidth: decodeSize,
                maxHeight: decodeSize,
              ),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, _) =>
                  frame == null ? _fallback() : child,
              errorBuilder: (context, _, _) => _fallback(),
            ),
    ),
  );
}

class _ReplyTile extends StatelessWidget {
  final CommentReply reply;
  final bool nested;

  const _ReplyTile({required this.reply, this.nested = false});

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final time = reply.relativeTime();
    final avatarDim = nested ? 18.0 : 22.0;
    final bodyText = reply.replyToUserName.isNotEmpty
        ? '回复 @${reply.replyToUserName}：${reply.text}'
        : reply.text;
    return Padding(
      padding: EdgeInsets.only(
        top: nested ? 5 : 6,
        bottom: nested ? 2 : 6,
        left: nested ? 10 : 0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CommentAvatar(
            url: reply.userAvatar,
            dimension: avatarDim,
            decodeSize: 48,
            backgroundColor: palette.surface,
            iconColor: palette.muted,
            iconSize: nested ? 10 : 11,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        reply.userName.isEmpty ? '读者' : reply.userName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.muted,
                          fontSize: nested ? 11 : 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (time.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Text(
                        time,
                        style: TextStyle(color: palette.muted, fontSize: 10.5),
                      ),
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
                        color: palette.ink,
                        fontSize: nested ? 12 : 12.5,
                        height: 1.55,
                      ),
                    ),
                  ),
                if (reply.imageUrls.isNotEmpty) ...[
                  if (bodyText.isNotEmpty) const SizedBox(height: 8),
                  CommentImages(imageUrls: reply.imageUrls),
                ],
                if (reply.subReplies.isNotEmpty)
                  for (final sub in reply.subReplies)
                    _ReplyTile(reply: sub, nested: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
