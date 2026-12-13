part of '../media_item.dart';

extension MediaItemJson on MediaItem {
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'cover': cover,
    'author': author,
    'badge': badge,
    'ep': ep,
    'kind': kind,
    if (wordNumber > 0) 'wordNumber': wordNumber,
    if (score != null) 'score': score,
    if (intro.isNotEmpty) 'intro': intro,
    if (readCount.isNotEmpty) 'readCount': readCount,
    if (creationStatus >= 0) 'creationStatus': creationStatus,
    if (categories.isNotEmpty) 'categories': categories,
    if (rankTags.isNotEmpty) 'rankTags': rankTags,
    if (recTags.isNotEmpty) 'recTags': [for (final t in recTags) t.toJson()],
    // The promotional badge must survive a round-trip; the keys reuse
    // [MediaTag.fromRaw]'s payload shape so both paths stay lossless.
    if (tag != null)
      'tag': {
        'text': tag!.text,
        'bg_color': tag!.lightColors,
        'dark_bg_color': tag!.darkColors,
      },
  };

  /// Restores what [toJson] wrote; `null` when required fields are missing.
  static MediaItem? fromJson(Map<String, dynamic> map) {
    String field(String key) => map[key]?.toString() ?? '';
    final id = field('id');
    final title = field('title');
    final kind = field('kind');
    if (id.isEmpty || title.isEmpty || kind.isEmpty) return null;
    return MediaItem(
      id: id,
      title: title,
      cover: field('cover'),
      author: field('author'),
      badge: field('badge'),
      ep: field('ep'),
      kind: kind,
      wordNumber: _asInt(map['wordNumber']) ?? 0,
      score: MediaItem._validScore(map['score']),
      tag: MediaTag.fromRaw(
        map['tag'] is Map ? (map['tag'] as Map).cast<String, dynamic>() : null,
      ),
      intro: field('intro'),
      readCount: field('readCount'),
      creationStatus: _asInt(map['creationStatus']) ?? -1,
      categories: map['categories'] is List
          ? List.unmodifiable((map['categories'] as List).map((e) => '$e'))
          : const [],
      rankTags: map['rankTags'] is List
          ? List.unmodifiable((map['rankTags'] as List).map((e) => '$e'))
          : const [],
      recTags: [
        if (map['recTags'] is List)
          for (final e in map['recTags'] as List)
            if (e is Map) ...MediaRecTag.fromJson(Map<String, dynamic>.from(e)),
      ],
    );
  }
}
