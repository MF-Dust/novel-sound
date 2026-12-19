part of 'fanqie_account_service.dart';

/// Thrown when a sync needs an official session but the persisted WebView
/// login is absent or has expired.
class FanqieNotLoggedInException implements Exception {
  const FanqieNotLoggedInException();

  @override
  String toString() => '尚未登录番茄账号';
}

/// 站内登录（发码/验证码登录）的结果：成功或一句给用户看的原因及风控字段。
@immutable
class FanqieLoginResult {
  const FanqieLoginResult.success()
    : error = null,
      errorCode = null,
      captcha = null,
      verifyConf = null,
      cancelToken = null;
  const FanqieLoginResult.failure(
    this.error, {
    this.errorCode,
    this.captcha,
    this.verifyConf,
    this.cancelToken,
  });

  final String? error;

  /// 上游 passport 错误码（例如 1101 图形验证码、2046 二次验证、1075 注销冷静期）。
  final int? errorCode;

  /// 上游返回的图形验证码 base64 字符串。
  final String? captcha;

  /// 上游返回的二次验证配置 JSON（error_code == 2046）。
  final String? verifyConf;

  /// 注销冷静期账号恢复凭证（error_code == 1075）。
  final String? cancelToken;

  bool get ok => error == null;
  bool get needsCaptcha =>
      errorCode == 1101 || (captcha != null && captcha!.isNotEmpty);
  bool get needsSecondaryVerify =>
      errorCode == 2046 || (verifyConf != null && verifyConf!.isNotEmpty);
  bool get accountCancelling =>
      errorCode == 1075 || (cancelToken != null && cancelToken!.isNotEmpty);
}

/// 当前登录用户在番茄的公开身份：昵称与头像。
///
/// 只保留「我的」页顶部需要展示的两项；余额、会员状态等属于账号页，不在这里
/// 缓存。字段名沿用上游 `UserBaseInfo`（`user_name` / `user_avatar`）。
@immutable
class FanqieAccountIdentity {
  const FanqieAccountIdentity({required this.name, this.avatarUrl});

  final String name;
  final String? avatarUrl;

  bool get isEmpty => name.isEmpty && (avatarUrl ?? '').isEmpty;

  static FanqieAccountIdentity? fromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! Map) return null;
    final name = (data['user_name'] ?? '').toString().trim();
    // 头像优先用 expand_user_avatar（原图），回退到 user_avatar。
    final avatar = (data['expand_user_avatar'] ?? data['user_avatar'] ?? '')
        .toString()
        .trim();
    if (name.isEmpty && avatar.isEmpty) return null;
    return FanqieAccountIdentity(
      name: name,
      avatarUrl: avatar.isEmpty ? null : avatar,
    );
  }
}

/// 新建分组的结果：成功带 id，失败带上游原话。
class FanqieFolderResult {
  const FanqieFolderResult.success(String this.id) : error = null;
  const FanqieFolderResult.failure(String this.error) : id = null;

  final String? id;
  final String? error;

  bool get ok => id != null;
}

/// 番茄书架的一个分组。
class FanqieFolder {
  const FanqieFolder({
    required this.id,
    required this.name,
    required this.itemCount,
  });

  final String id;
  final String name;
  final int itemCount;

  static List<FanqieFolder> listFromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! Map) return const [];
    final folders = data['folders'];
    if (folders is! List) return const [];
    return [
      for (final raw in folders)
        if (raw is Map)
          if (int.tryParse('${raw['folder_id'] ?? ''}') case final id?)
            FanqieFolder(
              id: '$id',
              name: '${raw['folder_name'] ?? ''}'.trim(),
              itemCount: int.tryParse('${raw['item_count'] ?? 0}') ?? 0,
            ),
    ];
  }
}

/// 一次推送的结果：成功新增/移除/改分组的条数。
class FanqiePushResult {
  const FanqiePushResult(this.added, this.removed, this.grouped);

  final int added;
  final int removed;
  final int grouped;

  bool get isEmpty => added == 0 && removed == 0 && grouped == 0;

  @override
  String toString() => '新增 $added · 移除 $removed · 分组 $grouped';
}

/// One completed pull from the official account.
class FanqieSyncSummary {
  const FanqieSyncSummary({
    required this.shelf,
    required this.history,
    required this.books,
    required this.matched,
    required this.unresolved,
    required this.shelfSourceFailed,
    required this.finishedAt,
    this.groups = 0,
    this.groupAssignments = 0,
    this.removed = 0,
  });

  /// Shelf records added or refreshed locally.
  final int shelf;

  /// Previously synced remote shelf entries removed locally.
  final int removed;

  /// History records written or updated locally.
  final int history;

  /// Books the capture parsed, including history-only books.
  final int books;

  /// Imported positions matched to a local chapter.
  final int matched;

  /// Positions kept by id because the directory could not resolve them.
  final int unresolved;

  /// True when the shelf endpoint failed; the sync then only merged history.
  final bool shelfSourceFailed;

  final DateTime finishedAt;
  final int groups;
  final int groupAssignments;

  Map<String, dynamic> toJson() => {
    'shelf': shelf,
    'removed': removed,
    'groups': groups,
    'groupAssignments': groupAssignments,
    'history': history,
    'books': books,
    'matched': matched,
    'unresolved': unresolved,
    'shelfSourceFailed': shelfSourceFailed,
    'finishedAt': finishedAt.toIso8601String(),
  };

  static FanqieSyncSummary? decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map) return null;
      final finishedAt = DateTime.tryParse('${value['finishedAt']}');
      if (finishedAt == null) return null;
      int count(String key) => value[key] is int ? value[key] as int : 0;
      return FanqieSyncSummary(
        shelf: count('shelf'),
        removed: count('removed'),
        groups: count('groups'),
        groupAssignments: count('groupAssignments'),
        history: count('history'),
        books: count('books'),
        matched: count('matched'),
        unresolved: count('unresolved'),
        shelfSourceFailed: value['shelfSourceFailed'] == true,
        finishedAt: finishedAt,
      );
    } catch (_) {
      return null;
    }
  }
}
