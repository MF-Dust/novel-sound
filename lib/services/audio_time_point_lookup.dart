import '../models/audio_time_track.dart';

/// 把「正文某一段」落到 `/timepoints` 时间轴上的起播毫秒。
///
/// 时间轴里的 `AudioSyncPoint.startPara` 是上游段号，而正文有两种来源：
///
/// * 带 `<p idx="N">` 的标记章节 —— 段号（[paraIndex]）直接可对；
/// * 纯文本章节（`/api/content`，一个 id 都不带）—— 只能按段序对。
///
/// 后者「标题算不算第 0 段」各家书源口径不一，所以两个口径都试一遍：先
/// [ordinal]（标题不计入），再 `ordinal + 1`（标题占第 0 段）。都对不上返回
/// null，调用方落回章首——错位的时间轴比没有更糟，宁可从头播。
int? startMsForParagraph(
  AudioTimeTrack track, {
  String? novelChapterId,
  int? paraIndex,
  required int ordinal,
}) {
  final targetChapter = novelChapterId?.trim() ?? '';
  final trackChapter = track.novelItemId.trim();
  // Match Rust's lookup_start_ms_for_paragraph even for unsorted input.
  // Only these three paragraph IDs can win, so no per-track map is needed.
  int? exact, direct, shifted;
  for (final point in track.points) {
    final id = point.startPara;
    final ms = point.startTime;
    if (!point.isBody || id < 0 || ms < 0) continue;
    if (targetChapter.isNotEmpty) {
      final pointChapter = point.novelItemId.trim();
      final effectiveChapter = pointChapter.isEmpty
          ? trackChapter
          : pointChapter;
      if (effectiveChapter.isNotEmpty && effectiveChapter != targetChapter) {
        continue;
      }
    }
    if (id == paraIndex) {
      if (exact == null || ms < exact) exact = ms;
    } else if (ordinal >= 0 && id == ordinal) {
      if (direct == null || ms < direct) direct = ms;
    } else if (ordinal >= 0 && id == ordinal + 1) {
      if (shifted == null || ms < shifted) shifted = ms;
    }
  }
  return exact ?? direct ?? shifted;
}
