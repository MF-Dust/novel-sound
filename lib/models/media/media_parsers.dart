part of '../media_item.dart';

/// Parses the normalized directory payload into chapter lists grouped by
/// volume. Both the app bridge shape and raw upstream shapes are accepted.
///
/// Note: the bridge's `chapterListWithVolume` entries carry no `version`, so it
/// is merged in from the raw `item_data_list` in the same payload — see
/// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
List<List<Chapter>> parseDirectory(Map<String, dynamic> payload) {
  final versions = _directoryVersions(payload);
  final inner = _directoryInner(payload);
  if (inner is List) {
    final entries = _asMapList(inner);
    if (entries != null && entries.isNotEmpty) {
      final chapters =
          [
                for (var i = 0; i < entries.length; i++)
                  Chapter.fromRaw(entries[i], index: i),
              ]
              .map((chapter) => _withVersion(chapter, versions))
              .where((chapter) => chapter.itemId.isNotEmpty)
              .toList();
      return chapters.isEmpty ? [] : [chapters];
    }
  }
  if (inner is! Map) return [];

  final volumes = <List<Chapter>>[];
  final volumeRaw = inner['chapterListWithVolume'];
  if (volumeRaw is List) {
    for (final volume in volumeRaw) {
      final rawChapters = _chapterListFromVolume(volume);
      if (rawChapters == null) continue;
      final volumeName = volume is Map
          ? (volume['volume_name'] ?? volume['volumeName'] ?? '').toString()
          : '';
      final chapters = <Chapter>[];
      for (var i = 0; i < rawChapters.length; i++) {
        final raw = rawChapters[i];
        final chapter = Chapter.fromRaw(raw, index: i);
        if (chapter.itemId.isEmpty) continue;
        chapters.add(
          Chapter(
            itemId: chapter.itemId,
            title: chapter.title,
            volumeName: chapter.volumeName.isEmpty
                ? volumeName
                : chapter.volumeName,
            version: _withVersion(chapter, versions).version,
            hasKnownIndex: chapter.hasKnownIndex,
          ),
        );
      }
      if (chapters.isNotEmpty) volumes.add(chapters);
    }
  }

  if (volumes.isEmpty) {
    final found = _findDirectoryEntries(inner);
    if (found != null) {
      final chapters = <Chapter>[];
      for (var i = 0; i < found.length; i++) {
        final chapter = Chapter.fromRaw(found[i], index: i);
        if (chapter.itemId.isNotEmpty) {
          chapters.add(_withVersion(chapter, versions));
        }
      }
      if (chapters.isNotEmpty) volumes.add(chapters);
    }
  }
  return volumes;
}

/// Fills in a chapter's missing `version` from the raw `item_data_list` of the
/// same payload; the bridge-normalized entries omit it entirely.
Chapter _withVersion(Chapter chapter, Map<String, String> versions) =>
    chapter.version.isEmpty && versions[chapter.itemId]?.isNotEmpty == true
    ? Chapter(
        itemId: chapter.itemId,
        title: chapter.title,
        volumeName: chapter.volumeName,
        version: versions[chapter.itemId]!,
        hasKnownIndex: chapter.hasKnownIndex,
      )
    : chapter;

/// Indexes `item_id → version` from the first raw `item_data_list` found in
/// the payload. The normalized bridge chapters have no `version`, but the same
/// response always also embeds the raw upstream list, which does.
Map<String, String> _directoryVersions(dynamic value, [int depth = 0]) {
  final versions = <String, String>{};
  if (depth > 6 || value is! Map) return versions;
  final raw = value['item_data_list'];
  if (raw is List) {
    for (final entry in raw) {
      if (entry is! Map) continue;
      final id = (entry['item_id'] ?? entry['itemId'] ?? '').toString();
      final version = (entry['version'] ?? '').toString();
      if (id.isNotEmpty && version.isNotEmpty) versions[id] = version;
    }
    if (versions.isNotEmpty) return versions;
  }
  for (final child in value.values) {
    if (child is Map) versions.addAll(_directoryVersions(child, depth + 1));
  }
  return versions;
}

List<Map<String, dynamic>>? _findDirectoryEntries(
  dynamic value, [
  int depth = 0,
]) {
  if (depth > 5 || value == null) return null;
  if (value is Map) {
    for (final key in ['episodes', 'item_data_list', 'lists', 'item_list']) {
      final found = _asMapList(value[key]);
      if (found != null && found.isNotEmpty) return found;
    }
    for (final nested in value.values) {
      final found = _findDirectoryEntries(nested, depth + 1);
      if (found != null && found.isNotEmpty) return found;
    }
  }
  return null;
}

