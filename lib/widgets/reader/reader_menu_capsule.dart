// Modern reader chrome: a compact icon-only glass capsule (contents, Aa,
// search, bookmarks, more) that floats at the bottom-end below the scrubber.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/reader_preferences.dart';
import '../wenku/wenku_ui.dart';
import 'reader_theme.dart';

class ReaderMenuCapsule extends StatelessWidget {
  const ReaderMenuCapsule({
    super.key,
    required this.preset,
    required this.onDirectory,
    required this.onAppearance,
    required this.onFind,
    required this.onBookmarks,
    required this.onMore,
  });

  final ReaderThemePreset preset;
  final VoidCallback onDirectory;
  final VoidCallback onAppearance;
  final VoidCallback? onFind;
  final VoidCallback onBookmarks;
  final ValueChanged<BuildContext>? onMore;

  static const _button = 44.0;

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);
    final capsule = LiquidGlass(
      key: const ValueKey('reader-liquid-dock'),
      radius: (_button + 8) / 2,
      thickness: 16,
      tintColor: preset.panelColor,
      padding: const EdgeInsets.all(4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CapsuleButton(
            key: const ValueKey('reader-catalogue-entry'),
            icon: CupertinoIcons.list_bullet,
            label: '目录',
            color: preset.textColor,
            disabledColor: preset.mutedTextColor.withValues(alpha: .4),
            onPressed: onDirectory,
          ),
          _CapsuleButton(
            key: const ValueKey('reader-settings'),
            icon: CupertinoIcons.textformat,
            label: '主题与设置',
            color: preset.textColor,
            disabledColor: preset.mutedTextColor.withValues(alpha: .4),
            onPressed: onAppearance,
          ),
          _CapsuleButton(
            key: const ValueKey('reader-find-entry'),
            icon: CupertinoIcons.search,
            label: '搜索',
            color: preset.textColor,
            disabledColor: preset.mutedTextColor.withValues(alpha: .4),
            onPressed: onFind,
          ),
          _CapsuleButton(
            key: const ValueKey('reader-bookmarks-entry'),
            icon: CupertinoIcons.bookmark,
            label: '书签',
            color: preset.textColor,
            disabledColor: preset.mutedTextColor.withValues(alpha: .4),
            onPressed: onBookmarks,
          ),
          GlassMenuAnchor(
            child: Builder(
              builder: (anchor) => _CapsuleButton(
                key: const ValueKey('reader-capsule-more'),
                icon: CupertinoIcons.ellipsis,
                label: '更多',
                color: preset.textColor,
                disabledColor: preset.mutedTextColor.withValues(alpha: .4),
                onPressed: onMore == null ? null : () => onMore!(anchor),
              ),
            ),
          ),
        ],
      ),
    );
    if (!preset.isEink && !highContrast) return capsule;
    // E-ink and high contrast get an explicit hairline so the capsule edge
    // survives without blur or translucency.
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: StadiumBorder(
          side: BorderSide(
            color: preset.isEink ? Colors.black : preset.textColor,
            width: preset.isEink ? 1 : 1.5,
          ),
        ),
      ),
      child: capsule,
    );
  }
}

class _CapsuleButton extends StatelessWidget {
  const _CapsuleButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.disabledColor,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Color disabledColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    enabled: onPressed != null,
    label: label,
    excludeSemantics: true,
    child: JellyTapSurface(
      onTap: onPressed,
      child: SizedBox.square(
        dimension: ReaderMenuCapsule._button,
        child: Center(
          child: ArchiveIcon(
            icon,
            size: 22,
            color: onPressed == null ? disabledColor : color,
          ),
        ),
      ),
    ),
  );
}
