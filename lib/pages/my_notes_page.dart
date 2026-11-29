import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import '../models/shuqi_book.dart';
import '../services/book_open_preferences.dart';
import '../services/chapter_cache_store.dart';
import '../services/library_store.dart';
import '../services/media_history_store.dart';
import '../services/reader_bookmark_store.dart';
import '../services/reader_underline_store.dart';
import '../services/shelf_store.dart';
import '../services/shuqi_reader_source.dart';
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/settings_archive_page.dart';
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
    this.isRangeUnderline = false,
  });

  final String bookId;
  final String text;
  final int createdAt;
  final String typeLabel;
  final bool isBookmark;
  final String storageKey;
  final String chapterTitle;
  final bool isRangeUnderline;
}

/// 跨书籍查看与管理本地保存的阅读书签和划线笔记。
class MyNotesPage extends StatefulWidget {
  const MyNotesPage({
    super.key,
    this.bookmarkStore,
    this.underlineStore,
    this.cacheStore,
  });

  final ReaderBookmarkStore? bookmarkStore;
  final ReaderUnderlineStore? underlineStore;
  final ChapterCacheStore? cacheStore;

  @override
  State<MyNotesPage> createState() => _MyNotesPageState();
}

class _MyNotesPageState extends State<MyNotesPage> {
  late final ReaderBookmarkStore _bookmarkStore =
      widget.bookmarkStore ?? ReaderBookmarkStore.instance;
  late final ReaderUnderlineStore _underlineStore =
      widget.underlineStore ?? ReaderUnderlineStore.instance;
  late final ChapterCacheStore _cacheStore =
      widget.cacheStore ?? ChapterCacheStore.instance;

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
            typeLabel: '段落划线',
            isBookmark: false,
            storageKey: ul.key,
          ),
        for (final range in underlines.ranges)
          _NoteEntry(
            bookId: range.bookId,
            text: range.text,
            createdAt: range.createdAt,
            typeLabel: '选文划线',
            isBookmark: false,
            storageKey: range.key,
            isRangeUnderline: true,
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
        final kind = '${entry['kind'] ?? 'book'}';
        final source = historySource(entry);
        final key = historyStorageKeyFor(contentId, kind, source: source);
        final title = '${entry['title'] ?? ''}'.trim();
        if (contentId.isEmpty || title.isEmpty) continue;
        map[key] = MediaItem(
          id: contentId,
          title: title,
          cover: '${entry['cover'] ?? ''}',
          author: '${entry['author'] ?? ''}',
          badge: '',
          ep: '',
          kind: kind,
          source: source,
          seriesId: entry['seriesId']?.toString(),
          episodeId: entry['episodeId']?.toString(),
        );
      }
      try {
        final cached = await _cacheStore.books();
        for (final summary in cached) {
          final book = summary.book;
          final shuqiId = shuqiBookIdFromReaderId(book.id);
          map.putIfAbsent(
            book.id,
            () => MediaItem(
              id: shuqiId ?? book.id,
              title: book.title,
              cover: book.cover,
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
              source: shuqiId != null ? shuqiSourceId : ShelfIdentity.fanqie,
            ),
          );
        }
      } catch (_) {}
    }
    if (ShelfStore.instance.isReady) {
      for (final record in ShelfStore.instance.records()) {
        final item = record.item;
        final key = historyStorageKeyFor(
          item.id,
          item.kind,
          source: item.source,
        );
        map.putIfAbsent(key, () => item);
      }
    }
    return map;
  }

  MediaItem _bookItemFor(String bookId) {
    final found = _booksById[bookId];
    if (found != null) return found;
    final shuqiId = shuqiBookIdFromReaderId(bookId);
    return MediaItem(
      id: shuqiId ?? bookId,
      title: '书籍 $bookId',
      cover: '',
      author: '',
      badge: '',
      ep: '',
      kind: 'book',
      source: shuqiId != null ? shuqiSourceId : ShelfIdentity.fanqie,
    );
  }

  List<_NoteEntry> get _filteredNotes {
    final query = _query.trim().toLowerCase();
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

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final muted = classic ? palette.muted : scheme.onSurfaceVariant;
    final bookmarkCount = _notes.where((n) => n.isBookmark).length;
    final underlineCount = _notes.length - bookmarkCount;
    final filtered = _filteredNotes;

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, style: TextStyle(color: muted)),
              const SizedBox(height: 12),
              FilledButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    } else {
      body = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: classic ? 680 : 760),
          child: ListView(
            key: const ValueKey('my-notes-list'),
            padding: featurePadding(context),
            children: [
              TextField(
                key: const ValueKey('my-notes-search'),
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: '搜索书名、章节或摘录内容',
                  prefixIcon: const Icon(LucideIcons.search, size: 18),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(LucideIcons.x, size: 16),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: classic ? palette.surface : scheme.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: palette.line),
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
                    ChoiceChip(
                      key: ValueKey('my-notes-filter-${filter.name}'),
                      label: Text(filter.label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '共 ${_notes.length} 条 · 书签 $bookmarkCount · 划线 $underlineCount',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              const SizedBox(height: 16),
              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Column(
                    children: [
                      Icon(LucideIcons.bookmark, size: 36, color: muted),
                      const SizedBox(height: 12),
                      Text(
                        _notes.isEmpty ? '还没有书签或划线' : '没有匹配的记录',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: classic ? palette.ink : scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _notes.isEmpty
                            ? '阅读小说时添加的书签与段落/选文划线会统一汇集在这里。'
                            : '试试更换筛选条件或搜索关键词。',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: muted),
                      ),
                    ],
                  ),
                )
              else
                for (var i = 0; i < filtered.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _NoteCard(
                    note: filtered[i],
                    bookTitle: _bookItemFor(filtered[i].bookId).title,
                    classic: classic,
                    onOpen: () => _openBook(filtered[i]),
                    onCopy: () => _copy(filtered[i]),
                    onDelete: () => _delete(filtered[i]),
                  ),
                ],
            ],
          ),
        ),
      );
    }

    return SettingsArchivePage(
      title: '书签与划线',
      code: 'PERSONAL / NOTES',
      child: body,
    );
  }
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({
    required this.note,
    required this.bookTitle,
    required this.classic,
    required this.onOpen,
    required this.onCopy,
    required this.onDelete,
  });

  final _NoteEntry note;
  final String bookTitle;
  final bool classic;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final ink = classic ? palette.ink : scheme.onSurface;
    final muted = classic ? palette.muted : scheme.onSurfaceVariant;
    final date = _formatTimestamp(note.createdAt);

    final content = Column(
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
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
            ),
            const SizedBox(width: 8),
            DecoratedBox(
              decoration: BoxDecoration(
                color: palette.eink
                    ? Colors.transparent
                    : (classic ? palette.soft : scheme.primaryContainer),
                border: palette.eink
                    ? Border.all(color: Colors.black, width: 0.7)
                    : null,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                child: Text(
                  note.typeLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: palette.eink
                        ? Colors.black
                        : (classic
                              ? palette.accentText
                              : scheme.onPrimaryContainer),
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
            style: TextStyle(fontSize: 12, color: muted),
          ),
        ],
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: palette.eink ? Colors.black : palette.accentText,
                width: 2,
              ),
            ),
          ),
          child: Text(
            note.text,
            maxLines: 6,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, height: 1.55, color: ink),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            TextButton.icon(
              onPressed: onOpen,
              icon: const Icon(LucideIcons.book_open, size: 14),
              label: const Text('打开书籍'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
            ),
            TextButton.icon(
              onPressed: onCopy,
              icon: const Icon(LucideIcons.copy, size: 14),
              label: const Text('复制'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              ),
            ),
            const Spacer(),
            IconButton(
              tooltip: '删除笔记',
              onPressed: onDelete,
              icon: Icon(LucideIcons.trash, size: 16, color: muted),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ],
    );

    if (classic) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.line, width: 0.7),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
          child: content,
        ),
      );
    }
    return ContentPanel(onTap: onOpen, child: content);
  }

  static String _formatTimestamp(int millis) {
    if (millis <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }
}
