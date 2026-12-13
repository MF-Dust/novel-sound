/// Normalized content models used by the Flutter client.
///
/// The upstream service returns different field names for novels, short
/// dramas, comics and audio books.  Keep that compatibility code here so the
/// pages only deal with stable, typed values.
library;

part 'media/media_types.dart';
part 'media/media_parsers.dart';
part 'media/media_item_json.dart';

bool isVideoKind(String kind) => kind == 'video' || kind == 'manju';

class MediaItem {
  static final _videoRe = RegExp(r'短剧|短片|剧集|video|drama', caseSensitive: false);
  static final _mangaRe = RegExp(r'漫画|轻漫|条漫|comic|manga', caseSensitive: false);
  static final _audioRe = RegExp(
    r'有声|听书|音频|朗读|audio|novelfm',
    caseSensitive: false,
  );

  final String id;
  final String title;
  final String cover;
  final String author;
  final String badge;
  final String ep;
  final String kind; // 'book', 'video', 'manju', 'manga', 'audio', or 'author'

  /// 榜单条目自带的在读人数，可能是裸数字（`"12345"`）或现成文案
  /// （`"286万人在读"`）。空串表示未知。
  final String readCount;

  /// 连载状态，沿用上游 `creation_status`：0=完结、1=连载中、4=停更；
  /// -1 表示条目没带这个字段（非榜单来源通常都是 -1）。
  final int creationStatus;

  /// Novel length (`word_number`) from the search card's `book_data`.
  /// Zero when the card carries none, which is normal for non-novel kinds.
  final int wordNumber;

  /// Upstream rating on a 0–10 scale; absent or invalid ratings stay unknown.
  final double? score;

  /// Decorative corner tag the upstream attaches to some cards, e.g. `上新` or
  /// `爆款`. Null when the card carries none.
  final MediaTag? tag;

  /// For short dramas, seriesId is the ID accepted by the pseries directory
  /// endpoint and episodeId is an optional individual video ID.
  final String? seriesId;
  final String? episodeId;

  /// Series synopsis (`series_intro` in the 短剧 template cell's
  /// `video_detail`). Empty when the card carries none.
  final String intro;

  /// Category names for the info panel's chip row: `secondary_infos` entries
  /// with `data_type == 3` (categories), falling back to `category_schema`
  /// names. Empty when the card carries neither.
  final List<String> categories;

  /// 排行行副标题：`secondary_info_list` 各条的 `content`（如
  /// 「多人二刷」「9320万热度」），按 `line_idx` 分行后顺序拼接。官方排行块
  /// 的行内 TagLayout（`b8w.xml` `f5p`）渲染的就是它们；空表不渲染该行。
  final List<String> rankTags;

  /// 书卡标签行（`book_data.recommend_reason_list`，服务端模板
  /// `#tag_list_0`）：推荐理由 chips，文字与配色都来自服务端
  /// （`rec_reason_style` 的番茄金是当前线上的统一样式）。
  final List<MediaRecTag> recTags;

  /// 数据源标识：`fanqie`（默认）或 `shuqi`。
  ///
  /// 书旗的 bookId 与番茄同为纯数字，光看 id 无法区分来源，所以来源必须随条目
  /// 一起传递；否则点击书旗结果会被送到番茄详情页去查一本不存在的书。
  /// 见 `models/shuqi_book.dart` 的 `shuqiSourceId`。
  final String source;

  MediaItem({
    required this.id,
    required this.title,
    required this.cover,
    required this.author,
    required this.badge,
    required this.ep,
    required this.kind,
    this.readCount = '',
    this.creationStatus = -1,
    this.wordNumber = 0,
    this.score,
    this.tag,
    this.seriesId,
    this.episodeId,
    this.intro = '',
    this.categories = const [],
    this.rankTags = const [],
    this.recTags = const [],
    this.source = 'fanqie',
  });

