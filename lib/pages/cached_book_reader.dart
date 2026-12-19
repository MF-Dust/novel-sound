import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/book_updates.dart';
import '../services/chapter_cache_store.dart';
import '../services/connectivity_status.dart';
import '../services/imported_book_store.dart';
import '../services/library_store.dart';
import '../services/reader_history.dart';
import 'reader_page.dart';

/// 最近读过且本地还留着目录时直接续读，不等待详情页或网络探测。
///
/// 上次读到的章节正文也必须仍在缓存。
Future<bool> openRecentBook(
  BuildContext context,
  MediaItem item, {
  ChapterCache? cache,
  ReaderStore? readerStore,
  BookDirectoryLoader? directoryLoader,
}) async {
  final kind = item.kind;
  if (kind != 'book' || item.id.isEmpty) return false;
  final readerId = item.id;
  final store = cache ?? ChapterCacheStore.instance;
  final historyStore = readerStore ?? LibraryStore.instance;
  CachedBook? book;
  int? index;
  try {
    final saved = await ReaderHistory(historyStore).load(readerId);
    if (saved == null || (saved['kind'] != null && saved['kind'] != kind)) {
      return false;
    }
    book = await store.cachedBook(readerId);
    if (book == null) return false;
    index = resumeEpisodeIndex({
      ...saved,
      if (saved['chapterId'] != null)
        'chapterId': saved['chapterId'].toString(),
    }, book.chapters);
    if (index == null) return false;
    if (!(await store.cachedChapterIds(
      readerId,
    )).contains(book.chapters[index].itemId)) {
      return false;
    }
  } catch (_) {
    // 缓存或历史不可用时，交给原有加载和重试入口。
    return false;
  }
  if (!context.mounted) return false;
  final cachedBook = book;
  final startIndex = index;
  final title = item.title.isNotEmpty ? item.title : cachedBook.title;
  final cover = item.cover.isNotEmpty ? item.cover : cachedBook.cover;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _RecentBookReader(
        book: CachedBook(
          id: readerId,
          title: title,
          cover: cover,
          chapters: cachedBook.chapters,
        ),
        startIndex: startIndex,
        cache: cache,
        readerStore: historyStore,
        item: item,
        // 注入缓存的调用方自带数据，仅显式提供 loader 时联网。
        directoryLoader:
            directoryLoader ?? (cache == null ? loadBookDirectory : null),
      ),
    ),
  );
  return true;
}

/// 先显示缓存正文，目录更新不阻塞开书，也不重建阅读器的 State。
class _RecentBookReader extends StatefulWidget {
  final CachedBook book;
  final int startIndex;
  final ChapterCache? cache;
  final ReaderStore readerStore;
  final MediaItem item;
  final BookDirectoryLoader? directoryLoader;

  const _RecentBookReader({
    required this.book,
    required this.startIndex,
    required this.cache,
    required this.readerStore,
    required this.item,
    required this.directoryLoader,
  });

  @override
  State<_RecentBookReader> createState() => _RecentBookReaderState();
}

class _RecentBookReaderState extends State<_RecentBookReader>
    with WidgetsBindingObserver {
  late List<Chapter> _chapters = widget.book.chapters;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final loader = widget.directoryLoader;
    if (loader == null || _refreshing) return;
    _refreshing = true;
    try {
      final chapters = await loader(widget.book.id);
      if (mounted && chapters.isNotEmpty) {
        setState(() => _chapters = chapters);
      }
    } catch (_) {
      // 更新检测失败不影响缓存阅读，下次回到前台重试。
    } finally {
      _refreshing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ReaderPage(
    bookId: widget.book.id,
    title: widget.book.title,
    cover: widget.book.cover,
    chapters: _chapters,
    startIndex: widget.startIndex,
    chapterCache: widget.cache,
    readerStore: widget.readerStore,
    shelfItem: widget.item,
  );
}

/// 用本地缓存直接起阅读器，全程不碰网络。
///
/// 官方客户端从书架、下载列表点书就是直接进阅读器（`ReaderBundleBuilder`），
/// 中间没有那个要联网取目录的页面——离线时「下载了却读不了」正是那个中间页
/// 造成的。这里把同一套逻辑收在一处，离线缓存页、书架、详情页兜底共用，
/// 免得三处各写一遍再各自走样。
///
/// 返回 false 表示这本书没有可读的缓存章节（或缓存章节都不在目录里），
/// 调用方应回退到联网路径。
///
/// Note: 离线续读入口的取舍、以及为何联网时不抢在详情页前面 — 见
/// .agents/notes/implemented/feature/2026-10-10-offline-resume-entry.md
Future<bool> openCachedBook(
  BuildContext context, {
  required CachedBook book,
  ChapterCache? cache,
  ReaderStore? readerStore,
  MediaItem? shelfItem,
}) async {
  final store = cache ?? ChapterCacheStore.instance;
  final historyStore = readerStore ?? LibraryStore.instance;
  final cached = await store.cachedChapterIds(book.id);
  if (cached.isEmpty || !context.mounted) return false;
  Map<String, dynamic>? saved;
  try {
    saved = await ReaderHistory(historyStore).load(book.id);
  } catch (_) {
    // An unavailable history store must not block cached chapters.
  }
  if (!context.mounted) return false;
  final index = cachedStartIndex(book, cached, saved);
  if (index < 0) return false;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: book.id,
        title: book.title,
        cover: book.cover,
        chapters: book.chapters,
        startIndex: index,
        // 注入缓存即声明「调用方自带数据」：阅读页据此不再为段评/目录去联网
        // （见 ReaderPage._loadIdeas），这正是离线可读的前提。
        chapterCache: store,
        readerStore: historyStore,
        shelfItem: shelfItem,
      ),
    ),
  );
  return true;
}

