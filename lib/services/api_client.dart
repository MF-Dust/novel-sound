import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/home_cell.dart';
import '../models/homepage_page.dart';
import '../models/author_profile.dart';
import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/chapter_ideas.dart';
import '../models/chapter_media.dart';
import '../models/chapter_summary.dart';
import '../models/comment_reply.dart';
import '../models/media_item.dart';
import '../models/media_id.dart';
import '../models/rank.dart';
import '../models/category_front.dart';
import '../models/search_discovery.dart';
import '../models/ugc_story.dart';
import 'app_log.dart';
import 'api_response_decoder.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'chapter_text_formatter.dart';
import 'request_gate.dart';
import 'rust_reader_bridge.dart';

export '../models/homepage_page.dart';
part 'ugc_story_api.dart';

/// API client talking to the local Rust core.
///
/// Uses the same `/api/*` bridge the web UI uses, so responses are already
/// normalized for the frontend (search tabs, chapterListWithVolume, etc.).
class ApiClient {
  ApiClient({
    http.Client? client,
    String? baseUrl,
    this._timeout = const Duration(seconds: 20),
  }) : _transport = client != null || baseUrl != null
           ? HttpBackendTransport(
               client: client,
               baseUrl: baseUrl ?? BackendService.instance.baseUrl,
             )
           : BackendService.instance.transport;

  static final ApiClient instance = ApiClient();

