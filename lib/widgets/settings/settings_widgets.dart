import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/app_theme.dart';
import '../apple_books/apple_books_design.dart';
import '../home/home_back_button.dart';
import '../home/home_shelf.dart';

/// 设置类页面的共享骨架。
///
/// 收敛点（审查结论）：4 套设置行 / 3 套卡片（20+0.6、18+1.0、16+0.6）/
/// 2 套开关（Material Switch、SwitchListTile）/ 5 种空错态。这里给出唯一
/// 一套：卡片圆角 [SettingsGroupCard.radius]、行高 52/64、行内标题 15sp、
/// 副标题 12.5sp，开关统一走 [SettingsSwitch]。颜色一律 `AppleBooksPalette`，
/// 墨水屏自动退化为纯黑白。

/// 设置页统一的 AppBar：画布色、无 elevation / surface tint、Lucide 返回。
///
/// 背景取 [AppleBooksPalette.canvas]，与 SettingsScaffold 的 body 同色；只设 body
/// 色的旧页面在 AppBar 与 body 之间不会再出现两色拼接。
AppBar settingsAppBar(
  BuildContext context, {
  required String title,
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
  // Embedded panes (Windows two-pane settings) own a Navigator with exactly
  // one route; a back button there cannot pop, so the shell can omit it.
  bool showBack = true,
}) {
  final palette = AppleBooksPalette.of(context);
  return AppBar(
    backgroundColor: palette.groupedCanvas,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    centerTitle: true,
    leadingWidth: 56,
    automaticallyImplyLeading: false,
    leading: showBack
        ? const Padding(
            padding: EdgeInsets.only(left: 10),
            child: Center(child: HomeBackButton()),
          )
        : null,
    title: Text(title),
    actions: actions,
    bottom: bottom,
  );
}

/// 设置页外壳：分组画布底色 + [settingsAppBar]。
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.bottom,
    this.resizeToAvoidBottomInset,
    this.showBack = true,
  });

  final String title;
  final Widget body;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;

  final bool? resizeToAvoidBottomInset;

  /// Default keeps the original settings behaviour; the feature-page shell
  /// passes the nearest Navigator's `canPop` for embedded panes.
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Scaffold(
      backgroundColor: palette.groupedCanvas,
      appBar: settingsAppBar(
        context,
        title: title,
        actions: actions,
        bottom: bottom,
        showBack: showBack,
      ),
      resizeToAvoidBottomInset: resizeToAvoidBottomInset,
      body: body,
    );
  }
}

/// A surface panel: `surface` fill, a 0.6dp `line` border and the shared
/// corner radius.
///
/// It is the shell behind [SettingsGroupCard], so a panel looks the same
/// wherever it appears.
///
/// Two shells share the one visual definition. With `ink` (the default for
/// [SettingsGroupCard]) the fill is a `Material` with `Clip.antiAlias`, so
/// `InkWell` ripples are hosted and clipped to the rounded shape. Without it
/// the fill is a plain `DecoratedBox` — visually identical, but with no clip
/// layer and no ink host, which keeps the per-frame repaint of the whole page
/// cheap while the keyboard animation relayouts it (a `Material` here cost
/// about twice the paint/build work of the decorated box on the same page).
/// Cards without an interactive ink child should stay on the default.
class SurfacePanel extends StatelessWidget {
  const SurfacePanel({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = SettingsGroupCard.radius,
    this.ink = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Corner radius; the shared token by default.
  final double radius;

  /// Host `InkWell` ink and clip it to the shape.
  final bool ink;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final borderSide = false
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
      side: borderSide,
    );
    final body = Padding(padding: padding, child: child);
    if (!ink) {
      return DecoratedBox(
        decoration: ShapeDecoration(color: palette.surface, shape: shape),
        child: body,
      );
    }
    return Material(
      color: palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: shape,
      child: body,
    );
  }
}

/// 设置分组卡片：Apple Books / iOS Inset Grouped 超椭圆卡片。
///
/// [children] 之间自动插入一条缩进 56dp 的发丝分隔线（与 28dp 图标砖 +
/// 12dp 间距后的文字起点对齐）；放自定义内容时可用 [showDividers] 关掉。
class SettingsGroupCard extends StatelessWidget {
  const SettingsGroupCard({
    super.key,
    required this.children,
    this.showDividers = true,
  });

  /// 设置卡片的唯一圆角。
  static const double radius = 16;

  /// 行间分隔线的左侧缩进。
  static const double dividerIndent = 56;

