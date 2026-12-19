import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'apple_books/apple_books_design.dart';

/// 零重排侧边栏动画壳层：动画期间保持内容区约束不变，仅在展开彻底结束后
/// 才一次性更新内容区宽度，消除侧边栏展开/收起时的逐帧重排卡顿。
class SideNavShell extends StatefulWidget {
  const SideNavShell({
    super.key,
    required this.expanded,
    required this.collapsedWidth,
    required this.expandedWidth,
    required this.reduceMotion,
    required this.sidebarBuilder,
    required this.content,
  });

  final bool expanded;
  final double collapsedWidth;
  final double expandedWidth;
  final bool reduceMotion;
  final Widget Function(
    BuildContext context,
    double progress,
    double visualWidth,
  )
  sidebarBuilder;
  final Widget content;

  @override
  State<SideNavShell> createState() => _SideNavShellState();
}

class _SideNavShellState extends State<SideNavShell>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  bool _updatingWidget = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: widget.expanded ? 1.0 : 0.0,
    );
    _curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _controller.addStatusListener(_onStatusChanged);
  }

  void _onStatusChanged(AnimationStatus status) {
    if (_updatingWidget) return;
    if ((status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) &&
        mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(SideNavShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = widget.expanded ? 1.0 : 0.0;
    _updatingWidget = true;
    try {
      if (widget.expanded != oldWidget.expanded) {
        if (widget.reduceMotion) {
          _controller.value = target;
        } else {
          widget.expanded ? _controller.forward() : _controller.reverse();
        }
      } else if (widget.reduceMotion && _controller.isAnimating) {
        _controller.value = target;
      }
    } finally {
      _updatingWidget = false;
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatusChanged);
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;
        final totalHeight = constraints.maxHeight;
        // 收起态或动画运行期间，内容区始终维持较宽（collapsedWidth 旁）的稳定宽度，
        // 动画过程中内容约束一像素都不变，完全避免逐帧重排！
        // 展开动画彻底结束后，内容区再一次性适配到 expandedWidth 旁的宽度。
        final useWideContent = !widget.expanded || _controller.isAnimating;
        final targetSidebarWidth = useWideContent
            ? widget.collapsedWidth
            : widget.expandedWidth;
        final contentWidth = math.max(0.0, totalWidth - targetSidebarWidth);
        return AnimatedBuilder(
          animation: _curve,
          child: RepaintBoundary(child: widget.content),
          builder: (context, contentChild) {
            final t = _curve.value;
            final visualWidth = ui.lerpDouble(
              widget.collapsedWidth,
              widget.expandedWidth,
              t,
            )!;
            return ClipRect(
              child: Stack(
                children: [
                  Positioned(
                    left: visualWidth,
                    top: 0,
                    width: contentWidth,
                    height: totalHeight,
                    child: contentChild!,
                  ),
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: visualWidth,
                    child: widget.sidebarBuilder(context, t, visualWidth),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

/// 非 Windows 宽屏（Linux / macOS / 平板横屏）使用的档案风侧边导航栏。
class AdaptiveNavRail extends StatelessWidget {
  const AdaptiveNavRail({
    super.key,
    required this.selectedIndex,
    required this.onSelectTab,
    required this.expanded,
    required this.canExpand,
    required this.progress,
    this.collapsedWidth = 72.0,
    this.expandedWidth = 224.0,
    required this.onToggleExpanded,
    required this.onOpenSettings,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelectTab;
  final bool expanded;
  final bool canExpand;
  final double progress;
  final double collapsedWidth;
  final double expandedWidth;
  final VoidCallback onToggleExpanded;
  final VoidCallback onOpenSettings;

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

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final visualWidth = ui.lerpDouble(collapsedWidth, expandedWidth, progress)!;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: DecoratedBox(
        key: const Key('adaptive-nav-rail'),
        decoration: BoxDecoration(
          color: palette.sidebar,
          border: Border(
            right: BorderSide(color: palette.separator, width: 0.5),
          ),
        ),
        child: SafeArea(
          right: false,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: expandedWidth,
              maxWidth: expandedWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _RailHeader(
                    expanded: expanded,
                    canExpand: canExpand,
                    progress: progress,
                    collapsedWidth: collapsedWidth,
                    expandedWidth: expandedWidth,
                    palette: palette,
                    onToggleExpanded: onToggleExpanded,
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(top: 6, bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          RailSectionHeader(
                            title: '阅读',
                            progress: progress,
                            palette: palette,
                          ),
                          for (var i = 0; i < _destinations.length; i++)
                            RailNavItem(
                              key: ValueKey('adaptive-rail-tab-$i'),
                              icon: selectedIndex == i
                                  ? _destinations[i].activeIcon
                                  : _destinations[i].icon,
                              label: _destinations[i].label,
                              selected: selectedIndex == i,
                              progress: progress,
                              collapsedWidth: collapsedWidth,
                              expandedWidth: expandedWidth,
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
                    key: const Key('adaptive-rail-settings'),
                    icon: CupertinoIcons.settings,
                    label: '设置',
                    selected: false,
                    progress: progress,
                    collapsedWidth: collapsedWidth,
                    expandedWidth: expandedWidth,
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
    );
  }
}

class _RailHeader extends StatelessWidget {
  const _RailHeader({
    required this.expanded,
    required this.canExpand,
    required this.progress,
    required this.collapsedWidth,
    required this.expandedWidth,
    required this.palette,
    required this.onToggleExpanded,
  });

  final bool expanded;
  final bool canExpand;
  final double progress;
  final double collapsedWidth;
  final double expandedWidth;
  final AppleBooksPalette palette;
  final VoidCallback onToggleExpanded;

  @override
  Widget build(BuildContext context) {
    final logo = ClipRSuperellipse(
      borderRadius: BorderRadius.circular(6),
      child: Image.asset(
        'assets/images/app_logo.webp',
        width: 24,
        height: 24,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
      ),
    );

    final innerExpandedWidth = math.max(0.0, expandedWidth - 16);
    final innerCollapsedWidth = math.max(0.0, collapsedWidth - 16);

    if (!canExpand) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 6),
        child: SizedBox(
          width: innerCollapsedWidth,
          height: 36,
          child: Center(child: logo),
        ),
      );
    }

    final titleOpacity = ((progress - 0.25) / 0.75).clamp(0.0, 1.0);
    final collapsedToggleLeft = math.max(0.0, (innerCollapsedWidth - 34) / 2);
    final expandedToggleLeft = math.max(0.0, innerExpandedWidth - 34);
    final toggleLeft = ui.lerpDouble(
      collapsedToggleLeft,
      expandedToggleLeft,
      progress,
    )!;

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 6),
      child: SizedBox(
        width: innerExpandedWidth,
        height: 36,
        child: Stack(
          children: [
            if (titleOpacity > 0)
              Positioned(
                left: 6,
                top: 0,
                bottom: 0,
                width: math.max(0.0, innerExpandedWidth - 34 - 12),
                child: IgnorePointer(
                  ignoring: progress < 0.5,
                  child: Opacity(
                    opacity: titleOpacity,
                    child: Row(
                      children: [
                        logo,
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '什锦铺',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.3,
                              color: palette.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              left: toggleLeft,
              top: 1,
              child: _RailIconButton(
                key: const Key('adaptive-rail-toggle'),
                tooltip: expanded ? '收起导航栏' : '展开导航栏',
                icon: progress > 0.5
                    ? CupertinoIcons.sidebar_left
                    : CupertinoIcons.sidebar_left,
                palette: palette,
                onTap: onToggleExpanded,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RailIconButton extends StatefulWidget {
  const _RailIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.palette,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final AppleBooksPalette palette;
  final VoidCallback onTap;

  @override
  State<_RailIconButton> createState() => _RailIconButtonState();
}

class _RailIconButtonState extends State<_RailIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final hoverFill = palette.dark
        ? palette.secondarySurface
        : Colors.black.withValues(alpha: 0.05);
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        label: widget.tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              width: 34,
              height: 34,
              decoration: ShapeDecoration(
                color: _hovered ? hoverFill : Colors.transparent,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              alignment: Alignment.center,
              child: Icon(widget.icon, size: 17, color: palette.ink),
            ),
          ),
        ),
      ),
    );
  }
}

class RailSectionHeader extends StatelessWidget {
  const RailSectionHeader({
    super.key,
    required this.title,
    required this.progress,
    required this.palette,
  });

  final String title;
  final double progress;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    final t = ((progress - 0.55) / 0.45).clamp(0.0, 1.0);
    if (t <= 0) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      heightFactor: t,
      child: Opacity(
        opacity: t,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 6, 16, 4),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
              color: palette.secondaryInk,
            ),
          ),
        ),
      ),
    );
  }
}

class RailNavItem extends StatefulWidget {
  const RailNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.progress,
    required this.collapsedWidth,
    required this.expandedWidth,
    this.showCompactLabel = true,
    required this.palette,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final double progress;
  final double collapsedWidth;
  final double expandedWidth;
  final bool showCompactLabel;
  final AppleBooksPalette palette;
  final VoidCallback onTap;

  @override
  State<RailNavItem> createState() => _RailNavItemState();
}

class _RailNavItemState extends State<RailNavItem> {
  bool _hovered = false;
  bool _focusHighlighted = false;

  static const _activateShortcuts = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
  };

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final selectedBg = palette.brandKey.withValues(
      alpha: palette.dark ? 0.14 : 0.08,
    );
    final hoverBg = palette.dark
        ? palette.secondarySurface.withValues(alpha: 0.5)
        : Colors.black.withValues(alpha: 0.035);
    final bg = widget.selected
        ? selectedBg
        : (_hovered ? hoverBg : Colors.transparent);
    final iconColor = widget.selected
        ? palette.brandKey
        : palette.secondaryInk;
    final labelColor = widget.selected
        ? palette.brandKey
        : palette.secondaryInk;

    final visualWidth = ui.lerpDouble(
      widget.collapsedWidth,
      widget.expandedWidth,
      widget.progress,
    )!;
    final collapsedHeight = widget.showCompactLabel ? 42.0 : 36.0;
    final itemHeight = ui.lerpDouble(collapsedHeight, 36.0, widget.progress)!;
    final pillWidth = math.max(0.0, visualWidth - 16);
    final iconChannelWidth = math.max(0.0, widget.collapsedWidth - 16);
    final iconDy = widget.showCompactLabel
        ? ui.lerpDouble(-6.0, 0.0, widget.progress)!
        : 0.0;
    final compactLabelOpacity = (1.0 - widget.progress / 0.4).clamp(0.0, 1.0);
    final expandedLabelOpacity = ((widget.progress - 0.25) / 0.75).clamp(
      0.0,
      1.0,
    );
    final expandedLabelLeft = widget.collapsedWidth - 12;
    final expandedLabelWidth = math.max(
      0.0,
      widget.expandedWidth - 16 - expandedLabelLeft - 12,
    );

    final pillBorderRadius = BorderRadius.circular(10);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: pillWidth,
          height: itemHeight,
          child: FocusableActionDetector(
            shortcuts: _activateShortcuts,
            actions: <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  widget.onTap();
                  return null;
                },
              ),
            },
            mouseCursor: SystemMouseCursors.click,
            onShowHoverHighlight: (show) {
              if (_hovered != show) setState(() => _hovered = show);
            },
            onShowFocusHighlight: (show) {
              if (_focusHighlighted != show) {
                setState(() => _focusHighlighted = show);
              }
            },
            child: Semantics(
              button: true,
              selected: widget.selected,
              label: widget.label,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 110),
                  decoration: ShapeDecoration(
                    color: bg,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: pillBorderRadius,
                      side: _focusHighlighted
                          ? BorderSide(color: palette.accentGraphic, width: 2)
                          : BorderSide.none,
                    ),
                  ),
                  child: ClipRSuperellipse(
                    borderRadius: pillBorderRadius,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: [
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: iconChannelWidth,
                          child: Center(
                            child: Transform.translate(
                              offset: Offset(0, iconDy),
                              child: Icon(
                                widget.icon,
                                size: 18,
                                color: iconColor,
                              ),
                            ),
                          ),
                        ),
                        if (widget.showCompactLabel && compactLabelOpacity > 0)
                          Positioned(
                            left: 0,
                            width: iconChannelWidth,
                            bottom: 2,
                            child: IgnorePointer(
                              child: Opacity(
                                opacity: compactLabelOpacity,
                                child: Text(
                                  widget.label,
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: widget.selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: labelColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (expandedLabelOpacity > 0)
                          Positioned(
                            left: expandedLabelLeft,
                            top: 0,
                            bottom: 0,
                            width: expandedLabelWidth,
                            child: IgnorePointer(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Opacity(
                                  opacity: expandedLabelOpacity,
                                  child: Text(
                                    widget.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: widget.selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: labelColor,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.progress < 0.2) {
      return Tooltip(message: widget.label, child: content);
    }
    return content;
  }
}
