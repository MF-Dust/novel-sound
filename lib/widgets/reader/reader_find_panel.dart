import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/desktop_platform.dart' show isMediaDesktop;
import '../../services/reader_preferences.dart';
import '../../src/rust/api.dart' as rust;
import '../../src/rust/frb_generated.dart';
import '../../src/rust/reader.dart' as rust_reader;
import '../wenku/app_search_field.dart';
import '../wenku/wenku_glass.dart';
import 'reader_theme.dart';
import '../apple_books/apple_books_design.dart';

@immutable
class ReaderFindParagraph {
  const ReaderFindParagraph({required this.start, required this.text});

  /// Global display offset from ReaderChapterLayout.blocks. The caller omits
  /// title and image blocks; offsets therefore need not be contiguous.
  final int start;
  final String text;
}

@immutable
class ReaderFindMatch {
  const ReaderFindMatch({
    required this.start,
    required this.end,
    required this.paragraph,
  });

  /// Global, UTF-16 display offsets; [end] is exclusive.
  final int start;
  final int end;
  final int paragraph;
}

@immutable
class ReaderFindResult {
  ReaderFindResult(List<ReaderFindMatch> matches, {this.truncated = false})
    : matches = List.unmodifiable(matches);

  const ReaderFindResult.empty() : matches = const [], truncated = false;

  final List<ReaderFindMatch> matches;
  final bool truncated;
}

/// Literal Unicode case-insensitive chapter search executed in Rust (`fqapi-reader::search`).
Future<ReaderFindResult> findInReader(
  List<ReaderFindParagraph> paragraphs,
  String query,
) async {
  final term = query.trim();
  if (term.isEmpty || term.length > 120) {
    return const ReaderFindResult.empty();
  }
  if (!RustLib.instance.initialized) {
    throw StateError('Rust 核心尚未初始化，无法执行章内查找');
  }
  final res = await rust.searchChapterTextNative(
    paragraphs: [
      for (final p in paragraphs)
        rust_reader.SearchParagraphInputDto(start: p.start, text: p.text),
    ],
    query: term,
    limit: 500,
  );
  if (res.matches.isEmpty) return const ReaderFindResult.empty();
  return ReaderFindResult([
    for (final m in res.matches)
      ReaderFindMatch(start: m.start, end: m.end, paragraph: m.paragraph),
  ], truncated: res.truncated);
}

/// Ported from Wenku8_Flutter ebcd7f1 lib/reader_find.dart: header, glass search
/// field, sliver spacing and excerpt geometry. Returns a global display match.
class ReaderFindPanel extends StatefulWidget {
  const ReaderFindPanel({
    super.key,
    required this.paragraphs,
    required this.preset,
    this.autofocus = false,
    this.initialQuery = '',
    this.previousMatch,
    this.onMatchSelected,
  });

  final List<ReaderFindParagraph> paragraphs;
  final ReaderThemePreset preset;
  final bool autofocus;
  final String initialQuery;
  final ReaderFindMatch? previousMatch;
  final void Function(
    String query,
    List<ReaderFindMatch> matches,
    int selectedIndex,
  )?
  onMatchSelected;

  /// The search field and desktop reader share Enter / Shift+Enter cycling.
  /// Leave key repeats, modified shortcuts, and IME confirmation alone.
  static int? navigationStep(KeyEvent event) {
    if (!isMediaDesktop || event is! KeyDownEvent) return null;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return null;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return null;
    }
    return keyboard.isShiftPressed ? -1 : 1;
  }

  /// Both debounce and explicit submission must wait for the IME to commit.
  static bool isComposing(TextEditingValue value) =>
      value.composing.isValid && !value.composing.isCollapsed;

  @override
  State<ReaderFindPanel> createState() => _ReaderFindPanelState();
}

class _ReaderFindPanelState extends State<ReaderFindPanel> {
  final _query = TextEditingController();
  late final _queryFocus = FocusNode(onKeyEvent: _onFieldKey);
  int? _pendingStep;
  final _scroll = ScrollController();
  Timer? _debounce;
  int _generation = 0;
  bool _searching = false;
  bool _failed = false;
  ReaderFindResult _result = const ReaderFindResult.empty();

  @override
  void initState() {
    super.initState();
    _query.addListener(_edited);
    if (widget.initialQuery.trim().isNotEmpty) {
      _query.text = widget.initialQuery.trim();
      _query.selection = TextSelection.collapsed(offset: _query.text.length);
    }
  }