/// Parses search payload into tabs and preserves parent metadata when video
/// results are nested in a `video_data` array. Search responses also contain
/// author cards and UI-only cells; only media and author records with identities
/// belong in the result list.
/// When [tabType] is requested, select that source before splitting manju so
/// another tab's results or pagination cannot leak into the requested page.
List<SearchTab> parseSearchTabs(Map<String, dynamic> payload, {int? tabType}) {
  // /api/search wraps its result in data; /api/v1/search returns the
  // upstream search_tabs object directly.
  final data = payload['data'] ?? payload;
  if (data is! Map) return [];
  final tabs = data['search_tabs'];
  if (tabs is! List) return [];

  final requestedTitle = const {
    1: '综合',
    3: '书籍',
    11: '短剧',
    2: '听书',
    6: '作者',
  }[tabType];
  final selected = tabType == null
      ? tabs
      : tabs.where((tab) {
          if (tab is! Map) return false;
          final type = _asInt(tab['tab_type']);
          return type == tabType ||
              (type == null &&
                  requestedTitle != null &&
                  tab['title'] == requestedTitle);
        });
  final parsed = selected
      .where(
        (tab) =>
            tab is! Map ||
            (_asInt(tab['tab_type']) != 8 && tab['title'] != '漫画'),
      )
      .map((rawTab) {
        if (rawTab is! Map) return SearchTab(title: '', items: []);
        final title = (requestedTitle ?? rawTab['title'] ?? '').toString();
        final rawItems = rawTab['data'];
        final items = <MediaItem>[];
        if (rawItems is List) {
          for (final rawItem in rawItems) {
            if (rawItem is! Map) continue;
            final item = Map<String, dynamic>.from(rawItem);
            final authors = item['search_user_data'];
            if (authors is List) {
              for (final rawAuthor in authors) {
                if (rawAuthor is! Map) continue;
                final author = Map<String, dynamic>.from(rawAuthor);
                if (author['is_author'] != true) continue;
                final id = (author['user_id'] ?? '').toString();
                final name = (author['user_name'] ?? '').toString();
                if (id.isEmpty || name.isEmpty) continue;
                items.add(
                  MediaItem(
                    id: id,
                    title: name,
                    cover:
                        (author['expand_user_avatar'] ??
                                author['user_avatar'] ??
                                '')
                            .toString(),
                    author: (author['recommend_text'] ?? '').toString(),
                    badge: '',
                    ep: '',
                    kind: 'author',
                  ),
                );
              }
              continue;
            }
            final videoData = item['video_data'];
            if (videoData is List && videoData.isNotEmpty) {
              for (final child in videoData) {
                if (child is! Map) continue;
                final merged = Map<String, dynamic>.from(item);
                merged.addAll(Map<String, dynamic>.from(child));
                final media = MediaItem.fromRaw(merged);
                if (media.id.isNotEmpty) items.add(media);
              }
            } else if (item['book_data'] is List) {
              final before = items.length;
              for (final child in item['book_data'] as List) {
                if (child is! Map) continue;
                final book = Map<String, dynamic>.from(child);
                if (!_isSearchMediaNode({'book_data': book})) continue;
                final merged = Map<String, dynamic>.from(item)
                  ..addAll(book)
                  ..['book_data'] = book;
                final media = MediaItem.fromRaw(merged);
                if (media.id.isNotEmpty) items.add(media);
              }
              // Some legacy cells put the only ID on the parent and use
              // book_data solely for metadata. Keep that existing fallback.
              if (items.length == before && _isSearchMediaNode(item)) {
                final media = MediaItem.fromRaw(item);
                if (media.id.isNotEmpty) items.add(media);
              }
            } else if (_isSearchMediaNode(item)) {
              final media = MediaItem.fromRaw(item);
              if (media.id.isNotEmpty) items.add(media);
            }
          }
        }
        return SearchTab(
          title: title,
          items: items.where((item) => item.kind != 'manga').toList(),
          hasMore: rawTab['has_more'] is bool
              ? rawTab['has_more'] as bool
              : null,
          nextOffset: _asInt(rawTab['next_offset']),
        );
      })
      .toList();
  return separateManjuSearchTabs(parsed);
}

