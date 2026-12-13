import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../models/shuqi_book.dart';
import '../services/api_client.dart';
import '../services/library_store.dart';
import '../services/reader_history.dart';
import '../services/shuqi_reader_source.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/detail/detail_archive.dart';
import '../widgets/detail/detail_states.dart';
import '../widgets/detail/detail_style.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'reader_page.dart';

/// 书旗书籍详情 + 目录。
///
/// 书旗只读取上游内容，支持加入本机书架与阅读进度，不提供手动下载入口。
/// 阅读器以 `localOnly: true` 打开，使用书旗正文加载器，并以 `shuqi:` 作用域
/// 复用磁盘章节缓存；本机历史使用相同作用域，阅读时长仍不计入统计。
///
/// 书旗 bookId 与番茄同为纯数字，所以在阅读器里加 `shuqi:` 前缀，避免两套 id
/// 在同一条进度/缓存键上相撞。
class ShuqiDetailPage extends StatefulWidget {
  final String bookId;

  /// 搜索结果带过来的标题/封面，只用于首屏占位，加载完成后以详情为准。
  final String initialTitle;
  final String initialCover;

  final ReaderStore? readerStore;
  final ChapterTextLoader? chapterLoader;

  const ShuqiDetailPage({
    super.key,
    required this.bookId,
    this.initialTitle = '',
    this.initialCover = '',
    this.readerStore,
    this.chapterLoader,
  });

  @override
  State<ShuqiDetailPage> createState() => _ShuqiDetailPageState();
}

class _ShuqiDetailPageState extends State<ShuqiDetailPage> {
  ShuqiBook? _book;
  ShuqiToc? _toc;
  bool _loading = true;
  String? _error;

  /// 目录的加载/错误状态独立于详情：目录失败时详情照常展示。
  bool _tocLoading = true;
  String? _tocError;
  Map<String, dynamic>? _savedHistory;

  ReaderStore get _readerStore => widget.readerStore ?? LibraryStore.instance;

  int? get _resumeIndex =>
      resumeEpisodeIndex(_savedHistory, _toc?.toReaderChapters() ?? const []);

