import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable, setEquals;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:pull_down_button/pull_down_button.dart';

import '../models/media_item.dart';
import '../services/fanqie_account_service.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/settings/settings_widgets.dart'
    show showSettingsConfirmDialog;
import '../models/shelf_categories.dart';
import '../models/shelf_identity.dart';
import '../models/shelf_view_state.dart';
import '../services/app_log.dart';
import '../services/book_open_preferences.dart';
import '../services/book_updates.dart';
import '../services/chapter_cache_store.dart';
import '../services/shell_visibility.dart';
import '../services/connectivity_status.dart';
import '../services/desktop_platform.dart';
import '../services/imported_book_store.dart';
import '../services/haptic_preferences.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/shelf_group_store.dart';
import '../services/shelf_projection.dart';
import '../services/shelf_store.dart';
import '../services/shelf_view_store.dart';
import '../services/update_check_gate.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/shelf/book_collection_tiles.dart';
import '../widgets/shelf/shelf_collection_view.dart';
import '../widgets/shelf/shelf_empty.dart';
import '../widgets/shelf/shelf_groups_sheet.dart';
import '../widgets/shelf/shelf_performance_scope.dart';
import '../widgets/tab_swipe_area.dart';
import '../widgets/wenku/archive_shelf.dart';
import '../widgets/wenku/book_collection_layout.dart';
import '../widgets/wenku/shelf_options_sheet.dart';
import '../widgets/wenku/shelf_toolbar.dart';
import '../widgets/wenku/src/app_text.dart';
import '../widgets/wenku/src/archive_shelf_entry.dart';
import '../widgets/wenku/src/dock_layout.dart';
import '../widgets/wenku/wenku_loading.dart';
import '../widgets/wenku/wenku_overlay.dart';
import '../widgets/wenku/wenku_reveal.dart';
import 'cached_book_reader.dart';
import 'cached_books_page.dart';
import 'detail_page.dart';
import 'search_page.dart';

part 'library_page_actions.dart';
part 'library_shelf_chrome.dart';
part 'library_shelf_entry.dart';
part 'library_shelf_views.dart';
part 'library_shelf_widgets.dart';

/// 顶栏一级 tab 的官方文案（书架 / 浏览历史）。
const _tabTitles = ['书架', '浏览历史'];

/// 一次批量更新探测覆盖的书数：官方 `bookapi/multi-detail` 的单批上限。
const int _updateProbeBatchSize = 100;

/// 书架页（两 tab）。
///
/// 档案版式、排序、阅读状态、来源、分类、宫格密度与立体书架参数来自
/// [ShelfViewStore]；分组来自 [ShelfGroupStore]；排序/筛选由
/// [ShelfProjection] 完成。视觉按上游 1:1（WenkuPage / ShelfToolbar /
/// ArchiveFileCarousel / ShelfNovelRow / ShelfBookGridTile / showJellySheet /
/// GlassMenuAnchor），fqapp 专有行为（长按编辑、多选移出与撤销、历史删除
/// 确认、续读分流、离线直读、更新检测、本地导入、下拉刷新、编辑态拦截返回、
/// 隐藏 tab 不重建）全部保留。
class LibraryPage extends StatefulWidget {
  /// 空书架上的「去书城找书」要切到首页 tab；由 RootShell 注入，测试里可以为
  /// 空，此时按钮不响应。
  final VoidCallback? onBrowse;

  final ReaderStore? readerStore;
  final Future<ConnectivityView> Function()? connectivity;
  final BookDirectoryLoader? directoryLoader;

  /// 本页在壳层里的下标，用来判断 [shellVisibleTab] 是否指向自己。
  ///
  /// 独立页面/测试把它设成宿主的下标即可；默认按主壳层的顺序取 1。
  final int shellIndex;

