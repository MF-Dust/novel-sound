import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import 'app_log.dart';
import 'api_client.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'fanqie_library_capture_service.dart';
import 'fanqie_login_session.dart';
import 'fanqie_library_import_service.dart';

/// Thrown when a sync needs an official session but the persisted WebView
/// login is absent or has expired.
class FanqieNotLoggedInException implements Exception {
  const FanqieNotLoggedInException();

  @override
  String toString() => '尚未登录番茄账号';
}

/// 站内登录（发码/验证码登录）的结果：成功或一句给用户看的原因。
@immutable
class FanqieLoginResult {
  const FanqieLoginResult.success() : error = null;
  const FanqieLoginResult.failure(this.error);

  final String? error;

  bool get ok => error == null;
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
  });

  /// Shelf records added or refreshed locally.
  final int shelf;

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

/// Login state and pull-only shelf sync for the official Fanqie account.
///
/// The session cookie never leaves the platform WebView store or this
/// in-memory copy: it is not written to preferences, captures, or backups.
/// Sync reuses the same fixed read-only capture and merge pipeline as the
/// import page, so it never writes to the account.
class FanqieAccountService extends ChangeNotifier {
  FanqieAccountService({
    FanqieLibraryCaptureService? collector,
    FanqieLibraryImportService? importer,
    Future<void> Function()? backendStarter,
    this.availableOverride,
  }) : _collector = collector ?? FanqieLibraryCaptureService(),
       _importer = importer ?? FanqieLibraryImportService(),
       _backendStarter = backendStarter ?? BackendService.instance.start;

  static final FanqieAccountService instance = FanqieAccountService();

  static const _lastSyncKey = 'fanqie_account_last_sync_v1';
  static const _lastSummaryKey = 'fanqie_account_last_summary_v1';
  static const _autoSyncKey = 'fanqie_account_auto_sync_v1';

  /// Background sync is skipped while the last successful pull is this fresh.
  static const autoSyncInterval = Duration(hours: 6);

  final FanqieLibraryCaptureService _collector;
  final FanqieLibraryImportService _importer;
  final Future<void> Function() _backendStarter;

  String? _cookie;

  /// 站内手机号登录拿到的会话（与网页登录的 WebView 会话分开存：一份退出不
  /// 影响另一份，重启后由安全存储恢复）。
  String? _directCookie;
  bool _busy = false;
  bool _autoSync = false;
  DateTime? _lastSync;
  FanqieSyncSummary? _lastSummary;
  String? _status;
  Future<void>? _initializing;
  Future<void> _pushQueue = Future<void>.value();
  List<String> _pendingPushAdd = <String>[];
  List<String> _pendingPushRemove = <String>[];
  bool _pushScheduled = false;
  FanqieAccountIdentity? _identity;
  bool _identityLoading = false;

  /// 本会话固定使用的设备 id。
  ///
  /// **必须固定**：不传 `device_id` 时后端每次从设备池随机取一个，而上游按
  /// 设备身份隔离数据 —— 同一 cookie 在不同 device 下看到的书架、分组、余额
  /// 都不同。之前分组列表时有时无、书架只回 1 本书，根因就是这里在轮换。
  ///
  /// 由后端在第一次账号请求时选好并在响应里回传 `device_id`，这里记住后
  /// 后续请求都带上，不再让后端重选。
  String? _deviceId;
  int _sessionGeneration = 0;

  /// Web has no native login window. Android, iOS, Windows, macOS and Linux
  /// each provide an official login surface.
  final bool? availableOverride;
  bool get available => availableOverride ?? !kIsWeb;

  bool get busy => _busy;

  /// 网页登录或站内手机号登录任一有效即算已登录。
  bool get loggedIn => _cookie != null || _directCookie != null;
  bool get autoSync => _autoSync;
  DateTime? get lastSync => _lastSync;
  FanqieSyncSummary? get lastSummary => _lastSummary;

  /// 当前登录用户的昵称与头像；未登录或尚未读到时为 null。
  FanqieAccountIdentity? get identity => _identity;
  bool get identityLoading => _identityLoading;

  /// Human-readable capture/parse progress while [busy].
  String? get status => _status;