  String get _readLabel => _resumeIndex == null ? '开始阅读' : '继续阅读';

  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _tocLoading = true;
      _tocError = null;
    });
    // 详情与目录互不依赖，并行发出：目录首次可能是一次整本 H5 页。
    await Future.wait([_loadBook(), _loadToc(), _loadHistory()]);
  }

  Future<void> _loadHistory() async {
    Map<String, dynamic>? saved;
    try {
      saved = await ReaderHistory(
        _readerStore,
      ).load(shuqiReaderId(widget.bookId));
      if (saved?['kind'] != null && saved?['kind'] != 'book') saved = null;
    } catch (_) {
      // An unavailable history store must not prevent online reading.
    }
    if (mounted) setState(() => _savedHistory = saved);
  }

  Future<void> _openReading() async {
    // Wait for the previous reader's saves, including an exit immediately
    // followed by reopening. Explicit catalogue choices bypass this index.
    await _loadHistory();
    if (mounted) await _openChapter(_resumeIndex ?? 0);
  }

  Future<void> _loadBook() async {
    try {
      final payload = await ApiClient.instance.shuqiBook(widget.bookId);
      if (!mounted) return;
      final detail = payload['data'];
      setState(() {
        _book = detail is Map
            ? ShuqiBook.fromJson(Map<String, dynamic>.from(detail))
            : null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = userFacingError(error);
        _loading = false;
      });
    }
  }

  Future<void> _loadToc() async {
    setState(() {
      _tocLoading = true;
      _tocError = null;
    });
    try {
      final payload = await ApiClient.instance.shuqiToc(widget.bookId);
      if (!mounted) return;
      final toc = payload['data'];
      setState(() {
        _toc = ShuqiToc.fromJson(
          toc is Map ? Map<String, dynamic>.from(toc) : null,
        );
        _tocLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _tocError = userFacingError(error);
        _tocLoading = false;
      });
    }
  }

  Future<void> _openChapter(int index) async {
    final book = _book;
    final toc = _toc;
    if (book == null || toc == null || toc.chapters.isEmpty) return;
    final start = index < 0 ? 0 : (index >= toc.chapters.length ? 0 : index);
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          bookId: shuqiReaderId(widget.bookId),
          title: book.name,
          cover: book.coverUrl,
          shelfItem: book.toMediaItem(),
          chapters: toc.toReaderChapters(),
          startIndex: start,
          localOnly: true,
          // `localOnly` 关闭番茄在线功能，不禁止书旗独立作用域的自动缓存。
          readerStore: _readerStore,
          chapterLoader:
              widget.chapterLoader ??
              (chapter) => loadShuqiChapter(widget.bookId, chapter),
        ),
      ),
    );
    if (mounted) await _loadHistory();
  }

  String get _title => _book?.name.isNotEmpty == true
      ? _book!.name
      : (widget.initialTitle.isEmpty ? '书旗' : widget.initialTitle);

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        leadingWidth: 56,
        automaticallyImplyLeading: false,
        leading: const Padding(
          padding: EdgeInsets.only(left: 10),
          child: Center(child: HomeBackButton()),
        ),
        title: AppText(
          '书籍详情',
          style: TextStyle(
            color: palette.ink,
            fontSize: 17,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.2,
          ),
        ),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(hairline),
          child: Divider(
            height: hairline,
            thickness: hairline,
            color: palette.separator,
          ),
        ),
      ),
      body: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final media = MediaQuery.of(context);
    final safe = media.padding;
    final edge = media.size.width >= 700
        ? 40.0
        : responsiveArchiveGutter(media.size.width);
    final horizontal = edge + safe.left;
    final rightPad = edge + safe.right;

    if (_loading) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          24,
          rightPad,
          32 + safe.bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const DetailSkeleton(),
            const SizedBox(height: 18),
            AppText(
              '正在加载书籍与目录',
              style: TextStyle(fontSize: 13, color: palette.secondaryInk),
            ),
          ],
        ),
      );
    }
    final error = _error;
    if (error != null) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          32,
          rightPad,
          32 + safe.bottom,
        ),
        child: DetailInlineError(message: error, onRetry: _load),
      );
    }
    final book = _book;
    if (book == null) {
      return Center(
        child: AppText(
          '没有取到书籍数据',
          style: TextStyle(color: palette.secondaryInk, fontSize: 14),
        ),
      );
    }

    final toc = _toc;
    final chapters = toc?.chapters ?? const <ShuqiChapter>[];
    final showingChapters = _tocError == null && !_tocLoading;
    final cardColor = palette.eink
        ? Colors.white
        : (palette.dark ? palette.surface : palette.secondarySurface);
    final cardBorder = palette.eink
        ? const BorderSide(color: Colors.black, width: 1)
        : (palette.dark
              ? BorderSide(color: palette.separator, width: 0.5)
              : BorderSide.none);

    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            key: const Key('shuqi-detail-scroll'),
            controller: _scroll,
            physics: palette.eink
                ? const ClampingScrollPhysics()
                : const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(horizontal, 22, rightPad, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _identity(context, book, palette),
                      if (book.intro.isNotEmpty) ...[
                        const SizedBox(height: 28),
                        DetailArchiveSynopsis(text: book.intro),
                      ],
                      const SizedBox(height: 28),
                      _contentsHeading(context, toc, chapters, palette),
                      const SizedBox(height: 12),
                      if (_tocError != null)
                        DetailInlineError(
                          message: _tocError!,
                          onRetry: () => unawaited(_loadToc()),
                        )
                      else if (_tocLoading)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Row(
                            children: [
                              SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: palette.accentGraphic,
                                ),
                              ),
                              const SizedBox(width: 10),
                              AppText(
                                '正在加载目录',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: palette.secondaryInk,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (showingChapters && chapters.isEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 0, rightPad, 0),
                  sliver: SliverToBoxAdapter(
                    child: AppleBooksGroupedCard(
                      radius: AppleBooksShape.cardRadius,
                      backgroundColor: cardColor,
                      showDividers: false,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 20,
                          ),
                          child: Center(
                            child: AppText(
                              '暂无章节',
                              style: TextStyle(
                                fontSize: 14,
                                color: palette.secondaryInk,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (showingChapters && chapters.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(horizontal, 0, rightPad, 0),
                  sliver: DecoratedSliver(
                    decoration: ShapeDecoration(
                      color: cardColor,
                      shape: AppleBooksShape.superellipse(
                        AppleBooksShape.cardRadius,
                        side: cardBorder,
                      ),
                    ),
                    sliver: SliverList.builder(
                      itemCount: chapters.length,
                      itemBuilder: (context, index) => _chapterRow(
                        context,
                        chapters[index],
                        index,
                        total: chapters.length,
                        palette: palette,
                      ),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 24)),
            ],
          ),
        ),
        _bottomActionBar(context, palette, chapters),
      ],
    );
  }

  Widget _bottomActionBar(
    BuildContext context,
    AppleBooksPalette palette,
    List<ShuqiChapter> chapters,
  ) {
    final hairline = palette.eink ? 1.0 : 0.5;
    final disabled = chapters.isEmpty;
    final buttonHeight = DockLayout.heightOf(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          top: BorderSide(color: palette.separator, width: hairline),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DockLayout.actionMaxWidth,
              ),
              child: SizedBox(
                width: double.infinity,
                height: buttonHeight,
                child: FilledButton.icon(
                  key: const Key('detail_read_button'),
                  onPressed: disabled ? null : _openReading,
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.ctaFill,
                    foregroundColor: palette.ctaOnFill,
                    disabledBackgroundColor: palette.secondarySurface,
                    disabledForegroundColor: palette.tertiaryInk,
                    elevation: 0,
                    minimumSize: Size(double.infinity, buttonHeight),
                    shape: AppleBooksShape.superellipse(
                      AppleBooksShape.pillRadius,
                      side: palette.eink && disabled
                          ? const BorderSide(color: Colors.black, width: 1)
                          : BorderSide.none,
                    ),
                  ),
                  icon: const Icon(CupertinoIcons.play_fill, size: 17),
                  label: AppText(
                    disabled ? '暂无章节' : _readLabel,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _identity(
    BuildContext context,
    ShuqiBook book,
    AppleBooksPalette palette,
  ) {
    final cover = book.coverUrl.trim();
    final meta = [
      book.status,
      book.wordCount,
      book.kind,
      '书旗小说',
    ].where((part) => part.isNotEmpty).join(' · ');
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 650;
        final coverWidth = wide ? 148.0 : 114.0;
        final art = AppleBooksCoverFrame(
          radius: AppleBooksShape.largeCoverRadius,
          elevated: !palette.eink,
          child: SizedBox(
            width: coverWidth,
            height: coverWidth * 1.4,
            child: cover.isEmpty
                ? ColoredBox(color: palette.secondarySurface)
                : Image.network(
                    cover,
                    cacheWidth:
                        (coverWidth * MediaQuery.devicePixelRatioOf(context))
                            .ceil(),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        ColoredBox(color: palette.secondarySurface),
                  ),
          ),
        );
        final info = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppText(
              book.name.isEmpty ? _title : book.name,
              key: const Key('shuqi-book-title'),
              style: TextStyle(
                color: palette.ink,
                fontWeight: FontWeight.w700,
                fontSize: wide ? 28 : 23,
                height: 1.22,
                letterSpacing: -0.5,
              ),
            ),
            if (book.author.isNotEmpty) ...[
              const SizedBox(height: 8),
              AppText(
                book.author,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 15,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 8),
              AppText(
                meta,
                style: TextStyle(
                  color: palette.secondaryInk,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
            ],
          ],
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            art,
            SizedBox(width: wide ? 28 : 18),
            Expanded(child: info),
          ],
        );
      },
    );
  }

  Widget _contentsHeading(
    BuildContext context,
    ShuqiToc? toc,
    List<ShuqiChapter> chapters,
    AppleBooksPalette palette,
  ) {
    return AppleBooksSectionHeader(
      title: '目录',
      subtitle: toc == null ? '目录未加载' : '共 ${chapters.length} 章',
      showTopDivider: true,
      action: toc != null && !toc.hasRealTitles
          ? AppText(
              '（章名为占位）',
              style: TextStyle(color: palette.secondaryInk, fontSize: 12),
            )
          : null,
    );
  }

  Widget _chapterRow(
    BuildContext context,
    ShuqiChapter chapter,
    int index, {
    required int total,
    required AppleBooksPalette palette,
  }) {
    final isFirst = index == 0;
    final isLast = index == total - 1;
    final hairline = palette.eink ? 1.0 : 0.5;
    final rowRadius = BorderRadius.vertical(
      top: isFirst
          ? const Radius.circular(AppleBooksShape.cardRadius)
          : Radius.zero,
      bottom: isLast
          ? const Radius.circular(AppleBooksShape.cardRadius)
          : Radius.zero,
    );

    return Material(
      key: ValueKey('shuqi-chapter-$index'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () => unawaited(_openChapter(index)),
        customBorder: RoundedSuperellipseBorder(borderRadius: rowRadius),
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              child: Row(
                children: [
                  SizedBox(
                    width: 36,
                    child: AppText(
                      (index + 1).toString().padLeft(2, '0'),
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.secondaryInk,
                        fontFeatures: detailNumericFeatures,
                      ),
                    ),
                  ),
                  Expanded(
                    child: AppText(
                      chapter.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: FontWeight.w500,
                        fontSize: 14.5,
                        height: 1.45,
                      ),
                    ),
                  ),
                  if (chapter.isVip) ...[
                    const SizedBox(width: 10),
                    DecoratedBox(
                      decoration: ShapeDecoration(
                        color: palette.eink
                            ? Colors.white
                            : palette.accent.withValues(alpha: 0.12),
                        shape: AppleBooksShape.superellipse(
                          AppleBooksShape.pillRadius,
                          side: palette.eink
                              ? const BorderSide(color: Colors.black, width: 1)
                              : BorderSide.none,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        child: AppText(
                          'VIP',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: palette.eink
                                ? Colors.black
                                : palette.accentText,
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 10),
                  Icon(
                    CupertinoIcons.chevron_right,
                    size: 13,
                    color: palette.tertiaryInk,
                  ),
                ],
              ),
            ),
            if (!isLast)
              Divider(
                height: hairline,
                thickness: hairline,
                indent: 52,
                color: palette.separator,
              ),
          ],
        ),
      ),
    );
  }
}
