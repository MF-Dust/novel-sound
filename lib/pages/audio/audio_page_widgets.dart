part of '../audio_page.dart';

/// Reviews sheet opened from the 书评 action.
class _AudioCommentsSheet extends StatefulWidget {
  final String bookId;
  final Future<BookCommentPage> Function(String bookId, {int offset})? loader;
  final ReviewReplyLoader? replyLoader;

  const _AudioCommentsSheet({
    required this.bookId,
    this.loader,
    this.replyLoader,
  });

  @override
  State<_AudioCommentsSheet> createState() => _AudioCommentsSheetState();
}

class _AudioCommentsSheetState extends State<_AudioCommentsSheet> {
  BookCommentPage? _page;
  List<BookComment> _comments = const [];
  bool _failed = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _nextOffset = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final loader = widget.loader;
    if (loader == null) {
      setState(() => _failed = true);
      return;
    }
    try {
      final page = await loader(widget.bookId);
      if (mounted) {
        setState(() {
          _page = page;
          _comments = page.comments;
          _hasMore = page.hasMore;
          _nextOffset = page.nextOffset;
        });
      }
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadMore() async {
    final loader = widget.loader;
    if (loader == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await loader(widget.bookId, offset: _nextOffset);
      if (!mounted) return;
      setState(() {
        _comments = [..._comments, ...page.comments];
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
        _loadingMore = false;
      });
    } on Exception {
      // The appended list stays; the footer flips back so it can be retried.
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final page = _page;
    final hasMore = _hasMore && widget.loader != null;
    return HomeSheetFrame(
      title: page?.headerLabel ?? '书评',
      children: [
        if (page != null && page.scoreLabel.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              page.scoreLabel,
              style: TextStyle(color: palette.secondaryInk, fontSize: 12),
            ),
          ),
        SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.55,
          child: _body(context, palette, page, hasMore),
        ),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    AppleBooksPalette palette,
    BookCommentPage? page,
    bool hasMore,
  ) {
    if (_failed) {
      return Center(
        child: Text('暂时无法加载书评', style: TextStyle(color: palette.secondaryInk)),
      );
    }
    if (page == null) {
      return Center(
        child: CircularProgressIndicator(color: palette.accentGraphic),
      );
    }
    if (_comments.isEmpty) {
      return Center(
        child: Text('还没有书评', style: TextStyle(color: palette.secondaryInk)),
      );
    }
    return _commentList(palette, hasMore);
  }

  Widget _commentList(AppleBooksPalette palette, bool hasMore) =>
      ListView.separated(
        itemCount: _comments.length + (hasMore ? 1 : 0),
        separatorBuilder: (context, index) =>
            Divider(height: 1, color: palette.separator),
        itemBuilder: (context, index) => index >= _comments.length
            ? _moreRow(palette)
            : DetailCommentTile(
                key: ValueKey('audio_review_${_comments[index].id}'),
                comment: _comments[index],
                replyLoader: widget.replyLoader,
              ),
      );

  Widget _moreRow(AppleBooksPalette palette) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Center(
      child: _loadingMore
          ? SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.accentGraphic,
              ),
            )
          : TextButton(
              key: const Key('audio_comments_more'),
              onPressed: _loadMore,
              child: Text(
                '加载更多书评',
                style: TextStyle(color: palette.accentText, fontSize: 13),
              ),
            ),
    ),
  );
}

/// Compact transport control.
///
/// With [label] it is the official icon-over-caption button used by 目录 / 定时
/// (`bin.xml`: 24dp icon + 12sp text); without it, a bare 24dp icon button
/// (上一章 / 下一章).
class _TransportButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final String? label;

  const _TransportButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.label,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final color = onTap == null
        ? palette.separator
        : (active ? palette.accentText : palette.ink);
    final caption = label;
    if (caption == null) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        iconSize: 24,
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          foregroundColor: color,
          disabledForegroundColor: palette.separator,
          minimumSize: const Size(48, 48),
        ),
        icon: Icon(icon),
      );
    }
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: color),
                const SizedBox(height: 4),
                Text(caption, style: TextStyle(color: color, fontSize: 12)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AudioCatalog extends StatefulWidget {
  final List<Chapter> chapters;
  final int currentIndex;

  /// 章节单位：真人讲书按「集」计，其它情况仍是「章」。
  final String unit;

  const _AudioCatalog({
    required this.chapters,
    required this.currentIndex,
    this.unit = '章',
  });

  @override
  State<_AudioCatalog> createState() => _AudioCatalogState();
}

class _AudioCatalogState extends State<_AudioCatalog> {
  late final _controller = ScrollController(
    initialScrollOffset: widget.currentIndex * 72.0,
  );
  String _query = '';

  String get _hintLabel => widget.unit == '集' ? '搜索集名或序号' : '搜索章节名称或序号';

  String get _emptyLabel => widget.unit == '集' ? '没有匹配的集' : '没有匹配的章节';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final indexes = [
      for (var index = 0; index < widget.chapters.length; index++)
        if (_query.isEmpty ||
            widget.chapters[index].title.toLowerCase().contains(_query) ||
            '${index + 1}' == _query)
          index,
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            decoration: InputDecoration(
              hintText: _hintLabel,
              hintStyle: TextStyle(color: palette.secondaryInk),
              prefixIcon: Icon(LucideIcons.search, color: palette.secondaryInk),
            ),
            onChanged: (value) {
              setState(() => _query = value.trim().toLowerCase());
              if (_controller.hasClients) _controller.jumpTo(0);
            },
          ),
        ),
        SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.55,
          child: indexes.isEmpty
              ? Center(
                  child: Text(
                    _emptyLabel,
                    style: TextStyle(color: palette.secondaryInk),
                  ),
                )
              : ListView.builder(
                  controller: _controller,
                  itemCount: indexes.length,
                  itemExtent: 72,
                  itemBuilder: (context, offset) =>
                      _row(context, indexes[offset], palette),
                ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int index, AppleBooksPalette palette) {
    final chapter = widget.chapters[index];
    final current = index == widget.currentIndex;
    return ListTile(
      key: ValueKey('audio-chapter-$index'),
      selected: current,
      leading: Text('${index + 1}'),
      title: Text(chapter.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: chapter.volumeName.isEmpty
          ? null
          : Text(
              chapter.volumeName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: current
          ? Icon(LucideIcons.audio_lines, color: palette.accentText)
          : null,
      onTap: () => Navigator.pop(context, index),
    );
  }
}