/// The upstream searches manju in the short-drama tab. Keep a distinct app
/// filter without classifying unrelated matches by their search keyword.
List<SearchTab> separateManjuSearchTabs(List<SearchTab> tabs) {
  final manju = <MediaItem>[];
  final seen = <String>{};
  SearchTab? source;
  for (final tab in tabs) {
    if (tab.title == '短剧' || tab.title == '漫剧') source = tab;
    for (final item in tab.items) {
      if (item.kind == 'manju' && item.id.isNotEmpty && seen.add(item.id)) {
        manju.add(item);
      }
    }
  }
  if (source == null && manju.isEmpty) return tabs;
  final manjuTab = SearchTab(
    title: '漫剧',
    items: manju,
    hasMore: source?.hasMore,
    nextOffset: source?.nextOffset,
  );
  final result = <SearchTab>[];
  var inserted = false;
  for (final tab in tabs) {
    if (tab.title == '漫剧') continue;
    result.add(
      SearchTab(
        title: tab.title,
        items: const {'短剧', '小说', '书籍', '听书'}.contains(tab.title)
            ? tab.items.where((item) => item.kind != 'manju').toList()
            : tab.items,
        hasMore: tab.hasMore,
        nextOffset: tab.nextOffset,
      ),
    );
    if (tab.title == '短剧') {
      result.add(manjuTab);
      inserted = true;
    }
  }
  if (!inserted) result.add(manjuTab);
  return result;
}

const _searchMediaIdKeys = <String>[
  'book_id',
  'video_id',
  'vid',
  'series_id',
  'pseries_id',
  'manga_id',
  'comic_id',
  'audio_book_id',
  'audio_id',
  'album_id',
  'item_id',
  'id',
];

const _searchMediaContentKeys = <String>[
  'title',
  'name',
  'raw_book_name',
  'book_name',
  'thumb_url',
  'cover',
  'cover_url',
  'poster',
  'author',
  'author_name',
];

bool _isSearchMediaNode(Map<String, dynamic> item) {
  bool hasValue(Map<dynamic, dynamic> candidate, String key) {
    final value = candidate[key];
    return value != null && value.toString().trim().isNotEmpty;
  }

  bool hasMediaId(Map<dynamic, dynamic> candidate) {
    return _searchMediaIdKeys.any((key) {
      if (!hasValue(candidate, key)) return false;
      final id = candidate[key].toString().trim();
      return id.isNotEmpty && id != '0';
    });
  }

  // A nested book_data container is an explicit media shape. UI-only cells
  // can carry misleading book_id values (for example the "社区" entry uses
  // book_id=104), so a top-level ID alone is not sufficient.
  final bookData = item['book_data'];
  if (bookData is Map && hasMediaId(bookData)) return true;
  if (bookData is Iterable) {
    if (bookData.any((value) => value is Map && hasMediaId(value))) {
      return true;
    }
  }

  // Keep compatibility with already-normalized/legacy flat search results,
  // but require actual media metadata as well as an ID.
  return hasMediaId(item) &&
      _searchMediaContentKeys.any((key) => hasValue(item, key));
}

