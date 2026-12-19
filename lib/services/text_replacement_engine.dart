import 'dart:async';

import '../models/text_replacement_rule.dart';
import 'chapter_text_formatter.dart';
import 'rust_reader_bridge.dart';

enum TextBoundaryBias { start, end }

class TextReplacementCancellation {
  bool _cancelled = false;
  void Function()? _onCancel;
  bool get cancelled => _cancelled;
  void cancel() {
    _cancelled = true;
    _onCancel?.call();
  }
}

class _Edit {
  const _Edit(this.start, this.end, this.outputStart, this.outputEnd);
  final int start, end, outputStart, outputEnd;
}

class _MapStage {
  _MapStage(this.edits);
  final List<_Edit> edits;

  int map(int offset, TextBoundaryBias bias, {required bool reverse}) {
    var delta = 0;
    for (final edit in edits) {
      final a = reverse ? edit.outputStart : edit.start;
      final b = reverse ? edit.outputEnd : edit.end;
      final c = reverse ? edit.start : edit.outputStart;
      final d = reverse ? edit.end : edit.outputEnd;
      if (offset < a) return offset + delta;
      if (offset == a) return a == b && bias == TextBoundaryBias.end ? d : c;
      if (offset < b) return bias == TextBoundaryBias.start ? c : d;
      if (offset == b) return d;
      delta = d - b;
    }
    return offset + delta;
  }
}

/// Coordinates are UTF-16 offsets, matching Flutter TextPosition.
class TextOffsetMap {
  TextOffsetMap(this.sourceLength, this.displayLength, this._stages);
  final int sourceLength, displayLength;
  final List<_MapStage> _stages;

  factory TextOffsetMap.identity(int length) =>
      TextOffsetMap(length, length, const []);

  /// Builds one mapping stage from source/display replacement segments.
  factory TextOffsetMap.fromSegments(
    int sourceLength,
    int displayLength,
    List<({int start, int end, int outputStart, int outputEnd})> segments,
  ) {
    final edits = [
      for (final segment in segments)
        _Edit(
          segment.start,
          segment.end,
          segment.outputStart,
          segment.outputEnd,
        ),
    ]..sort((a, b) => a.start.compareTo(b.start));
    return TextOffsetMap(
      sourceLength,
      displayLength,
      edits.isEmpty ? const [] : [_MapStage(edits)],
    );
  }

  /// Builds a multi-stage offset map directly from precomputed replacement stages.
  factory TextOffsetMap.fromRawStages(
    int sourceLength,
    int displayLength,
    List<List<({int start, int end, int outputStart, int outputEnd})>> stages,
  ) {
    final mapStages = <_MapStage>[
      for (final stage in stages)
        if (stage.isNotEmpty)
          _MapStage([
            for (final edit in stage)
              _Edit(edit.start, edit.end, edit.outputStart, edit.outputEnd),
          ]),
    ];
    return TextOffsetMap(sourceLength, displayLength, mapStages);
  }

  /// Composes this map with [next], where [next] maps this map's display
  /// coordinates into its own display coordinates.
  TextOffsetMap followedBy(TextOffsetMap next) {
    if (_stages.isEmpty) return next;
    if (next._stages.isEmpty) return this;
    return TextOffsetMap(sourceLength, next.displayLength, [
      ..._stages,
      ...next._stages,
    ]);
  }

  int toSource(int displayOffset, {required TextBoundaryBias bias}) {
    var value = displayOffset.clamp(0, displayLength);
    for (final stage in _stages.reversed) {
      value = stage.map(value, bias, reverse: true);
    }
    return value.clamp(0, sourceLength);
  }

  int toDisplay(int sourceOffset, {required TextBoundaryBias bias}) {
    var value = sourceOffset.clamp(0, sourceLength);
    for (final stage in _stages) {
      value = stage.map(value, bias, reverse: false);
    }
    return value.clamp(0, displayLength);
  }
}

class TextReplacementResult {
  TextReplacementResult({
    required this.source,
    required this.content,
    required this.snapshotRevision,
    this.paragraphMaps = const {},
    this.error,
  });
  final ChapterContent source;
  final ChapterContent content;
  final int snapshotRevision;
  final Map<int, TextOffsetMap> paragraphMaps;
  final String? error;