  /// Copy with selected fields replaced.
  ///
  /// Callers that need to rebuild an item with one field changed (the home feed
  /// forcing a category's kind, for instance) must use this instead of calling
  /// the constructor by hand: a hand-written rebuild silently drops any field
  /// added later, which is exactly how the cover badge went missing on the home
  /// feed. Nullable fields cannot be cleared through this method, which is fine
  /// for its callers and keeps the signature free of sentinels.
  MediaItem copyWith({
    String? id,
    String? title,
    String? cover,
    String? author,
    String? badge,
    String? ep,
    String? kind,
    String? readCount,
    int? creationStatus,
    int? wordNumber,
    double? score,
    MediaTag? tag,
    String? seriesId,
    String? episodeId,
    String? intro,
    List<String>? categories,
    List<String>? rankTags,
    List<MediaRecTag>? recTags,
    String? source,
  }) => MediaItem(
    id: id ?? this.id,
    title: title ?? this.title,
    cover: cover ?? this.cover,
    author: author ?? this.author,
    badge: badge ?? this.badge,
    ep: ep ?? this.ep,
    kind: kind ?? this.kind,
    readCount: readCount ?? this.readCount,
    creationStatus: creationStatus ?? this.creationStatus,
    wordNumber: wordNumber ?? this.wordNumber,
    score: score ?? this.score,
    tag: tag ?? this.tag,
    seriesId: seriesId ?? this.seriesId,
    episodeId: episodeId ?? this.episodeId,
    intro: intro ?? this.intro,
    categories: categories ?? this.categories,
    rankTags: rankTags ?? this.rankTags,
    recTags: recTags ?? this.recTags,
    source: source ?? this.source,
  );