  const LibraryPage({
    super.key,
    this.onBrowse,
    this.readerStore,
    this.connectivity,
    this.directoryLoader,
    this.shellIndex = 1,
  });

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

/// 书架页状态的共享字段与生命周期。拆出去的动作 / 页头 / 内容区 mixin
/// （library_page_actions.dart、library_shelf_chrome.dart、
/// library_shelf_views.dart）都 `on` 这个 mixin，从而共用同一份状态。
mixin _LibraryPageStateBase on State<LibraryPage>, WidgetsBindingObserver {
  bool get _reduceMotion => MediaQuery.disableAnimationsOf(context);

  int _tab = 0;
  bool _editing = false;
  bool _importingBook = false;
  bool _openingBook = false;
  bool _assigningCategory = false;
  final Set<String> _selected = {};
  // Selection changes alone don't need a page rebuild. Mode and data
  // changes already rebuild the page and reconcile the selected keys.
  final _selectionRevision = ValueNotifier<int>(0);
  int _todayMinutes = 0;
  List<_ShelfEntry> _shelf = const [];
  List<_ShelfEntry> _browseHistory = const [];

  /// 书架 tab 的媒介类型筛选:null 全部 / book 小说 / audio 听书。
  String? _shelfKindFilter;
  bool _visible = false;
  final Map<String, int> _latestChapterCounts = {};
  final _updateChecks = UpdateCheckGate();

  /// 离线缓存扫描结果（源限定键，如 `book:123`）。扫描完成前「已缓存」
  /// 来源筛选不匹配任何行，页面显示「正在检查离线缓存…」；扫描失败时
  /// 保持未完成并显示「离线缓存暂不可用」。
  Set<String> _cachedContentKeys = const {};
  bool _cacheScanComplete = false;
  bool _cacheScanFailed = false;
  Future<void>? _cacheScan;

  /// 立体书架只在首次出现时播放入场；切 tab / 隐藏后回来不重播。
  bool _carouselEntrancePlayed = false;

  /// 最近一次宫格几何，供视图弹层的密度预览使用。
  BookGridViewport? _gridViewport;

  late final Listenable _historyChanges;
  late final Listenable _readTimeChanges;
  late final ValueListenable<int> _shelfChanges;
  late final Listenable _viewChanges;
  late final ValueListenable<int> _groupChanges;
  late final ValueListenable<int> _chapterCacheChanges;
  int _cacheScanGeneration = 0;
  bool _cacheScanDirty = false;

  /// 立体书架宽屏信息栏的按钮文案取决于「书架点书直达阅读器」偏好。
  /// 页面必须在冷启动时加载它并跟随变化，否则用户关掉开关后仍显示
  /// 「继续阅读 / 开始阅读」（design §2.5：传实际值）。
  late final ValueNotifier<bool> _shelfDirectReader;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    shellVisibleTab.addListener(_onShellVisibility);
    _historyChanges = LibraryStore.instance.historyListenable
      ..addListener(_storeChanged);
    _readTimeChanges = LibraryStore.instance.readTimeListenable
      ..addListener(_readTimeChanged);
    _shelfChanges = ShelfStore.instance.listenable..addListener(_storeChanged);
    _viewChanges = ShelfViewStore.instance..addListener(_presentationChanged);
    _groupChanges = ShelfGroupStore.instance.listenable
      ..addListener(_presentationChanged);
    _chapterCacheChanges = ChapterCacheStore.instance.changes
      ..addListener(_onCacheChanged);
    _shelfDirectReader = BookOpenPreferences.instance.shelfDirectReader
      ..addListener(_presentationChanged);
    unawaited(BookOpenPreferences.instance.load());
    unawaited(_loadViewPreferences());
    unawaited(_scanCache());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 可见性由壳层的 [shellVisibleTab] 通知，不再读 `TickerMode`：后者会让
    // 整页在每次底部切页时 `didChangeDependencies` → 重建。
    final shown = shellVisibleTab.value;
    _applyVisibility(shown == null || shown == widget.shellIndex);
  }

