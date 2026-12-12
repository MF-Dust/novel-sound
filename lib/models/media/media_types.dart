part of '../media_item.dart';

/// A decorative corner chip the upstream attaches to a card (e.g. `上新`).
///
/// The label and its gradient both come from the payload: `上新` is green while
/// `爆款` is red, so neither can be hardcoded. Colours are kept as hex strings
/// to keep this model free of Flutter types.
class MediaTag {
  final String text;
  final List<String> lightColors;
  final List<String> darkColors;

  const MediaTag({
    required this.text,
    this.lightColors = const [],
    this.darkColors = const [],
  });

  /// Colours to use for [dark], falling back to the other set and then to none
  /// so a payload that only ships one variant still renders.
  List<String> colorsFor({required bool dark}) {
    if (dark) {
      return darkColors.isNotEmpty ? darkColors : lightColors;
    }
    return lightColors.isNotEmpty ? lightColors : darkColors;
  }

  /// Whether the upstream supplied a gradient.
  ///
  /// This is what separates a promotional badge from a plain label: on the
  /// home feed `tag_info` is only ever `上新`/`爆款` (both coloured), while in
  /// search results the same field also carries the kind label (`漫剧`,
  /// `小说改编`) with no colours. Cards already show the kind, so only coloured
  /// tags are rendered as a badge.
  bool get hasColors => lightColors.isNotEmpty || darkColors.isNotEmpty;

  static MediaTag? fromRaw(Map<String, dynamic>? raw) {
    if (raw == null) return null;
    final text = raw['text'];
    final label = text is String ? text.trim() : '';
    if (label.isEmpty) return null;
    return MediaTag(
      text: label,
      lightColors: _hexList(raw['bg_color']),
      darkColors: _hexList(raw['dark_bg_color']),
    );
  }

  /// Keeps only well-formed `#RRGGBB` values, so a malformed payload cannot
  /// produce an unparseable colour later.
  static List<String> _hexList(dynamic value) {
    if (value is! List) return const [];
    final out = <String>[];
    for (final entry in value) {
      if (entry is! String) continue;
      final hex = entry.trim();
      if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) out.add(hex);
    }
    return List.unmodifiable(out);
  }
}

/// A text chapter or short-drama episode in a directory.
class Chapter {
  final String itemId;
  final String title;
  final String volumeName;

  /// Chapter content version from the directory (`item_data_list[i].version`).
  ///
  /// Paragraph comments cannot be listed without it: the upstream answers
  /// `103001 book_id, item_version, or para_index invalid` when it is missing.
  /// Empty for chapters restored from a cache written before it was kept.
  ///
  /// Note: why a novel directory must be read with [Chapter.fromRaw] — see
  /// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
  final String version;

  /// False for a playable video supplied without its series catalogue. Its
  /// position in a fallback list must not become a global episode number.
  final bool hasKnownIndex;

  Chapter({
    required this.itemId,
    required this.title,
    required this.volumeName,
    this.version = '',
    this.hasKnownIndex = true,
  });

  factory Chapter.fromRaw(Map<String, dynamic> m, {int? index}) => Chapter(
    itemId: _entryId(m),
    title: _entryTitle(m, index: index),
    volumeName: (m['volume_name'] ?? m['volumeName'] ?? '').toString(),
    version: (m['version'] ?? '').toString(),
  );
}

bool hasCompleteEpisodeCatalogue(List<Chapter> episodes) =>
    episodes.isNotEmpty && episodes.every((episode) => episode.hasKnownIndex);

class SearchTab {
  final String title;
  final List<MediaItem> items;
  final bool? hasMore;
  final int? nextOffset;

  SearchTab({
    required this.title,
    required this.items,
    this.hasMore,
    this.nextOffset,
  });
}
