part of '../api_client.dart';

/// `data` 是数组的端点（批量详情 / 批量章节信息）统一的取行逻辑。
List<Map<String, dynamic>> _payloadRows(Map<String, dynamic> payload) {
  final data = payload['data'];
  if (data is! List) return const [];
  return [
    for (final row in data)
      if (row is Map<String, dynamic>) row,
  ];
}

extension ApiBookMedia on ApiClient {
  /// Book detail, addressed through the v1 route.
  ///
  /// Kept as a plain envelope accessor (unlike [bookDetail], which parses a
  /// model) for callers and tests that only need the raw payload.
  Future<Map<String, dynamic>> detail(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', const {}),
    );
    return _decodeAsync(r);
  }

  /// 批量书籍详情（官方 `bookapi/multi-detail`）。
  ///
  /// 书架一次能问 100 本，核心按上限自动切片并把各片的 `data` 拼成一个
  /// 数组，调用方不用关心分片。返回的是每本的扁平字段（与 `/detail` 同一
  /// 套 schema，只缺 `author_info`，由 `author` / `author_id` 兜底），直接
  /// 交给 [BookDetail.fromPayload] 解释。
  Future<List<Map<String, dynamic>>> bookDetailsBatch(
    List<String> bookIds,
  ) async {
    final ids = [
      for (final id in bookIds)
        if (id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return const [];
    final r = await _get(_url('/api/v1/books/batch', {'ids': ids.join(',')}));
    return _payloadRows(await _decodeAsync(r));
  }

  /// 批量章节元数据（官方 `directory/all_infos`）。
  ///
  /// 一次最多 50 章，核心自动切片。每行是目录同款字段（`item_id`、
  /// `title`、`volume_name`、`version`、`chapter_word_number`），可以直接用
  /// [Chapter.fromRaw] 还原。
  Future<List<Map<String, dynamic>>> chapterInfosBatch(
    List<String> itemIds,
  ) async {
    final ids = [
      for (final id in itemIds)
        if (id.isNotEmpty) id,
    ];
    if (ids.isEmpty) return const [];
    final r = await _get(
      _url('/api/v1/chapters/infos', {'ids': ids.join(',')}),
    );
    return _payloadRows(await _decodeAsync(r));
  }

  /// Book directory — returns data.data.chapterListWithVolume.
  Future<Map<String, dynamic>> directory(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(_directoryUrl(bookId, tab));
    return _decodeAsync(r);
  }

  /// Directory variant that performs decode + chapter normalization in the
  /// same background isolate.
  Future<List<List<Chapter>>> directoryChapters(
    String bookId, {
    String tab = '小说',
  }) async {
    final r = await _get(_directoryUrl(bookId, tab));
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(
      bodyBytes.length,
      () => parseDirectory(_decodeEnvelope(statusCode, bodyBytes)),
    );
  }

  String _contentUrl(String itemId, {String? toneId}) => _url(
    '/api/v1/chapters/${Uri.encodeComponent(itemId)}',
    {'tone_id': ?toneId},
  );

  Future<Map<String, dynamic>> content(String itemId, {String? toneId}) async {
    final r = await _get(_contentUrl(itemId, toneId: toneId));
    return _decodeAsync(r);
  }

  /// Resolve the playable audio model for [itemId].
  ///
  /// A book ID is required: the `/api/content` speech bridge returns subtitles
  /// only (`speech_text`) and can never yield a playable URL (see
  /// docs/validation/native-media-api-validation-20260908.md), so silently
  /// querying it would fail with a misleading error.
  Future<AudioSource> audioSource(
    String itemId, {
    String? toneId,
    String? bookId,
  }) async {
    final trimmedBookId = bookId?.trim() ?? '';
    if (trimmedBookId.isEmpty) {
      throw ArgumentError.value(
        bookId,
        'bookId',
        'audioSource requires a book ID; the speech-text bridge does not '
            'return a playable audio URL',
      );
    }
    final selectedTone = toneId == null || toneId.trim().isEmpty
        ? '0'
        : toneId.trim();
    // The official single-chapter playback endpoint honours the requested
    // tone_id — the legacy video_model/mget bridge ignores it, which made
    // switching 智能朗读 a no-op. A pure-TTS book answers NO_THIS_TONE for
    // tone 0, so the caller falls back to the first selectable voice.
    final response = await _get(
      _url(
        '/api/v1/audio/books/${Uri.encodeComponent(trimmedBookId)}'
        '/chapters/${Uri.encodeComponent(itemId)}',
        {'tone_id': selectedTone},
      ),
    );
    final statusCode = response.statusCode;
    final bodyBytes = response.bodyBytes;
    final baseUrl = _resourceBase;
    return decodeResponseBody(bodyBytes.length, () {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      try {
        return parsePlayinfoSource(
          payload,
          itemId: itemId,
          toneId: selectedTone,
          baseUrl: baseUrl,
        );
      } on FormatException catch (error) {
        // An upstream business error is final — do not fall through to the
        // legacy mget shape, which can never answer a playinfo payload.
        if (!error.message.contains('未获取到音频地址')) {
          throw ApiException(error.message);
        }
        return parseAudioSource(
          payload,
          itemId: itemId,
          toneId: selectedTone,
          baseUrl: baseUrl,
        );
      }
    });
  }

  /// Voice IDs come from ordinary book detail, as in the existing web player.
  /// Optional metadata failures must not prevent playing the default voice.
  Future<List<AudioVoice>> audioVoices(String bookId) async {
    try {
      final payload = await detail(bookId, tab: '小说');
      return parseAudioVoices(payload);
    } on Exception {
      return defaultAudioVoices;
    }
  }

  // --- Rich detail metadata -------------------------------------------------
  // The endpoints below feed the redesigned detail and listening pages. All of
  // them are optional decoration: a failure must degrade to a hidden section
  // rather than an error page, so each loader is wrapped by its caller.

  /// Rich book metadata (category, word count, rating, tags, author level…).
  /// Returns an empty model when the backend has no detail record.
  Future<BookDetail> bookDetail(String bookId) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => BookDetail.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Book reviews plus the counters shown above them.
  Future<BookCommentPage> bookComments(
    String bookId, {
    int count = 10,
    int offset = 0,
  }) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/comments', {
        'count': '$count',
        'offset': '$offset',
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => BookCommentPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Companion works: the original novel.
  Future<List<RelatedWork>> relatedWorks(String bookId) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/related', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => RelatedWork.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// 智能朗读 / 真人讲书 voices with their display names.
  Future<AudioToneSet> bookTones(String bookId) async {
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/tones', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    final tones = await decodeResponseBody(
      bytes.length,
      () => AudioToneSet.fromPayload(_decodeEnvelope(status, bytes)),
    );
    unawaited(AudioToneCatalog.instance.recordTones(tones.ttsTones));
    return tones;
  }

  /// 边听边读 subtitles for one chapter.
  ///
  /// `genre` and `tone_id` are mandatory for a usable answer: the backend
  /// defaults (`genre=4`, `tone_id=99`) always return `1301008 no available
  /// speech text`, while a real tone id with `genre=1` returns the track. A
  /// book without generated speech text yields [SubtitleTrack.empty]. Transport
  /// and decode failures propagate so the caller can retry and distinguish
  /// temporary unavailability from a complete answer.
  Future<SubtitleTrack> chapterTimeline(
    String itemId, {
    String toneId = '1',
    int genre = 1,
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final request = BackendRequest();
    if (cancel != null) {
      unawaited(cancel.then((_) => request.cancel()));
    }
    try {
      return await withCancellation(request, () async {
        final response = await _get(
          _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/timeline', {
            'genre': '$genre',
            'tone_id': toneId,
          }),
          timeout: timeout,
        );
        final status = response.statusCode;
        final bytes = response.bodyBytes;
        return decodeResponseBody(bytes.length, () {
          final payload = _decodeEnvelope(status, bytes);
          // Only an explicit "no speech text" answer means the optional track
          // does not exist. Transport/decode failures stay visible to the
          // controller, which owns retrying.
          return _parseSubtitleTrackPayload(payload);
        });
      });
    } on BackendRequestAborted catch (error) {
      if (error.timedOut) throw TimeoutException(error.message);
      rethrow;
    }
  }

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。
  ///
  /// 阅读页的朗读高亮靠它：上游按音频毫秒直出「第几段第几个字符」，客户端
  /// 不需要做句子匹配。没有生成过时间轴的书返回 [AudioTimeTrack.empty]，
  /// 这是正常应答而不是失败。
  ///
  /// [reqType] 默认 3：实测只有 3 会返回可用的偏移。1 对无 TTS 的书回
  /// `101049`，2 回 `101002`，4 虽然 `code:0` 但偏移全为 0。
  ///
  /// 真人讲书用 2 取音频时间轴；这一版上游对部分书直接拒绝（`101002
  /// NOVEL_DATA_GET_ERROR`）、给空轨，或只有音频坐标而没有原著章节映射。
  /// 这些章节随即改用 3 再取一次，并
  /// 记住回落结果：同一章之后直接取 3，不反复试错。超时、HTTP 失败或解码
  /// 错误不属于“2 不支持”，会原样抛给调用方且不污染回落缓存。
  Future<AudioTimeTrack> chapterTimePoints(
    String bookId,
    String itemId, {
    String toneId = '0',
    int reqType = 3,
    Future<void>? cancel,
    Duration? timeout,
  }) async {
    final request = BackendRequest();
    if (cancel != null) {
      unawaited(cancel.then((_) => request.cancel()));
    }
    try {
      return await withCancellation(
        request,
        () => _chapterTimePoints(bookId, itemId, toneId, reqType, timeout),
      );
    } on BackendRequestAborted catch (error) {
      if (error.timedOut) throw TimeoutException(error.message);
      rethrow;
    }
  }

  Future<AudioTimeTrack> _chapterTimePoints(
    String bookId,
    String itemId,
    String toneId,
    int reqType,
    Duration? timeout,
  ) async {
    final response = await _get(
      _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/timepoints', {
        'book_id': bookId,
        'tone_id': toneId,
        'req_type': '$reqType',
      }),
      timeout: timeout,
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(bytes.length, () {
      final payload = _decodeEnvelope(status, bytes);
      return _parseAudioTimeTrackPayload(payload, audioItemId: itemId);
    });
  }

  /// Chapter ideas (段评 / 章评): per-paragraph counts and comment ids.
  /// These come from the item-ideas service, not the book review list — the
  /// latter rejects the item and paragraph comment types outright. The payload
  /// carries counts and comment ids only; comment bodies need a second call
  /// through [bookReviews] with the paragraph recipe.
  Future<ChapterIdeas> chapterIdeas(
    String itemId, {
    String? itemVersion,
    int commentSource = 3,
  }) async {
    try {
      final response = await _get(
        _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/reviews', {
          'comment_source': '$commentSource',
          if (itemVersion != null && itemVersion.isNotEmpty)
            'item_version': itemVersion,
        }),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(bytes.length, () {
        final payload = _decodeEnvelope(status, bytes);
        if (isUnavailableIdeaCode(payload['code'])) return ChapterIdeas.empty;
        return ChapterIdeas.fromPayload(payload);
      });
    } on Exception {
      // Ideas are decoration; a failure must not break chapter loading.
      return ChapterIdeas.empty;
    }
  }

  /// Comment bodies for one paragraph.
  ///
  /// Note: `server_channel` must be **38**, not the 43 the official presenter
  /// assigns — see
  /// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
  ///
  /// This is the official client's paragraph-comment recipe, with one field
  /// corrected against live data. 43 (the decompiled presenter's value) is
  /// accepted (`code=0`) but always answers `total=0`. Channel 39 was the first
  /// fix — it matched the idea count on the two books verified then — but on
  /// other books (e.g. 7276384138653862966, 我不是戏神) it returns `total=0`
  /// while the idea list reports 77519. Channel **38** matches the idea count
  /// on every book tested, including those two, so it is the real paragraph
  /// channel and 39 was a partial mirror.
  ///
  /// The container is the **chapter item id** while `business_param.book_id`
  /// stays the real book id. All three of `book_id`, [itemVersion] and
  /// [paraIndex] are required: the upstream rejects the request with
  /// `103001 book_id, item_version, or para_index invalid` unless each is usable.
  Future<BookCommentPage> paragraphComments(
    String bookId,
    String itemId, {
    required String itemVersion,
    required int paraIndex,
    int count = 20,
    String? cursor,
  }) async {
    // Old saved catalogues have no version. Refresh it on demand instead of
    // turning a paragraph with a nonzero bubble count into an empty page.
    var version = itemVersion.trim();
    if (version.isEmpty) {
      final volumes = await directoryChapters(bookId);
      for (final chapter in volumes.expand((volume) => volume)) {
        if (chapter.itemId == itemId) {
          version = chapter.version.trim();
          break;
        }
      }
      if (version.isEmpty) {
        throw const ApiException('章节信息暂时无法加载');
      }
    }
    final response = await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/reviews', {
        'book_id': bookId,
        'group_id': itemId,
        'group_type': '15',
        'comment_source': '2',
        'comment_type': '1',
        // 38 is the paragraph-comment channel that matches the idea count on
        // every book tested. 43 (the official presenter's value) is accepted
        // but always yields an empty list; 39 matched only some books.
        'server_channel': '38',
        'para_index': '$paraIndex',
        'item_version': version,
        'count': '$count',
        // Pagination token: the numeric `common_list_info.cursor` of the
        // previous page. Omitted on the first request so it stays byte for
        // byte identical with the verified recipe.
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    final payload = _decodeEnvelope(status, bytes);
    // [_decodeEnvelope] exempts "unavailable" codes because chapter ideas treat
    // them as decoration. For a paragraph's comment list a business error is
    // not "no comments": surfacing it lets the sheet show the real reason and
    // retry, instead of an empty state pretending the paragraph has none.
    final code = _envelopeCode(payload);
    if (isUnavailableIdeaCode(code) || isUnavailableCode(code)) {
      throw ApiException(
        _envelopeMessage(payload),
        upstreamCode: code is int ? code : int.tryParse('$code'),
      );
    }
    return decodeResponseBody(
      bytes.length,
      () => parseParagraphComments(payload),
    );
  }

  // --- Discovery: suggestions, hot search, authors, ranks ------------------
}