  /// 壳层切走/切回：只补数据与刷新，不触发整页重建。
  ///
  /// 桌面/移动端切壳时 `LazyIndexedStack.dispose` 会在树锁定期间同步将
  /// [shellVisibleTab] 置空，此时必须延迟到帧末再应用，避免
  /// `setState() or markNeedsBuild() called when widget tree was locked`。
  void _onShellVisibility() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final shown = shellVisibleTab.value;
        _applyVisibility(shown == null || shown == widget.shellIndex);
      });
      return;
    }
    final shown = shellVisibleTab.value;
    _applyVisibility(shown == null || shown == widget.shellIndex);
  }

  void _applyVisibility(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    // Catch up once when returning from another tab or an opaque route.
    if (visible) {
      _load();
      unawaited(_refreshUpdates());
      if (!_cacheScanComplete) unawaited(_scanCache());
    }
  }

  /// Later cache writes/clears invalidate the initial snapshot while visible.
  void _onCacheChanged() {
    if (!_visible) return;
    _cacheScanComplete = false;
    _cacheScanDirty = true;
    _cacheScanGeneration++;
    unawaited(_scanCache());
  }

  /// Retained pages stay off the rebuild path while hidden: a write only marks
  /// them dirty and the snapshot is reloaded on the next visit.
  void _storeChanged() {
    if (_visible) _load();
  }

  // Grouping, layout and open preferences are read during build. No library
  // data changed, so don't reload and sort the shelf and history here.
  void _presentationChanged() {
    if (_visible && mounted) setState(() {});
  }

  void _readTimeChanged() {
    if (!_visible) return;
    final minutes = _todayReadMinutes();
    if (_todayMinutes != minutes) setState(() => _todayMinutes = minutes);
  }

  Future<void> _loadViewPreferences() async {
    try {
      await ShelfViewStore.instance.load();
    } catch (_) {
      // ShelfViewStore.load keeps defaults and marks itself loaded.
    }
    _presentationChanged();
  }

  /// 一次扫描得到「已缓存」来源筛选需要的源限定键。扫描失败保持未完成，
  /// 页面显示「离线缓存暂不可用」，绝不把未扫描当成「没缓存」。
  Future<void> _scanCache() =>
      _cacheScan ??= _runCacheScan().whenComplete(() => _cacheScan = null);

  Future<void> _runCacheScan() async {
    while (true) {
      final generation = ++_cacheScanGeneration;
      if (mounted && _cacheScanFailed) {
        setState(() => _cacheScanFailed = false);
      }
      try {
        final books = await ChapterCacheStore.instance.books();
        if (!mounted) return;
        if (generation != _cacheScanGeneration) {
          if (_cacheScanDirty) {
            _cacheScanDirty = false;
            continue;
          }
          return;
        }
        _cachedContentKeys = {
          for (final summary in books)
            ShelfIdentity.contentKeyFor('book', summary.book.id),
        };
        _cacheScanComplete = true;
        // Rebuild the rows: `cached` is folded into each entry at load time.
        _load();
      } catch (error, stack) {
        if (!mounted) return;
        if (generation != _cacheScanGeneration) {
          if (_cacheScanDirty) {
            _cacheScanDirty = false;
            continue;
          }
          return;
        }
        AppLog.w('shelf', '离线缓存扫描失败', error: error, stack: stack);
        setState(() => _cacheScanFailed = true);
        return;
      }
      if (!_cacheScanDirty) return;
      _cacheScanDirty = false;
    }
  }

  /// 可见 / 回前台的重查走最短间隔；下拉刷新用 `force: true` 绕过。
  Future<void> _refreshUpdates({bool force = false}) => _updateChecks.run(
    _checkUpdates,
    interval: const Duration(minutes: 10),
    force: force,
  );

  Future<void> _checkUpdates() async {
    final cache = ChapterCacheStore.instance;
    // 更新检测只处理番茄小说：本地导入没有上游目录。
    final books = [
      for (final entry in _shelf)
        if (entry.item.kind == 'book' &&
            !ImportedBookStore.isLocalBookId(entry.item.id))
          entry.item,
    ];
    var changed = false;
    for (final item in books) {
      final key = ShelfIdentity.contentKeyOf(item);
      try {
        final book = await cache.savedCatalogue(item.id);
        if (!mounted) return;
        if (book != null &&
            book.chapters.length > (_latestChapterCounts[key] ?? 0)) {
          _latestChapterCounts[key] = book.chapters.length;
          changed = true;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    // 本地缓存扫描不需要网络：先发现的变化马上刷新，不跟着整轮网络探测等。
    if (changed && _visible) {
      _load();
      changed = false;
    }
    final network = await (widget.connectivity ?? probeConnectivity)();
    if (network?.online == true) {
      // 官方批量详情：100 本一个请求，替代「每本一次 detail」的 N+1。
      changed |= await _probeUpdatesBatch(books);
    }
    // One rebuild for the whole sweep instead of one per batch.
    if (!mounted) return;
    if (changed && _visible) _load();
  }

  /// 批量探测：一轮 `bookapi/multi-detail` 拿回 100 本的总章数。
  ///
  /// 抓包里官方书架就是这么做的（14 次批量详情支撑整页列表），比逐本打
  /// `/detail` 少两个数量级的请求；单批失败直接跳过这一批。旧核心没有批量
  /// 路由时由 [loadBookUpdateSnapshots] 退回逐本，保持原有更新检测可用。
  Future<bool> _probeUpdatesBatch(List<MediaItem> books) async {
    var changed = false;
    for (var start = 0; start < books.length; start += _updateProbeBatchSize) {
      if (!mounted || !_visible) break;
      final batch = books
          .skip(start)
          .take(_updateProbeBatchSize)
          .toList(growable: false);
      final Map<String, BookUpdateSnapshot> snapshots;
      try {
        snapshots = await loadBookUpdateSnapshots([
          for (final item in batch) item.id,
        ]);
      } catch (_) {
        // 整批失败不影响其它批次，也不阻塞书架渲染。
        continue;
      }
      if (!mounted) break;
      for (final item in batch) {
        final snap = snapshots[item.id];
        if (snap == null) continue;
        final missingMeta =
            item.title.trim().isEmpty ||
            item.title == '未知作品' ||
            item.cover.trim().isEmpty ||
            item.author.trim().isEmpty;
        if (missingMeta) {
          unawaited(
            ShelfStore.instance.backfillMetadata(
              item,
              title: snap.title,
              cover: snap.cover,
              author: snap.author,
            ),
          );
        }
        if (snap.chapterCount <= 0) continue;
        changed |= _applyChapterCount(item, snap.chapterCount);
      }
      // 把解码与落库的 CPU 让回 UI 线程。
      await Future<void>.delayed(Duration.zero);
    }
    return changed;
  }

  bool _applyChapterCount(MediaItem item, int count) {
    final key = ShelfIdentity.contentKeyOf(item);
    final changed = _latestChapterCounts[key] != count;
    _latestChapterCounts[key] = count;
    return changed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_visible && state == AppLifecycleState.resumed) {
      unawaited(_refreshUpdates());
    }
  }

  void _load() {
    if (!mounted) return;
    final history = LibraryStore.instance.historySnapshot();
    final byIdentity = <String, Map<String, dynamic>>{
      for (final entry in history)
        ShelfIdentity.contentKeyFor(
          entry['kind']?.toString() ?? 'book',
          historyContentId(entry),
        ): entry,
    };
    setState(() {
      _shelf = _shelfEntries(ShelfStore.instance.records(), byIdentity);
      final overrides = {
        for (final row in _shelf) row.contentKey: row.finishedOverride,
      };
      _browseHistory = [
        for (final entry in history)
          if (entry['kind'] != 'manga' &&
              !isVideoKind(entry['kind']?.toString() ?? ''))
            _ShelfEntry.fromHistory(entry, overrides),
      ];
      // 选中集合随数据回真：条目在别处被移出 / 删除后，它的键不该继续占着
      // 「已选择 N 本」，也不该把全选判定带偏。
      if (_selected.isNotEmpty) {
        final available = {
          for (final entry in _tab == 1 ? _browseHistory : _shelf)
            entry.selectionKey,
        };
        _selected.removeWhere((key) => !available.contains(key));
      }
      _todayMinutes = _todayReadMinutes();
    });
  }

  /// 书架条目（关联阅读历史取进度/时间），按 contentKey 关联历史，避免
  /// 同数字 id 的不同来源互相串进度（design D-M6）。
  List<_ShelfEntry> _shelfEntries(
    List<ShelfRecord> records,
    Map<String, Map<String, dynamic>> byIdentity,
  ) {
    final entries = <_ShelfEntry>[];
    for (final record in records) {
      final item = record.item;
      if (item.kind == 'manga' || isVideoKind(item.kind)) continue;
      final key = ShelfIdentity.contentKeyOf(item);
      entries.add(
        _ShelfEntry.fromRecord(
          record,
          byIdentity[key],
          contentKey: key,
          latestChapterCount: _latestChapterCounts[key],
          cached:
              _cacheScanComplete &&
              item.kind == 'book' &&
              _cachedContentKeys.contains(key),
        ),
      );
    }
    return entries;
  }

  int _todayReadMinutes() =>
      LibraryStore.instance.readMinutesOn(DateTime.now());

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    shellVisibleTab.removeListener(_onShellVisibility);
    _historyChanges.removeListener(_storeChanged);
    _readTimeChanges.removeListener(_readTimeChanged);
    _shelfChanges.removeListener(_storeChanged);
    _viewChanges.removeListener(_presentationChanged);
    _groupChanges.removeListener(_presentationChanged);
    _chapterCacheChanges.removeListener(_onCacheChanged);
    _shelfDirectReader.removeListener(_presentationChanged);
    _selectionRevision.dispose();
    super.dispose();
  }
}

