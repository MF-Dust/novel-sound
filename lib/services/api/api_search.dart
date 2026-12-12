part of '../api_client.dart';

extension ApiSearch on ApiClient {
  /// Search across content types (raw envelope).
  Future<Map<String, dynamic>> search(String query, {int page = 1}) async {
    final offset = (page > 1 ? page - 1 : 0) * 10;
    final r = await _get(
      _url('/api/v1/search', {
        'query': query,
        'offset': '$offset',
        'count': '10',
      }),
    );
    return _decodeAsync(r);
  }

  /// 书旗数据源：搜索。
  ///
  /// 书旗搜索是单次返回，服务端不支持分页（`page` 参数在源协议里是模块名常量，
  /// 不是页码），所以这里不接收 page。
  Future<Map<String, dynamic>> shuqiSearch(String key) async {
    final r = await _get(_url('/api/v1/shuqi/search', {'key': key}));
    return _decodeAsync(r);
  }

  /// 书旗数据源：书籍详情（含总章数）。
  Future<Map<String, dynamic>> shuqiBook(String bookId) async {
    final r = await _get(_url('/api/v1/shuqi/book', {'book_id': bookId}));
    return _decodeAsync(r);
  }

  /// 书旗数据源：目录。
  ///
  /// 主路返回真章名（`data.path == 'h5'`）；回退路径的章名是「第N章」占位，
  /// 调用方可用 `data.path` 区分。
  Future<Map<String, dynamic>> shuqiToc(String bookId) async {
    final r = await _get(_url('/api/v1/shuqi/toc', {'book_id': bookId}));
    return _decodeAsync(r);
  }

  /// 书旗数据源：正文。
  ///
  /// `data.path == 'cdn'` 是免签 CDN 直出的明文；`'chapterinfo'` 是加密口兜底
  /// 解码后的结果，两者正文都已归一（`<br>` 已转换行）。
  Future<Map<String, dynamic>> shuqiChapter(
    String bookId,
    String chapterId,
  ) async {
    final r = await _get(
      _url('/api/v1/shuqi/chapter', {
        'book_id': bookId,
        'chapter_id': chapterId,
      }),
    );
    return _decodeAsync(r);
  }

  /// Search with JSON decoding and model parsing combined into one isolate
  /// hop. This avoids decoding a large response in one isolate and then
  /// copying the resulting map into a second isolate for normalization.
  Future<List<SearchTab>> searchTabs(
    String query, {
    int page = 1,
    int? tabType,
    int? offset,
  }) async {
    final searchOffset = offset ?? (page > 1 ? page - 1 : 0) * 10;
    final url = _url('/api/v1/search', {
      'query': query,
      if (tabType != null) 'tab_type': '$tabType',
      'offset': '${searchOffset < 0 ? 0 : searchOffset}',
      'count': '10',
    });
    final r = await _get(url);
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(
      bodyBytes.length,
      () => parseSearchTabs(
        _decodeEnvelope(statusCode, bodyBytes),
        tabType: tabType,
      ),
    );
  }

  // Note: ID 识别、精确匹配与目录回退见 .agents/notes/implemented/feature/2026-09-10-id-search.md
  Future<MediaItem?> lookupMediaById(String input) async {
    final id = input.trim();
    if (!isValidMediaId(id)) {
      throw const ApiException('作品 ID 需为 1 至 20 位数字，且不能全为 0');
    }
    Exception? failure;
    StackTrace? failureStack;
    for (final endpoint in ['detail', 'directory']) {
      try {
        final response = await _get(_url('/api/v1/books/$id/$endpoint', {}));
        final status = response.statusCode;
        final bytes = response.bodyBytes;
        final item = await decodeResponseBody(
          bytes.length,
          () => parseMediaIdResult(_decodeEnvelope(status, bytes), id),
        );
        if (item != null) return item;
      } on Exception catch (error, stack) {
        if (error is ApiException) {
          // BOOK_NOT_EXIST_ERROR is a definitive lookup result. Requesting
          // a directory for it adds delay and can obscure it with a timeout.
          if (error.upstreamCode == 101104) break;
          if (error.statusCode == 404) continue;
        }
        failure = error;
        failureStack = stack;
      }
    }
    // An unavailable source is retryable; it must not become "no results".
    if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    return null;
  }
}
