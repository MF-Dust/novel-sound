part of '../api_client.dart';

extension ApiFanqie on ApiClient {
  /// Library resources (reads and official writes); credentials stay in POST body.
  Future<Map<String, dynamic>> fanqieLibraryResource({
    required String cookie,
    required String resource,
    String? deviceId,
    String? xTtToken,
    int offset = 0,
    int bookType = 0,
    int serverTime = 0,
    int addBookSource = 0,
    List<String> bookIds = const [],
    String? folderId,

    /// `shelf_update` 专用：目标分组；空串表示未分类。
    String groupName = '',

    /// `shelf_update` 的修改时间（毫秒）。上游对 0 回 PARAM_INVALID。
    int modifyTime = 0,

    /// `folder_update` 的操作类型：`create` / `update` / `delete`。
    String folderOperate = '',

    /// `folder_update` 的分组名。
    String folderName = '',

    /// `folder_item_update` 的操作类型：`add` / `move` / `delete`。
    String itemOperate = '',

    /// `folder_item_update` 的源分组（`move` 时用）。
    String? originFolderId,

    /// `progress_upload` 的条目列表（官方 `ProgressRateInfo` JSON）。
    List<Map<String, dynamic>> progressItems = const [],

    /// `progress_upload` 写入模式：`0` 仅进度，`1` 进度+历史。
    int? writeMode,

    /// `history_update` 的条目列表（官方 `ReadHistoryData` JSON）。
    List<Map<String, dynamic>> historyItems = const [],

    /// `bookmark_sync` 待新增的书签对象列表（官方 `ApiBookmarkData` JSON）。
    List<Map<String, dynamic>> addBookmarkData = const [],

    /// `bookmark_sync` 待删除的书签 ID 列表。
    List<String> delBookmarkIds = const [],

    /// `topping_report` 的置顶记录数组（官方 `ReportBookShelfToppingRequest.datas`）。
    List<Map<String, dynamic>> toppingDatas = const [],
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/library',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'resource': resource,
            'device_id': ?deviceId,
            if (xTtToken != null && xTtToken.isNotEmpty) 'x_tt_token': xTtToken,
            'offset': offset,
            'book_type': bookType,
            if (serverTime > 0) 'server_time': serverTime,
            if (addBookSource > 0) 'add_book_source': addBookSource,
            'book_ids': bookIds,
            'folder_id': ?folderId,
            if (resource == 'shelf_update') 'group_name': groupName,
            if (modifyTime != 0) 'modify_time': modifyTime,
            if (folderOperate.isNotEmpty) 'folder_operate': folderOperate,
            if (folderName.isNotEmpty) 'folder_name': folderName,
            if (itemOperate.isNotEmpty) 'item_operate': itemOperate,
            'origin_folder_id': ?originFolderId,
            if (progressItems.isNotEmpty) 'progress_items': progressItems,
            'write_mode': ?writeMode,
            if (historyItems.isNotEmpty) 'history_items': historyItems,
            if (addBookmarkData.isNotEmpty)
              'add_bookmark_data': addBookmarkData,
            if (delBookmarkIds.isNotEmpty) 'del_bookmark_ids': delBookmarkIds,
            if (toppingDatas.isNotEmpty) 'topping_datas': toppingDatas,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// Preserve the detail payload for later interpretation instead of dropping
  /// fields through the display model. This endpoint needs no account cookie.
  Future<Map<String, dynamic>> fanqieBookMetadata(String bookId) async =>
      _decodeAsync(
        await _get(
          _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', {}),
        ),
      );

  /// Read-only upstream operation. POST keeps the temporary login cookie out
  /// of URLs; the Rust adapter only permits the fixed upstream history GET.
  Future<Map<String, dynamic>> fanqieHistoryPage({
    required String cookie,
    required int offset,
    required int lastMinReadTimestampMs,
    required bool firstLoad,
    String? deviceId,
    String? xTtToken,
    int bookType = 0,
    bool fullField = true,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/history',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'offset': offset,
            'last_min_read_timestamp_ms': lastMinReadTimestampMs,
            'is_first_load': firstLoad,
            'device_id': ?deviceId,
            if (xTtToken != null && xTtToken.isNotEmpty) 'x_tt_token': xTtToken,
            'book_type': bookType,
            'full_field': fullField,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// 账号资料与会员状态（`resource` 取 `info` 或 `vip` 或 `user`）。
  Future<Map<String, dynamic>> fanqieAccountProfile({
    required String cookie,
    required String resource,
    String? deviceId,
    String? xTtToken,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/profile',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'resource': resource,
            'device_id': ?deviceId,
            if (xTtToken != null && xTtToken.isNotEmpty) 'x_tt_token': xTtToken,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// 站内手机号登录与会话生命周期（发码 / 验证码登录 / 登出 / token 心跳 / 账号信息）。
  Future<Map<String, dynamic>> fanqieLogin({
    required String action,
    String mobile = '',
    String code = '',
    String captcha = '',
    int? codeType,
    int? unbindExist,
    bool is6Digits = false,
    int? checkRegister,
    bool? register,
    String? deviceId,
    String? cookie,
    String? xTtToken,
    String? logoutFrom,
    String? scene,
    bool? firstBeat,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/login',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'action': action,
            if (mobile.isNotEmpty) 'mobile': mobile,
            if (code.isNotEmpty) 'code': code,
            if (captcha.isNotEmpty) 'captcha': captcha,
            'code_type': ?codeType,
            'unbind_exist': ?unbindExist,
            if (is6Digits) 'is_6_digits': true,
            'check_register': ?checkRegister,
            'register': ?register,
            if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
            if (cookie != null && cookie.isNotEmpty) 'cookie': cookie,
            if (xTtToken != null && xTtToken.isNotEmpty) 'x_tt_token': xTtToken,
            if (logoutFrom != null && logoutFrom.isNotEmpty)
              'logout_from': logoutFrom,
            if (scene != null && scene.isNotEmpty) 'scene': scene,
            'first_beat': ?firstBeat,
          }),
        ),
      ),
    );
    // Upstream passport rejections come back as HTTP 401 with structured JSON
    // (`error_code`, `captcha`, `verify_conf`, `cancel_token`, `device_id`,
    // `x_tt_token`). Return that envelope so callers can pin the device and
    // trigger captcha / secondary-verify recovery instead of throwing them away.
    if (response.statusCode == 401 && response.bodyBytes.isNotEmpty) {
      final decoded = await decodeResponseBody<Map<String, dynamic>?>(
        response.bodyBytes.length,
        () {
          try {
            final raw = jsonDecode(utf8.decode(response.bodyBytes));
            return raw is Map ? Map<String, dynamic>.from(raw) : null;
          } on FormatException {
            return null;
          }
        },
      );
      if (decoded != null) return decoded;
    }
    return _decodeAsync(response);
  }

  /// 登录态评论互动（点赞/发表书评段评/回复/删除）。
  ///
  /// 和书架一样走 POST：登录 cookie 只进请求体，不进 URL。返回上游原样
  /// 透传；业务拒绝（未授权等）由后端以 401/502 抛出，UI 层翻成人话提示。
  Future<Map<String, dynamic>> fanqieCommentAction({
    required String cookie,
    required String action,
    String? deviceId,
    String? xTtToken,
    String objectId = '',
    bool? liked,
    String groupId = '',
    int groupType = 0,
    int commentSource = 0,
    int commentType = 0,
    int score = 0,
    String text = '',
    String bookId = '',
    String itemId = '',
    String itemVersion = '',
    int? paraIndex,
    String replyToCommentId = '',
    String replyToReplyId = '',
    String parentReplyId = '',
    String replyToUserId = '',
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/comment',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'action': action,
            'device_id': ?deviceId,
            if (xTtToken != null && xTtToken.isNotEmpty) 'x_tt_token': xTtToken,
            if (objectId.isNotEmpty) 'object_id': objectId,
            'liked': ?liked,
            if (groupId.isNotEmpty) 'group_id': groupId,
            if (groupType != 0) 'group_type': groupType,
            if (commentSource != 0) 'comment_source': commentSource,
            if (commentType != 0) 'comment_type': commentType,
            if (score != 0) 'score': score,
            if (text.isNotEmpty) 'text': text,
            if (bookId.isNotEmpty) 'book_id': bookId,
            if (itemId.isNotEmpty) 'item_id': itemId,
            if (itemVersion.isNotEmpty) 'item_version': itemVersion,
            'para_index': ?paraIndex,
            if (replyToCommentId.isNotEmpty)
              'reply_to_comment_id': replyToCommentId,
            if (replyToReplyId.isNotEmpty) 'reply_to_reply_id': replyToReplyId,
            if (parentReplyId.isNotEmpty) 'parent_reply_id': parentReplyId,
            if (replyToUserId.isNotEmpty) 'reply_to_user_id': replyToUserId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }
}
