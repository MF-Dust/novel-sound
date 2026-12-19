part of '../api_client.dart';

extension ApiDiscovery on ApiClient {
  /// Query suggestions for the text being typed. Returns an empty list on
  /// failure: the field is an aid, never a blocker to searching.
  Future<List<SearchSuggestion>> searchSuggestions(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    try {
      final response = await _get(
        _url('/api/v1/search/suggest', {'q': trimmed}),
        timeout: const Duration(seconds: 10),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(
        bytes.length,
        () => SearchSuggestion.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return const [];
    }
  }

  /// The hot search board, used to fill the empty search screen.
  Future<HotSearch> hotSearch() async {
    try {
      final response = await _get(_url('/api/v1/search/hot', {}));
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(
        bytes.length,
        () => HotSearch.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return HotSearch.empty;
    }
  }

  /// The category front page (left-rail channels + tiles).
  ///
  /// Returns [CategoryFront.empty] on failure: the category entry then shows
  /// its error state instead of blocking the home page.
  Future<CategoryFront> categoryFront({int tab = 1}) async {
    try {
      final response = await _get(
        _url('/api/v1/category', {'category_tab': '$tab'}),
        timeout: const Duration(seconds: 15),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(
        bytes.length,
        () => CategoryFront.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return CategoryFront.empty;
    }
  }

  /// Author profile plus their catalogue. Returns [AuthorProfile.empty] on
  /// failure so the page can show a retry instead of crashing.
  Future<AuthorProfile> authorProfile(String authorId) async {
    final response = await _get(
      _url('/api/v1/authors/${Uri.encodeComponent(authorId)}', {}),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => AuthorProfile.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// The rank catalogue, which the upstream ships inside the novel homepage
  /// payload rather than on an endpoint of its own.
  Future<RankCatalog> rankCatalog() async {
    try {
      final response = await _get(_homepageUrl(2, 0, null));
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(
        bytes.length,
        () => RankCatalog.fromHomepagePayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return RankCatalog.empty;
    }
  }

  /// One page of a rank. [algo] is the catalogue's `rank_algo`, [categoryId] its
  /// `info_id` (0 = 全部).
  Future<RankBoard> rankBoard({
    required String rankId,
    required int algo,
    int categoryId = 0,
    int offset = 0,
    int startAt = 1,
  }) async {
    final response = await _get(
      _url('/api/v1/rank/${Uri.encodeComponent(rankId)}', {
        'algo_type': '$algo',
        'rank_sub_info_id': '$categoryId',
        if (offset > 0) 'offset': '$offset',
      }),
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => RankCatalog.parsePage(
        _decodeEnvelope(status, bytes),
        startAt: startAt,
      ),
    );
  }

  /// Replies to one review. All three ids are required by the backend.
  ///
  /// 上游按 `(comment_source, comment_type, group_type[, server_channel])` 四元组
  /// 切分评论数据空间：书评回复 `(501, 2, 1, 7)`、段评回复 `(503, 1, 1, 38)`。
  /// 可选参数仅在非空时拼进 query，保持已有书评调用方请求不变。
  Future<CommentReplyPage> commentReplies(
    String bookId,
    String commentId, {
    required String groupId,
    int commentSource = 501,
    int count = 20,
    int? commentType,
    int? groupType,
    int? serverChannel,
    String? itemId,
    int? paraIndex,
    String? itemVersion,
    String? cursor,
    Duration? timeout,
  }) async {
    final response = await _get(
      _url('/api/v1/comments/${Uri.encodeComponent(commentId)}/replies', {
        'comment_id': commentId,
        'group_id': groupId,
        'book_id': bookId,
        'comment_source': '$commentSource',
        'count': '$count',
        if (commentType != null) 'comment_type': '$commentType',
        if (groupType != null) 'group_type': '$groupType',
        if (serverChannel != null) 'server_channel': '$serverChannel',
        if (itemId != null && itemId.isNotEmpty) 'item_id': itemId,
        if (paraIndex != null) 'para_index': '$paraIndex',
        if (itemVersion != null && itemVersion.isNotEmpty)
          'item_version': itemVersion,
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      }),
      method: 'POST',
      timeout: timeout,
    );
    final status = response.statusCode;
    final bytes = response.bodyBytes;
    return decodeResponseBody(
      bytes.length,
      () => CommentReplyPage.fromPayload(_decodeEnvelope(status, bytes)),
    );
  }

  /// Chapter previews for the given chapter item ids.
  Future<ChapterSummary> chapterSummaries(
    String bookId,
    List<String> itemIds,
  ) async {
    if (itemIds.isEmpty) return ChapterSummary.empty;
    try {
      final response = await _get(
        _url('/api/v1/books/${Uri.encodeComponent(bookId)}/chapters/summary', {
          'item_ids': itemIds.join(','),
        }),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      return await decodeResponseBody(
        bytes.length,
        () => ChapterSummary.fromPayload(_decodeEnvelope(status, bytes)),
      );
    } on Exception {
      return ChapterSummary.empty;
    }
  }

  /// Text-reader variant that combines JSON decode, nested content lookup and
  /// HTML cleanup in one background-isolate pass.
  Future<String> contentText(String itemId, {Duration? timeout}) async {
    final r = await _get(_contentUrl(itemId), timeout: timeout);
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(bodyBytes.length, () {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      return _extractChapterText(payload);
    });
  }

  // Note: 图文接口的解密标记与旧缓存升级见
  // .agents/notes/implemented/bug-fix/2026-09-10-reader-illustrations.md
  //
  // [allowPlainTextFallback] stays on for the reader: a temporarily unavailable
  // illustrated source must not make a chapter unreadable. Downloads turn it
  // off so they never silently fall back to the legacy text route, which can
  // answer HTTP 200 with an empty body; the failure then carries the real cause.
  Future<ChapterContent> chapterContent(
    String itemId, {
    bool allowPlainTextFallback = true,
  }) async {
    final transport = _transport;
    if (transport is RustBackendTransport && RustReaderBridge.isReady) {
      final request = Zone.current[ApiClient._requestZoneKey];
      final backendRequest = request is BackendRequest ? request : null;
      final watch = Stopwatch()..start();
      try {
        final parsed = await _gate.run(
          'CHAPTER_NATIVE $itemId ${_timeout.inMilliseconds}',
          request: backendRequest,
          share: true,
          timeout: _timeout,
          send: () {
            final remaining = _timeout - watch.elapsed;
            if (remaining.inMilliseconds <= 0) {
              throw BackendRequestAborted('请求超时', timedOut: true);
            }
            return transport.fetchAndParseChapter(
              itemId,
              baseUrl: _resourceBase,
              timeout: remaining,
              request: backendRequest,
            );
          },
        );
        if (parsed != null) {
          final content = RustReaderBridge.toChapterContent(parsed);
          if (content.isEmpty) throw const ApiException('正文为空');
          return content;
        }
      } on BackendRequestAborted {
        rethrow;
      } on Exception catch (error) {
        if (backendRequest?.isCancelled == true) rethrow;
        throw ApiException(error.toString());
      }
    }

    final stopwatch = Stopwatch()..start();
    try {
      final response = await _get(
        _url('/api/v1/chapters/${Uri.encodeComponent(itemId)}/novel', {}),
      );
      final status = response.statusCode;
      final bytes = response.bodyBytes;
      final baseUrl = _resourceBase;
      if (RustReaderBridge.isReady) {
        final html = await decodeResponseBody<String>(bytes.length, () {
          final payload = _decodeEnvelope(status, bytes);
          final data = payload['data'];
          // Older backends return code=0 with ciphertext still in content.
          // Only consume a chapter the backend explicitly decrypted successfully.
          if (data is! Map ||
              data['content_decrypted'] != true ||
              data['content'] is! String) {
            throw const ApiException('图文正文尚未解密');
          }
          return data['content'] as String;
        });
        final content = await RustReaderBridge.parseChapterHtml(
          html,
          baseUrl: baseUrl,
        );
        if (content != null) {
          if (content.isEmpty) throw const ApiException('正文为空');
          return content;
        }
      }
      return await decodeResponseBody(bytes.length, () {
        final payload = _decodeEnvelope(status, bytes);
        final data = payload['data'];
        // Older backends return code=0 with ciphertext still in content.
        // Only consume a chapter the backend explicitly decrypted successfully.
        if (data is! Map ||
            data['content_decrypted'] != true ||
            data['content'] is! String) {
          throw const ApiException('图文正文尚未解密');
        }
        final content = parseChapterContent(
          data['content'] as String,
          baseUrl: baseUrl,
        );
        if (content.isEmpty) throw const ApiException('正文为空');
        return content;
      });
    } on Exception {
      if (!allowPlainTextFallback) rethrow;
      // Keep text available if the illustrated source is temporarily down.
      // The cache records this as incomplete, allowing a later visit to retry.
      // A slow illustrated answer must not stack a second full timeout on top:
      // the fallback inherits the remaining budget (floored so a fast failure
      // still gets a real attempt), keeping the worst case near one timeout
      // instead of two.
      final remaining = _timeout - stopwatch.elapsed;
      final text = await contentText(
        itemId,
        timeout: remaining > const Duration(seconds: 5)
            ? remaining
            : const Duration(seconds: 5),
      );
      if (text.trim().isEmpty) throw const ApiException('正文为空');
      return ChapterContent.fromPlainText(text);
    }
  }
}
