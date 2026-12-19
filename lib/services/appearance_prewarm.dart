import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';

/// 首帧之前的外观预热：读主题键写进全局 notifier。
///
/// 首帧主题：本地数据还没读完就画骨架，会让「系统浅色 + 应用内强制深色」
/// 的用户先闪一整屏浅色。外观偏好只有单个键，读它比整包本地数据快得多，
/// 所以先单独预热一次，再进 runApp。
///
/// 失败不阻塞启动：整包本地数据后面还会再读一次并覆盖。
Future<void> primeAppearance() async {
  try {
    final sp = await SharedPreferences.getInstance();
    // 按值判类型：历史脏数据退化成默认主题。
    final savedTheme = sp.get(themeModeKey);
    themeModeNotifier.value = themeModeFromName(
      savedTheme is String ? savedTheme : null,
    );
  } catch (_) {
    // 读不到就沿用初值，行为与预热前一致。
  }
}

/// 带等待上限的预热：`runApp` 不能为了等偏好而被平台通道无限期挡住。
Future<void> primeWithBudget(Duration budget) async {
  await primeAppearance().timeout(budget, onTimeout: () {});
}
