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
    // 书旗 bookId 与番茄同为纯数字，来源必须随条目一起落盘，否则恢复后会被
    // 当成番茄书。`fanqie` 省略，旧缓存数据保持原样。
    if (source != 'fanqie') 'source': source,
    if (wordNumber > 0) 'wordNumber': wordNumber,
    if (score != null) 'score': score,
    if (seriesId != null) 'seriesId': seriesId,
    if (episodeId != null) 'episodeId': episodeId,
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
    final source = field('source');
    return MediaItem(
      id: id,
      title: title,
      cover: field('cover'),
      author: field('author'),
      badge: field('badge'),
      ep: field('ep'),
      kind: kind,
      // 旧数据没有 source：默认番茄。
      source: source.isEmpty ? 'fanqie' : source,
      wordNumber: _asInt(map['wordNumber']) ?? 0,
      score: MediaItem._validScore(map['score']),
      tag: MediaTag.fromRaw(
        map['tag'] is Map ? (map['tag'] as Map).cast<String, dynamic>() : null,
      ),
      seriesId: (map['seriesId'] as String?),
      episodeId: (map['episodeId'] as String?),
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