  bool _setSession(String? cookie) {
    if (cookie == _cookie) return false;
    _cookie = cookie;
    _deviceId = null;
    _identity = null;
    _lastSync = null;
    _lastSummary = null;
    _status = null;
    _sessionGeneration++;
    return true;
  }

  bool _isCurrentSession(String? cookie) => cookie != null && cookie == _cookie;

  static List<String> remoteBookIds(Iterable<String> ids) => [
    for (final id in ids)
      if (!id.startsWith('local_') && RegExp(r'^[0-9]+$').hasMatch(id)) id,
  ];

  static List<String> _remoteBookIds(Iterable<String> ids) =>
      remoteBookIds(ids);

  Future<String?> _sessionCookie() async {
    // 顺序：本会话刚登录的 > 站内登录持久化的 > WebView 网页登录的。
    final cookie = _cookie ?? _directCookie ?? await _collector.session();
    if (cookie == null) return null;
    _setSession(cookie);
    return cookie;
  }

  /// Load persisted preferences once. Cheap: no WebView or network access.
  Future<void> initialize() => _initializing ??= _loadPreferences();

  Future<void> _loadPreferences() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      _autoSync = preferences.getBool(_autoSyncKey) ?? false;
      _lastSync = DateTime.tryParse(preferences.getString(_lastSyncKey) ?? '');
      final summary = preferences.getString(_lastSummaryKey);
      if (summary != null) _lastSummary = FanqieSyncSummary.decode(summary);
      _directCookie = await FanqieLoginSession.instance.read();
    } catch (error, stack) {
      AppLog.w(
        'fanqie_account',
        '读取番茄账号偏好失败，按未登录处理',
        error: error,
        stack: stack,
      );
    }
    notifyListeners();
  }

  /// Read the persisted WebView session without presenting the login page.
  Future<bool> refreshSession() async {
    if (!available) return false;
    final cookie = await _collector.session();
    final changed = _setSession(cookie);
    if (changed) notifyListeners();
    return cookie != null;
  }

  /// Show the official login page. Returns false when the user cancelled.
  Future<bool> login({bool? dark, bool eink = false}) async {
    if (!available) return false;
    final cookie = await _collector.login(dark: dark, eink: eink);
    if (cookie == null) return false;
    // 网页登录成功即接管身份：丢掉站内短信登录留下的那份，避免两份会话打架。
    await _forgetDirectSession();
    _setSession(cookie);
    notifyListeners();
    return true;
  }

  /// 请求短信验证码。成功返回 true；失败带一句给用户看的原因。
  Future<FanqieLoginResult> sendLoginCode(String mobile) async {
    if (!available) {
      return const FanqieLoginResult.failure('当前平台不支持番茄登录');
    }
    try {
      final payload = await ApiClient.instance.fanqieLogin(
        action: 'send_code',
        mobile: mobile,
        deviceId: _deviceId,
      );
      if (payload['success'] == true) return const FanqieLoginResult.success();
      final message = '${payload['error'] ?? ''}'.trim();
      return FanqieLoginResult.failure(
        message.isEmpty ? '验证码发送失败，请稍后重试' : message,
      );
    } catch (error, stack) {
      AppLog.w('fanqie_account', '发送登录验证码失败', error: error, stack: stack);
      return FanqieLoginResult.failure(_loginError(error));
    }
  }

  /// 用手机号 + 短信验证码登录。成功后会话写进安全存储并立即生效。
  Future<FanqieLoginResult> loginWithSmsCode({
    required String mobile,
    required String code,
  }) async {
    if (!available) {
      return const FanqieLoginResult.failure('当前平台不支持番茄登录');
    }
    try {
      final payload = await ApiClient.instance.fanqieLogin(
        action: 'sms_login',
        mobile: mobile,
        code: code,
        deviceId: _deviceId,
      );
      final cookie = '${payload['cookie'] ?? ''}'.trim();
      if (payload['success'] != true || cookie.isEmpty) {
        final message = '${payload['error'] ?? ''}'.trim();
        return FanqieLoginResult.failure(
          message.isEmpty ? '登录失败，请确认验证码是否正确' : message,
        );
      }
      await FanqieLoginSession.instance.write(cookie);
      _directCookie = cookie;
      _setSession(cookie);
      notifyListeners();
      return const FanqieLoginResult.success();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '短信登录失败', error: error, stack: stack);
      return FanqieLoginResult.failure(_loginError(error));
    }
  }

  /// 站内登录只存在安全存储里，退出时一并清掉；网页会话由 [_collector] 管。
  Future<void> _forgetDirectSession() async {
    _directCookie = null;
    await FanqieLoginSession.instance.clear();
  }

  /// 登录失败的用户可见原因：后端的 401/400 已经带上了上游原话，直接用。
  static String _loginError(Object error) {
    if (error is ApiException) {
      final message = error.message.trim();
      if (message.isNotEmpty && !message.startsWith('HTTP ')) return message;
      if (error.statusCode == 401) return '验证码不正确或已过期';
      if (error.statusCode == 400) return '手机号或验证码格式不正确';
    }
    final text = '$error';
    if (text.contains('超时') || text.contains('timeout')) {
      return '网络超时，请稍后重试';
    }
    return '无法连接番茄登录接口，请检查网络后重试';
  }

  /// Clear the official WebView session and forget local sync bookkeeping.
  Future<void> logout() async {
    try {
      await _collector.logout();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '退出番茄登录失败', error: error, stack: stack);
    }
    await _forgetDirectSession();
    _setSession(null);
    await _persist();
    notifyListeners();
  }

  /// 读取当前登录用户的昵称与头像，供「我的」页顶部展示。
  ///
  /// 失败不抛：顶部只需要一个能降级的显示，未登录时返回 false，调用方继续用
  /// 本地身份。结果缓存在 [_identity] 里，重复调用直接复用，不重复发请求。
  Future<bool> loadIdentity({bool force = false}) async {
    if (!available) return false;
    if (_identity != null && !force) return true;
    if (_identityLoading) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) {
      _identity = null;
      return false;
    }
    _identityLoading = true;
    notifyListeners();
    try {
      final payload = await ApiClient.instance.fanqieAccountProfile(
        cookie: cookie,
        resource: 'user',
      );
      final identity = FanqieAccountIdentity.fromPayload(payload);
      if (!_isCurrentSession(cookie)) return false;
      _identity = identity;
      return identity != null;
    } catch (error, stack) {
      AppLog.w('fanqie_account', '读取番茄账号身份失败', error: error, stack: stack);
      return false;
    } finally {
      _identityLoading = false;
      notifyListeners();
    }
  }

  Future<void> setAutoSync(bool value) async {
    if (_autoSync == value) return;
    _autoSync = value;
    notifyListeners();
    await _persist();
  }

  /// Pull the account shelf, history, and positions into the local stores.
  ///
  /// Only additions and refreshes: a book removed on the account stays in the
  /// local shelf, because this app also holds books that were never on the
  /// account. The merge keeps the newer local reading position per book.
  Future<FanqieSyncSummary> sync({
    BackendRequest? request,
    void Function(String message)? progress,
  }) async {
    if (!available) throw StateError('当前平台不支持番茄账号同步');
    if (_busy) throw StateError('同步正在进行');
    final run = request ?? BackendRequest();
    final cookie = await _sessionCookie();
    if (cookie == null) throw const FanqieNotLoggedInException();
    _busy = true;
    _status = '正在读取番茄账号…';
    notifyListeners();
    try {
      void report(String message) {
        _status = message;
        progress?.call(message);
        notifyListeners();
      }

      final capture = await _collector.collect(
        run,
        report,
        cookie: cookie,
        // Sync is a single merge; writing a fresh part set every automatic
        // pull would grow the private capture cache without a user-visible
        // benefit. The import page still owns persisted captures.
        persist: false,
      );
      if (capture == null) throw const FanqieNotLoggedInException();
      if (run.isCancelled) throw BackendRequestAborted('请求已取消');
      final preview = await _importer.prepare(capture, run, report);
      final merged = await _importer.merge(preview);
      final summary = FanqieSyncSummary(
        shelf: merged.shelf,
        groups: merged.groups,
        groupAssignments: merged.assignments,
        history: merged.history,
        books: preview.records.length,
        matched: preview.matched,
        unresolved: preview.unresolved,
        shelfSourceFailed: preview.shelfSourceFailed,
        finishedAt: DateTime.now(),
      );
      if (!_isCurrentSession(cookie)) {
        throw const FanqieNotLoggedInException();
      }
      _lastSync = summary.finishedAt;
      _lastSummary = summary;
      await _persist();
      return summary;
    } finally {
      _busy = false;
      _status = null;
      notifyListeners();
    }
  }

  /// Pull in the background when the user enabled auto sync and the last pull
  /// is older than [autoSyncInterval]. Failures stay in the log.
  Future<void> autoSyncIfDue() async {
    if (!available || _busy) return;
    await initialize();
    if (!_autoSync || _busy) return;
    final last = _lastSync;
    if (last != null && DateTime.now().difference(last) < autoSyncInterval) {
      return;
    }
    try {
      await _backendStarter();
      await sync();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '自动同步番茄账号失败', error: error, stack: stack);
    }
  }

  /// 把本地书架的增删推给番茄。分组写入需要单独确认。
  ///
  /// Pushes are serialized per service so an undo's add cannot overtake its
  /// preceding remove, and queued operations for the same book coalesce to
  /// their final state.
  Future<FanqiePushResult> pushShelf({
    required List<String> add,
    required List<String> remove,
  }) {
    for (final id in _remoteBookIds(add)) {
      if (!_pendingPushAdd.contains(id)) _pendingPushAdd.add(id);
      _pendingPushRemove.remove(id);
    }
    for (final id in _remoteBookIds(remove)) {
      if (!_pendingPushRemove.contains(id)) _pendingPushRemove.add(id);
      _pendingPushAdd.remove(id);
    }
    if (_pushScheduled) {
      return Future<FanqiePushResult>.value(const FanqiePushResult(0, 0, 0));
    }
    _pushScheduled = true;
    final result = _pushQueue.then((_) async {
      var added = 0;
      var removed = 0;
      while (_pendingPushAdd.isNotEmpty || _pendingPushRemove.isNotEmpty) {
        final currentAdd = _pendingPushAdd;
        final currentRemove = _pendingPushRemove;
        _pendingPushAdd = <String>[];
        _pendingPushRemove = <String>[];
        final part = await _pushShelfNow(
          add: currentAdd,
          remove: currentRemove,
        );
        added += part.added;
        removed += part.removed;
      }
      return FanqiePushResult(added, removed, 0);
    });
    _pushQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _pushScheduled = false;
    return result;
  }

  Future<FanqiePushResult> _pushShelfNow({
    required List<String> add,
    required List<String> remove,
  }) async {
    if (!available) return const FanqiePushResult(0, 0, 0);
    final cookie = await _sessionCookie();
    if (cookie == null) return const FanqiePushResult(0, 0, 0);
    final remoteAdd = _remoteBookIds(add);
    final remoteRemove = _remoteBookIds(remove);

    var added = 0;
    var removed = 0;
    // 官方接口按批接受 book_id 数组，但一次失败会带走整批；分成小批让单个
    // 坏 id 只损失自己那一批。
    final addChunks = RustLib.instance.initialized
        ? await rust.fanqieChunkBookIdsNative(bookIds: remoteAdd, chunkSize: 20)
        : _chunks(remoteAdd, 20);
    for (final chunk in addChunks) {
      try {
        await ApiClient.instance.fanqieLibraryResource(
          cookie: cookie,
          resource: 'shelf_add',
          deviceId: _deviceId,
          bookIds: chunk,
        );
        added += chunk.length;
      } catch (error, stack) {
        AppLog.w('fanqie_account', '推送书架新增失败', error: error, stack: stack);
      }
    }
    if (!_isCurrentSession(cookie)) return FanqiePushResult(added, 0, 0);
    final removeChunks = RustLib.instance.initialized
        ? await rust.fanqieChunkBookIdsNative(
            bookIds: remoteRemove,
            chunkSize: 20,
          )
        : _chunks(remoteRemove, 20);
    for (final chunk in removeChunks) {
      try {
        await ApiClient.instance.fanqieLibraryResource(
          cookie: cookie,
          resource: 'shelf_delete',
          deviceId: _deviceId,
          bookIds: chunk,
        );
        removed += chunk.length;
      } catch (error, stack) {
        AppLog.w('fanqie_account', '推送书架移除失败', error: error, stack: stack);
      }
    }
    if (!_isCurrentSession(cookie)) return FanqiePushResult(added, removed, 0);
    notifyListeners();
    return FanqiePushResult(added, removed, 0);
  }

  /// Writes an ordinary bookshelf group, never a collection folder.
  Future<void> writeShelfGroup(List<String> bookIds, String name) async {
    final cookie = await _sessionCookie();
    if (cookie == null) throw const FanqieNotLoggedInException();
    final payload = await ApiClient.instance.fanqieLibraryResource(
      cookie: cookie,
      resource: 'shelf_update',
      deviceId: _deviceId,
      bookIds: bookIds,
      groupName: name,
      modifyTime: DateTime.now().millisecondsSinceEpoch,
    );
    if (_isCurrentSession(cookie)) _rememberDevice(payload);
    if (RustLib.instance.initialized) {
      try {
        await rust.fanqieValidateGroupWriteNative(
          envelopeJson: jsonEncode(payload),
        );
        return;
      } catch (error) {
        var msg = '$error';
        const prefix = 'AnyhowException(';
        if (msg.startsWith(prefix) && msg.endsWith(')')) {
          msg = msg.substring(prefix.length, msg.length - 1);
        }
        throw FormatException(msg);
      }
    }
    final status = payload['upstream_status'];
    if (status is! int ||
        status < 200 ||
        status >= 300 ||
        _upstreamCode(payload) != 0) {
      throw FormatException(_upstreamMessage(payload) ?? '番茄没有确认分组写入');
    }
    final data = (payload['payload'] as Map)['data'];
    if (data is! Map ||
        ['error_update_info', 'retryable_update_info'].any((key) {
          final failures = data[key];
          return failures != null && (failures is! List || failures.isNotEmpty);
        })) {
      throw const FormatException('有小说未获番茄确认，请刷新官方书架核对');
    }
  }

  /// 番茄书架的分组（官方 `bookshelf_folder`）。
  ///
  /// 与本地 `ShelfGroupStore` 是**两套独立的东西**：官方分组存在账号上、跨设备
  /// 可见，本地分组只影响本机视图。要同步过去必须显式调这里。
  Future<List<FanqieFolder>> listFolders() async {
    final cookie = await _sessionCookie();
    if (cookie == null) return const [];
    try {
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'folder_list',
        deviceId: _deviceId,
      );
      if (_isCurrentSession(cookie)) _rememberDevice(payload);
      // 只记键名不记值：登录态不完整时书架接口仍回 code:0 但数据是降级的，
      // 靠这份键名清单能判断缺了哪些会话项。
      AppLog.d(
        'fanqie_account',
        'cookie 键: ${cookie.split(';').map((e) => e.trim().split('=').first).where((k) => k.isNotEmpty).join(',')}',
      );
      AppLog.d('fanqie_account', '分组列表响应: $payload');
      return FanqieFolder.listFromPayload(payload);
    } catch (error, stack) {
      AppLog.w('fanqie_account', '读取番茄书架分组失败', error: error, stack: stack);
      return const [];
    }
  }

  /// 新建番茄书架分组。成功返回分组 id，失败返回带**上游原话**的错误。
  ///
  /// 上游对重名回 `120003 已经有同名的收藏夹，换一个试试吧！`；把这句话原样
  /// 交给用户，比笼统的「失败」有用得多。
  Future<FanqieFolderResult> createFolder(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const FanqieFolderResult.failure('分组名不能为空');
    final cookie = await _sessionCookie();
    if (cookie == null) {
      AppLog.w('fanqie_account', '新建分组：拿不到登录态 cookie');
      return const FanqieFolderResult.failure('未取得登录态，请重新登录');
    }
    AppLog.d('fanqie_account', '新建分组：cookie 长度 ${cookie.length}，名称 $trimmed');
    try {
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'folder_update',
        deviceId: _deviceId,
        folderOperate: 'create',
        folderName: trimmed,
        modifyTime: DateTime.now().millisecondsSinceEpoch,
      );
      if (_isCurrentSession(cookie)) _rememberDevice(payload);
      // 上游把业务错误放在 `payload.code`（外层 `code` 恒为 0）。
      final code = _upstreamCode(payload);
      if (code != null && code != 0) {
        final message = _upstreamMessage(payload) ?? '新建分组失败（$code）';
        AppLog.w('fanqie_account', '新建分组被拒：$code $message');
        return FanqieFolderResult.failure(message);
      }
      // 上游在 `data.folders[]` 里回**本次新建的那个分组**，直接取第一个即可。
      final created = FanqieFolder.listFromPayload(payload);
      if (created.isNotEmpty) {
        return FanqieFolderResult.success(created.first.id);
      }
      // 上游偶尔只回成功不回列表；再拉一次，取列表里同名或最新那个。
      final all = await listFolders();
      for (final folder in all) {
        if (folder.name == trimmed) {
          return FanqieFolderResult.success(folder.id);
        }
      }
      if (all.isNotEmpty) return FanqieFolderResult.success(all.first.id);
      return const FanqieFolderResult.failure('分组已提交但未能确认，请刷新查看');
    } catch (error, stack) {
      AppLog.w('fanqie_account', '新建番茄分组失败', error: error, stack: stack);
      return FanqieFolderResult.failure(_friendlyError(error));
    }
  }

  /// 记住后端本次实际使用的设备 id，后续请求复用它。
  ///
  /// 后端的响应里带 `device_id`；第一次不传时它自己挑一个，我们记下来之后
  /// 就固定住 —— 否则每次请求换设备，上游按设备隔离的数据就会来回跳。
  void _rememberDevice(Map<String, dynamic> payload, {int? generation}) {
    if (generation != null && generation != _sessionGeneration) return;
    if (_deviceId != null && _deviceId!.isNotEmpty) return;
    final id = '${payload['device_id'] ?? ''}'.trim();
    if (id.isEmpty) return;
    _deviceId = id;
    AppLog.d('fanqie_account', '固定设备身份: $id');
  }

  /// 上游业务码（`payload.code`）。外层 `code` 恒为 0，业务码在内层。
  static int? _upstreamCode(Map<String, dynamic> payload) {
    final inner = payload['payload'];
    if (inner is! Map) return null;
    final code = inner['code'];
    if (code is int) return code;
    return int.tryParse('$code');
  }

  /// 上游业务消息（`payload.message`）。
  static String? _upstreamMessage(Map<String, dynamic> payload) {
    final inner = payload['payload'];
    if (inner is! Map) return null;
    final message = '${inner['message'] ?? ''}'.trim();
    return message.isEmpty ? null : message;
  }

  /// 把异常翻成用户能读懂的一句话。
  static String _friendlyError(Object error) {
    final text = '$error';
    if (text.contains('超时') || text.contains('timeout')) {
      return '网络超时，请稍后重试';
    }
    return '新建分组失败，请稍后重试';
  }

  /// 把一批书放进（或移出）番茄分组。
  ///
  /// [operate] 取 `add` / `move` / `delete`。返回成功的书数。
  Future<int> putBooksInFolder({
    required String folderId,
    required List<String> bookIds,
    String operate = 'add',
    String? originFolderId,
  }) async {
    if (bookIds.isEmpty) return 0;
    final cookie = await _sessionCookie();
    if (cookie == null) return 0;
    var ok = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final chunks = RustLib.instance.initialized
        ? await rust.fanqieChunkBookIdsNative(bookIds: bookIds, chunkSize: 20)
        : _chunks(bookIds, 20);
    for (final chunk in chunks) {
      try {
        await ApiClient.instance.fanqieLibraryResource(
          cookie: cookie,
          resource: 'folder_item_update',
          deviceId: _deviceId,
          itemOperate: operate,
          folderId: folderId,
          bookIds: chunk,
          modifyTime: now,
          originFolderId: originFolderId,
        );
        ok += chunk.length;
      } catch (error, stack) {
        AppLog.w('fanqie_account', '番茄分组操作失败', error: error, stack: stack);
      }
    }
    return ok;
  }

  /// 评论互动结果：成功与否，外加给用户看的一句话。
  Future<bool> _commentAct(
    Future<Map<String, dynamic>> Function(String cookie) send,
  ) async {
    if (!available) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    try {
      final generation = _sessionGeneration;
      final payload = await send(cookie);
      _rememberDevice(payload, generation: generation);
      return true;
    } catch (error, stack) {
      AppLog.w('fanqie_account', '评论互动失败', error: error, stack: stack);
      return false;
    }
  }

  /// 点赞/取消点赞一条书评或段评（[objectId] 为评论 id）。
  Future<bool> likeComment(String objectId, {required bool liked}) =>
      _commentAct(
        (cookie) => ApiClient.instance.fanqieCommentAction(
          cookie: cookie,
          action: 'like_comment',
          deviceId: _deviceId,
          objectId: objectId,
          liked: liked,
        ),
      );

  /// 点赞/取消点赞一条回复。
  Future<bool> likeReply(String objectId, {required bool liked}) => _commentAct(
    (cookie) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      action: 'like_reply',
      deviceId: _deviceId,
      objectId: objectId,
      liked: liked,
    ),
  );

  /// 发表书评（[groupId] 为书籍 id，[score] 0-10）。
  Future<bool> addBookComment(
    String bookId, {
    required String text,
    int score = 0,
  }) => _commentAct(
    (cookie) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      action: 'add_comment',
      deviceId: _deviceId,
      groupId: bookId,
      groupType: 1,
      commentSource: 1,
      commentType: 2,
      score: score,
      text: text,
      bookId: bookId,
    ),
  );

  /// 发表段评（[itemId]/[itemVersion]/[paraIndex] 为段落上下文，缺一不可）。
  Future<bool> addParagraphComment({
    required String bookId,
    required String itemId,
    required String itemVersion,
    required int paraIndex,
    required String text,
  }) => _commentAct(
    (cookie) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      action: 'add_comment',
      deviceId: _deviceId,
      groupId: itemId,
      groupType: 15,
      commentSource: 2,
      commentType: 1,
      text: text,
      bookId: bookId,
      itemId: itemId,
      itemVersion: itemVersion,
      paraIndex: paraIndex,
    ),
  );

  /// 回复一条书评（[commentId] 为被回复的评论 id）。
  Future<bool> addBookReply(
    String bookId,
    String commentId, {
    required String text,
    String replyToReplyId = '',
    String parentReplyId = '',
    String replyToUserId = '',
  }) => _commentAct(
    (cookie) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      action: 'add_reply',
      deviceId: _deviceId,
      groupId: bookId,
      groupType: 1,
      commentSource: 501,
      commentType: 2,
      text: text,
      bookId: bookId,
      replyToCommentId: commentId,
      replyToReplyId: replyToReplyId,
      parentReplyId: parentReplyId,
      replyToUserId: replyToUserId,
    ),
  );

  /// 回复一条段评。
  Future<bool> addParagraphReply({
    required String bookId,
    required String itemId,
    required String itemVersion,
    required int paraIndex,
    required String commentId,
    required String text,
  }) => _commentAct(
    (cookie) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      action: 'add_reply',
      deviceId: _deviceId,
      groupId: itemId,
      groupType: 1,
      commentSource: 503,
      commentType: 1,
      text: text,
      bookId: bookId,
      itemId: itemId,
      itemVersion: itemVersion,
      paraIndex: paraIndex,
      replyToCommentId: commentId,
    ),
  );

  /// 删除自己发表的评论。
  Future<bool> deleteComment(String commentId, {int serviceId = 1}) =>
      _commentAct(
        (cookie) => ApiClient.instance.fanqieCommentAction(
          cookie: cookie,
          action: 'del_comment',
          deviceId: _deviceId,
          objectId: commentId,
          commentSource: serviceId,
          groupType: 1,
        ),
      );

  static Iterable<List<T>> _chunks<T>(List<T> values, int size) sync* {
    for (var i = 0; i < values.length; i += size) {
      yield values.sublist(
        i,
        i + size > values.length ? values.length : i + size,
      );
    }
  }

  Future<void> _persist() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_autoSyncKey, _autoSync);
      final last = _lastSync;
      if (last == null) {
        await preferences.remove(_lastSyncKey);
      } else {
        await preferences.setString(_lastSyncKey, last.toIso8601String());
      }
      final summary = _lastSummary;
      if (summary == null) {
        await preferences.remove(_lastSummaryKey);
      } else {
        await preferences.setString(
          _lastSummaryKey,
          jsonEncode(summary.toJson()),
        );
      }
    } catch (error, stack) {
      AppLog.w('fanqie_account', '保存番茄账号同步状态失败', error: error, stack: stack);
    }
  }
}
