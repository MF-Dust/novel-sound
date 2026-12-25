import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/value_guards.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/fanqie_dto.dart' show FanqiePushResultDto;
import '../src/rust/frb_generated.dart';
import 'app_log.dart';
import 'api_client.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'fanqie_library_capture_service.dart';
import 'fanqie_login_session.dart';
import 'fanqie_library_import_service.dart';
import 'reader_bookmark_store.dart';
import 'rust_error.dart';
import 'shelf_store.dart';

part 'fanqie_account_models.dart';

/// Login state and bidirectional shelf/progress sync for the official Fanqie account.
///
/// The session cookie, `X-Tt-Token`, and pinned `device_id` stay in the platform
/// WebView/secure storage (never in preferences, captures, or backups). Sync
/// pulls the account shelf/history/positions, merges newer local positions, and
/// retries pending local shelf writes.
class FanqieAccountService extends ChangeNotifier {
  FanqieAccountService({
    FanqieLibraryCaptureService? collector,
    FanqieLibraryImportService? importer,
    Future<void> Function()? backendStarter,
    FanqieLoginSession? loginSession,
    this.availableOverride,
  }) : _collector = collector ?? FanqieLibraryCaptureService(),
       _importer = importer ?? FanqieLibraryImportService(),
       _backendStarter = backendStarter ?? BackendService.instance.start,
       _loginSession = loginSession ?? FanqieLoginSession.instance;

  static final FanqieAccountService instance = FanqieAccountService();

  static const _lastSyncKey = 'fanqie_account_last_sync_v1';
  static const _lastSummaryKey = 'fanqie_account_last_summary_v1';
  static const _autoSyncKey = 'fanqie_account_auto_sync_v1';
  static const _syncDeletionsKey = 'fanqie_account_sync_deletions_v1';
  static const _remoteShelfIdsKey = 'fanqie_account_remote_shelf_ids_v1';
  static const _pendingPushKey = 'fanqie_account_pending_shelf_v1';
  static const _shelfServerTimeKey = 'fanqie_account_bs_server_time_v1';

  /// Background sync is skipped while the last successful pull is this fresh.
  static const autoSyncInterval = Duration(hours: 6);

  final FanqieLibraryCaptureService _collector;
  final FanqieLibraryImportService _importer;
  final Future<void> Function() _backendStarter;
  final FanqieLoginSession _loginSession;

  String? _cookie;

  /// 站内手机号登录拿到的会话（与网页登录的 WebView 会话分开存：一份退出不
  /// 影响另一份，重启后由安全存储恢复）。
  String? _directCookie;

  /// 官方 `TTTokenManager` 维护的 `X-Tt-Token`（与会话配套保存与轮换）。
  String? _xTtToken;

  /// 官方 `BookshelfSyncSystemExt` 维护的 `<userId>_bs_server_time` 游标。
  int _serverTime = 0;
  bool _firstBeat = true;

  bool _busy = false;
  bool _autoSync = false;
  bool _syncRemoteDeletions = false;
  Set<String> _knownRemoteShelfIds = <String>{};
  DateTime? _lastSync;
  FanqieSyncSummary? _lastSummary;
  String? _status;
  Future<void>? _initializing;
  Future<void> _pushQueue = Future<void>.value();
  List<String> _pendingPushAdd = <String>[];
  List<String> _pendingPushRemove = <String>[];
  bool _pushScheduled = false;
  Timer? _progressUploadTimer;
  Map<String, Map<String, dynamic>> _pendingProgress =
      <String, Map<String, dynamic>>{};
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
  bool get syncRemoteDeletions => _syncRemoteDeletions;
  DateTime? get lastSync => _lastSync;
  FanqieSyncSummary? get lastSummary => _lastSummary;

  /// 当前登录用户的昵称与头像；未登录或尚未读到时为 null。
  FanqieAccountIdentity? get identity => _identity;
  bool get identityLoading => _identityLoading;

  /// Human-readable capture/parse progress while [busy].
  String? get status => _status;

  bool _setSession(String? cookie, {bool preservePersistedMeta = false}) {
    if (cookie == _cookie) return false;
    _cookie = cookie;
    if (!preservePersistedMeta) {
      _deviceId = null;
      _xTtToken = null;
      _serverTime = 0;
      _firstBeat = true;
      _knownRemoteShelfIds = <String>{};
      _lastSync = null;
      _lastSummary = null;
    }
    _identity = null;
    _status = null;
    _sessionGeneration++;
    return true;
  }

  bool _isCurrentSession(String? cookie) => cookie != null && cookie == _cookie;

  static List<String> remoteBookIds(Iterable<String> ids) => [
    for (final id in ids)
      if (!id.startsWith('local_') && isAsciiDigits(id)) id,
  ];

  Future<String?> _sessionCookie() async {
    // 顺序：本会话已加载的 > 站内登录持久化的 > WebView 网页登录的。
    if (_cookie != null) return _cookie;
    if (_directCookie != null) {
      _setSession(_directCookie, preservePersistedMeta: true);
      return _directCookie;
    }
    final cookie = await _collector.session();
    if (cookie == null) return null;
    _setSession(cookie, preservePersistedMeta: true);
    return cookie;
  }

