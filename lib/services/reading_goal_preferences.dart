import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 本机每日阅读目标（分钟）。0 表示关闭每日目标提示。
class ReadingGoalPreferences extends ValueNotifier<int> {
  ReadingGoalPreferences._() : super(defaultMinutes);

  static final ReadingGoalPreferences instance = ReadingGoalPreferences._();

  static const storageKey = 'reading_daily_goal_minutes';
  static const defaultMinutes = 30;
  static const maxMinutes = 600;
  static const presets = [0, 15, 30, 45, 60, 90, 120];

  bool _loaded = false;
  Future<void>? _loading;
  int _revision = 0;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    final revision = _revision;
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getInt(storageKey);
      if (revision == _revision &&
          saved != null &&
          saved >= 0 &&
          saved <= maxMinutes) {
        value = saved;
      }
      _loaded = true;
    } catch (_) {
      // 可选偏好读取失败时保留默认值。
    } finally {
      _loading = null;
    }
  }

  Future<void> setGoalMinutes(int minutes) async {
    final clamped = minutes.clamp(0, maxMinutes);
    _revision++;
    value = clamped;
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(storageKey, clamped);
    } catch (_) {
      // 会话内立即生效，落盘失败不阻断使用。
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    _revision++;
    value = defaultMinutes;
  }
}
