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
import '../models/comment_user_config.dart';
import '../models/media_item.dart';
import '../models/media_id.dart';
import '../models/rank.dart';
import '../models/reader_strategy.dart';
import '../models/reading_recommendation.dart';
import '../models/category_front.dart';
import '../models/search_discovery.dart';
import '../models/ugc_story.dart';
import 'app_log.dart';
import 'api_response_decoder.dart';
import 'audio_tone_catalog.dart';
import 'backend_service.dart';
import 'backend_transport.dart';
import 'chapter_text_formatter.dart';
import 'request_gate.dart';
import 'rust_reader_bridge.dart';

export '../models/homepage_page.dart';

part 'api/api_fanqie.dart';
part 'api/api_reader_misc.dart';
part 'api/api_search.dart';
part 'api/api_book_media.dart';
part 'api/api_discovery.dart';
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

  /// Overall timeout budget applied to each backend request.
  Duration get requestTimeout => _timeout;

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

  /// Reader strategy for [bookId] (`GET /reading/reader/strategy/v`).
  ///
  /// Tolerant by design: 书末推荐是装饰能力，请求失败或字段缺失都退化为
  /// [ReaderStrategy.empty]，不能影响正常的最后一章提示。
  Future<ReaderStrategy> readerStrategy(String bookId) async {
    try {
      final r = await _get(
        _url('/api/v1/books/${Uri.encodeComponent(bookId)}/strategy', const {}),
      );
      return ReaderStrategy.fromPayload(await _decodeAsync(r));
    } on Exception {
      return ReaderStrategy.empty;
    }
  }

  /// One launch recommendation (`read_progress/recommend`).
  ///
  /// Returns null when the upstream has nothing to recommend or the call
  /// fails; callers already own a「已是最后一章」fallback.
  Future<ReadingRecommendation?> readProgressRecommendation({
    int landingTabType = 16,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/recommend/read-progress', {
          'landing_tab_type': '$landingTabType',
        }),
      );
      return ReadingRecommendation.fromPayload(await _decodeAsync(r));
    } on Exception {
      return null;
    }
  }

  /// Per-book comment switches (`comment/user_config/get`).
  ///
  /// Missing payloads fall back to [CommentUserConfig.visible]: a config
  /// request must never be the reason the reader loses its 段评 entry.
  Future<CommentUserConfig> commentUserConfig(
    String bookId, {
    int commentSource = 1501,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/comments/config', {
          'book_id': bookId,
          'comment_source': '$commentSource',
        }),
      );
      return CommentUserConfig.fromPayload(await _decodeAsync(r));
    } on Exception {
      return CommentUserConfig.visible;
    }
  }

  /// Writes the per-channel comment switches (`comment/user_config/set`).
  ///
  /// The core reads `config` as a JSON object from the query, so the map keeps
  /// its channel-id keys as strings (`{"1":1,"4":1}`).
  Future<void> setCommentUserConfig(Map<int, int> config) async {
    final r = await _get(
      _url('/api/v1/comments/config/set', {
        'config': jsonEncode(
          config.map((key, value) => MapEntry('$key', value)),
        ),
      }),
      method: 'POST',
    );
    await _decodeAsync(r);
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
  final code = _envelopeCode(payload);
  if (code != null &&
      code != 200 &&
      code != 0 &&
      !isUnavailableCode(code) &&
      !isUnavailableIdeaCode(code)) {
    throw ApiException(
      _envelopeMessage(payload),
      upstreamCode: code is int ? code : int.tryParse('$code'),
    );
  }
  if (payload['success'] == false) {
    throw ApiException('${payload['error'] ?? payload['message'] ?? '请求失败'}');
  }
  return payload;
}

dynamic _envelopeCode(Map<String, dynamic> payload) {
  if (payload['code'] != null) return payload['code'];
  if (payload['Code'] != null) return payload['Code'];
  final baseResp = payload['BaseResp'] ?? payload['base_resp'];
  if (baseResp is Map) {
    return baseResp['StatusCode'] ?? baseResp['status_code'];
  }
  return null;
}

String _envelopeMessage(Map<String, dynamic> payload) {
  for (final key in const ['message', 'Message', 'msg']) {
    final value = payload[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
  }
  final baseResp = payload['BaseResp'] ?? payload['base_resp'];
  if (baseResp is Map) {
    for (final key in const ['StatusMessage', 'status_message']) {
      final value = baseResp[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
  }
  return '请求失败';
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