  List<ChapterBlock> bodyBlocks(String title) {
    final indices = {
      for (var i = 0; i < source.blocks.length; i++) source.blocks[i]: i,
    };
    return [
      for (final block in source.withoutLeadingTitle(title).blocks)
        content.blocks[indices[block]!],
    ];
  }

  bool bodyIsEmpty(String title) {
    final body = source.withoutLeadingTitle(title);
    return body.blocks.isNotEmpty &&
        body.blocks.every((block) {
          if (block is ChapterImage) return false;
          final i = source.blocks.indexOf(block);
          return (content.blocks[i] as ChapterParagraph).text.trim().isEmpty;
        });
  }
}

class _ReplacementCacheKey {
  _ReplacementCacheKey(this.source, this.chapterTitle, this.snapshot);

  final ChapterContent source;
  final String chapterTitle;
  final TextReplacementSnapshot snapshot;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _ReplacementCacheKey) return false;
    return identical(source, other.source) &&
        chapterTitle == other.chapterTitle &&
        snapshot.revision == other.snapshot.revision &&
        snapshot.enabled == other.snapshot.enabled &&
        _sameRules(snapshot.rules, other.snapshot.rules);
  }

  @override
  int get hashCode => Object.hash(
    identityHashCode(source),
    source.blocks.length,
    source.legacyText.length,
    chapterTitle,
    snapshot.revision,
    snapshot.enabled,
  );
}

bool _sameRules(List<TextReplacementRule> a, List<TextReplacementRule> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final left = a[i];
    final right = b[i];
    if (left.id != right.id ||
        left.pattern != right.pattern ||
        left.replacement != right.replacement ||
        left.isRegex != right.isRegex ||
        left.enabled != right.enabled) {
      return false;
    }
  }
  return true;
}

class TextReplacementEngine {
  TextReplacementEngine._();
  static final instance = TextReplacementEngine._();
  static const Duration timeout = Duration(seconds: 1);
  final _cache = <_ReplacementCacheKey, TextReplacementResult>{};

  Future<void> validateRule(TextReplacementRule rule) => validateRules([rule]);

  Future<void> validateRules(List<TextReplacementRule> rules) async {
    if (rules.length > 50) throw const FormatException('最多添加 50 条规则');
    final ids = <String>{};
    for (final rule in rules) {
      rule.validateStructure();
      if (!ids.add(rule.id)) throw const FormatException('规则标识重复');
    }
    if (!rules.any((rule) => rule.isRegex)) return;
    if (!RustReaderBridge.isReady) {
      throw StateError('Rust 核心尚未初始化，无法校验正则替换规则');
    }
    final outcome = await RustReaderBridge.validateReplacementRules(rules);
    if (outcome == null || outcome.ok) return;
    throw FormatException(outcome.error ?? '替换规则无效');
  }

  Future<TextReplacementResult> transform({
    required ChapterContent source,
    required String chapterTitle,
    required TextReplacementSnapshot snapshot,
    TextReplacementCancellation? cancellation,
  }) async {
    TextReplacementResult original([String? error]) => TextReplacementResult(
      source: source,
      content: source,
      snapshotRevision: snapshot.revision,
      error: error,
    );
    if (!snapshot.active || cancellation?.cancelled == true) return original();
    final key = _ReplacementCacheKey(source, chapterTitle, snapshot);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return cached;
    }
    TextReplacementResult result;
    try {
      if (!RustReaderBridge.isReady) {
        return original('Rust 核心尚未初始化，无法执行正文替换');
      }
      final rustResult = await RustReaderBridge.replaceChapterContent(
        source: source,
        chapterTitle: chapterTitle,
        snapshot: snapshot,
      );
      if (cancellation?.cancelled == true) return original();
      if (rustResult == null) {
        return original('正文替换引擎不可用');
      }
      result = rustResult;
    } catch (error) {
      if (cancellation?.cancelled == true) return original();
      result = original(error is FormatException ? error.message : '$error');
    }
    _cache[key] = result;
    while (_cache.length > 8) {
      _cache.remove(_cache.keys.first);
    }
    return result;
  }
}
