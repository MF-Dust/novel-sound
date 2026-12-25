import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../services/desktop_platform.dart';
import 'adaptive_nav_rail.dart';
import 'apple_books/apple_books_design.dart';
import 'app_nav_destinations.dart';
import 'desktop_shell_scope.dart';
import 'desktop_window_bar.dart';

final desktopTab = DesktopTabs();

/// 桌面端主导航用保活标签页，记录最近访问顺序以支持鼠标侧键后退。
class DesktopTabs extends ValueNotifier<int> {
  DesktopTabs() : super(0);

  final _previous = <int>[];

  @override
  set value(int next) {
    if (value == next) return;
    _previous.remove(next);
    _previous.add(value);
    super.value = next;
  }

  void back() {
    if (_previous.isEmpty) return;
    super.value = _previous.removeLast();
  }
}

class DesktopAppFrame extends StatelessWidget {
  const DesktopAppFrame({super.key, required this.child});
  final Widget child;

  static const _destinations = kAppNavDestinations;

  void _select(int index) {
    DesktopPlatform.navigatorKey.currentState?.popUntil(
      (route) => route.isFirst,
    );
    desktopTab.value = index;
  }

  void _openSettings() {
    if (DesktopShellState.onSettingsPage.value) return;
    DesktopPlatform.navigatorKey.currentState?.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
  }

  void _openSearch() {
    if (DesktopShellState.onSearchPage.value) return;
    final navigator = DesktopPlatform.navigatorKey.currentState;
    final navContext = navigator?.context;
    if (navigator == null || navContext == null) return;
    navigator.push(
      SearchRoute.open<void>(navContext, builder: (_) => const SearchPage()),
    );
  }

  void _navigateBack() {
    DesktopPlatform.navigatorKey.currentState?.maybePop();
  }

  void _toggleSidebarIfAllowed() {
    if (DesktopShellState.readerChrome.value != null) return;
    DesktopShellState.toggleSidebar();
  }

