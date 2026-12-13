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

part 'detail/detail_desktop_workspace.dart';
part 'detail/detail_phone_layout.dart';
part 'detail/detail_page_actions.dart';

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

/// 打开结果卡片：作者进入作者页，作品默认进详情页；开启“点书直达阅读器”后，
/// 详情页加载完目录会按上次进度进阅读器（小说），返回时回到原列表。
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
  if (item.kind == 'author') {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AuthorPage(authorId: item.id, fallbackName: item.title),
      ),
    );
    return;
  }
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
