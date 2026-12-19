import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';

/// 底部弹层内容壳层：拖拽柄 + 标题 + Apple Books 圆形关闭按钮 + 可滚动内容。
///
/// 供需要直接嵌入弹层框架的子面板复用；打开新的底部弹层请使用
/// [showAppleBooksSheet]。
class HomeSheetFrame extends StatelessWidget {
  const HomeSheetFrame({
    super.key,
    required this.title,
    this.children = const [],
    this.scrollable,
    this.closeTooltip = '关闭',
    this.closeKey,
    this.onClose,
    this.maxHeightFactor = 0.82,
    this.contentPadding = const EdgeInsets.fromLTRB(20, 4, 20, 16),
    this.showHandle = true,
    this.scrollKey,
  });

  /// 统一的弹层顶部圆角（对齐 Apple Books 27.3 Liquid Glass 弹层）。
  static const double radius = AppleBooksShape.sheetRadius;

  /// 统一的弹层标题字号。
  static const double titleFontSize = 19;

  final String title;
  final List<Widget> children;

  /// A lazy list that owns its scrolling, padding and scroll key.
  final Widget? scrollable;
  final String closeTooltip;

  /// 关闭按钮的 key：面板原有的测试 / 无障碍契约（如
  /// `voice_settings_close`）在换到统一基座后仍可沿用。
  final Key? closeKey;

  /// 关闭动作；缺省返回上一页。需要先落盘再关时由调用方传入。
  final VoidCallback? onClose;

  /// 面板最多占屏高的比例，小屏 / 大字号下内容改为内部滚动。
  final double maxHeightFactor;

  /// 内容内边距。放整宽列表（目录、选集）时可传入更小的水平值。
  final EdgeInsetsGeometry contentPadding;
  final bool showHandle;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    assert(scrollable == null || children.isEmpty);
    final palette = AppleBooksPalette.of(context);
    final macosStyle = AppleBooksLayout.isMacOS(context);
    // 键盘 + 手势条：内容不压在输入法或系统导航条下面。
    final bottomInset =
        MediaQuery.viewInsetsOf(context).bottom +
        (macosStyle ? 0.0 : MediaQuery.paddingOf(context).bottom);
    final borderSide = palette.sheetShape(top: radius).side;
    final card = AnimatedContainer(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * maxHeightFactor,
      ),
      decoration: ShapeDecoration(
        color: palette.sheetSurface,
        shape: macosStyle
            ? AppleBooksShape.superellipse(
                AppleBooksShape.macosSheetRadius,
                side: BorderSide(
                  color: palette.separator.withValues(alpha: 0.8),
                  width: 0.5,
                ),
              )
            : AppleBooksShape.topSuperellipse(radius, side: borderSide),
        shadows: macosStyle
            ? const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showHandle && !macosStyle) _handle(palette),
              _header(context, palette, macosStyle: macosStyle),
              Flexible(
                child:
                    scrollable ??
                    SingleChildScrollView(
                      key: scrollKey,
                      padding: contentPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children,
                      ),
                    ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!macosStyle) return card;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppleBooksLayout.compactSheetMaxWidth,
          ),
          child: card,
        ),
      ),
    );
  }

  Widget _handle(AppleBooksPalette palette) => Container(
    margin: const EdgeInsets.only(top: 10, bottom: 4),
    width: 36,
    height: 4,
    decoration: BoxDecoration(
      color: palette.secondaryInk.withValues(alpha: 0.25),
      borderRadius: BorderRadius.circular(2),
    ),
  );

  Widget _header(
    BuildContext context,
    AppleBooksPalette palette, {
    required bool macosStyle,
  }) => Padding(
    padding: EdgeInsets.fromLTRB(20, macosStyle ? 10 : 0, 8, 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppleBooksTypography.navBarTitleFor(
              context,
            ).copyWith(color: palette.ink),
          ),
        ),
        AppleBooksSheetCloseButton(
          key: closeKey,
          tooltip: closeTooltip,
          onPressed: onClose ?? () => Navigator.maybePop(context),
        ),
      ],
    ),
  );
}
