import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

/// 站内手机号登录拿到的番茄会话 cookie、Token 与固定设备 id。
///
/// 只存在平台安全存储里：不进备份、不进日志、不进采集文件，也不随
/// `SharedPreferences` 落到明文。网页登录（WebView）的会话仍由 WebView 自己
/// 保存，两者互不覆盖：哪一份还在用就带哪一份。
class FanqieLoginSession {
  FanqieLoginSession._({SecureKeyStorage? storage})
    : _storage = storage ?? defaultSecureKeyStorage();

  static final FanqieLoginSession instance = FanqieLoginSession._();

  /// 测试用：换成内存实现，不驱动平台通道。
  @visibleForTesting
  factory FanqieLoginSession.withStorage(SecureKeyStorage storage) =>
      FanqieLoginSession._(storage: storage);

  /// 键名带版本号：以后要换存储位置时能安全地同时存在。
  static const _key = 'fqapp_fanqie_login_cookie_v1';
  static const _tokenKey = 'fqapp_fanqie_tt_token_v1';
  static const _deviceIdKey = 'fqapp_fanqie_device_id_v1';

  final SecureKeyStorage _storage;

  Future<String?> _readKey(String key) async {
    try {
      final value = await _storage.read(key);
      final trimmed = value?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } catch (error, stack) {
      AppLog.w(
        'fanqie_login_session',
        '读取安全存储键 $key 失败',
        error: error,
        stack: stack,
      );
      return null;
    }
  }

  Future<void> _writeKey(String key, String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return;
    try {
      await _storage.write(key, trimmed);
    } catch (error, stack) {
      // 写失败只影响下次启动能否自动续用，本次会话仍然有效。
      AppLog.w(
        'fanqie_login_session',
        '写入安全存储键 $key 失败',
        error: error,
        stack: stack,
      );
    }
  }

  Future<void> _deleteKey(String key) async {
    try {
      await _storage.delete(key);
    } catch (error, stack) {
      // 同上：删不掉也不该让退出登录失败。
      AppLog.w(
        'fanqie_login_session',
        '删除安全存储键 $key 失败',
        error: error,
        stack: stack,
      );
    }
  }

  Future<String?> read() => _readKey(_key);

  Future<void> write(String cookie) => _writeKey(_key, cookie);

  Future<String?> readToken() => _readKey(_tokenKey);

  Future<void> writeToken(String token) => _writeKey(_tokenKey, token);

  Future<void> clearToken() => _deleteKey(_tokenKey);

  Future<String?> readDeviceId() => _readKey(_deviceIdKey);

  Future<void> writeDeviceId(String deviceId) =>
      _writeKey(_deviceIdKey, deviceId);

  Future<void> clearDeviceId() => _deleteKey(_deviceIdKey);

  Future<void> clear() async {
    await _deleteKey(_key);
    await _deleteKey(_tokenKey);
    await _deleteKey(_deviceIdKey);
  }
}
