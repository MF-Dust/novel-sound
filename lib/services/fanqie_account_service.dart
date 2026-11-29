import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'fanqie_library_capture_service.dart';
import 'fanqie_library_import_service.dart';

/// Thrown when a sync needs an official session but the persisted WebView
/// login is absent or has expired.
class FanqieNotLoggedInException implements Exception {
  const FanqieNotLoggedInException();

  @override
  String toString() => '尚未登录番茄账号';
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

  Map<String, dynamic> toJson() => {
    'shelf': shelf,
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
  bool _busy = false;
  bool _autoSync = false;
  DateTime? _lastSync;
  FanqieSyncSummary? _lastSummary;
  String? _status;
  Future<void>? _initializing;

  /// Web has no native login window. Android, iOS, Windows, macOS and Linux
  /// each provide an official login surface.
  bool get available => !kIsWeb;

  bool get busy => _busy;
  bool get loggedIn => _cookie != null;
  bool get autoSync => _autoSync;
  DateTime? get lastSync => _lastSync;
  FanqieSyncSummary? get lastSummary => _lastSummary;

  /// Human-readable capture/parse progress while [busy].
  String? get status => _status;

  /// Load persisted preferences once. Cheap: no WebView or network access.
  Future<void> initialize() => _initializing ??= _loadPreferences();

  Future<void> _loadPreferences() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      _autoSync = preferences.getBool(_autoSyncKey) ?? false;
      _lastSync = DateTime.tryParse(preferences.getString(_lastSyncKey) ?? '');
      final summary = preferences.getString(_lastSummaryKey);
      if (summary != null) _lastSummary = FanqieSyncSummary.decode(summary);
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
    final changed = cookie != _cookie;
    _cookie = cookie;
    if (changed) notifyListeners();
    return cookie != null;
  }

  /// Show the official login page. Returns false when the user cancelled.
  Future<bool> login({bool? dark, bool eink = false}) async {
    if (!available) return false;
    final cookie = await _collector.login(dark: dark, eink: eink);
    if (cookie == null) return false;
    _cookie = cookie;
    notifyListeners();
    return true;
  }

  /// Clear the official WebView session and forget local sync bookkeeping.
  Future<void> logout() async {
    try {
      await _collector.logout();
    } catch (error, stack) {
      AppLog.w('fanqie_account', '退出番茄登录失败', error: error, stack: stack);
    }
    _cookie = null;
    _lastSync = null;
    _lastSummary = null;
    _status = null;
    await _persist();
    notifyListeners();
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
    final cookie = _cookie ?? await _collector.session();
    if (cookie == null) throw const FanqieNotLoggedInException();
    _cookie = cookie;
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
        history: merged.history,
        books: preview.records.length,
        matched: preview.matched,
        unresolved: preview.unresolved,
        shelfSourceFailed: preview.shelfSourceFailed,
        finishedAt: DateTime.now(),
      );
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
