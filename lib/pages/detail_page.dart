import '../widgets/desktop_chapter_sidebar.dart';
import '../services/desktop_platform.dart';
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/media_item.dart';
import '../models/media_description.dart';
import '../models/shuqi_book.dart';
import '../services/api_client.dart';
import '../services/audio_page_theme.dart' show fetchCoverPaletteHue;
import '../services/fanqie_account_service.dart';
import '../services/audio_history.dart';
import '../services/book_open_preferences.dart';
import '../services/catalogue_order_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download.dart';
import '../services/connectivity_status.dart';
import '../services/library_store.dart';
import '../services/reader_history.dart';
import '../services/shelf_store.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/detail/detail_archive.dart';
import '../widgets/detail/detail_description.dart';
import '../widgets/detail/detail_directory_sheet.dart';
import '../widgets/detail/desktop_detail_directory.dart';
import '../widgets/detail/detail_hero.dart';
import '../widgets/detail/detail_id_row.dart';
import '../widgets/detail/detail_reviews.dart';
import '../widgets/detail/detail_review_composer.dart';
import '../widgets/detail/detail_reviews_sheet.dart';
import '../widgets/detail/detail_states.dart';
import '../widgets/detail/detail_style.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/media_card.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'audio_page.dart';
import 'author_page.dart';
import 'cached_book_reader.dart';
import 'fanqie_account_page.dart';
import 'reader_page.dart';
import 'shuqi_detail_page.dart';
import 'ai_reading/settings/ai_book_settings_page.dart';

part 'detail/detail_desktop_workspace.dart';

/// Optional decorations for the detail page (currently the review block).
class DetailExtras {
  const DetailExtras({this.comments = const BookCommentPage()});

  final BookCommentPage comments;
}

class _Captured<T> {
  final T? value;
  final Object? error;

  const _Captured.value(T this.value) : error = null;
  const _Captured.error(this.error) : value = null;
}

Future<_Captured<T>> _capture<T>(Future<T> future) async {
  try {
    return _Captured<T>.value(await future);
  } catch (error) {
    return _Captured<T>.error(error);
  }
}

class DetailPage extends StatefulWidget {
  final MediaItem item;
  final Future<List<List<Chapter>>> Function(String bookId, {String tab})?
  directoryLoader;
  final ReaderStore? readerStore;

  /// Offline chapter cache behind the download action. Injectable so tests can
  /// download without a real Hive box.
  final ChapterCache? chapterCache;

  /// Chapter body loader behind the download; defaults to the live API and is
  /// injectable like the other loaders so tests stay offline.
  final Future<String> Function(Chapter chapter)? chapterLoader;

  /// 连通性探测。缺省走真实实现；注入后测试可完全离线。
  final Future<ConnectivityView> Function()? connectivity;

  const DetailPage({
    super.key,
    required this.item,
    this.directoryLoader,
    this.readerStore,
    this.chapterCache,
    this.chapterLoader,
    this.connectivity,
    this.autoOpenReader = false,
  });

  /// 「点击书籍直接进入阅读」（issue #19 第 3 条）：详情页加载出目录后，
  /// 直接按上次进度进阅读器，并用 pushReplacement 顶掉详情页。仅小说
  /// 走这条路；听书仍停留在详情页，加载失败时也停留在详情页。
  final bool autoOpenReader;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Map<String, dynamic>? _detail;
  BookDetail? _bookDetail;
  BookCommentPage _comments = const BookCommentPage();
  bool _commentsLoadingMore = false;
  List<Chapter> _allChapters = [];
  final _scroll = ScrollController();
  bool _loading = true;
  String? _detailError;
  String? _directoryError;
  bool _directoryRetrying = false;
  int _directoryRetryGeneration = 0;
  String? _reviewsError;
  late final String _tab;
  int _loadGeneration = 0;
  int _openGeneration = 0;
  int _historyGeneration = 0;
  int? _resumeIndex;

  /// When the saved place was recorded, for the resume row's muted `3 天前`.
  int? _resumeTime;
  bool _opening = false;
  bool _autoOpened = false;
  ChapterDownload? _download;
  final ValueNotifier<({int completed, int total})?> _downloadProgressNotifier =
      ValueNotifier<({int completed, int total})?>(null);

  /// 目录联网失败时查到的本地整本缓存；非空即给出「从缓存阅读」入口。
  CachedBook? _cachedBook;

  /// Inline catalogue state ported from upstream `DetailPage._directory`.
  /// fqapp shows the whole catalogue on the page (the searchable sheet stays
  /// one tap away) and persists the 正序/倒序 choice like upstream's
  /// `readerPreferences.catalogueReversed`.
  List<DetailVolumeGroup> _volumes = const [];
  final Set<String> _expandedVolumes = {};
  bool _catalogueReversed = false;
  bool _catalogueOrderSaving = false;
  Set<String> _cachedChapterIds = const {};

  /// 简介 expand/collapse state. Reset only when a different synopsis actually arrives.
  bool _synopsisExpanded = false;
  String _synopsisOwner = '';
  int _desktopSection = 0;
  double? _ambientHue;

  bool get _supported => kindLabels.containsKey(widget.item.kind);
  bool get _isAudio => widget.item.kind == 'audio';
  bool get _isBook => widget.item.kind == 'book';
  String get _contentId => widget.item.seriesId ?? widget.item.id;
  String get _chapterUnit => '章';

  /// Archives header title per content kind; follows the kind labels (小说详情, etc.).
  String get _pageTitle => '${kindLabels[widget.item.kind] ?? '小说'}详情';

  /// Source label on the identity block: the fqapp catalogue is 番茄's.
  String get _sourceLabel => '番茄${kindLabels[widget.item.kind] ?? '小说'}';

  String get _readLabel => switch (widget.item.kind) {
    'audio' => _resumeIndex == null ? '开始收听' : '继续收听',
    _ => _resumeIndex == null ? '开始阅读' : '继续阅读',
  };

  /// The primary pill names what it will open, e.g. `继续阅读 · 第205章`;
  /// without progress it keeps the plain CTA.
  String get _readBarLabel {
    final index = _resumeIndex;
    if (index == null || _allChapters.isEmpty) return _readLabel;
    final chapter = _allChapters[index.clamp(0, _allChapters.length - 1)];
    return '$_readLabel · ${_chapterNumber(chapter.title)}';
  }

