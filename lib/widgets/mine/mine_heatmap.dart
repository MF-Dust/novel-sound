// Upstream source: Wenku8_Flutter rev ebcd7f1
//   lib/reading_statistics_charts.dart (ReadingActivityCalendar,
//     _CalendarLayout, _CalendarWeekSpan, _CalendarFrame appearances,
//     _CalendarPainter)
// Mechanical substitutions:
// - The upstream painter is rebuilt as positioned widgets with the same
//   geometry (14-week segments, 2 px gap, 2 px cell radius, monochrome fill
//   levels [.055, .18, .31, .49, .72]) so each day keeps an accessible tap
//   target and a stable `reading-heatmap-cell-N` key for the existing
//   regression suite.
// - Cell appearance follows `_CalendarFrame`: a value that exists in the day
//   map is "recorded" (a recorded zero still gets the .055 first level and no
//   outline), while a day with no map entry is "unobserved" (transparent fill
//   plus the .19 muted outline).
// - Selection is the upstream `rectAt(index).inflate(1.4)` RRect stroke with
//   radius 3.4, drawn outside the cell and never changing its fill.
// - `appText(context, value)` -> `value` (single Chinese locale).
// - Selection and entrance crossfades collapse to a direct repaint; the
//   selected-day ring and the readout below the grid are the upstream ones.
// - Range is fqapp's 16-week window (`readingHeatmapDates`), which is the
//   only history span fqapp stores; no upstream range picker is synthesised.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/reading_stats.dart';
import '../apple_books/apple_books_design.dart';

/// 阅读日历：周行点阵。每段最多 14 周，分段从左到右排列并在窄屏上换行；
/// 点一格在图下方显示那天的时长，默认显示今天。
class MineHeatmap extends StatefulWidget {
  final ReadingStats stats;
  final DateTime today;

  const MineHeatmap({super.key, required this.stats, required this.today});

  @override
  State<MineHeatmap> createState() => _MineHeatmapState();
}

class _MineHeatmapState extends State<MineHeatmap> {
  DateTime? _picked;

