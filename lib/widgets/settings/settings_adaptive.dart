// Shared body vocabulary for the secondary settings surfaces: the local API
// console, logs, text replacement, system TTS, about, backup/import and
// reading statistics.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../home/home_design.dart';
import '../wenku/wenku_ui.dart';

/// Section title above a settings card.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.code,
    this.subtitle = '',
  });

  final String title;
  final String code;
  final String subtitle;

  @override
  Widget build(BuildContext context) =>
      ArchiveSection(title: title, code: code, subtitle: subtitle);
}

/// A group of settings rows inside `ContentPanel`.
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.children,
    this.archiveDividers = true,
    this.dividerHeight = 22,
  });

  final List<Widget> children;

  /// Turn off to keep an archive panel that had no hairlines before #292.
  final bool archiveDividers;

  final double dividerHeight;

  @override
  Widget build(BuildContext context) {
    return ContentPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < children.length; index++) ...[
            if (index > 0 && archiveDividers) Divider(height: dividerHeight),
            children[index],
          ],
        ],
      ),
    );
  }
}

/// An in-card action (`GlassTextButton`).
class SettingsActionRow extends StatelessWidget {
  const SettingsActionRow({
    super.key,
    required this.title,
    required this.onPressed,
    this.enabled = true,
  });

  final String title;
  final VoidCallback? onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final action = enabled ? onPressed : null;
    return GlassTextButton(onPressed: action, child: AppText(title));
  }
}

/// A standalone entry that owns its card.
class SettingsEntryCard extends StatelessWidget {
  const SettingsEntryCard({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final action = enabled ? onTap : null;
    return FeatureEntry(
      icon: icon,
      title: title,
      subtitle: subtitle,
      onTap: action,
    );
  }
}

/// A standalone button outside the row vocabulary.
class SettingsAction extends StatelessWidget {
  const SettingsAction({
    super.key,
    required this.label,
    this.onPressed,
    this.compact = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return GlassTextButton(
      compact: compact,
      onPressed: onPressed,
      child: AppText(label),
    );
  }
}

/// A collapsible block inside a [SettingsCard].
///
/// The expanded flag is **controlled** by the page State. A local flag would be
/// lost twice: `SettingsCard` switches between `SettingsGroupCard` and
/// `ContentPanel` (so the card's children are rebuilt into a new subtree), and a
/// list item scrolled out of the viewport is disposed entirely. Holding the
/// flag on the page keeps it across both.
///
/// Deliberately not `ExpansionTile`: that wraps a `ListTile`, and Flutter
/// animates `ListTile` text styles whenever `ListTileTheme` changes. Moving
/// between the classic theme (which defines one) and the archive `WenkuScope`
/// theme (which does not) makes `TextStyle.lerp` fail on mismatched `inherit`
/// values.
///
/// The height/chevron animation is driven by an explicit controller and
/// `SizeTransition`, not `AnimatedSize`: inside a list, an `AnimatedSize` whose
/// child changes height while it is being laid out asserts ("mutated in its own
/// performLayout"). Duration collapses to zero for reduced motion and e-ink.
class SettingsDisclosure extends StatefulWidget {
  const SettingsDisclosure({
    super.key,
    required this.title,
    required this.expanded,
    required this.onExpandedChanged,
    required this.children,
  });

  final String title;
  final bool expanded;
  final ValueChanged<bool> onExpandedChanged;
  final List<Widget> children;

  static const duration = Duration(milliseconds: 180);

  @override
  State<SettingsDisclosure> createState() => _SettingsDisclosureState();
}

class _SettingsDisclosureState extends State<SettingsDisclosure>
    with SingleTickerProviderStateMixin {
  late final AnimationController _size = AnimationController(
    vsync: this,
    duration: SettingsDisclosure.duration,
    value: widget.expanded ? 1 : 0,
  )..addStatusListener(_onStatus);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _size.duration = _motionDuration;
  }

  @override
  void didUpdateWidget(SettingsDisclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    _size.duration = _motionDuration;
    if (widget.expanded) {
      _size.forward();
    } else {
      _size.reverse();
    }
  }

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  /// Rebuild once a collapse finishes so the closed body leaves the tree (and
  /// the semantics tree) instead of staying clipped at zero height.
  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) setState(() {});
  }

  Duration get _motionDuration {
    final reduce =
        MediaQuery.disableAnimationsOf(context) || HomePalette.of(context).eink;
    return reduce ? Duration.zero : SettingsDisclosure.duration;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: widget.children,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: widget.expanded,
          child: InkWell(
            // InkWell maps ActivateIntent / ButtonActivateIntent, so Enter and
            // Space toggle the block once it has focus.
            onTap: () => widget.onExpandedChanged(!widget.expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: TextStyle(fontSize: 14, color: scheme.onSurface),
                    ),
                  ),
                  const SizedBox(width: 8),
                  RotationTransition(
                    turns: _size.drive(Tween<double>(begin: 0, end: .5)),
                    child: Icon(
                      LucideIcons.chevron_down,
                      size: 18,
                      color: muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        ClipRect(
          child: SizeTransition(
            sizeFactor: _size,
            alignment: Alignment.topCenter,
            child: widget.expanded || _size.value > 0
                ? body
                : const SizedBox(width: double.infinity),
          ),
        ),
      ],
    );
  }
}

/// Empty / error state.
class SettingsNotice extends StatelessWidget {
  const SettingsNotice({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return ContentNotice(
      icon: icon,
      title: title,
      message: message,
      actionLabel: actionLabel ?? '重试',
      onRetry: onAction,
    );
  }
}

/// Inline result banner (import/backup outcome, or a failed read).
class SettingsMessage extends StatelessWidget {
  const SettingsMessage({super.key, required this.message, this.error = false});

  final String message;
  final bool error;

  @override
  Widget build(BuildContext context) {
    if (error) return FeatureError(message);
    final muted = TextStyle(
      fontSize: 13,
      height: 1.7,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return ContentPanel(child: AppText(message, style: muted));
  }
}

/// Page-level heading used by the data pages (backup, 番茄 import).
class SettingsHeading extends StatelessWidget {
  const SettingsHeading({
    super.key,
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppText(
          title,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        AppText(
          subtitle,
          style: TextStyle(
            fontSize: 13,
            height: 1.7,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Preview counters (backup/import totals).
class SettingsStats extends StatelessWidget {
  const SettingsStats({super.key, required this.values});

  final Map<String, int> values;

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(
      fontSize: 12,
      height: 1.4,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Wrap(
      spacing: 14,
      runSpacing: 12,
      children: [
        for (final entry in values.entries)
          SizedBox(
            width: 72,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(entry.key, style: muted),
                const SizedBox(height: 6),
                AppText(
                  '${entry.value}',
                  style: const TextStyle(
                    fontSize: 24,
                    height: 1.1,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -.6,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
