import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../services/app_theme.dart';
import '../services/book_open_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/reader_bookmark_store.dart';
import '../services/reader_preferences.dart';
import '../services/reader_underline_store.dart';
import '../services/shelf_store.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/home/home_design.dart';
import '../widgets/reader/reader_theme.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';

enum _NotesFilter {
  all('全部'),
  bookmarks('书签'),
  underlines('划线');

  const _NotesFilter(this.label);
  final String label;
}

class _NoteEntry {
  const _NoteEntry({
    required this.bookId,
    required this.text,
    required this.createdAt,
    required this.typeLabel,
    required this.isBookmark,
    required this.storageKey,
    this.chapterTitle = '',
    this.highlightStyle,
  });

  final String bookId;
  final String text;
  final int createdAt;
  final String typeLabel;
  final bool isBookmark;
  final String storageKey;
  final String chapterTitle;
  final ReaderHighlightStyle? highlightStyle;
}

/// 跨书籍查看与管理本地保存的阅读书签和划线笔记。
class MyNotesPage extends StatefulWidget {
  const MyNotesPage({super.key, this.bookmarkStore, this.underlineStore});

  final ReaderBookmarkStore? bookmarkStore;
  final ReaderUnderlineStore? underlineStore;

  @override
  State<MyNotesPage> createState() => _MyNotesPageState();
}

class _MyNotesPageState extends State<MyNotesPage> {
  late final ReaderBookmarkStore _bookmarkStore =
      widget.bookmarkStore ?? ReaderBookmarkStore.instance;
  late final ReaderUnderlineStore _underlineStore =
      widget.underlineStore ?? ReaderUnderlineStore.instance;

  final _searchController = TextEditingController();
  _NotesFilter _filter = _NotesFilter.all;
  String _query = '';
  bool _loading = true;
  String? _error;
  List<_NoteEntry> _notes = const [];
  Map<String, MediaItem> _booksById = const {};
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _bookmarkStore.changes.addListener(_reload);
    _underlineStore.changes.addListener(_reload);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _bookmarkStore.changes.removeListener(_reload);
    _underlineStore.changes.removeListener(_reload);
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final generation = ++_generation;
    try {
      final bookmarks = await _bookmarkStore.loadAll(
        failWhenUnavailable: false,
      );
      final underlines = await _underlineStore.loadAll(
        failWhenUnavailable: false,
      );
      final books = await _resolveBooks();
      if (!mounted || generation != _generation) return;
      final merged = <_NoteEntry>[
        for (final bm in bookmarks)
          _NoteEntry(
            bookId: bm.bookId,
            text: bm.text,
            createdAt: bm.createdAt,
            typeLabel: '书签',
            isBookmark: true,
            storageKey: bm.key,
            chapterTitle: bm.title,
          ),
        for (final ul in underlines.paragraphs)
          _NoteEntry(
            bookId: ul.bookId,
            text: ul.text,
            createdAt: ul.createdAt,
            typeLabel: ul.style == ReaderHighlightStyle.underline
                ? '红色下划线'
                : '${ul.style.label}重点',
            isBookmark: false,
            storageKey: ul.key,
            highlightStyle: ul.style,
          ),
        for (final range in underlines.ranges)
          _NoteEntry(
            bookId: range.bookId,
            text: range.text,
            createdAt: range.createdAt,
            typeLabel: range.style == ReaderHighlightStyle.underline
                ? '红色下划线'
                : '${range.style.label}重点',
            isBookmark: false,
            storageKey: range.key,
            highlightStyle: range.style,
          ),
      ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

      setState(() {
        _notes = merged;
        _booksById = books;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '无法读取本地书签与划线';
      });
    }
  }

  Future<Map<String, MediaItem>> _resolveBooks() async {
    final map = <String, MediaItem>{};
    if (LibraryStore.instance.isInitialized) {
      for (final entry in LibraryStore.instance.historySnapshot()) {
        final contentId = historyContentId(entry);
        final title = '${entry['title'] ?? ''}'.trim();
        if (contentId.isEmpty || title.isEmpty) continue;
        final item = mediaItemFromHistory(entry, title: title);
        map[historyStorageKeyFor(item.id, item.kind)] = item;
      }
      try {
        final cached = await ChapterCacheStore.instance.books();
        for (final summary in cached) {
          final book = summary.book;
          map.putIfAbsent(
            book.id,
            () => MediaItem(
              id: book.id,
              title: book.title,
              cover: book.cover,
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
            ),
          );
        }
      } catch (_) {}
    }
    if (ShelfStore.instance.isReady) {
      for (final record in ShelfStore.instance.records()) {
        final item = record.item;
        final key = historyStorageKeyFor(item.id, item.kind);
        map.putIfAbsent(key, () => item);
      }
    }
    return map;
  }