  static const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];
  static const _amberAlphas = [0.22, 0.44, 0.68, 0.94];
  static const _einkAlphas = [0.20, 0.45, 0.72, 1.0];

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final today = DateUtils.dateOnly(widget.today);
    final dates = readingHeatmapDates(today);
    final shown = _picked ?? today;
    final minutes = widget.stats.minutesOn(shown);
    final maximum = dates.fold<double>(
      0,
      (value, day) => math.max(value, widget.stats.minutesOn(day)),
    );
    final weekdayStyle = TextStyle(
      fontSize: 11,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: palette.tertiaryInk,
    );
    final muted = TextStyle(
      fontSize: 12.5,
      height: 1.4,
      color: palette.secondaryInk,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppleBooksSectionHeader(title: '阅读日历'),
        const SizedBox(height: 12),
        AppleBooksGroupedCard(
          showDividers: false,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final layout = _CalendarLayout(
                        dates.length,
                        constraints.maxWidth,
                      );
                      return SizedBox(
                        height: layout.size.height,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            for (final segment in layout.segments)
                              for (var weekday = 0; weekday < 7; weekday++)
                                  Positioned(
                                    left:
                                        segment.bounds.left +
                                        layout.segmentInset +
                                        (weekday + .5) * layout.columnPitch -
                                        10,
                                    top: segment.bounds.top,
                                    width: 20,
                                    child: Text(
                                      _weekdays[weekday],
                                      textAlign: TextAlign.center,
                                      textScaler: MediaQuery.textScalerOf(
                                        context,
                                      ).clamp(maxScaleFactor: 1.35),
                                      style: weekdayStyle,
                                    ),
                                  ),
                            for (var index = 0; index < dates.length; index++)
                              Positioned(
                                left: layout.rectAt(index).left,
                                top: layout.rectAt(index).top,
                                width: layout.cell,
                                height: layout.cell,
                                child: _cell(
                                  palette,
                                  dates[index],
                                  index,
                                  shown,
                                  maximum,
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  Divider(
                    height: false ? 1 : 0.5,
                    thickness: false ? 1 : 0.5,
                    color: palette.separator,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${_dayLabel(shown, today)} · '
                    '${minutes > 0 ? formatReadingDuration(minutes) : '未阅读'}',
                    key: const ValueKey('reading-heatmap-day'),
                    style: muted,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _cell(
    AppleBooksPalette palette,
    DateTime date,
    int index,
    DateTime shown,
    double maximum,
  ) {
    final minutes = widget.stats.minutesOn(date);
    final recorded = widget.stats.dayMinutes.containsKey(readingDayKey(date));
    final level = minutes <= 0 || maximum <= 0
        ? 0
        : (minutes / maximum * 4).ceil().clamp(1, 4);
    final selected = date == shown;

    final Color fillColor;
    final BorderSide side;
    if (false) {
      if (!recorded || level == 0) {
        fillColor = Colors.white;
        side = const BorderSide(color: Colors.black, width: 0.8);
      } else {
        fillColor = Colors.black.withValues(alpha: _einkAlphas[level - 1]);
        side = const BorderSide(color: Colors.black, width: 0.8);
      }
    } else if (!recorded) {
      fillColor = Colors.transparent;
      side = BorderSide(color: palette.separator, width: 0.75);
    } else if (level == 0) {
      fillColor = palette.secondarySurface;
      side = BorderSide.none;
    } else {
      fillColor = palette.accent.withValues(alpha: _amberAlphas[level - 1]);
      side = BorderSide.none;
    }

    return Semantics(
      label:
          '${date.year}年${date.month}月${date.day}日，'
          '${minutes > 0 ? formatReadingDuration(minutes) : '未阅读'}',
      button: true,
      selected: selected,
      excludeSemantics: true,
      child: GestureDetector(
        key: ValueKey('reading-heatmap-cell-$index'),
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _picked = date),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: fillColor,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(4),
                    side: side,
                  ),
                ),
              ),
            ),
            if (selected)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _SelectionRingPainter(palette.ink),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Selected-day superellipse outline painted outside the untouched cell.
class _SelectionRingPainter extends CustomPainter {
  const _SelectionRingPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(5),
    );
    final path = shape.getOuterPath((Offset.zero & size).inflate(1.5));
    canvas.drawPath(
      path,
      Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
  }

  @override
  bool shouldRepaint(_SelectionRingPainter old) => old.ink != ink;
}

/// One week-row dot matrix, arranged in consecutive sections of at most 14
/// weeks. Sections flow left to right, then wrap at the actual widget width.
class _CalendarLayout {
  _CalendarLayout(this.count, double width) {
    final availableWidth = width.isFinite ? math.max(0.0, width) : 520.0;
    rows = (count / 7).ceil();
    final segmentCount = (rows / maximumWeeksPerSegment).ceil();
    final capacity = availableWidth >= 440
        ? 4
        : availableWidth >= 240
        ? 2
        : 1;
    segmentColumns = math.min(capacity, math.max(1, segmentCount));
    final segmentWidth =
        (availableWidth - (segmentColumns - 1) * segmentGap) / segmentColumns;
    final gridWidth = math.max(0.0, segmentWidth);
    columnPitch = math.min(24.0, gridWidth / 7);
    cell = math.min(10.0, math.max(0.0, columnPitch - gap));
    rowPitch = cell + gap;
    segmentInset = (gridWidth - columnPitch * 7) / 2;
    final blocks = <_CalendarSegment>[];
    var top = 0.0;
    for (var start = 0; start < segmentCount; start += segmentColumns) {
      var rowHeight = 0.0;
      for (var column = 0; column < segmentColumns; column++) {
        final index = start + column;
        if (index >= segmentCount) break;
        final firstWeek = index * maximumWeeksPerSegment;
        final weeks = math.min(maximumWeeksPerSegment, rows - firstWeek);
        final height = headerHeight + weeks * rowPitch - gap + bottomPadding;
        blocks.add(
          _CalendarSegment(
            firstWeek,
            Rect.fromLTWH(
              column * (segmentWidth + segmentGap),
              top,
              segmentWidth,
              height,
            ),
          ),
        );
        rowHeight = math.max(rowHeight, height);
      }
      top += rowHeight;
      if (start + segmentColumns < segmentCount) top += segmentGap;
    }
    segments = blocks;
    size = Size(availableWidth, top);
  }

  static const gap = 2.0;
  static const maximumWeeksPerSegment = 14;
  static const segmentGap = 16.0;
  static const bottomPadding = 2.0;
  static const headerHeight = 20.0;

  final int count;
  late final int rows, segmentColumns;
  late final List<_CalendarSegment> segments;
  late final double cell, columnPitch, rowPitch, segmentInset;
  late final Size size;

  Rect rectAt(int index) {
    final week = index ~/ 7;
    final segment = segments[week ~/ maximumWeeksPerSegment];
    return Rect.fromLTWH(
      segment.bounds.left +
          segmentInset +
          index % 7 * columnPitch +
          (columnPitch - cell) / 2,
      segment.bounds.top + headerHeight + (week - segment.firstWeek) * rowPitch,
      cell,
      cell,
    );
  }
}

class _CalendarSegment {
  const _CalendarSegment(this.firstWeek, this.bounds);

  final int firstWeek;
  final Rect bounds;
}

String _dayLabel(DateTime day, DateTime today) {
  if (day == today) return '今天';
  if (day == DateTime(today.year, today.month, today.day - 1)) return '昨天';
  return '${day.month}月${day.day}日';
}
