part of '../api_client.dart';

extension ApiReaderMisc on ApiClient {
  /// 官方字体包列表（阅读设置里的「更多字体」）。
  ///
  /// 返回体原样透传：`data[]` 的每一项带 `readerFontId`/`fontTitle`/
  /// `fontFamily`/`fileUrl`/`fontPic`/`fontVipType`/`fileSize`。失败时返回空
  /// 列表，阅读设置继续只用内置字体。
  Future<List<Map<String, dynamic>>> readerFontTypes({
    String fontOrderKey = '',
    bool requireVariableFonts = true,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/fonts', {
          if (fontOrderKey.isNotEmpty) 'font_order_key': fontOrderKey,
          'require_variable_fonts': requireVariableFonts ? 'true' : 'false',
        }),
      );
      final payload = await _decodeAsync(r);
      final data = payload['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } on Exception {
      return const [];
    }
  }

  /// 官方按当前字号回的 `FontData`（`data.fontSize`）。
  Future<Map<String, dynamic>> readerFontData(int fontSize) async =>
      _decodeAsync(await _get(_url('/api/v1/fonts/$fontSize', const {})));

  /// 官方书单：`data.bookList[]` 每项是一个书单，`data.totalCount` 是总数。
  ///
  /// `genre` 是官方频道的枚举原值（0 表示不限）。
  Future<Map<String, dynamic>> booklists({
    int genre = 0,
    int pageIndex = 0,
    int pageCount = 20,
  }) async => _decodeAsync(
    await _get(
      _url('/api/v1/booklists', {
        'genre': '$genre',
        'page_index': '$pageIndex',
        'page_count': '$pageCount',
      }),
    ),
  );

  /// 某本书的粉丝榜／人气榜页签（`data.tabInfo[]`）。
  ///
  /// [rankType] 是上游 `FanRankType` 的枚举原值；本地不猜序数，调用方给什么就
  /// 转发什么。
  Future<Map<String, dynamic>> fanRankTabs(
    String bookId, {
    int rankType = 0,
    bool isPrevious = false,
  }) async => _decodeAsync(
    await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/fan-rank/tabs', {
        'rank_type': '$rankType',
        'is_previous': isPrevious ? 'true' : 'false',
      }),
    ),
  );

  /// 某本书的粉丝榜／人气榜列表（`data.userList[]`）。
  Future<Map<String, dynamic>> fanRankList(
    String bookId, {
    int rankType = 0,
    int offset = 0,
    int count = 20,
  }) async => _decodeAsync(
    await _get(
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/fan-rank', {
        'rank_type': '$rankType',
        'offset': '$offset',
        'count': '$count',
      }),
    ),
  );

  /// 发帖／书评用的话题标签（`data.topicTags[]`、`data.recommendTags[]`）。
  ///
  /// 书页传 [bookId]，论坛页传 [forumId]（两者至少给一个，后端会拒掉都不给的
  /// 请求）。论坛没有书 ID，所以走 query 形式的路由，不能拼出 `/books//` 这种
  /// 空段路径。
  Future<Map<String, dynamic>> topicTags({
    String bookId = '',
    String forumId = '',
    bool needRecommendTag = true,
  }) async {
    final path = bookId.isEmpty
        ? '/api/v1/topic-tags'
        : '/api/v1/books/${Uri.encodeComponent(bookId)}/topic-tags';
    return _decodeAsync(
      await _get(
        _url(path, {
          if (forumId.isNotEmpty) 'forum_id': forumId,
          'need_recommend_tag': needRecommendTag ? 'true' : 'false',
        }),
      ),
    );
  }
}