  Widget _wrapDesktopCommands(Widget content) {
    final shortcuts = <ShortcutActivator, Intent>{
      const SingleActivator(LogicalKeyboardKey.digit1, control: true):
          const _SelectDesktopTabIntent(0),
      const SingleActivator(LogicalKeyboardKey.digit1, meta: true):
          const _SelectDesktopTabIntent(0),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true):
          const _SelectDesktopTabIntent(1),
      const SingleActivator(LogicalKeyboardKey.digit2, meta: true):
          const _SelectDesktopTabIntent(1),
      const SingleActivator(LogicalKeyboardKey.digit3, control: true):
          const _SelectDesktopTabIntent(2),
      const SingleActivator(LogicalKeyboardKey.digit3, meta: true):
          const _SelectDesktopTabIntent(2),
      const SingleActivator(LogicalKeyboardKey.comma, control: true):
          const _OpenDesktopSettingsIntent(),
      const SingleActivator(LogicalKeyboardKey.comma, meta: true):
          const _OpenDesktopSettingsIntent(),
      const SingleActivator(LogicalKeyboardKey.keyK, control: true):
          const _OpenDesktopSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
          const _OpenDesktopSearchIntent(),
      const SingleActivator(LogicalKeyboardKey.bracketLeft, control: true):
          const _DesktopBackIntent(),
      const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
          const _DesktopBackIntent(),
      const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
          const _DesktopBackIntent(),
      const SingleActivator(LogicalKeyboardKey.keyB, control: true):
          const _ToggleDesktopSidebarIntent(),
      const SingleActivator(LogicalKeyboardKey.keyB, meta: true):
          const _ToggleDesktopSidebarIntent(),
    };
    final commandTree = Shortcuts(
      shortcuts: shortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          _SelectDesktopTabIntent: CallbackAction<_SelectDesktopTabIntent>(
            onInvoke: (intent) {
              _select(intent.index);
              return null;
            },
          ),
          _OpenDesktopSettingsIntent:
              CallbackAction<_OpenDesktopSettingsIntent>(
                onInvoke: (_) {
                  _openSettings();
                  return null;
                },
              ),
          _OpenDesktopSearchIntent: CallbackAction<_OpenDesktopSearchIntent>(
            onInvoke: (_) {
              _openSearch();
              return null;
            },
          ),
          _DesktopBackIntent: CallbackAction<_DesktopBackIntent>(
            onInvoke: (_) {
              _navigateBack();
              return null;
            },
          ),
          _ToggleDesktopSidebarIntent:
              CallbackAction<_ToggleDesktopSidebarIntent>(
                onInvoke: (_) {
                  _toggleSidebarIfAllowed();
                  return null;
                },
              ),
        },
        child: content,
      ),
    );
    if (defaultTargetPlatform != TargetPlatform.macOS) return commandTree;
    return PlatformMenuBar(
      menus: [
        PlatformMenu(
          label: '什锦铺',
          menus: [
            PlatformMenuItem(
              label: '设置',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.comma,
                meta: true,
              ),
              onSelected: _openSettings,
            ),
          ],
        ),
        PlatformMenu(
          label: '显示',
          menus: [
            PlatformMenuItem(
              label: '主页',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit1,
                meta: true,
              ),
              onSelected: () => _select(0),
            ),
            PlatformMenuItem(
              label: '书库',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit2,
                meta: true,
              ),
              onSelected: () => _select(1),
            ),
            PlatformMenuItem(
              label: '我的',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit3,
                meta: true,
              ),
              onSelected: () => _select(2),
            ),
            PlatformMenuItemGroup(
              members: [
                PlatformMenuItem(
                  label: '搜索',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.keyK,
                    meta: true,
                  ),
                  onSelected: _openSearch,
                ),
                PlatformMenuItem(
                  label: '返回',
                  shortcut: const SingleActivator(
                    LogicalKeyboardKey.bracketLeft,
                    meta: true,
                  ),
                  onSelected: _navigateBack,
                ),
              ],
            ),
          ],
        ),
      ],
      child: commandTree,
    );
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kBackMouseButton) {
      return;
    }
    final nav = DesktopPlatform.navigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      unawaited(nav.maybePop());
    } else {
      desktopTab.back();
    }
  }

  @override
  // MaterialApp.builder is above its Navigator. The frame's own tooltips need
  // an overlay here; the page Navigator below cannot host a sibling's tooltip.
  Widget build(BuildContext context) => Overlay.wrap(
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      child: _wrapDesktopCommands(
        ValueListenableBuilder<bool>(
          valueListenable: DesktopPlatform.fullscreen,
          builder: (context, full, _) {
            if (full) return child;
            final palette = AppleBooksPalette.of(context);
            return DesktopShellScope(
              hasFrame: true,
              child: ValueListenableBuilder<DesktopReaderChrome?>(
                valueListenable: DesktopShellState.readerChrome,
                builder: (context, readerChrome, _) {
                  final hideNavPane = readerChrome != null;
                  final frameCanvas =
                      readerChrome?.barBackground ?? palette.sidebar;
                  final frameLine = readerChrome?.border ?? palette.separator;
                  return Material(
                    color: frameCanvas,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final canExpand = constraints.maxWidth >= 1040;
                        final compactRail = constraints.maxWidth < 680;
                        final collapsedWidth = compactRail ? 56.0 : 68.0;
                        const expandedWidth = 224.0;
                        return ValueListenableBuilder<bool>(
                          valueListenable: DesktopShellState.sidebarExpanded,
                          builder: (context, userExpanded, _) {
                            final expanded = canExpand && userExpanded;
                            return Column(
                              children: [
                                DesktopWindowBar(
                                  canToggleSidebar: !hideNavPane && canExpand,
                                  sidebarExpanded: expanded,
                                  readerChrome: readerChrome,
                                ),
                                Expanded(
                                  child: hideNavPane
                                      ? DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: frameCanvas,
                                            border: Border(
                                              top: BorderSide(
                                                color: frameLine,
                                                width: 0.5,
                                              ),
                                            ),
                                          ),
                                          child: child,
                                        )
                                      : SideNavShell(
                                          expanded: expanded,
                                          collapsedWidth: collapsedWidth,
                                          expandedWidth: expandedWidth,
                                          reduceMotion:
                                              MediaQuery.disableAnimationsOf(
                                                context,
                                              ),
                                          sidebarBuilder:
                                              (
                                                context,
                                                progress,
                                                visualWidth,
                                              ) => _DesktopNavPane(
                                                key: const Key(
                                                  'desktop-nav-pane',
                                                ),
                                                compactRail: compactRail,
                                                progress: progress,
                                                collapsedWidth: collapsedWidth,
                                                expandedWidth: expandedWidth,
                                                palette: palette,
                                                onSelectTab: _select,
                                                onOpenSettings: _openSettings,
                                              ),
                                          content: DecoratedBox(
                                            position:
                                                DecorationPosition.foreground,
                                            decoration: ShapeDecoration(
                                              shape: RoundedSuperellipseBorder(
                                                borderRadius:
                                                    const BorderRadius.only(
                                                      topLeft: Radius.circular(
                                                        12,
                                                      ),
                                                    ),
                                                side: BorderSide(
                                                  color: palette.separator,
                                                  width: 0.5,
                                                ),
                                              ),
                                            ),
                                            child: ClipRSuperellipse(
                                              borderRadius:
                                                  const BorderRadius.only(
                                                    topLeft: Radius.circular(
                                                      12,
                                                    ),
                                                  ),
                                              child: ColoredBox(
                                                color: palette.canvas,
                                                child: child,
                                              ),
                                            ),
                                          ),
                                        ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    ),
  );
}

class _SelectDesktopTabIntent extends Intent {
  const _SelectDesktopTabIntent(this.index);
  final int index;
}

class _OpenDesktopSettingsIntent extends Intent {
  const _OpenDesktopSettingsIntent();
}

class _OpenDesktopSearchIntent extends Intent {
  const _OpenDesktopSearchIntent();
}

class _DesktopBackIntent extends Intent {
  const _DesktopBackIntent();
}

class _ToggleDesktopSidebarIntent extends Intent {
  const _ToggleDesktopSidebarIntent();
}

class _DesktopNavPane extends StatelessWidget {
  const _DesktopNavPane({
    super.key,
    required this.compactRail,
    required this.progress,
    required this.collapsedWidth,
    required this.expandedWidth,
    required this.palette,
    required this.onSelectTab,
    required this.onOpenSettings,
  });

  final bool compactRail;
  final double progress;
  final double collapsedWidth;
  final double expandedWidth;
  final AppleBooksPalette palette;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final visualWidth = ui.lerpDouble(collapsedWidth, expandedWidth, progress)!;
    final showCompactLabel = !compactRail;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: DecoratedBox(
        decoration: BoxDecoration(color: palette.sidebar),
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.centerLeft,
            minWidth: expandedWidth,
            maxWidth: expandedWidth,
            child: ValueListenableBuilder<int>(
              valueListenable: desktopTab,
              builder: (context, selectedIndex, _) =>
                  ValueListenableBuilder<bool>(
                    valueListenable: DesktopShellState.onSettingsPage,
                    builder: (context, inSettings, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 6),
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                RailSectionHeader(
                                  title: '阅读',
                                  progress: progress,
                                  palette: palette,
                                ),
                                for (
                                  var i = 0;
                                  i < DesktopAppFrame._destinations.length;
                                  i++
                                )
                                  RailNavItem(
                                    key: ValueKey('desktop-nav-tab-$i'),
                                    icon: (!inSettings && selectedIndex == i)
                                        ? DesktopAppFrame
                                              ._destinations[i]
                                              .activeIcon
                                        : DesktopAppFrame._destinations[i].icon,
                                    label:
                                        DesktopAppFrame._destinations[i].label,
                                    selected: !inSettings && selectedIndex == i,
                                    progress: progress,
                                    collapsedWidth: collapsedWidth,
                                    expandedWidth: expandedWidth,
                                    showCompactLabel: showCompactLabel,
                                    palette: palette,
                                    onTap: () => onSelectTab(i),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 12),
                          child: SizedBox(
                            width: math.max(0.0, visualWidth - 24),
                            child: Divider(
                              height: 0.5,
                              thickness: 0.5,
                              color: palette.separator,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        RailSectionHeader(
                          title: '偏好',
                          progress: progress,
                          palette: palette,
                        ),
                        RailNavItem(
                          key: const Key('desktop-settings'),
                          icon: inSettings
                              ? CupertinoIcons.settings_solid
                              : CupertinoIcons.settings,
                          label: '设置',
                          selected: inSettings,
                          progress: progress,
                          collapsedWidth: collapsedWidth,
                          expandedWidth: expandedWidth,
                          showCompactLabel: showCompactLabel,
                          palette: palette,
                          onTap: onOpenSettings,
                        ),
                        const SizedBox(height: 10),
                      ],
                    ),
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