  @override
  void didUpdateWidget(ReaderFindPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.paragraphs, widget.paragraphs)) _edited();
  }

  void _edited() {
    _pendingStep = null;
    _debounce?.cancel();
    _generation++;
    final term = _query.text.trim();
    final ready =
        !ReaderFindPanel.isComposing(_query.value) &&
        term.isNotEmpty &&
        term.length <= 120;
    setState(() {
      _failed = false;
      _result = const ReaderFindResult.empty();
      _searching = ready;
    });
    if (ready) {
      _debounce = Timer(const Duration(milliseconds: 180), _search);
    }
  }

  Future<void> _search() async {
    _debounce?.cancel();
    if (ReaderFindPanel.isComposing(_query.value)) return;
    final generation = ++_generation;
    setState(() {
      _searching = true;
      _failed = false;
    });
    try {
      final result = await findInReader(widget.paragraphs, _query.text);
      if (!mounted || generation != _generation) return;
      setState(() {
        _result = result;
        _searching = false;
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
      final step = _pendingStep;
      _pendingStep = null;
      if (step != null && _queryFocus.hasPrimaryFocus) _openMatch(step);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      _pendingStep = null;
      setState(() {
        _failed = true;
        _searching = false;
      });
    }
  }

  KeyEventResult _onFieldKey(FocusNode node, KeyEvent event) {
    final step = ReaderFindPanel.navigationStep(event);
    if (step == null || ReaderFindPanel.isComposing(_query.value)) {
      return KeyEventResult.ignored;
    }
    if (_searching || _failed) {
      _pendingStep = step;
      if (_failed || _debounce?.isActive == true) unawaited(_search());
    } else {
      _openMatch(step);
    }
    return KeyEventResult.handled;
  }

  int get _currentIndex {
    final previous = widget.previousMatch;
    if (previous == null || _query.text.trim() != widget.initialQuery.trim()) {
      return -1;
    }
    return _result.matches.indexWhere(
      (m) => m.start == previous.start && m.end == previous.end,
    );
  }

  void _selectIndex(int index) {
    final match = _result.matches[index];
    widget.onMatchSelected?.call(_query.text.trim(), _result.matches, index);
    FocusScope.of(context).unfocus();
    Navigator.pop(context, match);
  }

  void _openMatch(int step) {
    final total = _result.matches.length;
    if (total == 0 || ModalRoute.isCurrentOf(context) == false) return;
    final current = _currentIndex;
    final index = current < 0
        ? (step > 0 ? 0 : total - 1)
        : (current + step) % total;
    _selectIndex(index);
  }

  String get _status {
    if (ReaderFindPanel.isComposing(_query.value)) return '完成输入后查找';
    if (_failed) return '查找失败，请重试';
    if (_searching) return '正在查找…';
    if (_query.text.trim().isEmpty) return '仅查找已加载的本章正文，点按结果跳到原文。';
    if (_query.text.trim().length > 120) return '查找文字请控制在 120 字以内';
    if (_result.matches.isEmpty) return '本章没有匹配文字';
    if (_result.truncated) return '显示前 500 处匹配，请缩短查找范围';
    final index = _currentIndex;
    if (index >= 0) return '第 ${index + 1} / ${_result.matches.length} 处匹配';
    return '${_result.matches.length} 处匹配';
  }

  @override
  void dispose() {
    _generation++;
    _debounce?.cancel();
    _queryFocus.dispose();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: widget.preset.theme(Theme.of(context)),
      child: Builder(builder: _buildArchive),
    );
  }

  Widget _buildArchive(BuildContext context) => SizedBox(
    height: math.min(520, MediaQuery.sizeOf(context).height * .64),
    child: CustomScrollView(
      key: const ValueKey('reader-find-scroll'),
      primary: false,
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 8, 14, 8),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                const Expanded(child: ArchiveSection(title: '章内查找')),
                GlassIconButton(
                  icon: CupertinoIcons.xmark,
                  label: '关闭章内查找',
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppSearchField(
                  inputKey: const ValueKey('reader-find-field'),
                  focusNode: _queryFocus,
                  controller: _query,
                  hint: '查找当前章节文字',
                  autofocus: widget.autofocus,
                  onSubmitted: (_) => _search(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _status,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (isMediaDesktop) ...[
                      IconButton(
                        key: const ValueKey('reader-find-previous'),
                        tooltip: '上一个匹配项（Shift + Enter）',
                        visualDensity: VisualDensity.compact,
                        onPressed: !_searching && _result.matches.isNotEmpty
                            ? () => _openMatch(-1)
                            : null,
                        icon: const Icon(Icons.keyboard_arrow_up, size: 18),
                      ),
                      IconButton(
                        key: const ValueKey('reader-find-next'),
                        tooltip: '下一个匹配项（Enter）',
                        visualDensity: VisualDensity.compact,
                        onPressed: !_searching && _result.matches.isNotEmpty
                            ? () => _openMatch(1)
                            : null,
                        icon: const Icon(Icons.keyboard_arrow_down, size: 18),
                      ),
                    ],
                  ],
                ),
                if (_failed)
                  GlassTextButton(onPressed: _search, child: const Text('重试')),
              ],
            ),
          ),
        ),
        if (!_searching && !_failed)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 24),
            sliver: SliverList.builder(
              itemCount: _result.matches.length,
              itemBuilder: (context, index) {
                final match = _result.matches[index];
                final paragraph = widget.paragraphs[match.paragraph];
                final text = paragraph.text;
                final localStart = match.start - paragraph.start;
                final localEnd = match.end - paragraph.start;
                var start = math.max(0, localStart - 24);
                var end = math.min(text.length, localEnd + 56);
                // Do not cut a supplementary character at preview edges.
                if (start > 0 && _isLowSurrogate(text.codeUnitAt(start))) {
                  start--;
                }
                if (end < text.length &&
                    _isLowSurrogate(text.codeUnitAt(end))) {
                  end++;
                }
                return JellyTapSurface(
                  key: ValueKey('reader-find-result-$index'),
                  onTap: () => _selectIndex(index),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 14,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '第 ${match.paragraph + 1} 段 · ${index + 1}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text:
                                    '${start > 0 ? '…' : ''}'
                                    '${text.substring(start, localStart)}',
                              ),
                              TextSpan(
                                text: text.substring(localStart, localEnd),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(
                                text:
                                    '${text.substring(localEnd, end)}'
                                    '${end < text.length ? '…' : ''}',
                              ),
                            ],
                          ),
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );

  static bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;
}