/// Opens a locally imported TXT/EPUB book directly in the reader.
///
/// Local books have no remote catalogue or detail page. History, statistics,
/// home continue-reading and browsing-history entries all converge here so a
/// removed shelf entry stays readable while its imported files remain on disk.
///
/// Returns false when the imported files are missing or unreadable.
Future<bool> openLocalBook(
  BuildContext context,
  MediaItem item, {
  ReaderStore? readerStore,
}) async {
  if (!ImportedBookStore.isLocalBookId(item.id)) return false;
  final store = ImportedBookStore.instance;
  ImportedBook? loaded;
  try {
    loaded = await store.book(item.id);
  } catch (_) {
    loaded = null;
  }
  if (!context.mounted) return false;
  if (loaded == null || loaded.chapters.isEmpty) return false;
  final book = loaded;
  final historyStore = readerStore ?? LibraryStore.instance;
  Map<String, dynamic>? saved;
  try {
    saved = await ReaderHistory(historyStore).load(book.id);
  } catch (_) {
    // An unavailable history store must not block the local files.
  }
  if (!context.mounted) return false;
  final startIndex = resumeEpisodeIndex(saved, book.chapters) ?? 0;
  await Navigator.push<void>(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ReaderPage(
        bookId: book.id,
        title: book.title,
        chapters: book.chapters,
        startIndex: startIndex,
        localOnly: true,
        readerStore: historyStore,
        chapterLoader: (chapter) => store.chapterText(book.id, chapter.itemId),
      ),
    ),
  );
  return true;
}

/// 书架点书的离线取舍：只有小说、无网、且本地确实有缓存章节时，才返回可以直读
/// 的那本书；返回 null 表示调用方应照旧走详情页（联网路径）。
///
/// 联网时不抢在详情页前面，是为了不把段评、章节目录预览这些联网能力悄悄降级。
Future<CachedBook?> cachedBookForOfflineOpen(
  MediaItem item, {
  required ChapterCache cache,
  required ConnectivityView connectivity,
}) async {
  if (item.kind != 'book' || item.id.isEmpty || connectivity.online) {
    return null;
  }
  CachedBook? catalogue;
  try {
    catalogue = await cache.cachedBook(item.id);
  } catch (_) {
    // 缓存读不出来就照旧走详情页，别把用户卡在书架上。
    return null;
  }
  if (catalogue == null) return null;
  // 目录被清掉时 store 只能用 bookId 兜底标题，书架上现成的书名/封面更准。
  return CachedBook(
    id: catalogue.id,
    title: item.title.isNotEmpty ? item.title : catalogue.title,
    cover: item.cover.isNotEmpty ? item.cover : catalogue.cover,
    chapters: catalogue.chapters,
  );
}

/// 离线续读的起读下标：先认上次读到的那一章，再退到阅读进度，最后退到目录里
/// 第一个有缓存的章节。返回 -1 表示缓存章节一个都不在目录里。
int cachedStartIndex(
  CachedBook book,
  Set<String> cached,
  Map<String, dynamic>? saved,
) {
  if (book.chapters.isEmpty) return -1;
  var index = book.chapters.indexWhere(
    (chapter) => chapter.itemId == saved?['chapterId']?.toString(),
  );
  if (saved?['fanqieImported'] == true &&
      saved?['chapterId'] != null &&
      (index < 0 || !cached.contains(book.chapters[index].itemId))) {
    // A different cached chapter must not silently replace an imported anchor.
    return -1;
  }
  if (index < 0) {
    final episode = num.tryParse(saved?['episode']?.toString() ?? '');
    index = (episode != null && episode.isFinite ? episode.toInt() : 0).clamp(
      0,
      book.chapters.length - 1,
    );
  }
  if (!cached.contains(book.chapters[index].itemId)) {
    index = book.chapters.indexWhere(
      (chapter) => cached.contains(chapter.itemId),
    );
  }
  return index;
}
