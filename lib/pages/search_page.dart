import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';
import '../models/media_id.dart';
import '../models/search_discovery.dart';
import '../services/api_client.dart';
import '../services/backend_transport.dart';
import '../services/desktop_platform.dart';
import '../services/search_filters.dart';
import '../services/search_history_store.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/search/search_discovery.dart';
import '../widgets/search/search_media_tile.dart';
import '../widgets/search/search_score_filter.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';

part 'search/search_page_view.dart';

/// fqapp opens search as a route rather than upstream's in-shell overlay. The
/// route keeps upstream's 420ms `ArchivePlaneTransition` (diagonal incoming
/// sheet).
class SearchRoute<T> extends PageRouteBuilder<T> {
  SearchRoute({required WidgetBuilder builder, super.settings})
    : super(
        transitionDuration: AppleBooksMotion.enter,
        reverseTransitionDuration: AppleBooksMotion.exit,
        pageBuilder: (context, _, _) => builder(context),
      );

  /// Pushes search with the archive route transition.
  static SearchRoute<T> open<T>(
    BuildContext context, {
    required WidgetBuilder builder,
    RouteSettings? settings,
  }) => SearchRoute<T>(builder: builder, settings: settings);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => MediaQuery.disableAnimationsOf(context)
      ? child
      : ArchivePlaneTransition(animation: animation, child: child);
}

class SearchPage extends StatefulWidget {
  final String? initialQuery;

  /// 分类入口带进来的分类词(如「都市」)。设置后结果按作品的分类标签过滤,
  /// 而不是把分类词当关键词只匹配书名。
  final String? initialTag;
  final Future<MediaItem?> Function(String id)? idSearchLoader;
  final Future<List<SearchTab>> Function(
    String query, {
    required int tabType,
    int offset,
  })?
  searchLoader;
  final SearchHistoryRepository? historyStore;

  /// 打开时选中的分类页签：分类页把用户所在频道带进来；缺省是「综合」。
  final SearchCategory initialCategory;

  const SearchPage({
    super.key,
    this.initialQuery,
    this.initialTag,
    this.idSearchLoader,
    this.searchLoader,
    this.historyStore,
    this.initialCategory = SearchCategory.general,
  });

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  static const _paginationThreshold = 480.0;
  static const _categories = SearchCategory.values;
  static const _listViewPreference = 'search_list_view';
  static const _minimumScorePreference = 'search_minimum_score';

  /// The thresholds the dropdown offers; storage may only hold one of these.
  static const _scoreThresholds = <double>[0, 8, 9];

