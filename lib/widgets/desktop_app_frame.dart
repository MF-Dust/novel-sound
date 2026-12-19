import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../pages/settings_page.dart';
import '../services/desktop_platform.dart';
import 'adaptive_nav_rail.dart';
import 'apple_books/apple_books_design.dart';
import 'desktop_shell_scope.dart';
import 'desktop_window_bar.dart';

final desktopTab = ValueNotifier<int>(0);

class DesktopAppFrame extends StatelessWidget {
  const DesktopAppFrame({super.key, required this.child});
  final Widget child;

  static const _destinations = <
    ({IconData icon, IconData activeIcon, String label})
  >[
    (
      icon: CupertinoIcons.book,
      activeIcon: CupertinoIcons.book_fill,
      label: '主页',
    ),
    (
      icon: CupertinoIcons.rectangle_stack,
      activeIcon: CupertinoIcons.rectangle_stack_fill,
      label: '书库',
    ),
    (
      icon: CupertinoIcons.person_crop_circle,
      activeIcon: CupertinoIcons.person_crop_circle_fill,
      label: '我的',
    ),
  ];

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

  @override
  // MaterialApp.builder is above its Navigator. The frame's own tooltips need
  // an overlay here; the page Navigator below cannot host a sibling's tooltip.
  Widget build(BuildContext context) => Overlay.wrap(
    child: ValueListenableBuilder<bool>(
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
                                      reduceMotion: MediaQuery
                                          .disableAnimationsOf(context),
                                      sidebarBuilder:
                                          (context, progress, visualWidth) =>
                                              _DesktopNavPane(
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
                                        position: DecorationPosition.foreground,
                                        decoration: ShapeDecoration(
                                          shape: RoundedSuperellipseBorder(
                                            borderRadius:
                                                const BorderRadius.only(
                                                  topLeft: Radius.circular(12),
                                                ),
                                            side: BorderSide(
                                              color: palette.separator,
                                              width: 0.5,
                                            ),
                                          ),
                                        ),
                                        child: ClipRSuperellipse(
                                          borderRadius: const BorderRadius.only(
                                            topLeft: Radius.circular(12),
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
  );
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