  final List<Widget> children;
  final bool showDividers;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return SurfacePanel(
      ink: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0 && showDividers)
              Divider(
                height: false ? 1 : 0.5,
                thickness: false ? 1 : 0.5,
                indent: dividerIndent,
                color: palette.separator,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// 一行设置：可选图标 / 38dp 图标砖 + 标题 + 副标题 + 尾部控件。
///
/// 尾部三选一：
/// * [trailing] 自定义（开关、按钮）；
/// * [value] + 自动 chevron（导航行）；
/// * 只给 [onTap] 时 auto chevron，用 [showChevron] 可关掉。
///
/// 最小高度 52dp（有副标题 64dp），大字号下随内容增高不裁切。
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconTile = false,
    this.trailing,
    this.value,
    this.onTap,
    this.enabled = true,
    this.showChevron,
  }) : assert(value == null || trailing == null, 'value 与 trailing 只能二选一');

  static const double minHeight = 52;
  static const double minHeightWithSubtitle = 64;

  final String title;
  final String? subtitle;

  /// 19dp 行内图标；[iconTile] 为 true 时改用 38dp soft 图标砖。
  final IconData? icon;
  final bool iconTile;
  final Widget? trailing;
  final String? value;
  final VoidCallback? onTap;
  final bool enabled;

  /// 缺省：有 [onTap] 时显示 chevron。
  final bool? showChevron;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final trailing = this.trailing ?? _defaultTrailing(palette);
    final content = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: subtitle == null ? minHeight : minHeightWithSubtitle,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            if (icon != null) ...[_icon(palette), const SizedBox(width: 12)],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: enabled ? palette.ink : palette.secondaryInk,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: palette.secondaryInk,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing],
          ],
        ),
      ),
    );
    if (onTap == null || !enabled) return content;
    return HomePressable(
      onTap: onTap!,
      borderRadius: BorderRadius.circular(SettingsGroupCard.radius),
      semanticLabel: subtitle == null ? title : '$title，$subtitle',
      child: content,
    );
  }

  Widget _icon(AppleBooksPalette palette) {
    final icon = this.icon!;
    if (!iconTile) return Icon(icon, size: 19, color: palette.secondaryInk);
    if (false) {
      return SizedBox(
        width: 28,
        height: 28,
        child: Center(child: Icon(icon, size: 19, color: Colors.black)),
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.secondarySurface,
        shape: AppleBooksShape.superellipse(8),
      ),
      child: SizedBox(
        width: 28,
        height: 28,
        child: Center(child: Icon(icon, size: 16, color: palette.accentText)),
      ),
    );
  }

  Widget? _defaultTrailing(AppleBooksPalette palette) {
    final chevron = (showChevron ?? onTap != null)
        ? Icon(
            CupertinoIcons.chevron_right,
            size: 14,
            color: false ? Colors.black : palette.secondaryInk,
          )
        : null;
    if (value == null && chevron == null) return null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (value != null)
          Text(value!, style: TextStyle(fontSize: 13, color: palette.secondaryInk)),
        if (value != null && chevron != null) const SizedBox(width: 4),
        ?chevron,
      ],
    );
  }
}

/// 设置页分区头：与 [HomeSectionHeader] 同一版式。
///
/// 设置页的 ListView 通常已经给了 16dp 水平内边距，[gutter] 默认 0，避免
/// 分区头再缩进一次；放在无内边距容器里时传 `homeGutter`。
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({
    super.key,
    required this.title,
    this.gutter = 0,
  });

  final String title;
  final double gutter;

  @override
  Widget build(BuildContext context) =>
      HomeSectionHeader(title: title, gutter: gutter);
}

/// 设置页开关：AppleBooksPalette 驱动，墨水屏纯黑白。
///
/// * 常规：选中 track = accentText、thumb 白；未选中 track = line。
/// * 墨水屏：选中黑 track / 白 thumb，未选中白 track / 黑 thumb + 黑描边，
///   两种状态在灰度上完全分开，不依赖 Material 的 tonal 色。
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final eink = false;
    if (!eink) {
      return Semantics(
        label: semanticLabel,
        child: CupertinoSwitch(
          value: value,
          onChanged: onChanged,
          activeTrackColor: palette.dark
              ? AppleBooksPalette.accentDark
              : AppleBooksPalette.accentLight,
          inactiveTrackColor: palette.separator,
        ),
      );
    }
    return Semantics(
      label: semanticLabel,
      child: Switch(
        value: value,
        onChanged: onChanged,
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : Colors.black,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.black
              : Colors.white,
        ),
        trackOutlineColor: WidgetStateProperty.all(Colors.black),
      ),
    );
  }
}

/// 设置页确认框：取消 + 确认（破坏性操作确认键用书架同款删除红）。
///
/// 墨水屏下删除红不进入主题（纯黑白要求），改用 [AppleBooksPalette.ink] 黑字
/// 并给按钮加 1dp 黑描边：`secondaryContainer` 与对话框底色都是白色，
/// 没有描边按钮边界会和对话框融为一体。
/// 返回 true 仅当用户点了确认；点遮罩 / 返回键关闭按取消处理。
Future<bool> showSettingsConfirmDialog({
  required BuildContext context,
  required String title,
  String? message,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final palette = AppleBooksPalette.of(dialogContext);
      return AlertDialog(
        title: Text(title),
        content: message == null ? null : Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(cancelLabel),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: destructive
                ? FilledButton.styleFrom(
                    foregroundColor: false
                        ? palette.ink
                        : AppTheme.deleteRed,
                    side: false
                        ? const BorderSide(color: Colors.black)
                        : null,
                  )
                : null,
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return confirmed ?? false;
}