  /// Fixed read-only library resources; credentials stay in the POST body.
  Future<Map<String, dynamic>> fanqieLibraryResource({
    required String cookie,
    required String resource,
    String? deviceId,
    int offset = 0,
    int bookType = 0,
    List<String> bookIds = const [],
    String? folderId,

    /// `shelf_update` 专用：目标分组；空串表示未分类。
    String groupName = '',

    /// `shelf_update` 的修改时间（毫秒）。上游对 0 回 PARAM_INVALID。
    int modifyTime = 0,

    /// `folder_update` 的操作类型：`create` / `update` / `delete`。
    String folderOperate = '',

    /// `folder_update` 的分组名。
    String folderName = '',

    /// `folder_item_update` 的操作类型：`add` / `move` / `delete`。
    String itemOperate = '',

    /// `folder_item_update` 的源分组（`move` 时用）。
    String? originFolderId,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/library',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'resource': resource,
            'device_id': ?deviceId,
            'offset': offset,
            'book_type': bookType,
            'book_ids': bookIds,
            'folder_id': ?folderId,
            if (resource == 'shelf_update') 'group_name': groupName,
            if (modifyTime != 0) 'modify_time': modifyTime,
            if (folderOperate.isNotEmpty) 'folder_operate': folderOperate,
            if (folderName.isNotEmpty) 'folder_name': folderName,
            if (itemOperate.isNotEmpty) 'item_operate': itemOperate,
            'origin_folder_id': ?originFolderId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// Preserve the detail payload for later interpretation instead of dropping
  /// fields through the display model. This endpoint needs no account cookie.
  Future<Map<String, dynamic>> fanqieBookMetadata(String bookId) async =>
      _decodeAsync(
        await _get(
          _url('/api/v1/books/${Uri.encodeComponent(bookId)}/detail', {}),
        ),
      );

  /// Read-only upstream operation. POST keeps the temporary login cookie out
  /// of URLs; the Rust adapter only permits the fixed upstream history GET.
  Future<Map<String, dynamic>> fanqieHistoryPage({
    required String cookie,
    required int offset,
    required int lastMinReadTimestampMs,
    required bool firstLoad,
    String? deviceId,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/history',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'offset': offset,
            'last_min_read_timestamp_ms': lastMinReadTimestampMs,
            'is_first_load': firstLoad,
            'device_id': ?deviceId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// 账号资料与会员状态（`resource` 取 `info` 或 `vip`）。
  ///
  /// 和书架/历史一样走 POST：登录 cookie 只进请求体，不进 URL。返回体原样透传
  /// 上游结构 —— `info` 是 `{balance, ticket}`，`vip` 是 `{isVip, updateTime,
  /// vipPriceInfo}`，都包在 `data` 里。
  Future<Map<String, dynamic>> fanqieAccountProfile({
    required String cookie,
    required String resource,
    String? deviceId,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/profile',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'resource': resource,
            'device_id': ?deviceId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// 站内手机号登录（发码 / 验证码登录）。
  ///
  /// 和后端其它账号接口一样走 POST：手机号与验证码只进请求体，不进 URL 与
  /// 日志。返回体原样透传，`success` 与 `cookie` 由 Rust 侧判定。
  Future<Map<String, dynamic>> fanqieLogin({
    required String action,
    required String mobile,
    String code = '',
    String captcha = '',
    int? codeType,
    int? checkRegister,
    bool? register,
    String? deviceId,
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/login',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'action': action,
            'mobile': mobile,
            if (code.isNotEmpty) 'code': code,
            if (captcha.isNotEmpty) 'captcha': captcha,
            'code_type': ?codeType,
            'check_register': ?checkRegister,
            'register': ?register,
            if (deviceId != null && deviceId.isNotEmpty) 'device_id': deviceId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

  /// 登录态评论互动（点赞/发表书评段评/回复/删除）。
  ///
  /// 和书架一样走 POST：登录 cookie 只进请求体，不进 URL。返回上游原样
  /// 透传；业务拒绝（未授权等）由后端以 401/502 抛出，UI 层翻成人话提示。
  Future<Map<String, dynamic>> fanqieCommentAction({
    required String cookie,
    required String action,
    String? deviceId,
    String objectId = '',
    bool? liked,
    String groupId = '',
    int groupType = 0,
    int commentSource = 0,
    int commentType = 0,
    int score = 0,
    String text = '',
    String bookId = '',
    String itemId = '',
    String itemVersion = '',
    int? paraIndex,
    String replyToCommentId = '',
    String replyToReplyId = '',
    String parentReplyId = '',
    String replyToUserId = '',
  }) async {
    final response = await _get(
      '$_base/api/v1/account/fanqie/comment',
      method: 'POST',
      body: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'cookie': cookie,
            'action': action,
            'device_id': ?deviceId,
            if (objectId.isNotEmpty) 'object_id': objectId,
            'liked': ?liked,
            if (groupId.isNotEmpty) 'group_id': groupId,
            if (groupType != 0) 'group_type': groupType,
            if (commentSource != 0) 'comment_source': commentSource,
            if (commentType != 0) 'comment_type': commentType,
            if (score != 0) 'score': score,
            if (text.isNotEmpty) 'text': text,
            if (bookId.isNotEmpty) 'book_id': bookId,
            if (itemId.isNotEmpty) 'item_id': itemId,
            if (itemVersion.isNotEmpty) 'item_version': itemVersion,
            'para_index': ?paraIndex,
            if (replyToCommentId.isNotEmpty) 'reply_to_comment_id': replyToCommentId,
            if (replyToReplyId.isNotEmpty) 'reply_to_reply_id': replyToReplyId,
            if (parentReplyId.isNotEmpty) 'parent_reply_id': parentReplyId,
            if (replyToUserId.isNotEmpty) 'reply_to_user_id': replyToUserId,
          }),
        ),
      ),
    );
    return _decodeAsync(response);
  }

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

  /// Per-instance gate: coalescing must not reach across test instances, and
  /// a restarted backend service gets a fresh flight table.
  final RequestGate _gate = RequestGate();

  /// Zone key carrying the [BackendRequest] a call belongs to.
  static final Object _requestZoneKey = Object();

  /// Binds every backend request started inside [body] to [request].
  ///
  /// The binding travels in the current Zone, so existing call sites keep their
  /// signatures while the request owner (a page, a feed loader) still controls
  /// cancellation: cancelling [request] aborts the in-flight Rust dispatch and
  /// the awaiting upstream call. This is the same mechanism
  /// `http.runWithClient` uses for test clients.
  Future<T> withCancellation<T>(
    BackendRequest request,
    Future<T> Function() body,
  ) {
    if (request.isCancelled) {
      return Future<T>.error(BackendRequestAborted('请求已取消'));
    }
    return runZoned(body, zoneValues: {_requestZoneKey: request});
  }

  /// Business calls go through the Rust core by default. Tests and the Web
  /// build inject an [http.Client]/base URL and get the loopback HTTP adapter,
  /// which shares the same Rust dispatcher.
  final BackendTransport _transport;

  /// Timeout applied to every backend request. The backend runs locally, so a
  /// healthy call returns in well under this; a hung child process or a stuck
  /// upstream request must not leave a page spinning forever.
  final Duration _timeout;

  /// Base URL used to resolve backend-relative resources (`/src/...`). It is
  /// read from the transport so a backend restart cannot leave a stale port.
  String get _base => _transport.baseUrl;

  /// Base URL for resources an HTTP client will fetch.
  ///
  /// Unlike [_base] it carries the loopback capability in its path and ends in
  /// `/`, which is what lets `resolveBackendResource` re-anchor a root-relative
  /// `/src/...` under it. JSON API paths keep using [_base]: they travel over
  /// FFI, which never crosses the socket and so needs no capability.
  String get _resourceBase =>
      backendResourceBase(_transport.baseUrl, _transport.capability);

  /// Decodes and envelope-checks a response body.
  ///
  /// Small envelopes stay on the calling isolate — an isolate hop costs more
  /// than the decode — while large payloads move off the UI thread.
  Future<Map<String, dynamic>> _decodeAsync(http.Response r) {
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(
      bodyBytes.length,
      () => _decodeEnvelope(statusCode, bodyBytes),
    );
  }

  /// Sends a request to the local backend with a timeout.
  ///
  /// [method] exists for the few bridge endpoints that are POST-only upstream
  /// (comment replies); callers still pass their arguments as query parameters,
  /// which the backend reads from the URL either way.
  ///
  /// Every call passes through [RequestGate]: identical concurrent GETs share
  /// one upstream flight, and no more than sixteen talk to the core at once.
  Future<http.Response> _get(
    String url, {
    Duration? timeout,
    String method = 'GET',
    Uint8List? body,
  }) {
    // The transport owns the deadline: cancelling drops the in-flight Rust
    // dispatch (and therefore the upstream request, its retry backoff and any
    // pending write), so a late result can never be published.
    final request = Zone.current[_requestZoneKey];
    final effectiveTimeout = timeout ?? _timeout;
    // 日志只记方法与路由模板（数值/长十六进制段打码），不记 query、参数与请求体。
    final route = '$method ${_logRoute(url)}';
    final watch = Stopwatch()..start();
    Duration? queueTime;
    final future = _gate.run(
      '$method $url ${effectiveTimeout.inMilliseconds}',
      request: request is BackendRequest ? request : null,
      share: method == 'GET' && body == null,
      timeout: effectiveTimeout,
      send: () async {
        queueTime = watch.elapsed;
        final remaining = effectiveTimeout - watch.elapsed;
        // FRB uses integer milliseconds; zero there means no deadline.
        if (remaining.inMilliseconds <= 0) {
          throw BackendRequestAborted('请求超时', timedOut: true);
        }
        final response = await _transport.send(
          method,
          Uri.parse(url),
          body: body,
          timeout: remaining,
          request: request is BackendRequest ? request : null,
        );
        return http.Response.bytes(
          response.body,
          response.statusCode,
          headers: response.contentType.isEmpty
              ? const {}
              : {'content-type': response.contentType},
        );
      },
    );
    // 只观察，不改变返回语义：错误照常传播给调用方。
    future.then(
      (response) {
        watch.stop();
        AppLog.d(
          'api',
          '$route ${response.statusCode} ${watch.elapsedMilliseconds}ms '
              'queue=${queueTime?.inMilliseconds ?? 'shared'}',
        );
      },
      onError: (Object error) {
        watch.stop();
        // Transport exceptions often include a complete URL, including query
        // parameters. Keep the failure observable without logging that detail.
        AppLog.w(
          'api',
          '$route 失败 ${watch.elapsedMilliseconds}ms (${error.runtimeType}) '
              'queue=${queueTime?.inMilliseconds ?? 'waiting/shared'}',
        );
      },
    );
    return future;
  }

  static final RegExp _hexSegment = RegExp(r'^[0-9a-fA-F]+$');

  /// 从请求 URL 提取可安全记录的路由模板：丢弃 query/fragment，把纯数字段与
  /// 长十六进制段替换为 `{id}`，最多保留前 5 段。
  static String _logRoute(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return '(invalid-url)';
    final masked = uri.pathSegments
        .where((s) => s.isNotEmpty)
        .map((s) {
          final numeric = int.tryParse(s) != null;
          final hexish = s.length >= 8 && _hexSegment.hasMatch(s);
          return numeric || hexish ? '{id}' : s;
        })
        .take(5);
    return '/${masked.join('/')}';
  }

  String _url(String path, Map<String, String> query) =>
      Uri.parse(_base).resolve(path).replace(queryParameters: query).toString();

  /// Directory route for [bookId].
  ///
  /// The old `/api/directory` Web bridge is gone; `/api/v1/books/<id>/directory`
  /// reaches the same `directory` endpoint. It returns the upstream payload, so
  /// the chapter list arrives as `data.item_data_list` instead of the bridge's
  /// pre-flattened `data.data.chapterListWithVolume` - [parseDirectory] accepts
  /// both.
  String _directoryUrl(String bookId, String tab) =>
      _url('/api/v1/books/${Uri.encodeComponent(bookId)}/directory', const {});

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

  /// Companion works: the original novel and any short-drama adaptation.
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
    return decodeResponseBody(
      bytes.length,
      () => AudioToneSet.fromPayload(_decodeEnvelope(status, bytes)),
    );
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
    return decodeResponseBody(
      bytes.length,
      () => parseParagraphComments(_decodeEnvelope(status, bytes)),
    );
  }

  // --- Discovery: suggestions, hot search, authors, ranks ------------------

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
  Future<ChapterContent> chapterContent(String itemId) async {
    final transport = _transport;
    if (transport is RustBackendTransport && RustReaderBridge.isReady) {
      final request = Zone.current[_requestZoneKey];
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

  Future<HomepagePage> homepagePage({
    int tabType = 2,
    int offset = 0,
    String? sessionId,
    int? tabIndex,
    int? lastTabIndex,
  }) async {
    final r = await _get(
      _homepageUrl(
        tabType,
        offset,
        sessionId,
        tabIndex: tabIndex,
        lastTabIndex: lastTabIndex,
      ),
    );
    final statusCode = r.statusCode;
    final bodyBytes = r.bodyBytes;
    return decodeResponseBody(bodyBytes.length, () {
      final payload = _decodeEnvelope(statusCode, bodyBytes);
      int? nextOffset;
      String? nextSessionId;
      var selectedPayload = payload;
      final tabs = <HomeTabItem>[];
      var tabScoped = false;
      int? answeredTabType;
      final data = payload['data'];
      if (data is Map) {
        final tabItems = data['tab_item'];
        if (tabItems is List) {
          tabScoped = true;
          selectedPayload = <String, dynamic>{};
          for (final raw in tabItems) {
            if (raw is! Map) continue;
            // 顶栏分类：官方用服务端 title 当名字、tab_type 当身份，这里照抄。
            final rawType = raw['tab_type'];
            final rawTitle = raw['title'];
            if (rawType is num && rawTitle is String && rawTitle.isNotEmpty) {
              tabs.add(HomeTabItem(type: rawType.toInt(), title: rawTitle));
            }
            if (raw['tab_type']?.toString() != '$tabType') {
              continue;
            }
            selectedPayload = Map<String, dynamic>.from(raw);
            answeredTabType = rawType is num ? rawType.toInt() : tabType;
            final candidate = raw['next_offset'];
            if (candidate is num &&
                candidate.toInt() > offset &&
                (nextOffset == null || candidate.toInt() > nextOffset)) {
              nextOffset = candidate.toInt();
            }
            final candidateSession = raw['session_id'];
            if (candidateSession is String && candidateSession.isNotEmpty) {
              nextSessionId = candidateSession;
            }
          }
        }
      }
      final items = parseMediaItems(selectedPayload);
      final cells = parseHomeCells(selectedPayload);
      return HomepagePage(
        items: items,
        cells: cells,
        tabs: tabs,
        nextOffset: nextOffset,
        sessionId: nextSessionId,
        answeredTabType: answeredTabType,
        tabScoped: tabScoped,
      );
    });
  }

  String _homepageUrl(
    int tabType,
    int offset,
    String? sessionId, {
    int? tabIndex,
    int? lastTabIndex,
  }) => _url('/api/v1/recommend/homepage', {
    'tab_type': '$tabType',
    'offset': '$offset',
    // 上游按 `tab_index` 决定回哪个 tab 的 `cell_data`；只带 `tab_type` 时
    // 后端补 0，等于永远要推荐流的区块（「听书」会显示推荐榜）。官方请求
    // 模型里 `tabIndex`/`lastTabIndex` 都是正式字段
    // （J:rpc/model/BookstoreTabRequest.java:130,182）。
    if (tabIndex != null) 'tab_index': '$tabIndex',
    if (lastTabIndex != null) 'last_tab_index': '$lastTabIndex',
    if (sessionId != null && sessionId.isNotEmpty) 'session_id': sessionId,
  });

  /// Health check.
  Future<bool> health() async {
    try {
      final r = await _get(
        '$_base/health',
        timeout: const Duration(seconds: 3),
      );
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}

String? _errorMessageFromBody(List<int> bodyBytes) {
  if (bodyBytes.isEmpty) return null;
  try {
    final decoded = jsonDecode(utf8.decode(bodyBytes));
    if (decoded is Map) {
      final payload = Map<String, dynamic>.from(decoded);
      for (final key in ['error', 'message']) {
        final value = payload[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
    }
  } catch (_) {
    // Not a JSON error envelope; keep the HTTP status as the message.
  }
  return null;
}

Map<String, dynamic> _decodeEnvelope(int statusCode, List<int> bodyBytes) {
  if (statusCode != 200) {
    throw ApiException(
      _errorMessageFromBody(bodyBytes) ?? 'HTTP $statusCode',
      statusCode: statusCode,
    );
  }
  final decoded = jsonDecode(utf8.decode(bodyBytes));
  if (decoded is! Map) throw ApiException('响应格式错误');
  final payload = Map<String, dynamic>.from(decoded);
  // The web bridge uses code=200; REST upstream-compatible endpoints use
  // code=0. Both are successful envelopes.
  //
  // The "unavailable" codes are exempted rather than thrown: they mean "this
  // item has no subtitles / no paragraph comments", which the subtitle and
  // chapter-idea callers answer with an empty result. Throwing here made their
  // `isUnavailableCode`/`isUnavailableIdeaCode` guards unreachable dead code -
  // they only ever saw the exception path.
  if (payload['code'] != null &&
      payload['code'] != 200 &&
      payload['code'] != 0 &&
      !isUnavailableCode(payload['code']) &&
      !isUnavailableIdeaCode(payload['code'])) {
    final code = payload['code'];
    throw ApiException(
      '${payload['message'] ?? '请求失败'}',
      upstreamCode: code is int ? code : int.tryParse('$code'),
    );
  }
  if (payload['success'] == false) {
    throw ApiException('${payload['error'] ?? payload['message'] ?? '请求失败'}');
  }
  return payload;
}

SubtitleTrack _parseSubtitleTrackPayload(Map<String, dynamic> payload) {
  if (isUnavailableCode(payload['code'])) return SubtitleTrack.empty;

  dynamic data;
  if (payload.containsKey('data')) {
    data = payload['data'];
    if (data is Map && data['data'] is Map) data = data['data'];
  } else if (payload.containsKey('speech_text')) {
    // A few speech-text bridges return the data object without a wrapper.
    data = payload;
  } else {
    throw const FormatException('字幕轨响应缺少 data');
  }
  if (data == null) return SubtitleTrack.empty;
  if (data is! Map) throw const FormatException('字幕轨 data 类型错误');
  if (!data.containsKey('speech_text')) return SubtitleTrack.empty;

  final speechText = data['speech_text'];
  if (speechText == null) return SubtitleTrack.empty;
  if (speechText is! String) {
    throw const FormatException('字幕轨 speech_text 类型错误');
  }
  final track = SubtitleTrack.parse(speechText);
  if (speechText.trim().isNotEmpty && track.isEmpty) {
    throw const FormatException('字幕轨 speech_text 无法解析');
  }
  return track;
}

AudioTimeTrack _parseAudioTimeTrackPayload(
  Map<String, dynamic> payload, {
  required String audioItemId,
}) {
  if (isUnavailableCode(payload['code'])) return AudioTimeTrack.empty;
  if (!payload.containsKey('para_match_data') && !payload.containsKey('data')) {
    throw const FormatException('时间轴响应缺少 data');
  }
  final match = payload['para_match_data'] ?? payload['data'];
  if (match == null) return AudioTimeTrack.empty;
  if (match is! Map) throw const FormatException('时间轴 data 类型错误');

  final byAudio = match['audio_para_match_data'];
  if (byAudio != null && byAudio is! Map) {
    throw const FormatException('audio_para_match_data 类型错误');
  }

  final hasFlatPoints =
      match.containsKey('time_points') || match.containsKey('timePoints');
  final flatPoints = match['time_points'] ?? match['timePoints'];
  if (flatPoints != null && flatPoints is! List) {
    throw const FormatException('time_points 类型错误');
  }

  final track = AudioTimeTrack.fromPayload(payload, audioItemId: audioItemId);
  if (track.isNotEmpty) return track;

  if (byAudio is Map && byAudio.isNotEmpty) {
    final key = byAudio.containsKey(audioItemId)
        ? audioItemId
        : '${byAudio.keys.first}';
    final points = byAudio[key];
    if (points == null || (points is List && points.isEmpty)) {
      return AudioTimeTrack.empty;
    }
    if (points is! List) {
      throw const FormatException('audio_para_match_data 分片类型错误');
    }
    throw const FormatException('时间轴 points 无法解析');
  }

  if (hasFlatPoints) {
    if (flatPoints == null || (flatPoints is List && flatPoints.isEmpty)) {
      return AudioTimeTrack.empty;
    }
    throw const FormatException('时间轴 time_points 无法解析');
  }

  const emptyKeys = {
    'audio_para_match_data',
    'item_ids',
    'text_para_match_data',
  };
  if (match.keys.every(emptyKeys.contains)) {
    return AudioTimeTrack.empty;
  }
  throw const FormatException('时间轴响应缺少可识别字段');
}

String _extractChapterText(Map<String, dynamic> payload) {
  String visit(dynamic value, [int depth = 0]) {
    if (depth > 7 || value == null) return '';
    if (value is Map) {
      for (final key in ['content', 'text', 'article_content', 'body']) {
        final candidate = value[key];
        if (candidate is String && candidate.trim().isNotEmpty) {
          return normalizeChapterText(candidate);
        }
      }
      for (final nested in value.values) {
        final result = visit(nested, depth + 1);
        if (result.isNotEmpty) return result;
      }
    } else if (value is List) {
      for (final nested in value) {
        final result = visit(nested, depth + 1);
        if (result.isNotEmpty) return result;
      }
    }
    return '';
  }

  return visit(payload);
}

class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final int? upstreamCode;

  const ApiException(this.message, {this.statusCode, this.upstreamCode});

  @override
  String toString() => message;
}
