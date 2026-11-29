// Legacy presentation from issue #288, fqapp-backup@f329399.
// Reads the current application stores; no legacy data or networking is copied.
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';
import '../home/home_design.dart';
import '../home/home_shelf.dart';

/// 首屏摘要：今日时长作大字，本周 / 累计 / 连续天数作一行副信息，下方可选
/// 附带每日阅读目标进度条。
class ClassicMineSummary extends StatelessWidget {
  final ReadingStats stats;
  final DateTime today;
  final int? goalMinutes;
  final VoidCallback? onTapGoal;

  const ClassicMineSummary({
    super.key,
    required this.stats,
    required this.today,
    this.goalMinutes,
    this.onTapGoal,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final todayMinutes = stats.minutesOn(today);
    final week = stats.weekMinutes(today);
    final streak = stats.streakDays(today);
    final detail = stats.isEmpty
        ? '读书、听书、看漫的时长都会记在这里'
        : [
            '本周 ${formatReadingDuration(week)}',
            '累计 ${formatReadingDuration(stats.totalMinutes)}',
            if (streak > 0) '连续 $streak 天',
          ].join(' · ');
    final goal = goalMinutes;
    return Padding(
      padding: const EdgeInsets.fromLTRB(homeGutter, 8, homeGutter, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '今日阅读',
            style: TextStyle(fontSize: 13, height: 1.3, color: palette.muted),
          ),
          const SizedBox(height: 4),
          Text(
            todayMinutes > 0 ? formatReadingDuration(todayMinutes) : '还没开始',
            key: const ValueKey('mine-today-minutes'),
            style: TextStyle(
              fontSize: 30,
              height: 1.2,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.5,
              color: palette.ink,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            style: TextStyle(fontSize: 13, height: 1.4, color: palette.muted),
          ),
          if (goal != null) ...[
            const SizedBox(height: 10),
            _ClassicGoalStrip(
              todayMinutes: todayMinutes,
              goalMinutes: goal,
              onTap: onTapGoal,
            ),
          ],
        ],
      ),
    );
  }
}

class _ClassicGoalStrip extends StatelessWidget {
  const _ClassicGoalStrip({
    required this.todayMinutes,
    required this.goalMinutes,
    this.onTap,
  });

  final double todayMinutes;
  final int goalMinutes;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final active = goalMinutes > 0;
    final ratio = active ? (todayMinutes / goalMinutes).clamp(0.0, 1.0) : 0.0;
    final reached = active && todayMinutes >= goalMinutes;
    final label = !active
        ? '设定每日阅读目标'
        : reached
        ? '已达成今日目标（$goalMinutes 分钟）'
        : '今日目标 ${todayMinutes.round()} / $goalMinutes 分钟';

    final content = DecoratedBox(
        decoration: BoxDecoration(
          color: palette.eink ? Colors.white : palette.soft,
          borderRadius: BorderRadius.circular(10),
          border: palette.eink
              ? Border.all(color: Colors.black, width: 0.7)
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    reached ? LucideIcons.circle_check : LucideIcons.target,
                    size: 15,
                    color: reached ? palette.accentText : palette.muted,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.3,
                        fontWeight: FontWeight.w500,
                        color: reached ? palette.ink : palette.muted,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (onTap != null)
                    Icon(
                      LucideIcons.chevron_right,
                      size: 14,
                      color: palette.muted,
                    ),
                ],
              ),
              if (active) ...[
                const SizedBox(height: 7),
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 3,
                    backgroundColor: palette.eink
                        ? Colors.black.withValues(alpha: 0.14)
                        : palette.line,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      palette.eink ? Colors.black : palette.accentText,
                    ),
                  ),
                ),
              ],
          ],
        ),
      ),
    );
    if (onTap == null) return content;
    return HomePressable(
      key: const ValueKey('classic-mine-goal-strip'),
      onTap: onTap!,
      borderRadius: BorderRadius.circular(10),
      semanticLabel: label,
      child: content,
    );
  }
}
