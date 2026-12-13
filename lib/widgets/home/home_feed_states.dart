import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../apple_books/apple_books_design.dart';

/// 紧凑版空 / 错态：16dp 超椭圆图标徽章 + 标题 + 说明 + 可选动作。
///
/// 与 [HomeFeedEmpty] / [HomeFeedError] 的整页大态区分：这个版本放在列表
/// 末尾、卡片内或弹层里都合适，自身不撑满高度。
///
/// [scrollable] 为 true 时按 [alignment] 定位（默认居中）并可垂直滚动，
/// 用于替页面承担滚动：内容区夹在 tab / chip 下面、高度有限时，窄屏大字号
/// 下的动作按钮仍可达。
class HomeStateView extends StatelessWidget {
  const HomeStateView({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
    this.actionIcon,
    this.padding = const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
    this.scrollable = false,
    this.alignment = Alignment.center,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final IconData? actionIcon;
  final EdgeInsetsGeometry padding;
  final bool scrollable;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final actionLabel = this.actionLabel;
    final actionIcon = this.actionIcon;
    final content = Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StateIconBadge(
            icon: icon,
            size: 48,
            iconSize: 22,
            iconColor: palette.accentText,
            palette: palette,
          ),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17,
              height: 1.3,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              color: palette.ink,
            ),
          ),
          if (message != null) ...[
            const SizedBox(height: 8),
            Text(
              message!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.5,
                color: palette.secondaryInk,
              ),
            ),
          ],
          if (actionLabel != null) ...[
            const SizedBox(height: 16),
            _action(palette, actionLabel, actionIcon),
          ],
        ],
      ),
    );
    if (!scrollable) return content;
    return Align(
      alignment: alignment,
      child: SingleChildScrollView(child: content),
    );
  }

  Widget _action(AppleBooksPalette palette, String label, IconData? icon) {
    final style = TextButton.styleFrom(
      foregroundColor: palette.accentText,
      minimumSize: const Size(48, 44),
      padding: const EdgeInsets.symmetric(horizontal: 16),
    );
    if (icon == null) {
      return TextButton(onPressed: onAction, style: style, child: Text(label));
    }
    return TextButton.icon(
      onPressed: onAction,
      style: style,
      icon: Icon(icon, size: 16),
      label: Text(label),
    );
  }
}

/// A loaded feed that ended up empty.
class HomeFeedEmpty extends StatelessWidget {
  final String title;
  final String message;
  final String actionLabel;
  final IconData icon;
  final Future<void> Function() onRefresh;

  const HomeFeedEmpty({
    super.key,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onRefresh,
    this.icon = LucideIcons.compass,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _StateIconBadge(
                icon: icon,
                size: 56,
                iconSize: 26,
                iconColor: palette.secondaryInk,
                palette: palette,
              ),
              const SizedBox(height: 18),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.45,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: palette.secondaryInk,
                ),
              ),
              const SizedBox(height: 22),
              _StatePrimaryButton(
                label: actionLabel,
                icon: LucideIcons.rotate_ccw,
                onPressed: onRefresh,
                palette: palette,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A failed first page rendered in centered Apple Books style.
class HomeFeedError extends StatelessWidget {
  final String headline;
  final String message;
  final String detail;
  final Future<void> Function() onRetry;

  const HomeFeedError({
    super.key,
    required this.headline,
    required this.message,
    required this.detail,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final trimmedDetail = detail.trim();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 44, 24, 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _StateIconBadge(
                icon: LucideIcons.cloud_off,
                size: 56,
                iconSize: 26,
                iconColor: palette.accentGraphic,
                palette: palette,
              ),
              const SizedBox(height: 18),
              Text(
                headline,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 22,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.45,
                  color: palette.ink,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.55,
                  color: palette.secondaryInk,
                ),
              ),
              if (trimmedDetail.isNotEmpty) ...[
                const SizedBox(height: 18),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: ShapeDecoration(
                    color: palette.secondarySurface,
                    shape: AppleBooksShape.superellipse(
                      AppleBooksShape.cardRadius,
                      side: palette.eink
                          ? const BorderSide(color: Colors.black, width: 1)
                          : BorderSide(color: palette.separator, width: 0.5),
                    ),
                  ),
                  child: Text(
                    trimmedDetail,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: palette.secondaryInk,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 22),
              _StatePrimaryButton(
                label: '重试',
                icon: LucideIcons.rotate_ccw,
                onPressed: onRetry,
                palette: palette,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 切分类时的安静居中占位态。
class HomeFeedLoading extends StatelessWidget {
  const HomeFeedLoading({super.key, this.message = '正在刷新内容'});

  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (palette.eink)
              Icon(LucideIcons.book_open, size: 16, color: palette.ink)
            else
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.secondaryInk,
                ),
              ),
            const SizedBox(width: 10),
            Text(
              message,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: palette.secondaryInk,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StateIconBadge extends StatelessWidget {
  const _StateIconBadge({
    required this.icon,
    required this.size,
    required this.iconSize,
    required this.iconColor,
    required this.palette,
  });

  final IconData icon;
  final double size;
  final double iconSize;
  final Color iconColor;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        color: palette.secondarySurface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.cardRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: iconSize, color: iconColor),
    );
  }
}

class _StatePrimaryButton extends StatelessWidget {
  const _StatePrimaryButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    required this.palette,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      style: FilledButton.styleFrom(
        foregroundColor: palette.ctaOnFill,
        backgroundColor: palette.ctaFill,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        minimumSize: const Size(0, 44),
        shape: AppleBooksShape.superellipse(14),
      ),
    );
  }
}