  MediaItem _bookItemFor(String bookId) {
    final found = _booksById[bookId];
    if (found != null) return found;
    return MediaItem(
      id: bookId,
      title: '书籍 $bookId',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
    );
  }

  List<_NoteEntry> get _filteredNotes {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty && _filter == _NotesFilter.all) return _notes;
    return _notes
        .where((note) {
          if (_filter == _NotesFilter.bookmarks && !note.isBookmark) {
            return false;
          }
          if (_filter == _NotesFilter.underlines && note.isBookmark) {
            return false;
          }
          if (query.isEmpty) return true;
          final bookTitle = _bookItemFor(note.bookId).title.toLowerCase();
          return bookTitle.contains(query) ||
              note.chapterTitle.toLowerCase().contains(query) ||
              note.text.toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  Future<void> _copy(_NoteEntry note) async {
    await Clipboard.setData(ClipboardData(text: note.text));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制笔记内容')));
  }

  Future<void> _delete(_NoteEntry note) async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '删除这条${note.isBookmark ? '书签' : '划线'}',
      message: '删除后无法恢复，原文不受影响。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      if (note.isBookmark) {
        await _bookmarkStore.remove(note.storageKey);
      } else {
        await _underlineStore.remove(note.storageKey);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已删除')));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('删除失败，请重试')));
    }
  }

