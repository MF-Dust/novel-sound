import 'package:flutter/foundation.dart';

import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

/// 站内手机号登录拿到的番茄会话 cookie。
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

  final SecureKeyStorage _storage;

  Future<String?> read() async {
    try {
      final value = await _storage.read(_key);
      final cookie = value?.trim() ?? '';
      return cookie.isEmpty ? null : cookie;
    } catch (_) {
      // 平台没有安全存储（或通道不可用）时按未登录处理，不影响网页登录。
      return null;
    }
  }

  Future<void> write(String cookie) async {
    final value = cookie.trim();
    if (value.isEmpty) return;
    try {
      await _storage.write(_key, value);
    } catch (_) {
      // 写失败只影响下次启动能否自动续用，本次会话仍然有效。
    }
  }

  Future<void> clear() async {
    try {
      await _storage.delete(_key);
    } catch (_) {
      // 同上：删不掉也不该让退出登录失败。
    }
  }
}