  final TextEditingController _ctrl = TextEditingController();
  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );

  /// 两套搜索框共用同一个焦点节点：切主题会替换整棵展示树，但焦点、键盘
  /// 连接和 controller 里的 IME composition 不能跟着换。
  final FocusNode _searchFocus = FocusNode(debugLabel: 'search-input');

  /// 档案页头的实际渲染尺寸：切到档案时用它算出被玻璃页头遮住的高度，
  /// 内容锚点按“可见内容顶”而不是滚动视口顶对齐。
  final GlobalKey _archiveHeaderKey = GlobalKey(
    debugLabel: 'search-archive-header',
  );

  /// 每个结果条目的稳定 GlobalKey，按来源限定的 kind:id 复用。切换风格或
  /// 列表/网格时用它测量“当前可见作品 + 行内偏移”，不能只靠像素偏移。
  final Map<String, GlobalKey> _resultKeys = <String, GlobalKey>{};
  late List<_SearchFeed> _feeds = [for (final _ in _categories) _SearchFeed()];
  String _query = '';
  // Only reusable within the submitted keyword. An empty list remembers a
  // successful general lookup that had no exact matching author.
  List<MediaItem>? _exactAuthors;
  String? _idQuery;
  int _tabIndex = 0;
  int _requestGeneration = 0;
  double _minimumScore = 0;

  /// 状态 / 字数 / 分类词的二次筛选,只作用于番茄关键词结果。
  SearchFilters _filters = const SearchFilters();

  /// Upstream search results are always `NovelRow` lists; the cover grid is
  /// an opt-in that fqapp persists.
  bool _listView = true;

  bool _layoutChosen = false;

  /// 本地存档里的版式；null 表示用户从没手动选过，保持上游默认列表。
  bool? _savedLayout;
  Future<void> _layoutWrite = Future<void>.value();

  /// Guards against a late preference read overwriting a choice the user
  /// already made while the read was in flight (same contract as
  /// [_layoutChosen]).
  bool _scoreChosen = false;
  Future<void> _scoreWrite = Future<void>.value();

  // The novel page and its general author lookup can be in flight together.
  // Cancel the whole query when its generation changes, not on pagination.
  BackendRequest _activeRequest = BackendRequest();
  List<String> _history = const [];
  bool _historyLoading = true;
  int _historyGeneration = 0;

  /// Live text in the field, which differs from [_query] while it is edited.
  String _draft = '';
  HotSearch _hot = HotSearch.empty;
  List<SearchSuggestion> _suggestions = const [];
  Timer? _suggestDebounce;
  int _suggestGeneration = 0;

  _SearchResultAnchor? _pendingResultAnchor;
  int _anchorRestoreAttempts = 0;
  int _anchorRestoreGeneration = 0;

  SearchHistoryRepository get _historyStore =>
      widget.historyStore ?? SearchHistoryStore.instance;

  /// The viewer is editing the field rather than reading the executed query.
  bool get _refining => _draft.trim() != _query;

  /// Suggestions are only useful while the text differs from the executed
  /// query, i.e. the user is refining rather than reading results.
  bool get _showSuggestions => _suggestions.isNotEmpty && _refining;

  @override
  void initState() {
    super.initState();
    if (isWindowsDesktop) DesktopShellState.enterSearch();
    // 首帧就停在该页签：分区入口进来的搜索不该先闪「综合」。
    _tabIndex = _categories
        .indexOf(widget.initialCategory)
        .clamp(0, _categories.length - 1);
    _scrollController.addListener(_onScroll);
    _loadHistory();
    unawaited(_loadLayout());
    unawaited(_loadMinimumScore());
    unawaited(_loadHotSearch());
    final tag = widget.initialTag?.trim() ?? '';
    if (tag.isNotEmpty) _filters = _filters.copyWith(tag: tag);
    final query = widget.initialQuery?.trim() ?? '';
    final initial = query.isNotEmpty ? query : tag;
    if (initial.isNotEmpty) {
      _ctrl.text = initial;
      _draft = initial;
      _search(initial);
    } else {
      // 只有这次新开的搜索页是空的才自动聚焦；换主题重挂输入框时不能再
      // 无条件 autofocus，否则会把用户主动移走的焦点抢回来。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _searchFocus.hasFocus) return;
        _searchFocus.requestFocus();
      });
    }
  }

  Future<void> _loadLayout() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted) return;
      final saved = preferences.get(_listViewPreference);
      _savedLayout = saved is bool ? saved : null;
      if (_layoutChosen || _savedLayout == null) return;
      setState(() => _listView = _savedLayout!);
    } catch (_) {
      // Search remains usable if local preferences cannot be read.
    }
  }

  /// Restores the rating threshold the viewer picked last time.
  ///
  /// The dropdown used to reset to 「评分不限」 on every visit, so a viewer who
  /// only reads well-rated works had to re-pick the threshold after each
  /// search. Only the two offered thresholds are accepted; anything else in
  /// storage is treated as 「不限」 rather than filtered invisibly.
  Future<void> _loadMinimumScore() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!mounted || _scoreChosen) return;
      final saved = preferences.getDouble(_minimumScorePreference);
      if (saved == null || !_scoreThresholds.contains(saved)) return;
      setState(() => _minimumScore = saved);
    } catch (_) {
      // Search remains usable if local preferences cannot be read.
    }
  }

  void _selectMinimumScore(double value) {
    setState(() {
      _scoreChosen = true;
      _minimumScore = value;
    });
    // Serialize rapid picks so the final user choice is persisted last.
    _scoreWrite = _scoreWrite.then((_) async {
      try {
        final preferences = await SharedPreferences.getInstance();
        if (!await preferences.setDouble(_minimumScorePreference, value)) {
          throw StateError('Search rating threshold was not saved');
        }
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('评分筛选未保存，本次选择仍有效')));
      }
    });
  }

  void _toggleLayout() {
    final value = !_listView;
    // 列表/网格的行高完全不同，切之前先记下当前可见作品与行内偏移。
    final anchor = _captureResultAnchor();
    setState(() {
      _layoutChosen = true;
      _listView = value;
    });
    if (anchor != null) {
      _pendingResultAnchor = anchor;
      _anchorRestoreAttempts = 0;
      _scheduleResultAnchorRestore();
    }
    // Serialize rapid toggles so the final user choice is persisted last.
    _layoutWrite = _layoutWrite.then((_) async {
      try {
        final preferences = await SharedPreferences.getInstance();
        if (!await preferences.setBool(_listViewPreference, value)) {
          throw StateError('Search layout was not saved');
        }
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('视图设置未保存，本次选择仍有效')));
      }
    });
  }

  /// 作者卡片没有上游评分；阈值不能过滤作者结果。
  bool _matchesScore(MediaItem item) =>
      item.kind == 'author' ||
      _idQuery != null ||
      _minimumScore == 0 ||
      (item.score != null && item.score! >= _minimumScore);

  /// 状态 / 分类词二次筛选只作用于番茄作品结果；作者结果没有这些字段。
  bool get _filtersEnabled =>
      _idQuery == null && _categories[_tabIndex].kind != 'author';

  /// 当前结果视口的完整过滤：评分 + 仅作品结果适用的二次筛选。
  bool _matchesFilters(MediaItem item) =>
      _matchesScore(item) && (!_filtersEnabled || _filters.matches(item));

  // Fanqie returns author cards in 综合, but often only unrelated titles in
  // 小说. Share exact authors only; media and pagination stay in their tab.
  bool get _bookKeywordSearch =>
      _filtersEnabled &&
      _filters.tag == null &&
      _categories[_tabIndex] == SearchCategory.book;

  int get _generalIndex => _categories.indexOf(SearchCategory.general);

  bool _waitingForResults(_SearchFeed feed) {
    if (!feed.initialized) return feed.loading;
    if (!_bookKeywordSearch ||
        feed.items.isNotEmpty ||
        _resultAuthors(feed).isNotEmpty) {
      return false;
    }
    final general = _feeds[_generalIndex];
    return general.loading && !general.initialized;
  }

  List<MediaItem> _resultAuthors(_SearchFeed feed) {
    final matches = _exactAuthors;
    if (!_bookKeywordSearch || matches == null || matches.isEmpty) {
      return const [];
    }
    return [
      for (final author in matches)
        if (!feed.seen.contains('${author.kind}:${author.id}')) author,
    ];
  }

  void _lookUpBookAuthor(_SearchFeed books) {
    final general = _feeds[_generalIndex];
    if (_exactAuthors != null ||
        general.loading ||
        general.error != null ||
        books.triedAuthorLookup ||
        books.items.any((item) => item.kind == 'author')) {
      return;
    }
    final query = _query.toLowerCase();
    if (books.items.any(
      (item) =>
          normalizeSearchQuery(item.title).toLowerCase().contains(query) ||
          normalizeSearchQuery(item.author).toLowerCase() == query,
    )) {
      return;
    }
    books.triedAuthorLookup = true;
    unawaited(_loadTab(_generalIndex, forBookAuthors: true));
  }

  /// 应用一组新的二次筛选,并在需要时补一次分页检查。
  ///
  /// 筛选会缩小可见集合,视图底部可能因此出现空档;这里复用滚动分页的
  /// 判定(见 [_scheduleLoadMoreIfNeeded]),让它按既有的“新一页没有新增
  /// 可见结果就停下”的规则补页,而不会无界连发请求。
  void _setFilters(SearchFilters next) {
    if (!mounted) return;
    final clearedTag = _filters.tag != null && next.tag == null;
    setState(() => _filters = next);
    if (clearedTag && _bookKeywordSearch) {
      final books = _feeds[_tabIndex];
      if (books.initialized) _lookUpBookAuthor(books);
    }
    _scheduleLoadMoreIfNeeded(_tabIndex, _requestGeneration);
  }

  /// 空态里的“清除筛选”:一次清掉评分和二次筛选,回到纯关键词结果。
  void _clearLoadedFilters() {
    if (!mounted) return;
    if (_minimumScore > 0) _selectMinimumScore(0);
    _setFilters(const SearchFilters());
  }

  /// 结果条目的 kind:id 身份。
  String _resultIdentity(MediaItem item) => '${item.kind}:${item.id}';

  /// [KeyedSubtree] 的类型在两种主题、列表/网格之间保持一致，GlobalKey 才能
  /// 在同一帧里跟着内容移动；行/卡片自身仍保留原来的 ValueKey。
  GlobalKey _resultKey(MediaItem item) => _resultKeys.putIfAbsent(
    _resultIdentity(item),
    () => GlobalKey(debugLabel: 'search-result-${item.kind}-${item.id}'),
  );

  /// 搜索结果视口里真正显示的条目（已排除评分过滤和发现/联想态）。
  List<MediaItem> _visibleResultItems() {
    if (_query.isEmpty || _refining || _showSuggestions) return const [];
    final feed = _feeds[_tabIndex];
    if (!feed.initialized) return const [];
    final authors = _resultAuthors(feed);
    final items = feed.items.where(_matchesFilters).toList(growable: false);
    if (authors.isEmpty) return items;
    return [...authors, ...items];
  }

  RenderBox? _resultBox(MediaItem item) {
    final object = _resultKeys[_resultIdentity(item)]?.currentContext
        ?.findRenderObject();
    return object is RenderBox && object.hasSize ? object : null;
  }

  RenderBox? _viewportOf(RenderBox box) {
    final viewport = RenderAbstractViewport.of(box);
    return viewport is RenderBox ? viewport as RenderBox : null;
  }

  /// 新布局里“真正可见的内容顶”：玻璃页头盖在滚动视口上，要排除它的实际高度，
  /// 否则锚点会被藏在搜索框下面。
  double _visibleResultTop(RenderBox viewport) {
    final header = _archiveHeaderKey.currentContext?.findRenderObject();
    if (header is RenderBox && header.hasSize) {
      return header.localToGlobal(Offset.zero, ancestor: viewport).dy +
          header.size.height;
    }
    return 0;
  }

  /// 记录结果区顶部第一条可见作品及其行内偏移。
  ///
  /// 只用像素不够：列表/网格的行高完全不同。这里存内容身份（来源限定
  /// kind:id）和“作品顶部相对可见内容顶的位置”，恢复时按新布局重新测量。
  _SearchResultAnchor? _captureResultAnchor() {
    if (!_scrollController.hasClients) return null;
    final items = _visibleResultItems();
    if (items.isEmpty) return null;
    final viewportHeight = _scrollController.position.viewportDimension;
    for (var index = 0; index < items.length; index++) {
      final box = _resultBox(items[index]);
      if (box == null) continue;
      final viewport = _viewportOf(box);
      if (viewport == null) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      // 玻璃页头盖在视口上：只与视口相交、但完全落在页头下面的上一行不算
      // “可见”，否则恢复后会跳过真正露出的那条作品。
      final visibleTop = _visibleResultTop(viewport);
      if (top + box.size.height <= visibleTop || top >= viewportHeight) {
        continue;
      }
      return _SearchResultAnchor(
        identity: _resultIdentity(items[index]),
        distanceAboveVisibleTop: visibleTop - top,
      );
    }
    return null;
  }

  void _scheduleResultAnchorRestore() {
    if (_pendingResultAnchor == null) return;
    final generation = ++_anchorRestoreGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreResultAnchor(generation);
    });
  }

  RenderBox? _resultViewport(List<MediaItem> items) {
    for (final item in items) {
      final box = _resultBox(item);
      if (box == null) continue;
      final viewport = _viewportOf(box);
      if (viewport != null) return viewport;
    }
    return null;
  }

  double _clampScrollOffset(double value) {
    final position = _scrollController.position;
    return value.clamp(position.minScrollExtent, position.maxScrollExtent);
  }

  /// 新布局里锚点条目可能还没被懒构建：先用已构建条目的平均每条高度估算
  /// 目标偏移，跳过去后再逐帧精确测量。估算只用当前布局自己的几何，不会
  /// 把两种主题/列表网格的像素直接画等号。
  void _restoreResultAnchor(int generation) {
    if (!mounted || generation != _anchorRestoreGeneration) return;
    final anchor = _pendingResultAnchor;
    if (anchor == null || !_scrollController.hasClients) return;
    final items = _visibleResultItems();
    final index = items.indexWhere(
      (item) => _resultIdentity(item) == anchor.identity,
    );
    if (index < 0) {
      _pendingResultAnchor = null;
      return;
    }
    final viewport = _resultViewport(items);
    if (viewport == null) return;
    final desiredTop =
        _visibleResultTop(viewport) - anchor.distanceAboveVisibleTop;
    final box = _resultBox(items[index]);
    if (box != null) {
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final target = _clampScrollOffset(
        _scrollController.offset + top - desiredTop,
      );
      if ((target - _scrollController.offset).abs() > .5) {
        _scrollController.jumpTo(target);
      }
      _pendingResultAnchor = null;
      return;
    }
    final estimate = _estimateScrollOffsetForIndex(
      items,
      index,
      desiredTop,
      viewport,
    );
    if (estimate != null) {
      final target = _clampScrollOffset(estimate);
      if ((target - _scrollController.offset).abs() > .5) {
        _scrollController.jumpTo(target);
      }
    }
    if (++_anchorRestoreAttempts >= 8) {
      _pendingResultAnchor = null;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreResultAnchor(generation);
    });
  }

  double? _estimateScrollOffsetForIndex(
    List<MediaItem> items,
    int targetIndex,
    double desiredTop,
    RenderBox viewport,
  ) {
    int? firstIndex;
    int? lastIndex;
    double? firstTop;
    double? lastTop;
    for (var index = 0; index < items.length; index++) {
      final box = _resultBox(items[index]);
      if (box == null) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      firstIndex ??= index;
      lastIndex = index;
      firstTop ??= top;
      lastTop = top;
    }
    if (firstIndex == null ||
        lastIndex == null ||
        firstTop == null ||
        lastTop == null) {
      return null;
    }
    final offset = _scrollController.offset;
    final firstContentTop = offset + firstTop;
    var perIndex = lastIndex == firstIndex
        ? 0.0
        : ((offset + lastTop) - firstContentTop) / (lastIndex - firstIndex);
    if (!(perIndex > 0)) {
      final box = _resultBox(items[firstIndex]);
      perIndex = math.max(1, (box?.size.height ?? 1) / 2);
    }
    return firstContentTop + (targetIndex - firstIndex) * perIndex - desiredTop;
  }

  Future<void> _loadHotSearch() async {
    final hot = await ApiClient.instance.hotSearch();
    if (!mounted || hot.isEmpty) return;
    setState(() => _hot = hot);
  }

  /// Debounced so a fast typist does not issue a request per keystroke.
  void _onQueryChanged(String value) {
    _suggestDebounce?.cancel();
    // Invalidate at the edit, before the debounce window. A response for the
    // previous draft must not become selectable under the new text.
    final generation = ++_suggestGeneration;
    setState(() {
      _draft = value;
      _suggestions = const [];
    });
    final query = value.trim();
    if (query.isEmpty) {
      _showHistory();
      return;
    }
    _suggestDebounce = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_fetchSuggestions(query, generation)),
    );
  }

  Future<void> _fetchSuggestions(String query, int generation) async {
    final suggestions = await ApiClient.instance.searchSuggestions(query);
    // A late response must not overwrite a newer query's suggestions.
    if (!mounted ||
        generation != _suggestGeneration ||
        query != _draft.trim()) {
      return;
    }
    setState(() => _suggestions = suggestions);
  }

  Future<void> _loadHistory() async {
    final generation = _historyGeneration;
    try {
      final history = await _historyStore.load();
      if (!mounted || generation != _historyGeneration) return;
      setState(() {
        _history = history;
        _historyLoading = false;
      });
    } catch (_) {
      if (mounted && generation == _historyGeneration) {
        setState(() => _historyLoading = false);
      }
    }
  }

  void _resetRequests() {
    ++_requestGeneration;
    _activeRequest.cancel();
    _activeRequest = BackendRequest();
  }

  Future<void> _search(String q, {bool asKeyword = false}) async {
    final query = normalizeSearchQuery(q);
    if (query.isEmpty) return;
    _suggestDebounce?.cancel();
    if (_ctrl.text != query) {
      _ctrl.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _rememberQuery(query);
    _resetRequests();
    // Picking a suggestion runs a different query than the text typed so far, so
    // the draft follows the executed query; otherwise the suggestion panel would
    // linger over the results it just produced.
    ++_suggestGeneration;
    setState(() {
      _query = query;
      _exactAuthors = null;
      _draft = query;
      _suggestions = const [];
      _idQuery = asKeyword ? null : mediaIdFromSearch(query);
      _feeds = [for (final _ in _categories) _SearchFeed()];
      _resultKeys.clear();
    });
    await _loadTab(_tabIndex);
  }

  void _rememberQuery(String query) {
    final generation = ++_historyGeneration;
    setState(() {
      _history = mergeSearchHistory(_history, query);
      _historyLoading = false;
    });
    unawaited(_persistQuery(query, generation));
  }

  Future<void> _persistQuery(String query, int generation) async {
    try {
      final history = await _historyStore.add(query);
      if (mounted && generation == _historyGeneration) {
        setState(() => _history = history);
      }
    } catch (_) {
      // Search remains available even if local history persistence fails.
    }
  }

  Future<void> _removeHistory(String query) async {
    final generation = ++_historyGeneration;
    setState(() {
      final normalized = normalizeSearchQuery(query).toLowerCase();
      _history = _history
          .where((item) => item.toLowerCase() != normalized)
          .toList(growable: false);
    });
    try {
      final history = await _historyStore.remove(query);
      if (mounted && generation == _historyGeneration) {
        setState(() => _history = history);
      }
    } catch (_) {}
  }

  Future<void> _confirmClearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空搜索历史'),
        content: const Text('确定清空全部搜索记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    ++_historyGeneration;
    setState(() => _history = const []);
    try {
      await _historyStore.clear();
    } catch (_) {}
  }

  void _showHistory() {
    _suggestDebounce?.cancel();
    _resetRequests();
    ++_suggestGeneration;
    setState(() {
      _query = '';
      _exactAuthors = null;
      _idQuery = null;
      _draft = '';
      _suggestions = const [];
      _feeds = [for (final _ in _categories) _SearchFeed()];
      _resultKeys.clear();
    });
  }

  Future<void> _loadMore() => _loadTab(_tabIndex);

  Future<void> _loadId(String id) async {
    if (_feeds.first.loading || _feeds.first.initialized) return;
    final generation = _requestGeneration;
    setState(() {
      for (final feed in _feeds) {
        feed.loading = true;
        feed.error = null;
      }
    });
    try {
      final item = await ApiClient.instance.withCancellation(
        _activeRequest,
        () => (widget.idSearchLoader ?? ApiClient.instance.lookupMediaById)(id),
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        for (var index = 0; index < _categories.length; index++) {
          final feed = _feeds[index];
          final kind = _categories[index].kind;
          if (item != null &&
              item.kind != 'manga' &&
              !isVideoKind(item.kind) &&
              (kind == null || kind == item.kind)) {
            feed.items.add(item);
          }
          feed.initialized = true;
          feed.loading = false;
          feed.hasMore = false;
        }
      });
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        for (final feed in _feeds) {
          feed.loading = false;
          feed.error = userFacingError(error);
        }
      });
    }
  }

  // Note: 分类来源、游标与请求隔离见 .agents/notes/implemented/bug-fix/2026-09-10-search-categories.md
  Future<void> _loadTab(int index, {bool forBookAuthors = false}) async {
    if (_idQuery != null) return _loadId(_idQuery!);
    final feed = _feeds[index];
    if (_query.isEmpty || feed.loading || (feed.initialized && !feed.hasMore)) {
      return;
    }

    final generation = _requestGeneration;
    final category = _categories[index];
    final offset = feed.nextOffset;
    setState(() {
      feed.loading = true;
      feed.error = null;
    });

    try {
      final loader = widget.searchLoader ?? ApiClient.instance.searchTabs;
      final tabs = await ApiClient.instance.withCancellation(
        _activeRequest,
        () => loader(_query, tabType: category.tabType, offset: offset),
      );
      if (!mounted || generation != _requestGeneration) return;

      final sources = tabs
          .where(
            (tab) =>
                tab.title == category.sourceTitle ||
                tab.title == category.title,
          )
          .toList();
      final page = sources.firstWhere(
        (tab) =>
            tab.title == category.title ||
            (category == SearchCategory.book &&
                tab.title == category.sourceTitle),
        orElse: () => SearchTab(title: category.title, items: []),
      );
      final before = feed.items.where(_matchesFilters).length;
      setState(() {
        for (final item in page.items) {
          if (item.id.isEmpty ||
              item.kind == 'manga' ||
              isVideoKind(item.kind) ||
              (category.kind != null && item.kind != category.kind)) {
            continue;
          }
          if (feed.seen.add('${item.kind}:${item.id}')) feed.items.add(item);
        }
        if (category == SearchCategory.general && offset == 0) {
          final query = _query.toLowerCase();
          _exactAuthors = [
            for (final item in feed.items)
              if (item.kind == 'author' &&
                  normalizeSearchQuery(item.title).toLowerCase() == query)
                item,
          ];
        }
        final next = page.nextOffset;
        feed.hasMore = page.hasMore != false && next != null && next > offset;
        if (feed.hasMore) feed.nextOffset = next!;
        feed.initialized = true;
        feed.loading = false;
      });
      // A filtered-empty or duplicate page can still advance. Leave a manual
      // continuation instead of chaining requests without new visible results.
      if (feed.items.where(_matchesFilters).length > before) {
        _scheduleLoadMoreIfNeeded(index, generation);
      }
      if (offset == 0 && index == _tabIndex && _bookKeywordSearch) {
        _lookUpBookAuthor(feed);
      }
    } catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        feed.loading = false;
        // A failed background lookup must not poison a later visit to 综合.
        if (!forBookAuthors || index == _tabIndex) {
          feed.error = userFacingError(e);
        }
      });
    }
  }

  void _onScroll() {
    if (_idQuery != null) return;
    final feed = _feeds[_tabIndex];
    if (!_scrollController.hasClients ||
        !feed.initialized ||
        feed.error != null) {
      return;
    }
    if (_scrollController.position.extentAfter < _paginationThreshold) {
      _loadMore();
    }
  }

  void _scheduleLoadMoreIfNeeded(int index, int generation) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && index == _tabIndex && generation == _requestGeneration) {
        _onScroll();
      }
    });
  }

  @override
  void dispose() {
    if (isWindowsDesktop) DesktopShellState.exitSearch();
    ++_requestGeneration;
    ++_suggestGeneration;
    _activeRequest.cancel();
    _suggestDebounce?.cancel();
    _resultKeys.clear();
    _scrollController.dispose();
    _searchFocus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feeds[_tabIndex];
    return Builder(
      builder: (context) => WenkuPage(
        extraHeight: _tabsHeight(context),
        header: KeyedSubtree(
          key: _archiveHeaderKey,
          child: Builder(builder: (context) => _header(context)),
        ),
        child: Builder(
          builder: (context) => Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: AppleBooksLayout.isMacOS(context) ? 1180 : 840,
              ),
              // Upstream pads the whole search plane by the tab height, so
              // the scroll viewport starts below the search capsule and rows
              // only pass under the segmented tabs.
              child: Padding(
                padding: EdgeInsets.only(top: _tabsHeight(context)),
                child: _content(context, feed),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _statusLabels = <int, String>{
    -1: '状态不限',
    0: '已完结',
    1: '连载中',
    4: '已停更',
  };
  static const _wordLabels = <int, String>{
    0: '字数不限',
    1: '30 万字以下',
    2: '30–100 万字',
    3: '100–300 万字',
    4: '300 万字以上',
  };
  void _selectTab(int index) {
    if (index == _tabIndex) return;
    setState(() => _tabIndex = index);
    if (_query.isEmpty) return;
    final feed = _feeds[index];
    if (!feed.initialized && feed.error == null) {
      _loadTab(index);
    } else {
      if (_bookKeywordSearch && feed.initialized) _lookUpBookAuthor(feed);
      _scheduleLoadMoreIfNeeded(index, _requestGeneration);
    }
  }

  void _openItem(MediaItem item) {
    openBookDetail(context, item);
  }
}

/// 搜索页的分类页签。
enum SearchCategory {
  general('综合', 1),
  book('小说', 3, 'book'),
  audio('听书', 2, 'audio'),
  author('作者', 6, 'author');

  const SearchCategory(this.title, this.tabType, [this.kind]);

  final String title;
  final int tabType;
  final String? kind;

  String get sourceTitle => switch (this) {
    book => '书籍',
    _ => title,
  };
}

class _SearchResultAnchor {
  const _SearchResultAnchor({
    required this.identity,
    required this.distanceAboveVisibleTop,
  });

  /// 来源限定的 `kind:id`。
  final String identity;

  /// 作品顶部在“可见内容顶”之上多少像素；负数表示作品从可见内容顶
  /// 下方开始。
  final double distanceAboveVisibleTop;
}

class _SearchFeed {
  final items = <MediaItem>[];
  final seen = <String>{};
  bool triedAuthorLookup = false;
  bool initialized = false;
  bool loading = false;
  bool hasMore = false;
  int nextOffset = 0;
  String? error;
}
