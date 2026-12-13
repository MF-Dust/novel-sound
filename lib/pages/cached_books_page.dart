import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_theme.dart';
import '../services/book_txt_export.dart';
import '../services/chapter_cache_store.dart';
import '../services/shuqi_reader_source.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'cached_book_reader.dart';

class CachedBooksPage extends StatefulWidget {
  const CachedBooksPage({super.key});

  @override
  State<CachedBooksPage> createState() => _CachedBooksPageState();
}

class _CachedBooksPageState extends State<CachedBooksPage> {
  final ChapterCacheStore _store = ChapterCacheStore.instance;
  List<CachedBookSummary> _books = [];
  bool _loading = true;
  bool _openingBook = false;
  String? _error;
  int _generation = 0;
  BookTxtExport? _export;
  String? _exportBookId;

  @override
  void initState() {
    super.initState();
    _store.changes.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    _store.changes.removeListener(_reload);
    // 取文阶段离开页面会中止导出；写入阶段由 PopScope 留在页面等待结果。
    _export?.removeListener(_onExportChanged);
    _export?.dispose();
    _export = null;
    super.dispose();
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    try {
      final books = await _store.books();
      if (!mounted || generation != _generation) return;
      setState(() {
        _books = books;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _error = '无法读取缓存';
        });
      }
    }
  }

  Future<void> _clear([CachedBook? book]) async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: book == null ? '清空全部章节缓存' : '删除这本书的缓存',
      message: '只清理缓存正文与目录，阅读历史和排版设置会保留。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _store.clear(bookId: book?.id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('清理失败，请重试')));
      }
    }
  }

  Future<void> _open(CachedBook book) async {
    if (_openingBook) return;
    _openingBook = true;
    try {
      final opened = await openCachedBook(context, book: book, cache: _store);
      // 目录与章节对不上（章节已被逐出）时刷新列表，别让一行点不动又没反馈。
      if (!opened && mounted) await _reload();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法打开缓存，请重试')));
      }
    } finally {
      _openingBook = false;
    }
  }

  Future<List<Chapter>> _loadExportDirectory(String bookId) async {
    final volumes = await ApiClient.instance.directoryChapters(bookId);
    return [for (final volume in volumes) ...volume];
  }

  Future<String> _loadExportChapter(
    CachedBook book,
    Chapter chapter, {
    String? shuqiId,
    required bool Function() isActive,
  }) async {
    if (!isActive()) throw StateError('导出已取消');
    String? cachedBody;
    try {
      final cached = await _store.read(
        bookId: book.id,
        chapterId: chapter.itemId,
      );
      if (cached != null &&
          exportChapterBody(cached, chapterTitle: chapter.title) != null) {
        cachedBody = cached;
      }
    } catch (_) {
      // Damaged or unavailable cache falls back only to its original source.
    }
    // Cache reads may outlive cancellation. Do not start a missing chapter's
    // network request after this export has been cancelled or replaced.
    if (!isActive()) throw StateError('导出已取消');
    if (cachedBody != null) return cachedBody;
    if (shuqiId == null) {
      return ApiClient.instance.contentText(chapter.itemId);
    }
    return loadShuqiChapter(shuqiId, chapter);
  }

  /// Starts one whole-book export at a time. Its row can cancel fetching, but
  /// must wait for the platform result once saving begins.
  void _startExport(CachedBook book) {
    if (_export != null) return;
    final shuqiId = shuqiBookIdFromReaderId(book.id);
    if (book.id.startsWith('shuqi:') && shuqiId == null) {
      _snack('书旗缓存标识无效，请删除后重新缓存');
      return;
    }
    late final BookTxtExport export;
    export = BookTxtExport(
      cachedChapters: book.chapters,
      directoryLoader: shuqiId == null
          ? _loadExportDirectory
          : (_) => loadShuqiDirectory(shuqiId),
      // Both sources reuse only their own readable cache; a fresh TOC includes
      // new chapters, whose requests still pass through ApiClient's funnel.
      chapterLoader: (chapter) => _loadExportChapter(
        book,
        chapter,
        shuqiId: shuqiId,
        isActive: () => identical(_export, export) && export.value.running,
      ),
      sink: const PlatformTxtSink(),
    );
    export.addListener(_onExportChanged);
    _export = export;
    _exportBookId = book.id;
    setState(() {});
    export.start(bookId: book.id, title: book.title);
  }

  void _cancelExport() => _export?.cancel();

  void _onExportChanged() {
    final export = _export;
    if (export == null) return;
    final state = export.value;
    if (!state.running) {
      export.removeListener(_onExportChanged);
      _export = null;
      _exportBookId = null;
      // 不能在自己的 notifyListeners 调用栈里 dispose：那一刻通知列表正在被遍历。
      final message = state.message;
      Future<void>.microtask(export.dispose);
      if (message != null) _snack(message);
    }
    if (mounted) setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  String _sourceLabel(CachedBook book) =>
      book.id.startsWith('shuqi:') ? '书旗' : '番茄';

  Color _deleteColor(AppleBooksPalette palette) =>
      palette.eink ? Colors.black : AppTheme.deleteRed;

  EdgeInsets _listPadding(BuildContext context) {
    final media = MediaQuery.of(context);
    final gutter = responsiveArchiveGutter(media.size.width);
    return EdgeInsets.fromLTRB(
      media.padding.left + gutter,
      12,
      media.padding.right + gutter,
      media.padding.bottom + 32,
    );
  }

  /// Export/delete actions preserve keys and tooltips while adopting Apple
  /// Books tinting and e-ink safety.
  Widget _bookActions(
    CachedBookSummary item,
    AppleBooksPalette palette, {
    required Color deleteColor,
  }) {
    final bookId = item.book.id;
    final progress = _exportBookId == bookId ? _export?.value : null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (progress != null)
          IconButton(
            key: Key('cached_book_export_$bookId'),
            tooltip: progress.writing ? '正在保存文件' : '取消导出',
            onPressed: progress.canCancel ? _cancelExport : null,
            icon: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                value: progress.total == 0 || progress.writing
                    ? null
                    : progress.fraction,
                strokeWidth: 2,
                color: palette.accent,
              ),
            ),
          )
        else
          IconButton(
            key: Key('cached_book_export_$bookId'),
            tooltip: '导出 TXT 文件',
            onPressed: _export == null ? () => _startExport(item.book) : null,
            icon: Icon(
              LucideIcons.download,
              size: 19,
              color: _export == null
                  ? palette.secondaryInk
                  : palette.tertiaryInk,
            ),
          ),
        IconButton(
          tooltip: '删除《${item.book.title}》缓存',
          onPressed: () => _clear(item.book),
          icon: Icon(LucideIcons.trash, size: 19, color: deleteColor),
        ),
      ],
    );
  }

  Widget? _exportProgress(CachedBookSummary item, AppleBooksPalette palette) {
    final bookId = item.book.id;
    final progress = _exportBookId == bookId ? _export?.value : null;
    if (progress == null) return null;
    final key = Key('cached_book_export_progress_$bookId');
    final label = progress.writing
        ? '正在保存文件…'
        : progress.total == 0
        ? '导出中…'
        : '导出 ${progress.completed}/${progress.total} 章';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          label,
          key: key,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: palette.accentText,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }

  Widget _bookLeadingCover(CachedBook book, AppleBooksPalette palette) {
    final cover = book.cover.trim();
    final placeholder = ColoredBox(
      color: palette.secondarySurface,
      child: Center(
        child: Icon(
          LucideIcons.book_open,
          size: 17,
          color: palette.secondaryInk,
        ),
      ),
    );
    return AppleBooksCoverFrame(
      radius: 7,
      elevated: false,
      showSpineCrease: cover.isNotEmpty,
      child: SizedBox(
        width: 38,
        height: 50,
        child: cover.isEmpty
            ? placeholder
            : Image.network(
                cover,
                cacheWidth: (38 * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }

  Widget _cachedBookRow(
    CachedBookSummary item,
    AppleBooksPalette palette,
    Color deleteColor,
  ) {
    final progress = _exportProgress(item, palette);
    return Material(
      key: ValueKey('cached-book-row-${item.book.id}'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _open(item.book),
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 13, 8, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _bookLeadingCover(item.book, palette),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          item.book.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(height: 5),
                        AppText(
                          '${_sourceLabel(item.book)} · '
                          '${item.stats.chapterCount}/'
                          '${item.book.chapters.length} 章'
                          ' · ${formatCacheBytes(item.stats.byteCount)}',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: palette.secondaryInk,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  _bookActions(item, palette, deleteColor: deleteColor),
                ],
              ),
              if (progress != null)
                Padding(
                  padding: const EdgeInsets.only(left: 52),
                  child: progress,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(AppleBooksPalette palette) {
    if (_loading) {
      return Center(child: CircularProgressIndicator(color: palette.accent));
    }
    if (_error case final error?) {
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: _listPadding(context),
            children: [
              AppleBooksGroupedCard(
                radius: AppleBooksShape.cardRadius,
                showDividers: false,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AppText(
                          error,
                          style: TextStyle(
                            fontSize: 14,
                            color: palette.secondaryInk,
                          ),
                        ),
                        const SizedBox(height: 14),
                        FilledButton(
                          onPressed: _reload,
                          style: FilledButton.styleFrom(
                            backgroundColor: palette.ctaFill,
                            foregroundColor: palette.ctaOnFill,
                            elevation: 0,
                            minimumSize: const Size(96, 40),
                            shape: AppleBooksShape.superellipse(
                              AppleBooksShape.pillRadius,
                            ),
                          ),
                          child: const AppText(
                            '重试',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final count = _books.fold(0, (sum, item) => sum + item.stats.chapterCount);
    final bytes = _books.fold(0, (sum, item) => sum + item.stats.byteCount);
    final deleteColor = _deleteColor(palette);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          key: const ValueKey('cached-books-scroll'),
          padding: _listPadding(context),
          children: [
            AppleBooksSectionHeader(
              title: '本地存储',
              subtitle: _books.isEmpty
                  ? '已缓存正文与插图可离线阅读。清理缓存不会移出书架，也不会删除阅读进度。'
                  : '已缓存 ${_books.length} 本 · 共 $count 章 · '
                        '${formatCacheBytes(bytes)}',
            ),
            if (_books.isNotEmpty) ...[
              const SizedBox(height: 8),
              AppText(
                '已缓存正文与插图可离线阅读。清理缓存不会移出书架，也不会删除阅读进度。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.55,
                  color: palette.secondaryInk,
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (_books.isEmpty)
              AppleBooksGroupedCard(
                radius: AppleBooksShape.cardRadius,
                showDividers: false,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 28,
                    ),
                    child: Column(
                      children: [
                        Icon(
                          LucideIcons.book_open,
                          size: 34,
                          color: palette.secondaryInk,
                        ),
                        const SizedBox(height: 12),
                        AppText(
                          '暂无缓存章节',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: palette.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        AppText(
                          '阅读小说后会自动保存，详情页「下载」会保存整本；下载的章节不会被自动清理。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.55,
                            color: palette.secondaryInk,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            else
              AppleBooksGroupedCard(
                radius: AppleBooksShape.cardRadius,
                dividerIndent: 68,
                children: [
                  for (final item in _books)
                    _cachedBookRow(item, palette, deleteColor),
                ],
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final writing = _export?.value.writing == true;
    final hairline = palette.eink ? 1.0 : 0.5;
    return PopScope(
      canPop: !writing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _export?.value.writing == true) {
          _snack('正在保存文件，请稍候');
        }
      },
      child: Scaffold(
        backgroundColor: palette.groupedCanvas,
        appBar: AppBar(
          backgroundColor: palette.groupedCanvas,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: true,
          leadingWidth: 56,
          automaticallyImplyLeading: false,
          leading: Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Center(
              child: HomeBackButton(
                onPressed: writing ? null : () => Navigator.maybePop(context),
              ),
            ),
          ),
          title: AppText(
            '小说离线缓存',
            style: TextStyle(
              color: palette.ink,
              fontSize: 17,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.2,
            ),
          ),
          actions: [
            IconButton(
              tooltip: '清空全部缓存',
              onPressed: _books.isEmpty ? null : () => _clear(),
              icon: Icon(
                CupertinoIcons.trash,
                size: 20,
                color: _books.isEmpty ? palette.tertiaryInk : palette.ink,
              ),
            ),
            const SizedBox(width: 4),
          ],
          bottom: PreferredSize(
            preferredSize: Size.fromHeight(hairline),
            child: Divider(
              height: hairline,
              thickness: hairline,
              color: palette.separator,
            ),
          ),
        ),
        body: _body(palette),
      ),
    );
  }
}
