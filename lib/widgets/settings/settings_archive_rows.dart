// Ported layout helpers from Wenku8_Flutter (revision ebcd7f1):
//   lib/pages.dart               -> SettingsPage._toggleSetting (icon + title +
//                                   description + glass switch)
//   lib/pages.dart               -> the inline ContentPanel row used by the
//                                   reading/data sections (icon + title +
//                                   chevron)
//
// Mechanical substitutions:
// - `AppControls.toggle` -> `GlassControls.toggle`
//   (`lib/widgets/wenku/glass_controls.dart`, the shared vendored
//   `glass_controls.dart` / `app_ui.dart` adapters).
// - `app_ui.dart` AppText/ArchiveIcon/ContentPanel/JellyTapSurface/ArchivePart
//   -> the shared `wenku_ui.dart` exports.
// - `NovelMotion` is not referenced by these rows.
//
// These are fqapp settings rows, not upstream widgets with the same names:
// they exist so every ported settings surface shares one geometry.

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../apple_books/apple_books_design.dart';
import '../wenku/wenku_ui.dart';

/// Apple Books / iOS Inset Grouped settings panel with 16dp superellipse
/// corners and hairline inset dividers between rows.
class SettingsPanel extends StatelessWidget {
  const SettingsPanel({
    super.key,
    required this.children,
    this.dividerHeight = 20,
  });
  final List<Widget> children;
  final double dividerHeight;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : BorderSide(color: palette.separator, width: 0.5);
    return Material(
      color: palette.surface,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.cardRadius,
        side: borderSide,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var index = 0; index < children.length; index++) ...[
              if (index > 0)
                Divider(
                  height: dividerHeight,
                  thickness: palette.eink ? 1 : 0.5,
                  indent: 40,
                  color: palette.separator,
                ),
              children[index],
            ],
          ],
        ),
      ),
    );
  }
}

/// Upstream `SettingsPage._toggleSetting`: 28dp superellipse icon tile, title,
/// description and an Apple Books toggle switch.
class SettingsToggleRow extends StatelessWidget {
  const SettingsToggleRow({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.value,
    required this.onChanged,
    this.optimistic = true,
  });

  final IconData icon;
  final String title;
  final String description;
  final bool value;
  final FutureOr<void> Function(bool)? onChanged;

  /// Pass false when [onChanged] may ask for confirmation or a system
  /// permission: the switch must keep the persisted value until it commits.
  final bool optimistic;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final change = onChanged;
    return JellyTapSurface(
      onTap: change == null ? null : () => change(!value),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _SettingsIconTile(icon: icon, palette: palette),
              const SizedBox(width: 12),
              Expanded(
                child: AppText(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: palette.ink,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              GlassControls.toggle(
                context,
                value: value,
                optimistic: optimistic,
                semanticLabel: title,
                accentColor: palette.eink
                    ? Colors.black
                    : palette.accentGraphic,
                onChanged: onChanged,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 40, top: 4),
            child: AppText(
              description,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: palette.secondaryInk,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline row used by settings sections: 28dp superellipse icon tile,
/// title/subtitle and a forward chevron (or a custom trailing control).
class SettingsLinkRow extends StatelessWidget {
  const SettingsLinkRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return JellyTapSurface(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            _SettingsIconTile(icon: icon, palette: palette),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppText(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    AppText(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: palette.secondaryInk,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            trailing ??
                ArchiveIcon(
                  CupertinoIcons.chevron_forward,
                  size: 14,
                  color: palette.eink ? Colors.black : palette.tertiaryInk,
                ),
          ],
        ),
      ),
    );
  }
}

class _SettingsIconTile extends StatelessWidget {
  const _SettingsIconTile({required this.icon, required this.palette});

  final IconData icon;
  final AppleBooksPalette palette;

  @override
  Widget build(BuildContext context) {
    if (palette.eink) {
      return SizedBox(
        width: 28,
        height: 28,
        child: Center(child: ArchiveIcon(icon, size: 19, color: Colors.black)),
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
        child: Center(
          child: ArchiveIcon(icon, size: 16, color: palette.accentText),
        ),
      ),
    );
  }
}

/// Secondary copy under a settings panel.
///
/// [emphasis] promotes a warning line to the main ink colour.
class SettingsHint extends StatelessWidget {
  const SettingsHint(
    this.text, {
    super.key,
    this.fontSize = 13,
    this.emphasis = false,
  });
  final String text;
  final double fontSize;
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    return AppText(
      text,
      style: TextStyle(
        fontSize: fontSize,
        height: 1.6,
        color: emphasis
            ? Theme.of(context).colorScheme.onSurface
            : Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