  /// `第205章 风起` → `第205章`; the mockup CTA carries the number only.
  static String _chapterNumber(String title) {
    final match = RegExp(
      r'^第\s*[0-9０-９一二三四五六七八九十百千零两]+\s*[章节回集话]',
    ).firstMatch(title.trim());
    return match?.group(0)?.replaceAll(RegExp(r'\s+'), '') ?? title;
  }

  /// Opens the author's home; null when the payload carried no author id.
  VoidCallback? get _openAuthorAction {
    final author = _bookDetail?.author;
    if (author == null || author.id.isEmpty) return null;
    return () => _openAuthor(author.id, author.name);
  }

  /// 是否已在本地书架。以 [ShelfStore] 为准，写入后由它的 listenable 触发重绘；
  /// 短剧/漫剧官方用的是「追剧」，这里统一沿用「加入书架」，与听书页和书架页
  /// 的文案保持一致。
  bool get _inShelf => ShelfStore.instance.containsItem(widget.item);

  Future<void> _toggleShelf() async {
    if (!ShelfStore.instance.isReady) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('本地书架暂不可用，请重试')));
      return;
    }
    final detail = _bookDetail;
    // Persist the resolved metadata, without replacing the source or identity
    // carried by the entry (notably series/episode ids for video results).
    final item = detail == null
        ? widget.item
        : widget.item.copyWith(
            title: detail.title.isNotEmpty ? detail.title : null,
            author: detail.author.name.isNotEmpty ? detail.author.name : null,
            cover: detail.cover.isNotEmpty ? detail.cover : null,
            intro: detail.abstract.isNotEmpty ? detail.abstract : null,
            categories: detail.tags.isNotEmpty
                ? detail.tags
                : detail.category.isNotEmpty
                ? [detail.category]
                : null,
            creationStatus: detail.creationStatus >= 0
                ? detail.creationStatus
                : null,
            wordNumber: detail.wordNumber > 0 ? detail.wordNumber : null,
          );
    final added = await ShelfStore.instance.toggle(item);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(added ? '已加入书架' : '已移出书架'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _tab = kindLabels[widget.item.kind] ?? '小说';
    // A whole-book download outlives this page: coming back re-attaches to the
    // same batch instead of starting a second one.
    final active = WholeBookDownload.active;
    if (active != null) {
      if (!active.value.running) {
        WholeBookDownload.release(active);
      } else if (active.book.id == _contentId) {
        _download = active;
        _downloadProgressNotifier.value = _downloadProgress;
        active.addListener(_onDownloadChanged);
      }
    }
    _load();
    unawaited(_loadCatalogueOrder());
  }

  void _setSynopsisExpanded(bool value) {
    if (!mounted || _synopsisExpanded == value) return;
    setState(() => _synopsisExpanded = value);
  }

  /// One summary for every renderer: the payload abstract first, the
  /// description fallback otherwise.
  String get _synopsisText => _bookDetail?.abstract.isNotEmpty == true
      ? _bookDetail!.abstract
      : extractMediaDescription(_detail);

  /// Restores upstream's persisted 目录正序/倒序 choice.
  Future<void> _loadCatalogueOrder() async {
    final reversed = await CatalogueOrderPreferences.instance.load();
    if (!mounted || reversed == _catalogueReversed) return;
    setState(() => _catalogueReversed = reversed);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _downloadProgressNotifier.dispose();
    final download = _download;
    if (download != null) {
      download.removeListener(_onDownloadChanged);
      // A running batch keeps going; a finished one can be collected.
      WholeBookDownload.release(download);
    }
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    ++_directoryRetryGeneration;
    ++_openGeneration;
    ++_historyGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _detailError = null;
        _directoryError = null;
        _directoryRetrying = false;
        _reviewsError = null;
        _detail = null;
        _bookDetail = null;
        _comments = const BookCommentPage();
        _commentsLoadingMore = false;
        _allChapters = const [];
        _opening = false;
        _resumeIndex = null;
        _resumeTime = null;
        _cachedBook = null;
        _volumes = const [];
        _expandedVolumes.clear();
        _cachedChapterIds = const {};
        _ambientHue = null;
      });
    }

    if (!_supported) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _loading = false);
      return;
    }

    if (widget.item.cover.isNotEmpty) {
      unawaited(_loadAmbientHue(generation, widget.item.cover));
    }

    // 离线时先摸清本地有没有整本缓存：详情页这条路离线必然失败，不该让用户
    // 对着骨架屏等到目录请求超时。联网时直接返回，在线路径一次缓存都不查。
    unawaited(_resolveCachedCatalogue(generation));

    final detailFuture = _capture(
      ApiClient.instance.detail(_contentId, tab: _tab),
    );
    final directoryFuture = _capture(
      (widget.directoryLoader ?? ApiClient.instance.directoryChapters)(
        _contentId,
        tab: _tab,
      ),
    );
    // Reviews are cosmetic: they load alongside and never gate the page.
    final extrasFuture = _capture(_loadExtras(_contentId));
    final detailResult = await detailFuture;
    final directoryResult = await directoryFuture;
    if (!mounted || generation != _loadGeneration) return;

    final detail = detailResult.value;
    final volumes = directoryResult.value ?? <List<Chapter>>[];

    final directoryFailed =
        volumes.every((volume) => volume.isEmpty) &&
        directoryResult.error != null;
    CachedBook? cached;
    if (directoryFailed && _isBook) {
      // 联网取目录失败：先看本地有没有整本缓存。有就把「从缓存阅读」的入口
      // 摆出来，而不是只给一个离线时永远不会成功的重试按钮。
      cached = await _cachedCatalogue();
      if (!mounted || generation != _loadGeneration) return;
    }

    // The rich metadata rides on the same detail response the page already
    // fetches, so no extra request is needed for the masthead.
    final nextBook = detail == null ? null : BookDetail.fromPayload(detail);
    final nextSummary = nextBook?.abstract.isNotEmpty == true
        ? nextBook!.abstract
        : extractMediaDescription(detail);
    setState(() {
      _detail = detail;
      _bookDetail = nextBook;
      // A different synopsis is a different book/edition: the old expansion no
      // longer applies. Refreshing the same text keeps it open.
      if (nextSummary.isNotEmpty && nextSummary != _synopsisOwner) {
        _synopsisOwner = nextSummary;
        _synopsisExpanded = false;
      }
      _allChapters = directoryFailed
          ? const []
          : volumes.expand((volume) => volume).toList(growable: false);
      _volumes = detailArchiveVolumes(_allChapters);
      _expandResumeVolume();
      _cachedBook = cached;
      _detailError = detail == null && detailResult.error != null
          ? userFacingError(detailResult.error!)
          : null;
      _directoryError = directoryFailed
          ? userFacingError(directoryResult.error!)
          : null;
      _loading = false;
    });
    unawaited(_loadCachedChapterIds(generation));
    unawaited(_refreshResume());
    unawaited(_maybeAutoOpenReader());
    if (widget.item.cover.isEmpty && (nextBook?.cover.isNotEmpty ?? false)) {
      unawaited(_loadAmbientHue(generation, nextBook!.cover));
    }

    await _applyExtras(extrasFuture, generation);
  }

  Future<void> _loadAmbientHue(int generation, String coverUrl) async {
    if (coverUrl.isEmpty || widget.directoryLoader != null) return;
    final hue = await fetchCoverPaletteHue(coverUrl);
    if (!mounted || generation != _loadGeneration || hue == null) return;
    setState(() => _ambientHue = hue);
  }

  Widget _ambientWash(HomePalette palette, {required double height}) {
    if (palette.eink || palette.oled) return const SizedBox.shrink();
    final hue = _ambientHue;
    final washColor = hue == null
        ? palette.ink
        : HSLColor.fromAHSL(
            1,
            hue,
            palette.dark ? 0.38 : 0.42,
            palette.dark ? 0.54 : 0.46,
          ).toColor();
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                washColor.withValues(alpha: hue == null ? 0.08 : 0.10),
                washColor.withValues(alpha: hue == null ? 0.03 : 0.045),
                palette.canvas.withValues(alpha: 0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
  }

  /// Applies the review payload or records its own section error.
  Future<void> _applyExtras(
    Future<_Captured<DetailExtras>> future,
    int generation,
  ) async {
    final extras = await future;
    if (!mounted || generation != _loadGeneration) return;
    if (extras.value case final DetailExtras loaded) {
      setState(() {
        _comments = loaded.comments;
        _commentsLoadingMore = false;
        _reviewsError = null;
      });
    } else {
      setState(() {
        _reviewsError = userFacingError(extras.error ?? '书评加载失败');
      });
    }
  }

  /// Retries only the review section; the rest of the page keeps its data.
  Future<void> _retryReviews() async {
    final generation = _loadGeneration;
    setState(() => _reviewsError = null);
    await _applyExtras(_capture(_loadExtras(_contentId)), generation);
  }

  /// Retries the novel catalogue without restarting unrelated detail and
  /// review requests.
  Future<void> _retryDirectory() async {
    if (_directoryRetrying) return;
    final pageGeneration = _loadGeneration;
    final retryGeneration = ++_directoryRetryGeneration;
    setState(() => _directoryRetrying = true);
    final result = await _capture(
      (widget.directoryLoader ?? ApiClient.instance.directoryChapters)(
        _contentId,
        tab: _tab,
      ),
    );
    if (!mounted ||
        pageGeneration != _loadGeneration ||
        retryGeneration != _directoryRetryGeneration) {
      return;
    }
    final volumes = result.value ?? const <List<Chapter>>[];
    final failed =
        volumes.every((volume) => volume.isEmpty) && result.error != null;
    setState(() {
      _directoryRetrying = false;
      _directoryError = failed ? userFacingError(result.error!) : null;
      if (!failed) {
        _allChapters = volumes.expand((volume) => volume).toList();
        _volumes = detailArchiveVolumes(_allChapters);
        _cachedBook = null;
        _expandResumeVolume();
      }
    });
    if (failed) return;
    unawaited(_refreshResume());
    unawaited(_loadCachedChapterIds(pageGeneration));
  }

  /// Resolves the optional review payload.
  ///
  /// A caller that already injects its own directory loader is offline by
  /// construction (tests, previews), so the page must not reach for the network
  /// behind its back.
  Future<DetailExtras> _loadExtras(String bookId) async {
    if (widget.directoryLoader != null) {
      return const DetailExtras();
    }
    return DetailExtras(
      comments: await ApiClient.instance.bookComments(bookId),
    );
  }

  /// Reply fetching is opt-in for the same reason as [_loadExtras]: a caller
  /// that injected its own loaders is offline, so the review list must not
  /// reach for the network when a row is tapped.
  ReviewReplyLoader? _replyLoader(String bookId) {
    if (widget.directoryLoader != null) {
      return null;
    }
    if (bookId.isEmpty) return null;
    return (commentId) =>
        ApiClient.instance.commentReplies(bookId, commentId, groupId: bookId);
  }

  /// Offset-based review paging, under the same offline rule as
  /// [_replyLoader]: injected-loader callers drive their own data, and the
  /// 「全部书评」 affordance stays hidden for them.
  Future<BookCommentPage> Function(int offset)? _commentsLoader() {
    if (widget.directoryLoader != null) {
      return null;
    }
    if (_contentId.isEmpty) return null;
    return (offset) =>
        ApiClient.instance.bookComments(_contentId, offset: offset);
  }

  /// Appends the next review page. A failure keeps the loaded list and just
  /// re-enables the affordance so it can be retried.
  Future<void> _loadMoreComments() async {
    final loader = _commentsLoader();
    if (loader == null || _commentsLoadingMore || !_comments.hasMore) return;
    final generation = _loadGeneration;
    final page = _comments;
    final offset = page.nextOffset;
    bool isCurrent() =>
        mounted &&
        generation == _loadGeneration &&
        identical(page, _comments) &&
        offset == _comments.nextOffset;
    setState(() => _commentsLoadingMore = true);
    try {
      final next = await loader(offset);
      if (!isCurrent()) return;
      setState(() {
        _comments = BookCommentPage(
          comments: [..._comments.comments, ...next.comments],
          totalCount: next.totalCount > 0
              ? next.totalCount
              : _comments.totalCount,
          scoreCount: _comments.scoreCount,
          scoreContext: _comments.scoreContext,
          hasMore: next.hasMore,
          nextOffset: next.nextOffset,
        );
        _commentsLoadingMore = false;
      });
    } on Exception {
      if (isCurrent()) setState(() => _commentsLoadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final desktop = isWindowsDesktop && MediaQuery.sizeOf(context).width >= 700;
    final overlay =
        (palette.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: palette.canvas,
            );
    if (desktop) {
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlay,
        child: Scaffold(
          backgroundColor: palette.canvas,
          body: _desktopBody(palette),
        ),
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: WenkuPage(
        header: Builder(builder: _archiveHeader),
        child: Builder(builder: _phoneBody),
      ),
    );
  }

  /// Upstream `_header`: archive bar with the back action and the cache entry.
  /// fqapp also keeps the audio entry here (its detail page owns 听书).
  Widget _archiveHeader(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ArchiveHeaderBar(
      leading: GlassIconButton(
        icon: CupertinoIcons.back,
        label: '返回',
        onPressed: () => Navigator.maybePop(context),
      ),
      title: FittedBox(
        fit: BoxFit.scaleDown,
        child: AppText(
          _pageTitle,
          key: const Key('detail_page_title'),
          style: const TextStyle(
            fontSize: 18,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      actions: [
        if (_isBook && _allChapters.isNotEmpty && constraints.maxWidth >= 360)
          GlassIconButton(
            key: const Key('detail_action_ai'),
            icon: CupertinoIcons.sparkles,
            label: '本书 AI 阅读优化',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AiBookSettingsPage(
                  bookId: _contentId,
                  title: widget.item.title,
                  chapters: _allChapters,
                ),
              ),
            ),
          ),
        if (_isBook)
          GlassIconButton(
            key: const Key('detail_action_听书'),
            icon: CupertinoIcons.headphones,
            label: '听书',
            onPressed: _openListening,
          ),
        if (_isBook)
          GlassIconButton(
            key: const Key('detail_action_下载'),
            icon: _downloadProgress == null
                ? CupertinoIcons.cloud_download
                : CupertinoIcons.arrow_down_circle,
            label: '缓存图书',
            onPressed: _showDownloadSheet,
          ),
        ValueListenableBuilder<({int completed, int total})?>(
          valueListenable: _downloadProgressNotifier,
          builder: (context, progress, _) {
            if (progress == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox.square(
                key: const Key('detail_download_progress'),
                dimension: 16,
                // Determinate: a running whole-book batch must not keep an endless
                // animation (and pumpAndSettle) alive.
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: progress.total == 0
                      ? 0
                      : progress.completed / progress.total,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            );
          },
        ),
      ],
    ),
  );

  String get _shelfLabel => _inShelf ? '移出书架' : '加入书架';

  /// Phone body: upstream `DetailPage.build` — one scroll view with the
  /// identity block, sections and the inline catalogue, plus the bottom dock.
  Widget _phoneBody(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final edge = MediaQuery.sizeOf(context).width >= 700 ? 40.0 : 24.0;
    final geometry = glassActionDockGeometry(
      context,
      primary: _readBarLabel,
      secondary: _shelfLabel,
    );
    final entries = !_loading && _supported
        ? detailArchiveContents(
            chapters: _allChapters,
            volumes: _volumes,
            expandedVolumes: _expandedVolumes,
            reversed: _catalogueReversed,
          )
        : const <DetailContentsEntry>[];
    return Stack(
      children: [
        _ambientWash(
          HomePalette.of(context),
          height: safe.top + FrostedHeader.toolbarHeight + 280,
        ),
        Positioned.fill(
          child: DefaultTextStyle.merge(
            style: const TextStyle(letterSpacing: 0),
            child: RefreshIndicator(
              onRefresh: _load,
              color: Theme.of(context).colorScheme.onSurface,
              backgroundColor: Theme.of(context).colorScheme.surface,
              child: CustomScrollView(
                key: const Key('detail_scroll'),
                controller: _scroll,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      edge + safe.left,
                      safe.top + FrostedHeader.toolbarHeight + 24,
                      edge + safe.right,
                      0,
                    ),
                    sliver: SliverToBoxAdapter(child: _phoneIntro(context)),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      edge + safe.left,
                      0,
                      edge + safe.right,
                      0,
                    ),
                    sliver: SliverList.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) =>
                          _directoryEntry(entries[index]),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(height: geometry.extent + 20),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: DetailArchiveDockUnderlay(height: geometry.extent),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              DockLayout.actionSideInset + safe.left,
              0,
              DockLayout.actionSideInset + safe.right,
              DockLayout.bottomPaddingOf(context, viewPadding: true),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DockLayout.actionMaxWidth,
              ),
              child: ValueListenableBuilder<int>(
                valueListenable: ShelfStore.instance.listenable,
                builder: (context, _, _) => DetailArchiveDock(
                  primaryLabel: _readBarLabel,
                  primaryIcon: CupertinoIcons.play_fill,
                  onPrimary: _supported && !_loading && _allChapters.isNotEmpty
                      ? _openLastPosition
                      : null,
                  primaryLoading: _opening,
                  secondaryLabel: _shelfLabel,
                  secondaryIcon: _inShelf
                      ? CupertinoIcons.bookmark_fill
                      : CupertinoIcons.bookmark,
                  onSecondary: _supported && !_loading ? _toggleShelf : null,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _phoneIntro(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = _bookDetail?.abstract.isNotEmpty == true
        ? _bookDetail!.abstract
        : extractMediaDescription(_detail);
    final tags = _bookDetail?.tags ?? const <String>[];
    final hasReviews =
        _comments.comments.isNotEmpty || _comments.totalCount > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DetailArchiveIdentity(
          item: widget.item,
          detail: _bookDetail,
          onOpenAuthor: _openAuthorAction,
          lastChapterTitle: _latestChapterTitle,
          sourceLabel: _sourceLabel,
          chapterCount: _allChapters.isNotEmpty ? _allChapters.length : null,
        ),
        if (!_supported) ...[
          const SizedBox(height: 28),
          _stateCard(
            icon: LucideIcons.file_question_mark,
            title: '暂不支持此内容类型',
            message: '可以返回继续发现其他故事。',
          ),
        ] else if (_loading) ...[
          const SizedBox(height: 28),
          const SizedBox(
            height: 310,
            width: double.infinity,
            child: LoadingSkeleton(
              layout: SkeletonLayout.detail,
              label: '正在加载书籍与目录',
            ),
          ),
          const SizedBox(height: 18),
          AppText(
            '正在加载书籍与目录',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ] else ...[
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 20),
            DetailArchiveTags(tags: tags),
          ],
          if (summary.trim().isNotEmpty) ...[
            const SizedBox(height: 28),
            DetailArchiveSynopsis(
              text: summary,
              expanded: _synopsisExpanded,
              onExpandedChanged: _setSynopsisExpanded,
            ),
          ],
          if (_detailError != null) ...[
            const SizedBox(height: 24),
            DetailInlineError(message: _detailError!, onRetry: _load),
          ],
          if (hasReviews || _reviewsError != null || _canWriteReview) ...[
            const SizedBox(height: 28),
            _phoneCard(
              context,
              child: _reviewsSection(
                HomePalette.of(context),
                hasReviews: hasReviews,
                showEmpty: true,
                flush: true,
              ),
            ),
          ],
          // Baseline order: 简介 → 目录预览 → 书评 → ID. The inline catalogue
          // replaces the preview, so the ID row stays above the catalogue
          // heading (and after the reviews) to remain reachable on long books.
          const SizedBox(height: 30),
          DetailIdRow(id: _contentId),
          const SizedBox(height: 30),
          DetailArchiveContentsHeading(
            countLabel: _directoryCountLabel,
            reversed: _catalogueReversed,
            onToggleOrder: _allChapters.length < 2
                ? null
                : _toggleCatalogueOrder,
            onOpenSheet: _allChapters.isEmpty ? null : _openDirectory,
            progress: _archiveProgress,
          ),
          if (_directoryError != null)
            DetailInlineError(message: _directoryError!, onRetry: _load)
          else if (_allChapters.isEmpty)
            AppText('暂无章节', style: TextStyle(color: scheme.onSurfaceVariant)),
        ],
      ],
    );
  }

  /// `5 卷 · 146 章` — the one place the catalogue count appears.
  String get _directoryCountLabel {
    final volumes = _volumes.where((volume) => volume.title.isNotEmpty).length;
    return '${volumes > 0 ? '$volumes 卷 · ' : ''}${_allChapters.length} $_chapterUnit';
  }

  /// fqapp keeps its readout (`23 / 146` + `已读 16% · 3 天前`) beside the
  /// ported heading; upstream's separate resume box would duplicate it.
  Widget? get _archiveProgress {
    final index = _resumeIndex;
    if (index == null || _allChapters.isEmpty) {
      return null;
    }
    final number = (index + 1).clamp(1, _allChapters.length);
    final percent = (number / _allChapters.length * 100).round();
    final time = _resumeTimeLabel();
    return DetailArchiveProgress(
      number: number,
      total: _allChapters.length,
      percent: percent,
      label: time == null || time.isEmpty
          ? '已读 $percent%'
          : '已读 $percent% · $time',
    );
  }

  Widget _directoryEntry(DetailContentsEntry entry) {
    final volume = entry.volume;
    if (volume != null) {
      final expanded = _expandedVolumes.contains(volume.key);
      return DetailArchiveVolumeRow(
        volume: volume,
        expanded: expanded,
        chapterCount: volume.length,
        cacheLabel: _cacheLabel(volume.indexes),
        onTap: () => setState(() {
          if (!_expandedVolumes.add(volume.key)) {
            _expandedVolumes.remove(volume.key);
          }
        }),
      );
    }
    final index = entry.chapterIndex!;
    final chapter = _allChapters[index];
    return DetailArchiveChapterRow(
      key: ValueKey('detail-directory-entry-$index'),
      index: chapter.hasKnownIndex ? index : null,
      title: chapter.title,
      current: _resumeIndex == index,
      cached: _cachedChapterIds.contains(chapter.itemId),
      onTap: () => _openChapter(chapter),
    );
  }

  Widget _phoneCard(BuildContext context, {required Widget child}) {
    final palette = AppleBooksPalette.of(context);
    final cardColor = palette.eink
        ? Colors.white
        : (palette.dark ? palette.surface : palette.secondarySurface);
    final borderSide = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : (palette.dark
              ? BorderSide(color: palette.separator, width: 0.5)
              : BorderSide.none);
    return Material(
      color: cardColor,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.cardRadius,
        side: borderSide,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }

  Widget _desktopSectionTabs(HomePalette palette) {
    const labels = ['简介', '目录', '评论'];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Material(
              // `InkWell` paints its splash into the nearest Material
              // *ancestor*, so the fill has to be the wrapper, not the child:
              // a Material under the well leaves the ripple on whatever
              // surface encloses the whole row, hidden behind this opaque
              // pill. The shape and colours are unchanged.
              color: _desktopSection == i ? palette.ink : palette.surface,
              shape: AppleBooksShape.superellipse(
                AppleBooksShape.pillRadius,
                side: BorderSide(
                  color: _desktopSection == i ? palette.ink : palette.line,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('detail_section_$i'),
                customBorder: AppleBooksShape.superellipse(
                  AppleBooksShape.pillRadius,
                ),
                onTap: () {
                  setState(() => _desktopSection = i);
                  if (_scroll.hasClients &&
                      MediaQuery.sizeOf(context).width >= 1000) {
                    _scroll.jumpTo(0);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Text(
                    labels[i],
                    style: TextStyle(
                      color: _desktopSection == i
                          ? palette.canvas
                          : palette.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _emptyReviews(HomePalette palette) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text('还没有读者评论', style: TextStyle(color: palette.muted, fontSize: 13)),
        if (_canWriteReview) ...[
          const SizedBox(height: 8),
          TextButton(
            key: const Key('detail_reviews_write_empty'),
            onPressed: _writeReview,
            child: const Text('写书评'),
          ),
        ],
      ],
    ),
  );

  Widget _loadingView(HomePalette palette) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const DetailSkeleton(),
      Padding(
        padding: const EdgeInsets.fromLTRB(homeGutter, 18, homeGutter, 24),
        child: Text(
          '正在加载书籍与目录',
          style: TextStyle(color: palette.muted, fontSize: 13),
        ),
      ),
    ],
  );

  Widget _stateCard({
    required IconData icon,
    required String title,
    required String message,
  }) {
    final palette = HomePalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: ShapeDecoration(
        color: palette.surface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.cardRadius,
          side: BorderSide(color: palette.line, width: palette.eink ? 1 : 0.5),
        ),
      ),
      child: Column(
        children: [
          Icon(icon, color: palette.muted, size: 30),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.ink,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.muted, fontSize: 13, height: 1.6),
          ),
        ],
      ),
    );
  }

  /// Opens the author's home. The author id is required; the row hides the
  /// affordance when the payload carried none.
  Future<void> _openAuthor(String authorId, String name) async {
    await _push(AuthorPage(authorId: authorId, fallbackName: name));
  }

  Future<void> _openDirectory() async {
    if (_allChapters.isEmpty) return;
    // Browsing the catalog supersedes a pending asynchronous resume action.
    ++_openGeneration;
    if (_opening) setState(() => _opening = false);
    final chapter = await showDetailDirectory(
      context,
      chapters: _allChapters,
      chapterUnit: _chapterUnit,
      currentIndex: _resumeIndex,
    );
    if (mounted && chapter != null) _openChapter(chapter);
  }

  /// 发表书评：需要官方登录态，成功后重载书评首屏。
  ///
  /// 注入自有 loader 的调用方（测试、预览）是离线构造的，不给写入口；未登录
  /// 时也不静默失败，而是把用户送到番茄账号页的官方登录窗口——手机号与人机
  /// 验证由用户本人在 WebView 里完成，客户端不代收凭据。
  Future<bool> _submitReview() async {
    if (widget.directoryLoader != null || _contentId.isEmpty) return false;
    final account = FanqieAccountService.instance;
    if (!account.available) {
      _reviewToast('当前平台不支持番茄账号登录');
      return false;
    }
    if (!account.loggedIn) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('发表书评需先登录番茄账号'),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: '去登录',
            onPressed: () => unawaited(_push(const FanqieAccountPage())),
          ),
        ),
      );
      return false;
    }
    final draft = await showDetailReviewComposer(context);
    if (draft == null || !mounted) return false;
    final ok = await account.addBookComment(
      _contentId,
      text: draft.text,
      score: draft.score,
    );
    if (!mounted) return false;
    _reviewToast(ok ? '书评已发表' : '发表失败，请确认已登录番茄账号');
    if (ok) await _retryReviews();
    return ok;
  }

  Future<void> _writeReview() => _submitReview();

  void _reviewToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  void _openAllReviews() {
    showDetailReviewsSheet(
      context,
      bookId: _contentId,
      title: _bookDetail?.title ?? widget.item.title,
      initialComments: _comments,
      replyLoader: _replyLoader(_contentId),
      loader: _commentsLoader(),
      likeHandler: widget.directoryLoader != null
          ? null
          : (id, {required liked}) =>
                FanqieAccountService.instance.likeComment(id, liked: liked),
      replyHandlerFor: widget.directoryLoader != null
          ? null
          : (commentId) =>
                (text) => FanqieAccountService.instance.addBookReply(
                  _contentId,
                  commentId,
                  text: text,
                ),
      onWriteReview: widget.directoryLoader != null ? null : _submitReview,
    );
  }

  /// Opens the listening page for the same work, starting where the saved
  /// audio progress left off.
  Future<void> _openListening() async {
    if (_allChapters.isEmpty || _opening) return;
    final generation = ++_openGeneration;
    setState(() => _opening = true);
    try {
      // Listening progress lives in the audio scope, even when the entry
      // being browsed is the text edition of the same book.
      final store = widget.readerStore ?? LibraryStore.instance;
      Map<String, dynamic>? saved;
      try {
        saved = await AudioHistory(store).load(_contentId);
      } catch (_) {
        // History is optional. Its absence must not block opening a book.
        saved = null;
      }
      if (!mounted || generation != _openGeneration || _allChapters.isEmpty) {
        return;
      }
      final index = resumeAudioChapterIndex(saved, _allChapters) ?? 0;
      await _push(
        AudioPage(
          bookId: _contentId,
          title: widget.item.title,
          cover: widget.item.cover,
          historyStore: widget.readerStore,
          chapters: _allChapters,
          startIndex: index,
        ),
      );
    } finally {
      if (mounted && generation == _openGeneration) {
        setState(() => _opening = false);
      }
    }
  }

  /// Starts — or, while a batch runs, stops — the whole-book download.
  ///
  /// The range sheet stays with the reader, where picking a batch size still
  /// makes sense; here one tap means the whole book: every remaining chapter in
  /// one batch, pinned so the cache's LRU budget cannot truncate it.
  ///
  /// Note: 详情页「下载」直接下全本、下载的章节不受缓存预算清理 — 见
  /// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
  void _toggleDownload() {
    if (_allChapters.isEmpty) return;
    final running = _download;
    if (running != null && running.value.running) {
      running.cancel();
      return;
    }
    final cache = widget.chapterCache ?? ChapterCacheStore.instance;
    unawaited(
      _startWholeBookDownload(cache).catchError((Object _) {
        if (mounted) _snack('缓存未能开始，请重试');
      }),
    );
  }

  /// Starts the whole-book batch from the first chapter that is not cached yet.
  ///
  /// Check the entire directory, including unread or evicted chapters before
  /// the reading position. [ChapterDownload] reuses cached bodies in the rest
  /// of the batch, so resuming a download does not re-fetch them.
  Future<void> _startWholeBookDownload(ChapterCache cache) async {
    final cached = await cache.cachedChapterIds(_contentId);
    if (!mounted) return;
    var startIndex = -1;
    for (var i = 0; i < _allChapters.length; i++) {
      if (!cached.contains(_allChapters[i].itemId)) {
        startIndex = i;
        break;
      }
    }
    if (startIndex < 0) {
      _snack('已全部缓存');
      return;
    }
    final count = _allChapters.length - startIndex;
    _attachDownload(
      WholeBookDownload.start(
        cache: cache,
        book: CachedBook(
          id: _contentId,
          title: widget.item.title,
          cover: widget.item.cover,
          chapters: _allChapters,
        ),
        loader:
            widget.chapterLoader ??
            (chapter) => ApiClient.instance.contentText(chapter.itemId),
        startIndex: startIndex,
        count: count,
      ),
    );
  }

  /// 底栏「下载」：整本下载与离线缓存收进同一个弹层，手机上不再多摆按钮。
  Future<void> _showDownloadSheet() async {
    final palette = HomePalette.of(context);
    final progress = _downloadProgress;
    final cached = _cachedBook != null;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: homeSheetColor(palette),
      shape: homeSheetShape(palette),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Padding(
          key: const Key('detail_download_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DetailSheetOption(
                key: const Key('detail_download_all'),
                icon: LucideIcons.download,
                title: '整本下载',
                subtitle: progress != null
                    ? '下载中 ${progress.completed}/${progress.total}'
                    : (_allChapters.isEmpty
                          ? '目录加载中'
                          : '缓存全部 ${_allChapters.length}$_chapterUnit'),
                enabled: _allChapters.isNotEmpty,
                onTap: () {
                  Navigator.pop(sheetContext);
                  _toggleDownload();
                },
              ),
              DetailSheetOption(
                key: const Key('detail_download_cached'),
                icon: LucideIcons.book_open,
                title: '离线缓存',
                subtitle: cached ? '用本地整本缓存直接阅读' : '暂无本地缓存',
                enabled: cached,
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_readCached());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The running batch as the read bar renders it; null while idle.
  ({int completed, int total})? get _downloadProgress {
    final download = _download;
    if (download == null || !download.value.running) return null;
    final state = download.value;
    return (completed: state.completed, total: state.total);
  }

  void _attachDownload(ChapterDownload download) {
    _download?.removeListener(_onDownloadChanged);
    _download = download;
    _downloadProgressNotifier.value = _downloadProgress;
    download.addListener(_onDownloadChanged);
    if (mounted) setState(() {});
  }

  /// Progress, and the final report of the attached batch.
  void _onDownloadChanged() {
    final download = _download;
    if (download == null) return;
    final state = download.value;
    if (!state.running) {
      download.removeListener(_onDownloadChanged);
      _download = null;
      _downloadProgressNotifier.value = null;
      WholeBookDownload.release(download);
      final message = state.message;
      if (message != null) _snack(message);
      if (mounted) setState(() {});
      return;
    }
    final hadProgress = _downloadProgressNotifier.value != null;
    _downloadProgressNotifier.value = (
      completed: state.completed,
      total: state.total,
    );
    if (!hadProgress && mounted) setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<Map<String, dynamic>?> _readSavedRecord() async {
    final store = widget.readerStore ?? LibraryStore.instance;
    try {
      final saved = switch (widget.item.kind) {
        'audio' => await AudioHistory(store).load(_contentId),
        _ => await ReaderHistory(store).load(_contentId),
      };
      if (saved?['kind'] != null && saved?['kind'] != widget.item.kind) {
        return null;
      }
      // Legacy text-reading records sometimes encode the chapter ID as a number.
      return saved != null
          ? {
              ...saved,
              if (saved['chapterId'] != null)
                'chapterId': saved['chapterId'].toString(),
            }
          : saved;
    } catch (_) {
      // History is optional. Its absence must not block opening a book.
      return null;
    }
  }

  int? _savedIndex(Map<String, dynamic>? saved) => _isAudio
      ? resumeAudioChapterIndex(saved, _allChapters)
      : resumeEpisodeIndex(saved, _allChapters);

  Future<void> _refreshResume() async {
    final generation = ++_historyGeneration;
    final saved = await _readSavedRecord();
    if (!mounted || generation != _historyGeneration) return;
    final next = _savedIndex(saved);
    final time = switch (saved?['time']) {
      final num value when value > 0 => value.toInt(),
      _ => null,
    };
    if (next == _resumeIndex && time == _resumeTime) return;
    setState(() {
      _resumeIndex = next;
      _resumeTime = time;
      _expandResumeVolume();
    });
  }

  /// Upstream expands the volume that holds the saved chapter. An unread book
  /// opens its first volume instead, so the catalogue always has visible rows
  /// (the previous fqapp preview did the same with its first three chapters).
  void _expandResumeVolume() {
    final volume = detailArchiveVolumeFor(_volumes, _resumeIndex);
    if (volume != null && volume.title.isNotEmpty) {
      _expandedVolumes.add(volume.key);
      return;
    }
    if (_expandedVolumes.isNotEmpty) return;
    for (final candidate in _volumes) {
      if (candidate.title.isNotEmpty) {
        _expandedVolumes.add(candidate.key);
        return;
      }
    }
  }

  /// Per-chapter cache marks in the inline catalogue (upstream reads the
  /// offline repository the same way). Decorative: failures stay silent.
  Future<void> _loadCachedChapterIds(int generation) async {
    if (!_isBook || _allChapters.isEmpty) return;
    // Same offline rule as [_loadExtras]: an injected loader means the caller
    // drives its own data, so the page must not open the real cache behind it.
    final cache =
        widget.chapterCache ??
        (widget.directoryLoader != null ? null : ChapterCacheStore.instance);
    if (cache == null) return;
    try {
      final ids = await cache.cachedChapterIds(_contentId);
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _cachedChapterIds = ids);
    } catch (_) {
      // A broken cache must not take the detail page down.
    }
  }

  /// `已缓存`, `已缓存 12 / 146`, or `未缓存`; null for non-book media.
  String? _cacheLabel(Iterable<int> indexes) {
    if (!_isBook) return null;
    final list = indexes.toList(growable: false);
    if (list.isEmpty) return null;
    final count = list
        .where(
          (index) => _cachedChapterIds.contains(_allChapters[index].itemId),
        )
        .length;
    if (count == 0) return '未缓存';
    return count == list.length ? '已缓存' : '已缓存 $count / ${list.length}';
  }

  /// Flips the inline catalogue and persists the choice, like upstream's
  /// `setReaderPreferences(catalogueReversed: …)`. A failed write keeps the
  /// in-session order and tells the user.
  Future<void> _toggleCatalogueOrder() async {
    if (_catalogueOrderSaving) return;
    final next = !_catalogueReversed;
    setState(() {
      _catalogueOrderSaving = true;
      _catalogueReversed = next;
    });
    final saved = await CatalogueOrderPreferences.instance.save(next);
    if (!mounted) return;
    setState(() => _catalogueOrderSaving = false);
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('目录顺序保存失败，请重试'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  /// 「点击书籍直接进入阅读」：详情页加载出目录后，直接按上次进度进
  /// 阅读器。目录为空（加载失败/无章节）时不触发，用户留在详情页看错误
  /// 与重试；`_autoOpened` 保证同一详情页实例只自动进一次。
  Future<void> _maybeAutoOpenReader() async {
    if (!widget.autoOpenReader ||
        _autoOpened ||
        !_isBook ||
        _allChapters.isEmpty) {
      return;
    }
    _autoOpened = true;
    await _openLastPosition(replace: true);
  }

  Future<void> _openLastPosition({bool replace = false}) async {
    if (_opening || _allChapters.isEmpty) return;
    final generation = ++_openGeneration;
    setState(() => _opening = true);
    try {
      final saved = await _readSavedRecord();
      if (!mounted || generation != _openGeneration || _allChapters.isEmpty) {
        return;
      }
      final restored = _savedIndex(saved);
      if (saved?['fanqieImported'] == true &&
          saved?['chapterId'] != null &&
          restored == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('导入的章节暂不在当前目录中，请在目录中选择可阅读章节')),
        );
        return;
      }
      final index = restored ?? 0;
      _openChapter(_allChapters[index], replace: replace);
    } finally {
      if (mounted && generation == _openGeneration) {
        setState(() => _opening = false);
      }
    }
  }

  Future<void> _openChapter(Chapter chapter, {bool replace = false}) async {
    // An explicit chapter selection supersedes any pending resume lookup.
    ++_openGeneration;
    ++_historyGeneration;
    if (_opening) setState(() => _opening = false);
    final index = _allChapters.indexWhere((c) => c.itemId == chapter.itemId);
    final startIndex = index < 0 ? 0 : index;
    final page = switch (widget.item.kind) {
      'audio' => AudioPage(
        bookId: _contentId,
        title: widget.item.title,
        cover: widget.item.cover,
        historyStore: widget.readerStore,
        chapters: _allChapters,
        startIndex: startIndex,
        resumeSession: false,
      ),
      _ => ReaderPage(
        bookDetail: _bookDetail,
        bookId: _contentId,
        title: widget.item.title,
        cover: widget.item.cover,
        readerStore: widget.readerStore,
        chapters: _allChapters,
        startIndex: startIndex,
        shelfItem: widget.item,
        // `replace` 会顶掉详情页，那时栈里没有作品页可回，菜单里就不出现
        // 「书籍详情」；push 进来时返回栈顶就是详情页，pop 即可。
        showBookDetail: !replace,
        // 详情页注入的缓存（离线下载/测试用内存缓存）即阅读器的缓存；
        // 生产调用方不传时为 null，阅读器沿用默认的 ChapterCacheStore。
        chapterCache: widget.chapterCache,
      ),
    };
    await _push(page, replace: replace);
  }

  Future<void> _push(Widget page, {bool replace = false}) async {
    if (replace) {
      // 直接进入阅读：顶掉详情页，阅读器返回时回到点书的页面，而不是详情页。
      await Navigator.pushReplacement(
        context,
        MaterialPageRoute<void>(builder: (_) => page),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => page),
      );
    }
    if (mounted) unawaited(_refreshResume());
  }

  /// 本地整本缓存：目录请求失败时用它兜底，让已下载的书仍能离线阅读。
  Future<CachedBook?> _cachedCatalogue() async {
    try {
      return await (widget.chapterCache ?? ChapterCacheStore.instance)
          .cachedBook(_contentId);
    } catch (_) {
      return null;
    }
  }

  /// 离线时提前查一次本地缓存：详情页这条路离线必然失败，不该等目录请求超时
  /// 才把「从缓存阅读」给出来。联网时立即返回，在线路径一次缓存都不查。
  Future<void> _resolveCachedCatalogue(int generation) async {
    if (!_isBook) return;
    final connectivity = await (widget.connectivity ?? currentConnectivity)();
    if (connectivity.online || !mounted || generation != _loadGeneration) {
      return;
    }
    final cached = await _cachedCatalogue();
    if (cached == null || !mounted || generation != _loadGeneration) return;
    setState(() => _cachedBook = cached);
  }

  Future<void> _readCached() async {
    final book = _cachedBook;
    if (book == null) return;
    final opened = await openCachedBook(
      context,
      book: book,
      cache: widget.chapterCache,
      readerStore: widget.readerStore,
    );
    if (!opened && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('缓存已失效，请联网后重试')));
    }
  }
}

/// 点书卡片的统一入口：默认进详情页；用户开了设置 → 阅读 →「点书直达阅读器」
/// 时，详情页加载完目录后自动按上次进度进阅读器（小说），返回时回到点书
/// 的页面。听书/短剧与加载失败时仍停留在详情页。
///
/// [entry] 决定用哪条偏好（issue #103）：书架、阅读历史这类「我的书」入口要显式
/// 传 [BookOpenEntry.shelf]，发现入口用默认值即可。调用方不要再直接
/// `Navigator.push(DetailPage(...))`，否则开关对那个入口不生效。
Future<void> openBookDetail(
  BuildContext context,
  MediaItem item, {
  BookOpenEntry entry = BookOpenEntry.discover,
}) async {
  if (item.kind == 'manga') return;
  // 书旗条目走自己的详情页：它的 bookId 是另一套命名空间，番茄的 DetailPage
  // 会拿这个 id 去查番茄接口，必然查不到。
  if (isShuqiItem(item)) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShuqiDetailPage(
          bookId: item.id,
          initialTitle: item.title,
          initialCover: item.cover,
        ),
      ),
    );
    return;
  }
  final preferences = BookOpenPreferences.instance;
  await preferences.load();
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(
        item: item,
        autoOpenReader: preferences.directReaderFor(entry),
      ),
    ),
  );
}