  factory MediaItem.fromRaw(Map<String, dynamic> item) {
    final bd = _mapFrom(item['book_data']) ?? item;
    final titleObj = item['title'];
    final highlightTitle =
        _dig(item, ['search_high_light', 'title', 'text']) ??
        _dig(titleObj, ['text']);

    final explicitKind = _normalizeKind(item['kind']);
    final kind = explicitKind.isNotEmpty
        ? explicitKind
        : _isManjuItem(item, bd)
        ? 'manju'
        : _isVideoItem(item, bd)
        ? 'video'
        : _isMangaItem(item, bd)
        ? 'manga'
        : _isAudioItem(item, bd)
        ? 'audio'
        : 'book';

    // `series_id_str` first: the numeric `series_id` of the 短剧 template cells is
    // shipped as a JSON double and is already truncated upstream
    // (`…880000` vs the exact `…880409`), so the string form is the only usable
    // identifier for the series detail / episode lookups.
    final seriesKeys = <String>['series_id_str', 'pseries_id', 'series_id'];
    // A search cell can wrap episodes in video_data and expose the series
    // identifier only as its book_id. A standalone video result should keep
    // its video_id instead, because that is what /api/content accepts.
    if (item['video_data'] is List) seriesKeys.add('book_id');
    final seriesId = isVideoKind(kind)
        ? (_firstString(item, ['seriesId']) ??
              _firstString(item, seriesKeys) ??
              _firstString(bd, seriesKeys))
        : null;
    final episodeId = isVideoKind(kind)
        ? (_firstString(item, [
                'episodeId',
                'video_id',
                'vid',
                'item_id',
                'id',
              ]) ??
              _firstString(bd, ['video_id', 'vid', 'item_id', 'id']))
        : null;

    final idKeys = switch (kind) {
      'video' || 'manju' => [
        'series_id_str',
        'video_id',
        'vid',
        'pseries_id',
        'series_id',
        'item_id',
        'id',
        'book_id',
        'cell_id',
      ],
      'manga' => [
        'manga_id',
        'comic_id',
        'book_id',
        'item_id',
        'id',
        'cell_id',
      ],
      'audio' => [
        'audio_book_id',
        'audio_id',
        'album_id',
        'book_id',
        'item_id',
        'id',
        'cell_id',
      ],
      _ => ['book_id', 'item_id', 'id', 'cell_id'],
    };

    // Corner tag. It rides on the card object itself, alongside title/cover,
    // and carries its own label and both light/dark gradients.
    final tagInfo = _mapFrom(item['tag_info']) ?? _mapFrom(bd['tag_info']);

    // 分类 chip 在 secondary_infos（data_type=3），其 fallback 是
    // category_schema 里的 name 列表。
    final categories = _secondaryCategories(
      item['secondary_infos'] ?? bd['secondary_infos'],
      fallback: item['category_schema'] ?? bd['category_schema'],
    );
    final rankTags = parseRankTags(
      bd['secondary_info_list'] ?? item['secondary_info_list'],
    );
    final recTags = parseRecTags(
      bd['recommend_reason_list'] ?? item['recommend_reason_list'],
    );

    return MediaItem(
      id:
          seriesId ??
          _firstString(bd, idKeys) ??
          _firstString(item, idKeys) ??
          '',
      kind: kind,
      wordNumber: _asInt(bd['word_number']) ?? _asInt(item['word_number']) ?? 0,
      score: _validScore(bd['score'] ?? item['score']),
      seriesId: seriesId,
      episodeId: episodeId,
      tag: MediaTag.fromRaw(tagInfo),
      title:
          highlightTitle ??
          _firstString(item, [
            'series_title',
            'title',
            'name',
            'raw_book_name',
          ]) ??
          _firstString(bd, ['title', 'name', 'raw_book_name', 'book_name']) ??
          _firstString(item, ['book_name']) ??
          _firstString(item, ['cell_name']) ??
          '未知',
      cover:
          _firstString(item, [
            'series_cover',
            'thumb_url',
            'cover',
            'cover_url',
            'poster',
          ]) ??
          _firstString(bd, ['thumb_url', 'cover', 'cover_url', 'poster']) ??
          '',
      author:
          _firstString(item, ['author', 'author_name']) ??
          _firstString(bd, ['author', 'author_name']) ??
          '',
      badge:
          _firstString(item, [
            'badge',
            'category',
            'type',
            'cell_alias',
            'card_tips',
            'book_type_name',
          ]) ??
          _firstString(bd, [
            'badge',
            'category',
            'type',
            'cell_alias',
            'card_tips',
            'book_type_name',
          ]) ??
          '',
      ep:
          _firstString(item, [
            'ep',
            'serial_count',
            'item_count',
            'episode_count',
            'episode_cnt',
          ]) ??
          _firstString(bd, [
            'ep',
            'serial_count',
            'item_count',
            'episode_count',
            'episode_cnt',
          ]) ??
          '',
      intro:
          _firstString(item, ['series_intro', 'intro', 'abstract']) ??
          _firstString(bd, ['series_intro', 'intro', 'abstract']) ??
          '',
      readCount:
          _firstString(bd, ['read_count']) ??
          _firstString(item, ['read_count']) ??
          '',
      creationStatus:
          _asInt(bd['creation_status'] ?? item['creation_status']) ?? -1,
      categories: categories,
      rankTags: rankTags,
      recTags: recTags,
    );
  }

  static double? _validScore(Object? raw) {
    final value = double.tryParse(raw?.toString().trim() ?? '');
    return value != null && value.isFinite && value > 0 && value <= 10
        ? value
        : null;
  }

