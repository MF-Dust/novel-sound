import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../apple_books/apple_books_design.dart';

/// One selectable entry in a voice picker (player 声音设置 and default voice).
class VoiceOption {
  const VoiceOption({
    required this.id,
    required this.title,
    this.description = '',
    this.badge = '',
    this.isMultiTone = false,
  });

  final String id;
  final String title;
  final String description;
  final String badge;
  final bool isMultiTone;
}

/// Two-column voice grid shared by the player's 声音设置 sheet and the
/// settings default-voice picker.
///
/// Cards keep a minimum height instead of a fixed one so large text scales can
/// grow; when a column would be too narrow for enlarged copy the grid falls
/// back to one column.
class VoiceOptionGrid extends StatelessWidget {
  final List<VoiceOption> voices;
  final String selectedId;
  final ValueChanged<VoiceOption> onSelect;

  /// Prefix for each card's key: `${keyPrefix}${voice.id}`.
  final String keyPrefix;

  const VoiceOptionGrid({
    super.key,
    required this.voices,
    required this.selectedId,
    required this.onSelect,
    this.keyPrefix = 'voice_option_',
  });

  @override
  Widget build(BuildContext context) {
    if (voices.isEmpty) return const SizedBox.shrink();
    final palette = AppleBooksPalette.of(context);
    final accent = palette.accentGraphic;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        final halfWidth = (constraints.maxWidth - 12) / 2;
        final singleColumn = halfWidth < 140 * scale;
        if (singleColumn) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < voices.length; index++) ...[
                if (index > 0) const SizedBox(height: 12),
                _VoiceCard(
                  key: ValueKey('$keyPrefix${voices[index].id}'),
                  voice: voices[index],
                  selected: voices[index].id == selectedId,
                  onSelect: onSelect,
                  palette: palette,
                  accent: accent,
                ),
              ],
            ],
          );
        }
        final rows = <Widget>[];
        for (var index = 0; index < voices.length; index += 2) {
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _VoiceCard(
                    key: ValueKey('$keyPrefix${voices[index].id}'),
                    voice: voices[index],
                    selected: voices[index].id == selectedId,
                    onSelect: onSelect,
                    palette: palette,
                    accent: accent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: index + 1 < voices.length
                      ? _VoiceCard(
                          key: ValueKey('$keyPrefix${voices[index + 1].id}'),
                          voice: voices[index + 1],
                          selected: voices[index + 1].id == selectedId,
                          onSelect: onSelect,
                          palette: palette,
                          accent: accent,
                        )
                      : const SizedBox(),
                ),
              ],
            ),
          );
          if (index + 2 < voices.length) rows.add(const SizedBox(height: 12));
        }
        return Column(children: rows);
      },
    );
  }
}

class _VoiceCard extends StatelessWidget {
  final VoiceOption voice;
  final bool selected;
  final ValueChanged<VoiceOption> onSelect;
  final AppleBooksPalette palette;
  final Color accent;

  const _VoiceCard({
    super.key,
    required this.voice,
    required this.selected,
    required this.onSelect,
    required this.palette,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return HomePressable(
      semanticLabel: voice.title,
      onTap: () => onSelect(voice),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        constraints: const BoxConstraints(minHeight: 64),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: false
              ? Colors.white
              : selected
              ? accent.withValues(alpha: 0.12)
              : palette.secondarySurface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: false
                ? Colors.black
                : selected
                ? accent.withValues(alpha: 0.55)
                : Colors.transparent,
            width: false && selected ? 1.5 : 1,
          ),
        ),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                voice.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: selected
                                      ? palette.accentText
                                      : palette.ink,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (voice.isMultiTone) ...[
                              const SizedBox(width: 4),
                              Icon(
                                LucideIcons.audio_lines,
                                size: 14,
                                color: selected
                                    ? palette.accentText
                                    : palette.secondaryInk,
                              ),
                            ],
                          ],
                        ),
                        if (voice.description.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            voice.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.secondaryInk,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected)
                    Icon(
                      LucideIcons.check,
                      size: 16,
                      color: palette.accentText,
                    ),
                ],
              ),
            ),
            if (voice.badge.isNotEmpty)
              Positioned(
                top: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: false
                        ? Colors.white
                        : accent.withValues(alpha: 0.14),
                    border: false
                        ? Border.all(color: Colors.black, width: 1)
                        : null,
                    borderRadius: const BorderRadius.only(
                      topRight: Radius.circular(8),
                      bottomLeft: Radius.circular(6),
                    ),
                  ),
                  child: Text(
                    voice.badge,
                    style: TextStyle(
                      color: palette.accentText,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