  void _openBook(_NoteEntry note) {
    openBookDetail(
      context,
      _bookItemFor(note.bookId),
      entry: BookOpenEntry.shelf,
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    final canPop = Navigator.of(context).canPop();
    final bookmarkCount = _notes.where((n) => n.isBookmark).length;
    final underlineCount = _notes.length - bookmarkCount;
    final filtered = _filteredNotes;

    Widget body;
    if (_loading) {
      body = Center(
        child: CircularProgressIndicator(color: palette.accentGraphic),
      );
    } else if (_error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: AppleBooksGroupedCard(
              radius: AppleBooksShape.cardRadius,
              showDividers: false,
              children: [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          color: palette.secondaryInk,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _reload,
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.ctaFill,
                          foregroundColor: palette.ctaOnFill,
                          elevation: 0,
                          minimumSize: const Size(104, 42),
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
          ),
        ),
      );
    } else {
      final fieldSide = BorderSide(color: palette.separator, width: hairline);
      body = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: AppleBooksGroupedList(
            key: const ValueKey('my-notes-list'),
            padding: _listPadding(context),
            itemCount: filtered.length,
            itemBuilder: (_, index) {
              final note = filtered[index];
              return _NoteRow(
                note: note,
                bookTitle: _bookItemFor(note.bookId).title,
                onOpen: () => _openBook(note),
                onCopy: () => _copy(note),
                onDelete: () => _delete(note),
              );
            },
            header: [
              TextField(
                key: const ValueKey('my-notes-search'),
                controller: _searchController,
                style: TextStyle(fontSize: 14.5, color: palette.ink),
                decoration: InputDecoration(
                  hintText: '搜索书名、章节或摘录内容',
                  hintStyle: TextStyle(
                    fontSize: 14,
                    color: palette.tertiaryInk,
                  ),
                  prefixIcon: Icon(
                    LucideIcons.search,
                    size: 17,
                    color: palette.secondaryInk,
                  ),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: Icon(
                            LucideIcons.x,
                            size: 16,
                            color: palette.secondaryInk,
                          ),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: palette.surface,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: fieldSide,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: fieldSide,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: palette.eink
                          ? Colors.black
                          : palette.accentGraphic,
                      width: palette.eink ? 1.2 : 1.0,
                    ),
                  ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final filter in _NotesFilter.values)
                    _NotesFilterPill(
                      key: ValueKey('my-notes-filter-${filter.name}'),
                      label: filter.label,
                      selected: _filter == filter,
                      onTap: () => setState(() => _filter = filter),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              AppleBooksSectionHeader(
                title: '阅读笔记',
                subtitle:
                    '共 ${_notes.length} 条 · 书签 $bookmarkCount · 划线 $underlineCount',
              ),
              const SizedBox(height: 12),
              if (filtered.isEmpty)
                AppleBooksGroupedCard(
                  radius: AppleBooksShape.cardRadius,
                  showDividers: false,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 36,
                      ),
                      child: Column(
                        children: [
                          Icon(
                            LucideIcons.bookmark,
                            size: 34,
                            color: palette.secondaryInk,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _notes.isEmpty ? '还没有书签或划线' : '没有匹配的记录',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                              color: palette.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _notes.isEmpty
                                ? '阅读小说时添加的书签与段落/选文划线会统一汇集在这里。'
                                : '试试更换筛选条件或搜索关键词。',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: palette.secondaryInk,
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

    return Scaffold(
      backgroundColor: palette.groupedCanvas,
      appBar: AppBar(
        backgroundColor: palette.groupedCanvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        automaticallyImplyLeading: false,
        leadingWidth: 56,
        leading: canPop
            ? const Padding(
                padding: EdgeInsets.only(left: 10),
                child: Center(child: HomeBackButton()),
              )
            : null,
        title: AppText(
          '书签与划线',
          style: AppleBooksTypography.navBarTitleFor(context).copyWith(color: palette.ink),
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
      body: body,
    );
  }
}

class _NotesFilterPill extends StatelessWidget {
  const _NotesFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final background = selected ? palette.ctaFill : palette.surface;
    final foreground = selected ? palette.ctaOnFill : palette.ink;
    final side = selected
        ? BorderSide.none
        : BorderSide(color: palette.separator, width: palette.eink ? 1.0 : 0.5);

    return Semantics(
      selected: selected,
      button: true,
      onTap: onTap,
      child: HomePressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppleBooksShape.pillRadius),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: background,
            shape: AppleBooksShape.superellipse(
              AppleBooksShape.pillRadius,
              side: side,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                height: 1.2,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow({
    required this.note,
    required this.bookTitle,
    required this.onOpen,
    required this.onCopy,
    required this.onDelete,
  });

  final _NoteEntry note;
  final String bookTitle;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final date = _formatTimestamp(note.createdAt);
    final deleteColor = palette.eink ? Colors.black : AppTheme.deleteRed;

    final style = note.highlightStyle;
    final highlightColor = style == null
        ? null
        : palette.eink
        ? Colors.black
        : AppleBooksHighlightColors.resolve(
            style,
            palette.dark ? ReaderThemePreset.dark : ReaderThemePreset.light,
          );
    final badgeFill = palette.eink
        ? Colors.white
        : (highlightColor ?? palette.accent).withValues(alpha: 0.16);
    final badgeTextColor = palette.eink
        ? Colors.black
        : highlightColor != null
        ? contrastSafe(highlightColor, Color.alphaBlend(badgeFill, palette.surface))
        : palette.accentText;
    final barColor = palette.eink
        ? Colors.black
        : (highlightColor ?? palette.accentGraphic);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onOpen,
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 15, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      bookTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: badgeFill,
                      shape: AppleBooksShape.superellipse(
                        AppleBooksShape.pillRadius,
                        side: palette.eink
                            ? const BorderSide(color: Colors.black, width: 1)
                            : BorderSide.none,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      child: Text(
                        note.typeLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: badgeTextColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (note.chapterTitle.isNotEmpty || date.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  [
                    if (note.chapterTitle.isNotEmpty) note.chapterTitle,
                    if (date.isNotEmpty) date,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: palette.secondaryInk,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: barColor,
                      width: style != null ? 3 : 2,
                    ),
                  ),
                ),
                child: Text(
                  note.text,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.55,
                    color: palette.ink,
                    decoration: style == ReaderHighlightStyle.underline
                        ? TextDecoration.underline
                        : null,
                    decorationColor: barColor,
                    decorationThickness: 1.8,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  TextButton.icon(
                    onPressed: onOpen,
                    icon: const Icon(LucideIcons.book_open, size: 14),
                    label: const Text('打开书籍'),
                    style: TextButton.styleFrom(
                      foregroundColor: palette.accentText,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: onCopy,
                    icon: const Icon(LucideIcons.copy, size: 14),
                    label: const Text('复制'),
                    style: TextButton.styleFrom(
                      foregroundColor: palette.secondaryInk,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '删除笔记',
                    onPressed: onDelete,
                    icon: Icon(LucideIcons.trash, size: 16, color: deleteColor),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatTimestamp(int millis) {
    if (millis <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }
}