  /// Load persisted preferences once. Cheap: no WebView or network access.
  Future<void> initialize() => _initializing ??= _loadPreferences();

  Future<void> _loadPreferences() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      _autoSync = preferences.getBool(_autoSyncKey) ?? false;
      _syncRemoteDeletions = preferences.getBool(_syncDeletionsKey) ?? false;
      _lastSync = DateTime.tryParse(preferences.getString(_lastSyncKey) ?? '');
      _serverTime = preferences.getInt(_shelfServerTimeKey) ?? 0;
      _knownRemoteShelfIds = {
        for (final id
            in (preferences.getStringList(_remoteShelfIdsKey) ?? const []))
          if (id.isNotEmpty) id,
      };
      final summary = preferences.getString(_lastSummaryKey);
      if (summary != null) _lastSummary = FanqieSyncSummary.decode(summary);
      final pendingRaw = preferences.getString(_pendingPushKey);
      if (pendingRaw != null) {
        final decoded = jsonDecode(pendingRaw);
        if (decoded is Map) {
          _pendingPushAdd = [
            for (final id in (decoded['add'] as List? ?? const [])) '$id',
          ];
          _pendingPushRemove = [
            for (final id in (decoded['remove'] as List? ?? const [])) '$id',
          ];
        }
      }
      _directCookie = await _loginSession.read();
      _xTtToken = await _loginSession.readToken();
      _deviceId = await _loginSession.readDeviceId();
      if (_directCookie != null && _cookie == null) {
        _cookie = _directCookie;
      }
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
  ///
  /// When an in-app SMS session (`_directCookie`) is active, keep it and its
  /// pinned device/token intact instead of clearing state on an empty WebView
  /// cookie jar. On cold start (`_cookie == null`), preserve persisted sync
  /// metadata loaded from preferences.
  Future<bool> refreshSession() async {
    if (!available) return false;
    if (_directCookie != null) {
      if (_cookie == null) {
        _setSession(_directCookie, preservePersistedMeta: true);
        notifyListeners();
      }
      return true;
    }
    final cookie = await _collector.session();
    final changed = _setSession(
      cookie,
      preservePersistedMeta: _cookie == null && cookie != null,
    );
    if (changed) notifyListeners();
    return cookie != null;
  }

  /// Show the official login page. Returns false when the user cancelled.
  Future<bool> login({bool? dark}) async {
    if (!available) return false;
    final cookie = await _collector.login(dark: dark);
    if (cookie == null) return false;
    // 网页登录成功即接管身份：丢掉站内短信登录留下的那份，避免两份会话打架。
    await _forgetDirectSession();
    _setSession(cookie);
    notifyListeners();
    return true;
  }

  /// 请求短信验证码。成功返回 ok；需要图形验证码/二次验证时携带对应字段。
  Future<FanqieLoginResult> sendLoginCode(
    String mobile, {
    String captcha = '',
    bool is6Digits = false,
  }) async {
    if (!available) {
      return const FanqieLoginResult.failure('当前平台不支持番茄登录');
    }
    try {
      final payload = await ApiClient.instance.fanqieLogin(
        action: 'send_code',
        mobile: mobile,
        captcha: captcha,
        is6Digits: is6Digits,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
      );
      _rememberDevice(payload);
      await _rememberToken(payload);
      if (payload['success'] == true) return const FanqieLoginResult.success();
      return _loginFailureFromPayload(payload, fallback: '验证码发送失败，请稍后重试');
    } catch (error, stack) {
      AppLog.w('fanqie_account', '发送登录验证码失败', error: error, stack: stack);
      return FanqieLoginResult.failure(_loginError(error));
    }
  }