/// 书架页状态：共享字段与生命周期在 [_LibraryPageStateBase]，动作 / 页头 /
/// 内容区分别由三个 part 文件里的 mixin 提供；这里只留 build。
class _LibraryPageState extends State<LibraryPage>
    with
        WidgetsBindingObserver,
        _LibraryPageStateBase,
        _LibraryPageActions,
        _LibraryShelfChrome,
        _LibraryShelfViews {
  @override
  Widget build(BuildContext context) {
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final palette = AppleBooksPalette.of(context);
    final archiveContent = ShelfPerformanceScope(
      shelf3d: ShelfViewStore.instance.state.shelf3d,
      child: Column(
        children: [
          if (inDesktopFrame)
            _desktopArchiveHeader(context)
          else
            _mobileArchiveHeader(context),
          Expanded(
            child: TabSwipeArea(
              index: _tab,
              count: _tabTitles.length,
              onSelect: _selectTab,
              // 编辑态里横向拖动留给列表自身（多选/滑动删除的起手）。
              enabled: !_editing,
              child: RefreshIndicator(
                onRefresh: () async {
                  await _refreshUpdates(force: true);
                  // 下拉刷新顺带拉一次番茄账号，对齐官方：
                  // 书架页下拉就是把云端进度取回来。
                  await FanqieAccountService.instance.sync();
                },
                child: _content(context),
              ),
            ),
          ),
        ],
      ),
    );
    return PopScope<Object?>(
      // 编辑态拦下系统返回 / 侧滑：先退出编辑态，而不是把整页 pop 掉。
      // 书架页是 RootShell 保活容器（移动端 Stack+Offstage / 桌面
      // LazyIndexedStack）的一个 child、不是独立路由，
      // 不拦的话返回事件会一路冒泡到根路由 —— 表现就是「侧滑直接退出应用」。
      canPop: !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _editing) _exitEdit();
      },
      child: Scaffold(
        backgroundColor: palette.canvas,
        bottomNavigationBar: _editing
            ? ListenableBuilder(
                listenable: _selectionRevision,
                builder: (context, _) => _editBottomBar(context),
              )
            : null,
        body: inDesktopFrame
            ? archiveContent
            : SafeArea(bottom: false, child: archiveContent),
      ),
    );
  }
}