  static bool _isVideoItem(Map<String, dynamic> item, Map<String, dynamic> bd) {
    final text = _textBlob([
      item['category'],
      item['type'],
      item['book_type_name'],
      item['cell_alias'],
      item['card_tips'],
      bd['category'],
      bd['type'],
      bd['book_type_name'],
    ]);
    final hasVideoPayload = _hasVideoPayload(item) || _hasVideoPayload(bd);
    final hasVideoId =
        _truthyAny(item, [
          'video_id',
          'vid',
          'video_platform',
          'use_video_model',
        ]) ||
        _truthyAny(bd, [
          'video_id',
          'vid',
          'video_platform',
          'use_video_model',
        ]);
    if (hasVideoPayload || hasVideoId) return true;
    // Genre 4 is an audio book and genre 1/110 is a manga. They must not win
    // over video only because a recommendation card also carries an adapted
    // series id. Keep a real video payload as the higher-priority signal above.
    if (_isAudioItem(item, bd) || _isMangaItem(item, bd)) return false;
    // Real work-detail records identify short dramas as genre=203 even when
    // they also carry book-shaped metadata. This must stay ahead of the
    // book-metadata guard below.
    if (_matchesGenre(item, 203) || _matchesGenre(bd, 203)) return true;

    final hasSeriesId =
        _truthyAny(item, ['pseries_id', 'series_id']) ||
        _truthyAny(bd, ['pseries_id', 'series_id']);
    // A `series_id` on a book card is often an adaptation identifier, not a
    // playable video id. Do not treat a card with book metadata as video just
    // because that field is present.
    final hasBookMetadata =
        _truthyAny(item, [
          'book_id',
          'book_name',
          'word_number',
          'serial_count',
        ]) ||
        _truthyAny(bd, ['book_id', 'book_name', 'word_number', 'serial_count']);
    if (hasBookMetadata) return false;

    return hasSeriesId || _videoRe.hasMatch(text);
  }

  static bool _hasVideoPayload(Map<String, dynamic> item) {
    final videoData = item['video_data'];
    if (videoData is Map && _hasVideoFields(videoData)) return true;
    if (videoData is Iterable) {
      for (final value in videoData) {
        if (value is Map && _hasVideoFields(value)) return true;
      }
    }
    final videoDetail = item['video_detail'];
    return videoDetail is Map && _hasVideoFields(videoDetail);
  }

  /// Whether [value] itself describes a playable video rather than a wrapper
  /// that merely carries a `video_data` container.
  ///
  /// The mixed recommendation feed also returns book cards whose `video_data`
  /// contains `video_detail.content_type == 0` and a nested `book_data`; those
  /// are readable books, not streams. A real video card carries a series id,
  /// a non-zero content type, or a concrete video id.
  static bool _hasVideoFields(Map<dynamic, dynamic> value) {
    if (_firstString(Map<String, dynamic>.from(value), [
          'vid',
          'video_id',
          'series_id_str',
          'series_id',
          'pseries_id',
          'first_vid',
        ]) !=
        null) {
      return true;
    }
    final contentType = value['content_type'];
    if (contentType is num && contentType != 0) return true;
    if (contentType is String &&
        contentType.trim().isNotEmpty &&
        contentType.trim() != '0') {
      return true;
    }
    final detail = value['video_detail'];
    if (detail is Map && _hasVideoFields(detail)) return true;
    final videos = value['video_list'];
    if (videos is Iterable) {
      for (final video in videos) {
        if (video is Map && _hasVideoFields(video)) return true;
      }
    }
    return false;
  }

  // Note: 漫剧的类型证据与视频接口复用，见
  // .agents/notes/implemented/feature/2026-09-09-manju.md
  static bool _isManjuItem(Map<String, dynamic> item, Map<String, dynamic> bd) {
    bool hasTag(dynamic value) {
      if (value is Map) return hasTag(value['text']);
      if (value is Iterable) return value.any(hasTag);
      return value is String &&
          const {'漫剧', '动态漫', '动态漫画'}.contains(value.trim());
    }

    bool matches(Map<String, dynamic> value) =>
        _matchesGenre(value, 205) ||
        hasTag(value['tag_info']) ||
        hasTag(value['cover_tag_info_list']) ||
        hasTag(value['book_type_name']) ||
        hasTag(value['type']);
    // Titles, synopses and publisher names may mention adaptations. Only
    // structured genre/tag metadata identifies the video itself as a manju.
    return matches(item) || matches(bd);
  }

  static String _normalizeKind(dynamic value) {
    final raw = value?.toString().trim().toLowerCase() ?? '';
    switch (raw) {
      case 'manju':
      case 'comic_drama':
      case '漫剧':
      case '动态漫':
        return 'manju';
      case 'video':
      case 'drama':
      case 'short_drama':
      case 'short-drama':
      case '短剧':
      case '短片':
        return 'video';
      case 'manga':
      case 'comic':
      case '漫画':
        return 'manga';
      case 'audio':
      case 'audiobook':
      case 'audio_book':
      case '听书':
      case '有声':
        return 'audio';
      case 'book':
      case 'novel':
      case '小说':
        return 'book';
      default:
        return '';
    }
  }