/// Extracts media cards from recommendation and legacy endpoint responses.
/// It understands the nested `tab_item/cell_data/book_data` format as well as
/// search and directory-style lists.
List<MediaItem> parseMediaItems(Map<String, dynamic> payload, {String? kind}) {
  final root = payload['data'] ?? payload;
  final out = <MediaItem>[];
  final seen = <String>{};

  void add(Map<String, dynamic> raw) {
    final item = MediaItem.fromRaw({...raw, 'kind': ?kind});
    if (item.id.isEmpty || item.kind == 'manga') return;
    final key = '${item.kind}:${item.id}';
    if (seen.add(key)) out.add(item);
  }

  void visit(dynamic value, [int depth = 0]) {
    // The audio recommend feed (tab_type=5) nests book_data four cell_data
    // levels deep, so keep the recursion generous enough to reach it.
    if (depth > 14 || value == null) return;
    if (value is Iterable) {
      for (final child in value) {
        visit(child, depth + 1);
      }
      return;
    }
    if (value is! Map) return;
    final map = Map<String, dynamic>.from(value);

    // Search cells may have a parent plus nested video_data. Merge the parent
    // fields into each child so cover/title/category information is retained.
    final videoData = map['video_data'];
    if (videoData is Iterable && videoData.isNotEmpty) {
      for (final child in videoData) {
        if (child is Map) {
          // 短剧的模板卡（`show_type=407`）把标题/封面/简介放在更深一层的
          // `video_data[].video_detail`（`series_title`/`series_cover`/`series_intro`），
          // 扁平卡则直接放在 `video_data[]` 上。这里把 detail 也提上来，让
          // `MediaItem.fromRaw` 只在一个平面里找字段。
          final detail = child['video_detail'];
          final merged = Map<String, dynamic>.from(map)
            ..addAll(
              detail is Map ? Map<String, dynamic>.from(detail) : const {},
            )
            ..addAll(Map<String, dynamic>.from(child));
          add(merged);
        }
      }
    }

    final hasIdentity = [
      'book_id',
      'video_id',
      'vid',
      'series_id',
      'pseries_id',
      'manga_id',
      'comic_id',
      'audio_book_id',
      'audio_id',
      'id',
      'item_id',
    ].any((key) => map[key] != null && map[key].toString().isNotEmpty);
    if (hasIdentity) add(map);

    for (final key in [
      'tab_item',
      'cell_data',
      // 官方短剧 feed 的第二段（`bookapi/bookmall/cell/change`）把卡片放在
      // `data.cell_view.cell_data[]` 里，比书城那层多包一个 `cell_view`。
      'cell_view',
      'book_data',
      'search_tabs',
      'data',
      'items',
      'lists',
      'item_data_list',
      'recommend_list',
    ]) {
      if (map.containsKey(key)) visit(map[key], depth + 1);
    }
  }

  visit(root);
  return out;
}

/// Picks the map/list that holds the chapter list.
///
/// Two shapes reach this function:
///
/// * The removed Web bridge nested the normalized list under `data.data`
///   (`chapterListWithVolume`).
/// * `/api/v1/books/<id>/directory` returns the upstream payload, where the
///   chapter list sits **beside** `data.data` as `item_data_list` / `lists` /
///   `item_list`.
///
/// Descending unconditionally broke the second shape: the inner `data` has no
/// chapter list, so the directory came back empty and the reader reported a
/// network error. Only descend when the inner map really is the directory.
dynamic _directoryInner(Map<String, dynamic> payload) {
  final dynamic data = payload['data'] ?? payload;
  if (data is! Map) return data;
  final dynamic nested = data['data'];
  if (nested is Map && _looksLikeDirectory(nested)) return nested;
  if (nested is List) return nested;
  return data;
}

/// Whether [value] carries a chapter list this parser can consume.
bool _looksLikeDirectory(dynamic value) =>
    _findDirectoryEntries(value) != null ||
    (value is Map &&
        (value['chapterListWithVolume'] is List ||
            value['chapterList'] is List));

List<Map<String, dynamic>>? _chapterListFromVolume(dynamic volume) {
  if (volume is List) return _asMapList(volume);
  if (volume is Map) {
    final map = Map<String, dynamic>.from(volume);
    if (map['chapterList'] is List) return _asMapList(map['chapterList']);
    // Some older responses use a map keyed by chapter id.
    return map.values
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }
  return null;
}

List<Map<String, dynamic>>? _asMapList(dynamic value) {
  if (value is! List) return null;
  return value
      .whereType<Map>()
      .map((m) => Map<String, dynamic>.from(m))
      .toList();
}

String _entryId(Map<String, dynamic> m) {
  for (final key in [
    'itemId',
    'item_id',
    'chapter_id',
    'video_id',
    'vid',
    'episode_id',
    'id',
    'item_ids',
  ]) {
    final value = m[key];
    if (value is String && value.trim().isNotEmpty && value.trim() != '0') {
      return value.trim();
    }
    if (value is num && value != 0) return value.toString();
  }
  return '';
}

String _entryTitle(
  Map<String, dynamic> m, {
  int? index,
  String fallbackPrefix = '第',
  String suffix = '章',
}) {
  for (final key in [
    'title',
    'episode_title',
    'chapter_title',
    'name',
    'item_title',
  ]) {
    final value = m[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is Map) {
      final text = value['text'];
      if (text is String && text.trim().isNotEmpty) return text.trim();
    }
  }
  return '$fallbackPrefix${(index ?? 0) + 1}$suffix';
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse('$value');
}

