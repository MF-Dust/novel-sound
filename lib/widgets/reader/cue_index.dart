import '../../models/audio_extra.dart';
import '../../src/rust/api.dart' as rust;
import '../../src/rust/frb_generated.dart';
import '../../src/rust/reader.dart' as rust_reader;
import 'reader_chapter_layout.dart';

/// 字幕里的一句，在正文中的落点（章节显示文本 UTF-16 下标）。
class CueSpan {
  const CueSpan({
    required this.start,
    required this.end,
    required this.cueIndex,
    required this.startMs,
    required this.endMs,
  });

  final int start;
  final int end;
  final int cueIndex;
  final int startMs;
  final int endMs;

  Duration get startPosition => Duration(milliseconds: startMs);

  int spokenOffset(int ms) {
    if (endMs <= startMs) return start;
    final t = ((ms - startMs) / (endMs - startMs)).clamp(0.0, 1.0);
    final spanLen = end - start;
    if (spanLen <= 1) return start;
    final advance = (spanLen * t).floor().clamp(0, spanLen - 1);
    return start + advance;
  }

  @override
  String toString() => 'CueSpan[$start,$end) cue=$cueIndex $startMs→$endMs';
}

/// 「正文字符位置 ↔ 音频时间」对照表；构建逻辑已下沉至 Rust（`fqapi-reader::cue_index`）。
class CueIndex {
  const CueIndex._(this.spans);

  static const empty = CueIndex._([]);

  /// 字幕与正文之间可忽略的标点与空白（供阅读页兜底搜索复用同一规则）。
  static final RegExp cueNoise = RegExp(
    r'[\s，。！？；：、“”‘’（）《》〈〉…—·,.!?;:"()\[\]{}]',
  );

  final List<CueSpan> spans;

  bool get isEmpty => spans.isEmpty;
  bool get isNotEmpty => spans.isNotEmpty;

  factory CueIndex.build({
    required ReaderChapterLayout layout,
    required SubtitleTrack track,
  }) {
    if (track.isEmpty || layout.blocks.length <= 1) return empty;
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法构建字幕索引');
    }
    final built = rust.buildCueIndexSync(
      blocks: [
        for (final block in layout.blocks)
          rust_reader.CueLayoutBlockInputDto(
            start: block.start,
            end: block.end,
            text: block.text,
            isImage: block.isImage,
          ),
      ],
      cues: [
        for (var i = 0; i < track.cues.length; i++)
          rust_reader.CueEntryInputDto(
            startMs: track.cues[i].startMs,
            endMs: track.endMsAt(i),
            text: track.cues[i].text,
          ),
      ],
    );
    if (built.isEmpty) return empty;
    return CueIndex._([
      for (final s in built)
        CueSpan(
          start: s.start,
          end: s.end,
          cueIndex: s.cueIndex,
          startMs: s.startMs,
          endMs: s.endMs,
        ),
    ]);
  }

  CueSpan? spanAtPositionMs(
    int ms, {
    int crossCueHoldMs = 0,
    (int, int)? currentRange,
  }) {
    if (spans.isEmpty) return null;
    var low = 0;
    var high = spans.length - 1;
    var found = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (spans[mid].startMs <= ms) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    if (found < 0) return null;
    if (crossCueHoldMs > 0 && found > 0 && currentRange != null) {
      final current = spans[found];
      final previous = spans[found - 1];
      if (previous.cueIndex != current.cueIndex &&
          ms < current.startMs + crossCueHoldMs &&
          currentRange == (previous.start, previous.end)) {
        return previous;
      }
    }
    return spans[found];
  }

  CueSpan? spanAtChar(int offset) {
    if (spans.isEmpty) return null;
    var low = 0;
    var high = spans.length - 1;
    var found = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (spans[mid].start <= offset) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return found < 0 ? spans.first : spans[found];
  }

  CueSpan? firstSpanIn(int blockStart, int blockEnd) {
    var low = 0;
    var high = spans.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (spans[mid].start < blockStart) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low < spans.length && spans[low].start < blockEnd
        ? spans[low]
        : null;
  }

  CueSpan? spanAtCharIn(int offset, int blockStart, int blockEnd) {
    final span = spanAtChar(offset);
    if (span == null) return null;
    return span.start < blockEnd && span.end > blockStart ? span : null;
  }
}