  /// 用手机号 + 短信验证码登录。成功后会话、Token 与固定设备 id 写进安全存储。
  Future<FanqieLoginResult> loginWithSmsCode({
    required String mobile,
    required String code,
    String captcha = '',
    bool? register,
  }) async {
    if (!available) {
      return const FanqieLoginResult.failure('当前平台不支持番茄登录');
    }
    try {
      final payload = await ApiClient.instance.fanqieLogin(
        action: 'sms_login',
        mobile: mobile,
        code: code,
        captcha: captcha,
        register: register,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
      );
      final devId = '${payload['device_id'] ?? ''}'.trim();
      final token = '${payload['x_tt_token'] ?? ''}'.trim();
      final cookie = '${payload['cookie'] ?? ''}'.trim();
      if (payload['success'] != true || cookie.isEmpty) {
        _rememberDevice(payload);
        await _rememberToken(payload);
        return _loginFailureFromPayload(payload, fallback: '登录失败，请确认验证码是否正确');
      }
      await _loginSession.write(cookie);
      _directCookie = cookie;
      _setSession(cookie);
      if (devId.isNotEmpty) {
        _deviceId = devId;
        await _loginSession.writeDeviceId(devId);
      }
      if (token.isNotEmpty) {
        _xTtToken = token;
        await _loginSession.writeToken(token);
      }
      notifyListeners();
      unawaited(checkSession(scene: 'wap_login'));
      return const FanqieLoginResult.success();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '短信登录失败', error: error, stack: stack);
      return FanqieLoginResult.failure(_loginError(error));
    }
  }

  static FanqieLoginResult _loginFailureFromPayload(
    Map<String, dynamic> payload, {
    required String fallback,
  }) {
    final message = '${payload['error'] ?? ''}'.trim();
    final rawCode = payload['error_code'];
    final errorCode = rawCode is int ? rawCode : int.tryParse('$rawCode');
    final captcha = '${payload['captcha'] ?? ''}'.trim();
    final verifyConf = '${payload['verify_conf'] ?? ''}'.trim();
    final cancelToken = '${payload['cancel_token'] ?? ''}'.trim();
    return FanqieLoginResult.failure(
      message.isEmpty ? fallback : message,
      errorCode: errorCode,
      captcha: captcha.isEmpty ? null : captcha,
      verifyConf: verifyConf.isEmpty ? null : verifyConf,
      cancelToken: cancelToken.isEmpty ? null : cancelToken,
    );
  }

  /// 调用官方 `/passport/token/beat/v2/` 保活并在响应头轮换时更新 token。
  Future<bool> checkSession({String scene = 'polling'}) async {
    if (!available) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    try {
      final generation = _sessionGeneration;
      final payload = await ApiClient.instance.fanqieLogin(
        action: 'token_beat',
        cookie: cookie,
        xTtToken: _xTtToken,
        deviceId: _deviceId,
        scene: scene,
        firstBeat: _firstBeat,
      );
      _firstBeat = false;
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      return payload['success'] == true;
    } catch (error, stack) {
      AppLog.w('fanqie_account', '番茄会话心跳失败', error: error, stack: stack);
      return false;
    }
  }

  /// 站内登录只存在安全存储里，退出时一并清掉；网页会话由 [_collector] 管。
  Future<void> _forgetDirectSession() async {
    _directCookie = null;
    await _loginSession.clear();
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

  /// Notify official `/passport/user/logout/`, clear WebView/secure session,
  /// and forget local sync bookkeeping.
  Future<void> logout() async {
    final cookie = _cookie ?? _directCookie;
    if (available && cookie != null && cookie.isNotEmpty) {
      try {
        await ApiClient.instance.fanqieLogin(
          action: 'logout',
          cookie: cookie,
          xTtToken: _xTtToken,
          deviceId: _deviceId,
          logoutFrom: 'user_logout',
        );
      } catch (error, stack) {
        AppLog.w(
          'fanqie_account',
          '远端退出番茄登录失败，继续清理本机会话',
          error: error,
          stack: stack,
        );
      }
    }
    try {
      await _collector.logout();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '退出番茄登录失败', error: error, stack: stack);
    }
    _pendingPushAdd = <String>[];
    _pendingPushRemove = <String>[];
    _progressUploadTimer?.cancel();
    _progressUploadTimer = null;
    _pendingProgress = <String, Map<String, dynamic>>{};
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
      final generation = _sessionGeneration;
      final payload = await ApiClient.instance.fanqieAccountProfile(
        cookie: cookie,
        resource: 'user',
        deviceId: _deviceId,
        xTtToken: _xTtToken,
      );
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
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

  Future<void> setSyncRemoteDeletions(bool value) async {
    if (_syncRemoteDeletions == value) return;
    _syncRemoteDeletions = value;
    notifyListeners();
    await _persist();
  }

  /// Computes shelf keys previously confirmed on the remote account that are
  /// now absent from an authoritative full shelf snapshot, excluding any IDs
  /// currently queued for local push.
  static Set<String> computeRemoteDeletions({
    required Set<String> previousRemoteIds,
    required Set<String> currentRemoteIds,
    required Iterable<String> pendingLocalAddIds,
  }) {
    final pending = pendingLocalAddIds.toSet();
    return {
      for (final key in previousRemoteIds)
        if (!currentRemoteIds.contains(key) &&
            !pending.contains(key) &&
            !key.startsWith('local_') &&
            !(key.startsWith('audio:') &&
                pending.contains(key.substring('audio:'.length))))
          key,
    };
  }

  static String _shelfStorageKey(String importKey) {
    if (importKey.startsWith('audio:')) {
      return ShelfStore.keyFor('audio', importKey.substring('audio:'.length));
    }
    return ShelfStore.keyFor('book', importKey);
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
    _busy = true;
    try {
      final cookie = await _sessionCookie();
      if (cookie == null) throw const FanqieNotLoggedInException();
      _status = '正在读取番茄账号…';
      notifyListeners();
      void report(String message) {
        _status = message;
        progress?.call(message);
        notifyListeners();
      }

      final capture = await _collector.collect(
        run,
        report,
        cookie: cookie,
        xTtToken: _xTtToken,
        deviceId: _deviceId,
        onDeviceSelected: (id) {
          if (_isCurrentSession(cookie) &&
              (_deviceId == null || _deviceId!.isEmpty)) {
            _deviceId = id;
            unawaited(_loginSession.writeDeviceId(id));
          }
        },
        onTokenRotated: (token) {
          if (_isCurrentSession(cookie) && token != _xTtToken) {
            _xTtToken = token;
            unawaited(_loginSession.writeToken(token));
          }
        },
        // Sync is a single merge; writing a fresh part set every automatic
        // pull would grow the private capture cache without a user-visible
        // benefit. The import page still owns persisted captures.
        persist: false,
      );
      if (capture == null) throw const FanqieNotLoggedInException();
      if (run.isCancelled) throw BackendRequestAborted('请求已取消');
      for (final source in capture.sources) {
        if (source['resource'] == 'shelf_list' &&
            source['status'] == 'received') {
          final payload = source['payload'];
          if (payload is Map && payload['data'] is Map) {
            final st =
                int.tryParse('${payload['data']['server_time'] ?? 0}') ?? 0;
            if (st > _serverTime) _serverTime = st;
          }
        }
      }
      final preview = await _importer.prepare(capture, run, report);
      final merged = await _importer.merge(preview);
      var removed = 0;
      if (preview.hasShelfSource && !preview.shelfSourceFailed) {
        final stale = computeRemoteDeletions(
          previousRemoteIds: _knownRemoteShelfIds,
          currentRemoteIds: preview.shelfIds,
          pendingLocalAddIds: _pendingPushAdd,
        );
        if (_syncRemoteDeletions &&
            stale.isNotEmpty &&
            ShelfStore.instance.isReady) {
          removed = await ShelfStore.instance.removeKeysSilently([
            for (final key in stale) _shelfStorageKey(key),
          ]);
        }
        if (_isCurrentSession(cookie)) {
          _knownRemoteShelfIds = {...preview.shelfIds};
        }
      }
      final summary = FanqieSyncSummary(
        shelf: merged.shelf,
        removed: removed,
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
      if (_pendingPushAdd.isNotEmpty || _pendingPushRemove.isNotEmpty) {
        unawaited(pushShelf(add: const [], remove: const []));
      }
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
      await checkSession(scene: 'boot');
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
    for (final id in remoteBookIds(add)) {
      if (!_pendingPushAdd.contains(id)) _pendingPushAdd.add(id);
      _pendingPushRemove.remove(id);
    }
    for (final id in remoteBookIds(remove)) {
      if (!_pendingPushRemove.contains(id)) _pendingPushRemove.add(id);
      _pendingPushAdd.remove(id);
    }
    if (_pushScheduled) {
      return Future<FanqiePushResult>.value(const FanqiePushResult(0, 0, 0));
    }
    _pushScheduled = true;
    final result = _pushQueue
        .then((_) async {
          var added = 0;
          var removed = 0;
          while (_pendingPushAdd.isNotEmpty || _pendingPushRemove.isNotEmpty) {
            final currentAdd = _pendingPushAdd;
            final currentRemove = _pendingPushRemove;
            _pendingPushAdd = <String>[];
            _pendingPushRemove = <String>[];
            try {
              final part = await _pushShelfNow(
                add: currentAdd,
                remove: currentRemove,
              );
              added += part.result.added;
              removed += part.result.removed;
              // Retrying at once would spin; the next push or sync retries.
              if (part.retained) break;
            } catch (error, stack) {
              _retainPendingPush(add: currentAdd, remove: currentRemove);
              await _persist();
              AppLog.w(
                'fanqie_account',
                '推送番茄书架变动失败，已保留待重试队列',
                error: error,
                stack: stack,
              );
              break;
            }
          }
          return FanqiePushResult(added, removed, 0);
        })
        .whenComplete(() {
          _pushScheduled = false;
        });
    _pushQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  static bool _isRemoteSuccess(Map<String, dynamic> payload) {
    final status = payload['upstream_status'];
    if (status is! int || status < 200 || status >= 300) return false;
    final code = _upstreamCode(payload);
    return code == null || code == 0;
  }

  Future<({FanqiePushResult result, bool retained})> _pushShelfNow({
    required List<String> add,
    required List<String> remove,
  }) async {
    const nothing = FanqiePushResult(0, 0, 0);
    if (!available) return (result: nothing, retained: false);
    final cookie = await _sessionCookie();
    if (cookie == null || !RustLib.instance.initialized) {
      _retainPendingPush(add: add, remove: remove);
      await _persist();
      return (result: nothing, retained: true);
    }
    final generation = _sessionGeneration;
    final FanqiePushResultDto res;
    try {
      res = await rust.fanqiePushShelfNative(
        cookie: cookie,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        addIds: remoteBookIds(add),
        removeIds: remoteBookIds(remove),
        modifyTimeMs: DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {
      // Never carry one account's failed changes over to the next one.
      if (!_isCurrentSession(cookie)) return (result: nothing, retained: false);
      rethrow;
    }
    final result = FanqiePushResult(res.added, res.removed, 0);
    if (!_isCurrentSession(cookie)) return (result: result, retained: false);
    await _rememberSession(res.deviceId, res.xTtToken, generation: generation);
    final failed =
        res.failedAddIds.isNotEmpty || res.failedRemoveIds.isNotEmpty;
    if (failed) {
      _retainPendingPush(add: res.failedAddIds, remove: res.failedRemoveIds);
    }
    await _persist();
    notifyListeners();
    return (result: result, retained: failed);
  }

  void _retainPendingPush({
    required List<String> add,
    required List<String> remove,
  }) {
    for (final id in add) {
      if (!_pendingPushAdd.contains(id) && !_pendingPushRemove.contains(id)) {
        _pendingPushAdd.add(id);
      }
    }
    for (final id in remove) {
      if (!_pendingPushRemove.contains(id) && !_pendingPushAdd.contains(id)) {
        _pendingPushRemove.add(id);
      }
    }
  }

  /// 节流排队上传阅读/听书进度（默认 15 秒合并同一本书的连续翻页/滚动）。
  void scheduleReadingProgress({
    required String bookId,
    required String itemId,
    int bookType = 0,
    int? readTimestampMs,
    double? itemProgressRate,
    double? progressRate,
    int? currentPlayTime,
    int? playerCumulativeTotalDuration,
    bool? isListenMode,
  }) {
    if (!available || !loggedIn) return;
    final cleanBookId = bookId.trim();
    if (!isAsciiDigits(cleanBookId)) return;
    final item = _buildProgressItem(
      bookId: cleanBookId,
      itemId: itemId,
      bookType: bookType,
      readTimestampMs: readTimestampMs,
      itemProgressRate: itemProgressRate,
      progressRate: progressRate,
      currentPlayTime: currentPlayTime,
      playerCumulativeTotalDuration: playerCumulativeTotalDuration,
      isListenMode: isListenMode,
    );
    _pendingProgress['$bookType:$cleanBookId'] = item;
    _progressUploadTimer ??= Timer(const Duration(seconds: 15), () {
      _progressUploadTimer = null;
      unawaited(_flushPendingProgress());
    });
  }

  Future<void> _flushPendingProgress() async {
    if (_pendingProgress.isEmpty || !available) return;
    final initialGeneration = _sessionGeneration;
    final pending = _pendingProgress;
    _pendingProgress = <String, Map<String, dynamic>>{};
    void retainEntries(
      Iterable<MapEntry<String, Map<String, dynamic>>> rows,
      int expectedGeneration,
    ) {
      if (expectedGeneration != _sessionGeneration) return;
      for (final entry in rows) {
        _pendingProgress.putIfAbsent(entry.key, () => entry.value);
      }
    }

    final cookie = await _sessionCookie();
    if (cookie == null) {
      retainEntries(pending.entries, initialGeneration);
      return;
    }
    final generation = _sessionGeneration;
    final entries = pending.entries.toList();
    for (final chunk in _chunks(entries, 20)) {
      try {
        final payload = await ApiClient.instance.fanqieLibraryResource(
          cookie: cookie,
          resource: 'progress_upload',
          deviceId: _deviceId,
          xTtToken: _xTtToken,
          progressItems: [for (final entry in chunk) entry.value],
          writeMode: 1,
        );
        _rememberDevice(payload, generation: generation);
        await _rememberToken(payload, generation: generation);
        if (!_isRemoteSuccess(payload)) {
          retainEntries(chunk, generation);
          AppLog.w('fanqie_account', '批量上传番茄阅读进度未获确认，已保留待下次重试');
        }
      } catch (error, stack) {
        retainEntries(chunk, generation);
        AppLog.w(
          'fanqie_account',
          '批量上传番茄阅读进度失败，已保留待下次重试',
          error: error,
          stack: stack,
        );
      }
    }
  }

  static Map<String, dynamic> _buildProgressItem({
    required String bookId,
    required String itemId,
    required int bookType,
    int? readTimestampMs,
    double? itemProgressRate,
    double? progressRate,
    int? currentPlayTime,
    int? playerCumulativeTotalDuration,
    bool? isListenMode,
  }) {
    final cleanItemId = itemId.trim();
    return {
      'book_id': bookId,
      'item_id': isAsciiDigits(cleanItemId) ? cleanItemId : bookId,
      'book_type': bookType,
      'read_timestamp_ms':
          readTimestampMs ?? DateTime.now().millisecondsSinceEpoch,
      if (itemProgressRate != null)
        'item_progress_rate': (itemProgressRate.clamp(0, 1) * 100).round(),
      if (progressRate != null)
        'progress_rate': (progressRate.clamp(0, 1) * 100).round(),
      'current_play_time': ?currentPlayTime,
      'player_cumulative_total_duration': ?playerCumulativeTotalDuration,
      'is_listen_mode': ?isListenMode,
    };
  }

  /// 上传阅读/听书进度到官方 `read_progress/upload/v1/`（`write_mode: 1` 同时更新历史）。
  Future<bool> pushReadingProgress({
    required String bookId,
    required String itemId,
    int bookType = 0,
    int? readTimestampMs,
    double? itemProgressRate,
    double? progressRate,
    int? currentPlayTime,
    int? playerCumulativeTotalDuration,
    bool? isListenMode,
    int writeMode = 1,
  }) async {
    if (!available) return false;
    final cleanBookId = bookId.trim();
    if (!isAsciiDigits(cleanBookId)) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    final generation = _sessionGeneration;
    final item = _buildProgressItem(
      bookId: cleanBookId,
      itemId: itemId,
      bookType: bookType,
      readTimestampMs: readTimestampMs,
      itemProgressRate: itemProgressRate,
      progressRate: progressRate,
      currentPlayTime: currentPlayTime,
      playerCumulativeTotalDuration: playerCumulativeTotalDuration,
      isListenMode: isListenMode,
    );
    try {
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'progress_upload',
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        progressItems: [item],
        writeMode: writeMode,
      );
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      return _isRemoteSuccess(payload);
    } catch (error, stack) {
      AppLog.w('fanqie_account', '上传番茄阅读进度失败', error: error, stack: stack);
      return false;
    }
  }

  /// Writes an ordinary bookshelf group, never a collection folder.
  Future<void> writeShelfGroup(List<String> bookIds, String name) async {
    final cookie = await _sessionCookie();
    if (cookie == null) throw const FanqieNotLoggedInException();
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法写入分组');
    }
    final generation = _sessionGeneration;
    try {
      final session = await rust.fanqieWriteShelfGroupNative(
        cookie: cookie,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        bookIds: bookIds,
        groupName: name,
        modifyTimeMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (_isCurrentSession(cookie)) {
        await _rememberSession(
          session.deviceId,
          session.xTtToken,
          generation: generation,
        );
      }
    } catch (error) {
      throw FormatException(unwrapRustError(error));
    }
  }

  /// 番茄书架的分组（官方 `bookshelf_folder`）。
  Future<List<FanqieFolder>> listFolders() async {
    final cookie = await _sessionCookie();
    if (cookie == null || !RustLib.instance.initialized) return const [];
    final generation = _sessionGeneration;
    try {
      final res = await rust.fanqieListFoldersNative(
        cookie: cookie,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
      );
      if (_isCurrentSession(cookie)) {
        await _rememberSession(
          res.deviceId,
          res.xTtToken,
          generation: generation,
        );
      }
      return [
        for (final f in res.folders)
          FanqieFolder(id: f.id, name: f.name, itemCount: f.itemCount.toInt()),
      ];
    } catch (error, stack) {
      AppLog.w('fanqie_account', '读取番茄书架分组失败', error: error, stack: stack);
      return const [];
    }
  }

  /// 新建番茄书架分组。成功返回分组 id，失败返回带上游原话的错误。
  Future<FanqieFolderResult> createFolder(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return const FanqieFolderResult.failure('分组名不能为空');
    final cookie = await _sessionCookie();
    if (cookie == null) {
      AppLog.w('fanqie_account', '新建分组：拿不到登录态 cookie');
      return const FanqieFolderResult.failure('未取得登录态，请重新登录');
    }
    if (!RustLib.instance.initialized) {
      return const FanqieFolderResult.failure('原生核心尚未就绪，请稍后重试');
    }
    final generation = _sessionGeneration;
    try {
      final res = await rust.fanqieCreateFolderNative(
        cookie: cookie,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        name: trimmed,
        modifyTimeMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (_isCurrentSession(cookie)) {
        await _rememberSession(
          res.deviceId,
          res.xTtToken,
          generation: generation,
        );
      }
      if (res.id != null) return FanqieFolderResult.success(res.id!);
      return FanqieFolderResult.failure(res.error ?? '新建分组失败，请稍后重试');
    } catch (error, stack) {
      AppLog.w('fanqie_account', '新建番茄分组失败', error: error, stack: stack);
      return const FanqieFolderResult.failure('新建分组失败，请稍后重试');
    }
  }

  Future<void> _rememberSession(
    String? deviceId,
    String? xTtToken, {
    int? generation,
  }) async {
    if (generation != null && generation != _sessionGeneration) return;
    if ((_deviceId == null || _deviceId!.isEmpty) &&
        deviceId != null &&
        deviceId.trim().isNotEmpty) {
      final id = deviceId.trim();
      _deviceId = id;
      unawaited(_loginSession.writeDeviceId(id));
      AppLog.d('fanqie_account', '固定设备身份: $id');
    }
    if (xTtToken != null &&
        xTtToken.trim().isNotEmpty &&
        xTtToken.trim() != _xTtToken) {
      _xTtToken = xTtToken.trim();
      await _loginSession.writeToken(_xTtToken!);
    }
  }

  @visibleForTesting
  static String? deviceIdFromPayload(Map<String, dynamic> payload) {
    final primary = '${payload['device_id'] ?? ''}'.trim();
    if (primary.isNotEmpty) return primary;
    final fallback = '${payload['_fqapp_device_id'] ?? ''}'.trim();
    return fallback.isEmpty ? null : fallback;
  }

  /// 记住后端本次实际使用的设备 id，后续请求复用它。
  ///
  /// 后端的响应里带 `device_id` 或 `_fqapp_device_id`；第一次不传时它自己挑
  /// 一个，我们记下来之后就固定住 —— 否则每次请求换设备，上游按设备隔离的
  /// 数据就会来回跳。
  void _rememberDevice(Map<String, dynamic> payload, {int? generation}) {
    if (generation != null && generation != _sessionGeneration) return;
    if (_deviceId != null && _deviceId!.isNotEmpty) return;
    final id = deviceIdFromPayload(payload);
    if (id == null) return;
    _deviceId = id;
    unawaited(_loginSession.writeDeviceId(id));
    AppLog.d('fanqie_account', '固定设备身份: $id');
  }

  Future<void> _rememberToken(
    Map<String, dynamic> payload, {
    int? generation,
  }) async {
    if (generation != null && generation != _sessionGeneration) return;
    final token =
        '${payload['x_tt_token'] ?? payload['_fqapp_x_tt_token'] ?? ''}'.trim();
    if (token.isEmpty || token == _xTtToken) return;
    _xTtToken = token;
    await _loginSession.writeToken(token);
  }

  /// 上游业务码（`payload.code`）。外层 `code` 恒为 0，业务码在内层。
  static int? _upstreamCode(Map<String, dynamic> payload) {
    final inner = payload['payload'];
    if (inner is! Map) return null;
    final code = inner['code'];
    if (code is int) return code;
    return int.tryParse('$code');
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
    if (cookie == null || !RustLib.instance.initialized) return 0;
    final generation = _sessionGeneration;
    try {
      final res = await rust.fanqiePutBooksInFolderNative(
        cookie: cookie,
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        folderId: folderId,
        bookIds: bookIds,
        operate: operate,
        modifyTimeMs: DateTime.now().millisecondsSinceEpoch,
        originFolderId: originFolderId,
      );
      if (_isCurrentSession(cookie)) {
        await _rememberSession(
          res.deviceId,
          res.xTtToken,
          generation: generation,
        );
      }
      return res.count;
    } catch (error, stack) {
      AppLog.w('fanqie_account', '番茄分组操作失败', error: error, stack: stack);
      return 0;
    }
  }

  /// 评论互动结果：成功与否，外加给用户看的一句话。
  Future<bool> _commentAct(
    Future<Map<String, dynamic>> Function(String cookie, String? xTtToken) send,
  ) async {
    if (!available) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    try {
      final generation = _sessionGeneration;
      final payload = await send(cookie, _xTtToken);
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      return true;
    } catch (error, stack) {
      AppLog.w('fanqie_account', '评论互动失败', error: error, stack: stack);
      return false;
    }
  }

  /// 点赞/取消点赞一条书评或段评（[objectId] 为评论 id）。
  Future<bool> likeComment(String objectId, {required bool liked}) =>
      _commentAct(
        (cookie, token) => ApiClient.instance.fanqieCommentAction(
          cookie: cookie,
          xTtToken: token,
          action: 'like_comment',
          deviceId: _deviceId,
          objectId: objectId,
          liked: liked,
        ),
      );

  /// 点赞/取消点赞一条回复。
  Future<bool> likeReply(String objectId, {required bool liked}) => _commentAct(
    (cookie, token) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      xTtToken: token,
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
    (cookie, token) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      xTtToken: token,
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
    (cookie, token) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      xTtToken: token,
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
    (cookie, token) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      xTtToken: token,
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
    (cookie, token) => ApiClient.instance.fanqieCommentAction(
      cookie: cookie,
      xTtToken: token,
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
        (cookie, token) => ApiClient.instance.fanqieCommentAction(
          cookie: cookie,
          xTtToken: token,
          action: 'del_comment',
          deviceId: _deviceId,
          objectId: commentId,
          commentSource: serviceId,
          groupType: 1,
        ),
      );

  /// 获取指定书籍的云端书签列表（官方 `GET /reading/reader/bookmark/list/`）。
  Future<List<Map<String, dynamic>>> listBookmarks(
    String bookId, {
    int offset = 0,
  }) async => await _fetchBookmarks(bookId, offset: offset) ?? const [];

  /// 读取失败返回 null，与「云端没有书签」区分开。
  Future<List<Map<String, dynamic>>?> _fetchBookmarks(
    String bookId, {
    int offset = 0,
  }) async {
    if (!available || !isAsciiDigits(bookId.trim())) return null;
    final cookie = await _sessionCookie();
    if (cookie == null) return null;
    try {
      final generation = _sessionGeneration;
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'bookmark_list',
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        bookIds: [bookId.trim()],
        offset: offset,
      );
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      if (!_isRemoteSuccess(payload)) return null;
      final inner = payload['payload'];
      final data = inner is Map ? inner['data'] : null;
      final list = data is Map ? data['bookmark_data'] : null;
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    } catch (error, stack) {
      AppLog.w('fanqie_account', '读取番茄书签列表失败', error: error, stack: stack);
      return null;
    }
  }

  /// 逐页读完整本书的云端书签（每页 50 条）；任何一页失败都视为整体失败，
  /// 否则没读到的书签会被当成云端缺失而重复上传。
  Future<List<Map<String, dynamic>>> _fetchAllBookmarks(String bookId) async {
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    while (true) {
      final page = await _fetchBookmarks(bookId, offset: rows.length);
      if (page == null) throw StateError('读取云端书签失败');
      var fresh = false;
      for (final row in page) {
        fresh |= seen.add('${row['item_id'] ?? ''}:${row['line_pos'] ?? 0}');
      }
      rows.addAll(page);
      if (page.length < 50 || !fresh) return rows;
    }
  }

  /// 同步书签增删（官方 `POST /reading/reader/bookmark/sync/`）。
  Future<bool> syncBookmarks({
    List<Map<String, dynamic>> add = const [],
    List<String> deleteIds = const [],
  }) async {
    if (!available || (add.isEmpty && deleteIds.isEmpty)) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    try {
      final generation = _sessionGeneration;
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'bookmark_sync',
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        addBookmarkData: add,
        delBookmarkIds: deleteIds,
      );
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      return _isRemoteSuccess(payload);
    } catch (error, stack) {
      AppLog.w('fanqie_account', '同步番茄书签失败', error: error, stack: stack);
      return false;
    }
  }

  /// 双向同步单本书的云端书签（拉取远端 → 上传本地独占 → 写入远端独占）。
  /// 返回本次从云端合入本地的书签数量。
  Future<int> syncBookBookmarks(String bookId) async {
    final cleanBookId = bookId.trim();
    if (!available || !isAsciiDigits(cleanBookId)) return 0;
    if (!ReaderBookmarkStore.instance.isReady) return 0;
    final remote = await _fetchAllBookmarks(cleanBookId);
    final local = await ReaderBookmarkStore.instance.loadBook(cleanBookId);
    final remoteKeys = <String>{
      for (final row in remote)
        '${row['item_id'] ?? ''}:${row['line_pos'] ?? 0}',
    };
    final localKeys = <String>{
      for (final bm in local) '${bm.chapterId}:${bm.sourceOffset}',
    };
    final toUpload = <Map<String, dynamic>>[
      for (final bm in local)
        if (isAsciiDigits(bm.chapterId) &&
            !remoteKeys.contains('${bm.chapterId}:${bm.sourceOffset}'))
          {
            'book_id': cleanBookId,
            'item_id': bm.chapterId,
            'para_content': bm.text,
            'bookmark_type': 0,
            'line_pos': bm.sourceOffset,
            'modify_time': bm.createdAt,
            'is_public': false,
          },
    ];
    var uploaded = true;
    for (var start = 0; uploaded && start < toUpload.length; start += 20) {
      uploaded = await syncBookmarks(
        add: toUpload.sublist(start, min(start + 20, toUpload.length)),
      );
    }
    var addedLocal = 0;
    for (final row in remote) {
      final itemId = '${row['item_id'] ?? ''}'.trim();
      final offset = int.tryParse('${row['line_pos'] ?? 0}') ?? 0;
      if (itemId.isEmpty || offset < 0) continue;
      if (localKeys.contains('$itemId:$offset')) continue;
      final createdAt =
          int.tryParse('${row['modify_time'] ?? 0}') ??
          DateTime.now().millisecondsSinceEpoch;
      final text = '${row['para_content'] ?? ''}'.trim();
      try {
        await ReaderBookmarkStore.instance.add(
          ReaderBookmark(
            bookId: cleanBookId,
            chapterId: itemId,
            title: text.isEmpty
                ? '云端书签'
                : (text.length > 24 ? '${text.substring(0, 24)}…' : text),
            text: text,
            sourceOffset: offset,
            createdAt: createdAt > 0
                ? createdAt
                : DateTime.now().millisecondsSinceEpoch,
          ),
        );
        addedLocal++;
      } on StateError catch (error, stack) {
        AppLog.w(
          'fanqie_account',
          '合并云端书签已停止（本机书签不可用或已达上限）',
          error: error,
          stack: stack,
        );
        break;
      } catch (error, stack) {
        // Ignore single malformed/duplicate bookmark rows.
        AppLog.w('fanqie_account', '跳过异常云端书签条目', error: error, stack: stack);
      }
    }
    if (!uploaded) throw StateError('上传本地书签失败');
    return addedLocal;
  }

  /// 上报书架置顶（官方 `POST /reading/bookapi/bookshelf/topping/report/v1/`）。
  Future<bool> reportTopping(List<Map<String, dynamic>> datas) async {
    if (!available || datas.isEmpty) return false;
    final cookie = await _sessionCookie();
    if (cookie == null) return false;
    try {
      final generation = _sessionGeneration;
      final payload = await ApiClient.instance.fanqieLibraryResource(
        cookie: cookie,
        resource: 'topping_report',
        deviceId: _deviceId,
        xTtToken: _xTtToken,
        toppingDatas: datas,
      );
      _rememberDevice(payload, generation: generation);
      await _rememberToken(payload, generation: generation);
      return _isRemoteSuccess(payload);
    } catch (error, stack) {
      AppLog.w('fanqie_account', '上报番茄书架置顶失败', error: error, stack: stack);
      return false;
    }
  }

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
      await preferences.setBool(_syncDeletionsKey, _syncRemoteDeletions);
      await preferences.setInt(_shelfServerTimeKey, _serverTime);
      if (_knownRemoteShelfIds.isEmpty) {
        await preferences.remove(_remoteShelfIdsKey);
      } else {
        await preferences.setStringList(
          _remoteShelfIdsKey,
          _knownRemoteShelfIds.toList(),
        );
      }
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
      if (_pendingPushAdd.isEmpty && _pendingPushRemove.isEmpty) {
        await preferences.remove(_pendingPushKey);
      } else {
        await preferences.setString(
          _pendingPushKey,
          jsonEncode({'add': _pendingPushAdd, 'remove': _pendingPushRemove}),
        );
      }
    } catch (error, stack) {
      AppLog.w('fanqie_account', '保存番茄账号同步状态失败', error: error, stack: stack);
    }
  }
}
