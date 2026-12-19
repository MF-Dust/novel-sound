/// Replies to a book review, from `/api/v1/comments/{id}/replies`.
///
/// The endpoint requires all three of `comment_id`, `group_id` and `book_id`;
/// omitting any of them answers 400. Each entry nests its body under `Common`
/// (capital C), like the paragraph-comment service.
///
/// Note: why replies need a separate call — see
/// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
library;

import 'comment_image.dart';
import 'value_guards.dart';

class CommentReply {
  const CommentReply({
    this.id = '',
    this.text = '',
    this.imageUrls = const [],
    this.userName = '',
    this.userAvatar = '',
    this.replyToUserName = '',
    this.subReplies = const [],
    this.diggCount = 0,
    this.createdAt,
  });

  final String id;
  final String text;
  final List<String> imageUrls;
  final String userName;
  final String userAvatar;
  final String replyToUserName;
  final List<CommentReply> subReplies;
  final int diggCount;
  final DateTime? createdAt;

  bool get isEmpty =>
      text.trim().isEmpty && imageUrls.isEmpty && subReplies.isEmpty;

  /// Relative publish time, matching the review list.
  String relativeTime({DateTime? now}) {
    final created = createdAt;
    if (created == null) return '';
    final seconds = (now ?? DateTime.now()).difference(created).inSeconds;
    if (seconds < 60) return '刚刚';
    if (seconds < 3600) return '${seconds ~/ 60}分钟前';
    if (seconds < 86400) return '${seconds ~/ 3600}小时前';
    if (seconds < 86400 * 30) return '${seconds ~/ 86400}天前';
    if (seconds < 86400 * 365) return '${seconds ~/ (86400 * 30)}个月前';
    return '${seconds ~/ (86400 * 365)}年前';
  }

  static CommentReply? fromRaw(dynamic raw, {int depth = 0}) {
    if (raw is! Map) return null;
    final common = raw['Common'] ?? raw['common'];
    if (common is! Map) return null;
    final content = common['content'];
    final contentMap = content is Map ? content : const {};
    final text = _string(contentMap['text']);
    final imageList = contentMap['image_data_list'];
    final imageUrls = parseCommentImageUrls(
      imageList is Map
          ? imageList['image_data']
          : (contentMap['image_url'] ?? imageList),
    );

    final subReplies = <CommentReply>[];
    if (depth < 2 && raw['sub_reply'] is List) {
      for (final entry in raw['sub_reply'] as List) {
        final child = fromRaw(entry, depth: depth + 1);
        if (child != null) subReplies.add(child);
      }
    }

    if (text.isEmpty && imageUrls.isEmpty && subReplies.isEmpty) return null;
    final user = common['user_info'];
    final userMap = user is Map ? user : const {};
    final base = userMap['base_info'];
    final baseMap = base is Map ? base : const {};
    final stat = raw['stat'];
    final statMap = stat is Map ? stat : const {};
    return CommentReply(
      id: _string(raw['reply_id']),
      text: text,
      imageUrls: imageUrls,
      userName: _firstNonEmpty([
        baseMap['user_name'],
        baseMap['nick_name'],
        userMap['user_name'],
      ]),
      userAvatar: _firstNonEmpty([
        baseMap['user_avatar'],
        baseMap['expand_user_avatar'],
        userMap['user_avatar'],
      ]),
      replyToUserName: _replyToUserName(raw['reply_to_user_info']),
      subReplies: List.unmodifiable(subReplies),
      diggCount: _int(statMap['digg_count']),
      createdAt: _timestamp(common['create_timestamp']),
    );
  }
}

String _replyToUserName(dynamic raw) {
  if (raw is! Map || raw.isEmpty) return '';
  final base = raw['base_info'];
  final user = raw['user_info'];
  final nestedBase = user is Map ? user['base_info'] : null;
  return _firstNonEmpty([
    if (base is Map) base['user_name'],
    if (base is Map) base['nick_name'],
    if (nestedBase is Map) nestedBase['user_name'],
    if (nestedBase is Map) nestedBase['nick_name'],
    raw['user_name'],
    raw['nick_name'],
  ]);
}

String _firstNonEmpty(Iterable<dynamic> candidates) {
  for (final value in candidates) {
    final text = _string(value);
    if (text.isNotEmpty) return text;
  }
  return '';
}

/// A page of replies plus whether more remain.
class CommentReplyPage {
  const CommentReplyPage({
    this.replies = const [],
    this.totalCount = 0,
    this.hasMore = false,
    this.cursor = '',
  });

  static const empty = CommentReplyPage();

  final List<CommentReply> replies;
  final int totalCount;
  final bool hasMore;
  final String cursor;

  bool get isEmpty => replies.isEmpty;
  bool get isNotEmpty => replies.isNotEmpty;

  String get headerLabel => totalCount > 0 ? '共 $totalCount 条回复' : '回复';

  static CommentReplyPage fromPayload(Map<String, dynamic> payload) {
    final code = payload['code'];
    if (code != null && code != 0 && code != 200) return empty;
    final data = payload['data'];
    if (data is! Map) return empty;
    final replies = <CommentReply>[];
    final raw = data['reply_list'];
    if (raw is List) {
      for (final entry in raw) {
        final reply = CommentReply.fromRaw(entry);
        if (reply != null) replies.add(reply);
      }
    }
    // 小说新接口使用 comment_list_info，旧接口使用 common_list_info。
    final info = data['common_list_info'] ?? data['comment_list_info'];
    final infoMap = info is Map ? info : const {};
    return CommentReplyPage(
      replies: List.unmodifiable(replies),
      totalCount: _int(infoMap['total']),
      hasMore: infoMap['has_more'] == true,
      cursor: _string(infoMap['cursor']),
    );
  }
}

String _string(dynamic value) => value == null ? '' : '$value'.trim();

int _int(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : 0;
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

/// Seconds upstream; milliseconds tolerated.
DateTime? _timestamp(dynamic value) {
  final raw = value is int ? value : int.tryParse('$value');
  if (raw == null || raw <= 0) return null;
  final milliseconds = raw > 100000000000 ? raw : raw * 1000;
  if (milliseconds > kMaxJsDateMs) return null;
  return DateTime.fromMillisecondsSinceEpoch(milliseconds);
}
