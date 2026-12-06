import 'package:material_ui/material_ui.dart';

import 'desktop_shell_scope.dart';

/// 主界面响应式的宽度与视口高度断点。
const double kCompactWidthBreakpoint = 600.0;
const double kSideNavBreakpoint = 840.0;
const double kSideNavExpandedBreakpoint = 1180.0;
const double kHomeMaxContentWidth = 1680.0;
const double kListMaxContentWidth = 1080.0;
const double kUgcSingleMaxWidth = 760.0;
const double kUgcTwoColumnMaxWidth = 1360.0;
const double kShortViewportHeight = 500.0;

/// 书城/推荐页的响应式水平栏距。
double responsiveHorizontalGutter(double width) {
  if (width < kCompactWidthBreakpoint) return 16.0;
  if (width < kSideNavBreakpoint) return 20.0;
  return 24.0;
}

/// 书城书籍网格的响应式列间距。
double responsiveGridGap(double width) {
  if (width < kCompactWidthBreakpoint) return 12.0;
  if (width < kSideNavBreakpoint) return 14.0;
  return 16.0;
}

/// 书架、我的与档案功能页的响应式水平栏距。
double responsiveArchiveGutter(double width) {
  if (width < 420.0) return 16.0;
  if (width < kCompactWidthBreakpoint) return 20.0;
  return 24.0;
}

/// 标记主壳层当前是否采用侧边导航栏，供内层页面决定底部留白与布局策略。
class MainShellLayoutScope extends InheritedWidget {
  const MainShellLayoutScope({
    super.key,
    required this.usesSideNavigation,
    required super.child,
  });

  final bool usesSideNavigation;

  static bool usesSideNavigationOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<MainShellLayoutScope>();
    if (scope != null) return scope.usesSideNavigation;
    return DesktopShellScope.hasFrameOf(context);
  }

  @override
  bool updateShouldNotify(MainShellLayoutScope oldWidget) =>
      usesSideNavigation != oldWidget.usesSideNavigation;
}
