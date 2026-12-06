import 'package:flutter/foundation.dart';

/// 壳层四个一级页面里「当前显示哪一个」。
///
/// 页面用它的变化来暂停/恢复播放器、取消定时器，但**不再依赖 `TickerMode`
/// 这个 InheritedWidget**。原因：`TickerMode.enabled` 翻转会让所有读过它的
/// 页面走一次 `didChangeDependencies` → 整页重建；真机日志里每次切底部 tab
/// 都跟着一次 50–280ms 的 UI 帧（dock 自身构建只要 0ms）。
///
/// `null` 表示没有壳层（独立页面），按「可见」处理。
final ValueNotifier<int?> shellVisibleTab = ValueNotifier<int?>(null);