/// 排行行副标题（`secondary_info_list`，`SecondaryInfo.java` 的 wire 格式）。
///
/// 官方按 `line_idx` 把条目分成两行（`ItemDataModel.setAllInfoList`），排行
/// 块的行把每行渲染成一个 TagLayout（`o$g$a.b2`）。这里按行序摊平成一组
/// `content`：行内顺序保持上游顺序，line 0 在前。
List<String> parseRankTags(dynamic value) {
  if (value is! List) return const [];
  final byLine = <int, List<String>>{};
  for (final entry in value) {
    if (entry is! Map) continue;
    final content = entry['content'];
    if (content is! String || content.trim().isEmpty) continue;
    final line = _asInt(entry['line_idx']) ?? 0;
    (byLine[line] ??= []).add(content.trim());
  }
  if (byLine.isEmpty) return const [];
  final lines = byLine.keys.toList()..sort();
  return List.unmodifiable([for (final line in lines) ...byLine[line]!]);
}

/// One chip of the card's tag row (`recommend_reason_list` entries).
///
/// Wire colours are server-authored `#RRGGBBAA` strings (`rec_reason_style`);
/// kept as strings so this model stays free of Flutter types — the widget
/// converts via [recTagColor] at render time.
class MediaRecTag {
  const MediaRecTag({
    required this.text,
    this.textColor = '',
    this.bgColor = '',
    this.darkTextColor = '',
    this.darkBgColor = '',
  });

  final String text;
  final String textColor;
  final String bgColor;
  final String darkTextColor;
  final String darkBgColor;

  Map<String, dynamic> toJson() => {
    'text': text,
    if (textColor.isNotEmpty) 'textColor': textColor,
    if (bgColor.isNotEmpty) 'bgColor': bgColor,
    if (darkTextColor.isNotEmpty) 'darkTextColor': darkTextColor,
    if (darkBgColor.isNotEmpty) 'darkBgColor': darkBgColor,
  };

  static List<MediaRecTag> fromJson(Map<String, dynamic> map) => [
    if ((map['text'] ?? '').toString().trim().isNotEmpty)
      MediaRecTag(
        text: map['text'].toString(),
        textColor: (map['textColor'] ?? '').toString(),
        bgColor: (map['bgColor'] ?? '').toString(),
        darkTextColor: (map['darkTextColor'] ?? '').toString(),
        darkBgColor: (map['darkBgColor'] ?? '').toString(),
      ),
  ];
}

/// Parses the wire `recommend_reason_list`（服务端模板 `#tag_list_0` 的值源）。
List<MediaRecTag> parseRecTags(dynamic value) {
  if (value is! List) return const [];
  final out = <MediaRecTag>[];
  for (final entry in value) {
    if (entry is! Map) continue;
    final text = (entry['content'] ?? '').toString().trim();
    if (text.isEmpty) continue;
    final style = entry['rec_reason_style'];
    final s = style is Map ? style : const <String, dynamic>{};
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = s[k]?.toString() ?? '';
        if (v.isNotEmpty) return v;
      }
      return '';
    }

    out.add(
      MediaRecTag(
        text: text,
        textColor: pick(['rec_style_text_color']),
        bgColor: pick(['rec_style_background_color']),
        darkTextColor: pick(['rec_style_dark_text_color']),
        darkBgColor: pick(['rec_style_dark_background_color']),
      ),
    );
  }
  return List.unmodifiable(out);
}

/// Category names for the info panel's chip row. The feed card's
/// `video_detail.secondary_infos` marks categories with `data_type == 3`
/// (other entries are actors and the like); `category_schema` — a JSON string
/// of `{name: …}` records, same shape the series detail page parses — is the
/// fallback when the card carries no secondary infos.
List<String> _secondaryCategories(dynamic secondaryInfos, {dynamic fallback}) {
  final names = <String>[];
  if (secondaryInfos is Iterable) {
    for (final entry in secondaryInfos) {
      if (entry is! Map) continue;
      final type = _asInt(entry['data_type']);
      final content = entry['content'];
      if (type == 3 && content is String && content.trim().isNotEmpty) {
        names.add(content.trim());
      }
    }
  }
  if (names.isEmpty && fallback is String && fallback.trim().isNotEmpty) {
    final matches = RegExp('"name"\\s*:\\s*"([^"]+)"').allMatches(fallback);
    for (final match in matches) {
      final name = match.group(1)?.trim() ?? '';
      if (name.isNotEmpty) names.add(name);
    }
  }
  return List.unmodifiable(names);
}