  static bool _isMangaItem(Map<String, dynamic> item, Map<String, dynamic> bd) {
    final text = _textBlob([
      item['category'],
      item['type'],
      item['book_type_name'],
      item['cell_alias'],
      item['card_tips'],
      bd['category'],
      bd['type'],
      bd['book_type_name'],
    ]);
    // The dedicated manga search (tab_type=8) uses this numeric genre pair.
    // Genre 6 also contains ordinary publications, so it cannot identify a
    // comic even when a copied search tab is labelled "漫画".
    return _matchesGenre(item, 1, 110) ||
        _matchesGenre(bd, 1, 110) ||
        _truthyAny(item, [
          'manga_id',
          'comic_id',
          'manga_type',
          'manga_info',
          'comic_info',
          'is_manga',
          'is_comic',
        ]) ||
        _truthyAny(bd, [
          'manga_id',
          'comic_id',
          'manga_info',
          'comic_info',
          'is_manga',
          'is_comic',
        ]) ||
        _mangaRe.hasMatch(text);
  }

  static bool _isAudioItem(Map<String, dynamic> item, Map<String, dynamic> bd) {
    final text = _textBlob([
      item['category'],
      item['type'],
      item['book_type_name'],
      item['cell_alias'],
      item['card_tips'],
      bd['category'],
      bd['type'],
      bd['book_type_name'],
    ]);
    // Actual audio-book search cards can have only book_id and genre=4;
    // their title and category need not mention audio or listening.
    return _matchesGenre(item, 4) ||
        _matchesGenre(bd, 4) ||
        _truthyAny(item, [
          'album_id',
          'audio_book_id',
          'audio_id',
          'listen_book_id',
          'audio_info',
          'tone_id',
          'is_audio',
          'is_listen',
        ]) ||
        _truthyAny(bd, [
          'album_id',
          'audio_book_id',
          'audio_id',
          'audio_info',
          'tone_id',
          'is_audio',
          'is_listen',
        ]) ||
        _audioRe.hasMatch(text);
  }

  static bool _matchesGenre(
    Map<String, dynamic> item,
    int genre, [
    int? genreType,
  ]) {
    bool matches(dynamic value, int expected) =>
        value == expected ||
        (value is String && value.trim() == expected.toString());
    return matches(item['genre'], genre) &&
        (genreType == null || matches(item['genre_type'], genreType));
  }

  static bool _truthyAny(Map<String, dynamic> map, List<String> keys) {
    return keys.any((key) => _truthy(map[key]));
  }

  static bool _truthy(dynamic value) {
    if (value == null || value == '' || value == 0 || value == false) {
      return false;
    }
    return true;
  }

  static Map<String, dynamic>? _mapFrom(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is List && value.isNotEmpty && value.first is Map) {
      return Map<String, dynamic>.from(value.first as Map);
    }
    return null;
  }

  static String _textBlob(Iterable<dynamic> values) {
    final out = <String>[];
    void visit(dynamic value) {
      if (value == null) return;
      if (value is Iterable) {
        for (final v in value) {
          visit(v);
        }
      } else if (value is Map) {
        for (final key in [
          'name',
          'title',
          'text',
          'category',
          'type',
          'tag_name',
          'tag_title',
        ]) {
          visit(value[key]);
        }
      } else {
        out.add(value.toString());
      }
    }

    for (final value in values) {
      visit(value);
    }
    return out.join(' ');
  }

  static String? _dig(dynamic value, List<String> keys) {
    dynamic current = value;
    for (final key in keys) {
      if (current is Map) {
        current = current[key];
      } else {
        return null;
      }
    }
    return current is String && current.isNotEmpty ? current : null;
  }

  static String? _firstString(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
      if (value is num && value != 0) return value.toString();
    }
    return null;
  }
}
