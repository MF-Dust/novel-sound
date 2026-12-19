//! Reading statistics aggregation (matching `lib/models/reading_stats.dart`).

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

/// Pre-tracking history entries without measured read time count as 10 minutes.
pub const FLAT_BOOK_MINUTES: f64 = 10.0;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReadTimeEntryInput {
    pub day_key: String,
    pub book_id: String,
    pub seconds: f64,
    #[serde(default)]
    pub kind: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HistoryStatsInput {
    pub id: String,
    pub kind: String,
    pub time_ms: i64,
    /// Original JSON payload index so Dart can keep display metadata cleanly.
    pub index: u32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReadingRankOutput {
    pub id: String,
    pub kind: Option<String>,
    pub history_index: Option<u32>,
    pub minutes: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DayMinutesOutput {
    pub day_key: String,
    pub minutes: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReadingStatsSummary {
    pub day_minutes: Vec<DayMinutesOutput>,
    pub rank: Vec<ReadingRankOutput>,
    pub listening_minutes: f64,
    pub total_minutes: f64,
    pub week_minutes: f64,
    pub streak_days: u32,
    pub active_days: u32,
    pub window_30_minutes: f64,
    pub window_30_active_days: u32,
    pub heatmap_window_minutes: f64,
    pub heatmap_window_active_days: u32,
    pub heatmap_max_minutes: f64,
    pub rolling_7_averages: Vec<f64>,
}

/// Howard Hinnant's `days_from_civil` (days since 1970-01-01).
fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let m = month + if month > 2 { -3 } else { 9 };
    let doy = (153 * m + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// Howard Hinnant's `civil_from_days` -> `(year, month, day)`.
fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    let year = y + if m <= 2 { 1 } else { 0 };
    (year, m, d)
}

/// Formats an unpadded calendar key matching Dart's `readingDayKey` (`2026-1-2`).
pub fn day_key_from_days(days: i64) -> String {
    let (y, m, d) = civil_from_days(days);
    format!("{y}-{m}-{d}")
}

/// Weekday matching Dart's `DateTime.weekday`: Monday = 1 .. Sunday = 7.
fn weekday_from_days(days: i64) -> i64 {
    // 1970-01-01 was Thursday (4).
    ((days + 3).rem_euclid(7)) + 1
}

/// Converts a UTC-adjusted epoch millisecond timestamp (caller adds local TZ offset)
/// into unpadded `Y-M-D`.
fn day_key_from_local_ms(local_ms: i64) -> String {
    let days = local_ms.div_euclid(86_400_000);
    day_key_from_days(days)
}

/// Aggregates measured read-time entries and history fallback rows into summary
/// metrics for the Mine & Reading Statistics pages.
///
/// `today_year/month/day` and `tz_offset_ms` are supplied by Dart so local
/// timezone rules match the user's device exactly.
pub fn compute_reading_stats(
    read_time: &[ReadTimeEntryInput],
    history: &[HistoryStatsInput],
    today_year: i32,
    today_month: u32,
    today_day: u32,
    tz_offset_ms: i64,
) -> ReadingStatsSummary {
    let mut day_minutes: HashMap<String, f64> = HashMap::new();
    let mut seconds_by_id: HashMap<String, f64> = HashMap::new();
    let mut kinds: HashMap<String, String> = HashMap::new();
    let mut listening_seconds = 0.0f64;

    for row in read_time {
        if !row.seconds.is_finite() || row.seconds <= 0.0 {
            continue;
        }
        *day_minutes.entry(row.day_key.clone()).or_insert(0.0) += row.seconds / 60.0;
        *seconds_by_id.entry(row.book_id.clone()).or_insert(0.0) += row.seconds;
        let is_audio = row.kind.as_deref() == Some("audio") || row.book_id.starts_with("audio:");
        if is_audio {
            listening_seconds += row.seconds;
        }
        if let Some(kind) = row.kind.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            kinds
                .entry(row.book_id.clone())
                .or_insert_with(|| kind.to_string());
        }
    }

    let mut history_by_id: HashMap<&str, &HistoryStatsInput> = HashMap::new();
    for entry in history {
        history_by_id.entry(entry.id.as_str()).or_insert(entry);
    }

    let mut by_book: HashMap<String, ReadingRankOutput> = HashMap::new();
    for (id, &seconds) in &seconds_by_id {
        let minutes = seconds / 60.0;
        if minutes <= 0.0 {
            continue;
        }
        let hist = history_by_id.get(id.as_str()).copied();
        let kind = hist
            .map(|h| h.kind.clone())
            .or_else(|| kinds.get(id).cloned())
            .or_else(|| {
                if id.starts_with("audio:") {
                    Some("audio".to_string())
                } else {
                    None
                }
            });
        if kind.as_deref() == Some("manga") {
            continue;
        }
        by_book.insert(
            id.clone(),
            ReadingRankOutput {
                id: id.clone(),
                kind,
                history_index: hist.map(|h| h.index),
                minutes,
            },
        );
    }

    // Legacy history rows without measured time contribute a flat estimate.
    for entry in history {
        if seconds_by_id.contains_key(&entry.id) {
            continue;
        }
        let local_ms = entry.time_ms.saturating_add(tz_offset_ms);
        let key = day_key_from_local_ms(local_ms);
        *day_minutes.entry(key).or_insert(0.0) += FLAT_BOOK_MINUTES;
        if entry.kind == "manga" {
            continue;
        }
        by_book
            .entry(entry.id.clone())
            .and_modify(|item| item.minutes += FLAT_BOOK_MINUTES)
            .or_insert(ReadingRankOutput {
                id: entry.id.clone(),
                kind: Some(entry.kind.clone()),
                history_index: Some(entry.index),
                minutes: FLAT_BOOK_MINUTES,
            });
    }

    let mut rank: Vec<ReadingRankOutput> = by_book.into_values().collect();
    rank.sort_by(|a, b| b.minutes.total_cmp(&a.minutes));

    let total_minutes: f64 = day_minutes.values().sum();
    let active_days = day_minutes.values().filter(|&&m| m > 0.0).count() as u32;

    let today_days = days_from_civil(today_year as i64, today_month as i64, today_day as i64);
    let weekday = weekday_from_days(today_days);
    let mut week_minutes = 0.0f64;
    for back in 0..weekday {
        if let Some(&m) = day_minutes.get(&day_key_from_days(today_days - back)) {
            week_minutes += m;
        }
    }

    let mut streak_cursor = today_days;
    if day_minutes
        .get(&day_key_from_days(streak_cursor))
        .copied()
        .unwrap_or(0.0)
        <= 0.0
    {
        streak_cursor -= 1;
    }
    let mut streak_days = 0u32;
    while day_minutes
        .get(&day_key_from_days(streak_cursor))
        .copied()
        .unwrap_or(0.0)
        > 0.0
    {
        streak_days += 1;
        streak_cursor -= 1;
    }

    // Last 30 calendar days including today.
    let mut last_30 = Vec::with_capacity(30);
    let mut window_30_minutes = 0.0f64;
    let mut window_30_active_days = 0u32;
    for back in (0..30).rev() {
        let m = day_minutes
            .get(&day_key_from_days(today_days - back))
            .copied()
            .unwrap_or(0.0);
        window_30_minutes += m;
        if m > 0.0 {
            window_30_active_days += 1;
        }
        last_30.push(m);
    }

    let mut rolling_7_averages = Vec::with_capacity(30);
    for i in 0usize..30 {
        let start = i.saturating_sub(6);
        let slice = &last_30[start..=i];
        let sum: f64 = slice.iter().sum();
        rolling_7_averages.push(sum / slice.len() as f64);
    }

    // Sixteen calendar weeks ending in today's week (Monday first).
    let heatmap_start = today_days - (weekday - 1) - 15 * 7;
    let mut heatmap_window_minutes = 0.0f64;
    let mut heatmap_window_active_days = 0u32;
    let mut heatmap_max_minutes = 0.0f64;
    for offset in 0..112 {
        let m = day_minutes
            .get(&day_key_from_days(heatmap_start + offset))
            .copied()
            .unwrap_or(0.0);
        heatmap_window_minutes += m;
        if m > 0.0 {
            heatmap_window_active_days += 1;
        }
        if m > heatmap_max_minutes {
            heatmap_max_minutes = m;
        }
    }

    let mut sorted_days: Vec<DayMinutesOutput> = day_minutes
        .into_iter()
        .map(|(day_key, minutes)| DayMinutesOutput { day_key, minutes })
        .collect();
    sorted_days.sort_by(|a, b| a.day_key.cmp(&b.day_key));

    ReadingStatsSummary {
        day_minutes: sorted_days,
        rank,
        listening_minutes: listening_seconds / 60.0,
        total_minutes,
        week_minutes,
        streak_days,
        active_days,
        window_30_minutes,
        window_30_active_days,
        heatmap_window_minutes,
        heatmap_window_active_days,
        heatmap_max_minutes,
        rolling_7_averages,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aggregates_measured_legacy_and_streak() {
        let read_time = vec![
            ReadTimeEntryInput {
                day_key: "2026-12-18".into(),
                book_id: "b1".into(),
                seconds: 1800.0,
                kind: Some("book".into()),
            },
            ReadTimeEntryInput {
                day_key: "2026-12-17".into(),
                book_id: "audio:a1".into(),
                seconds: 600.0,
                kind: Some("audio".into()),
            },
        ];
        // Legacy entry for 2026-12-16 12:00 UTC
        let ms_dec16 = days_from_civil(2026, 12, 16) * 86_400_000 + 43_200_000;
        let history = vec![
            HistoryStatsInput {
                id: "b1".into(),
                kind: "book".into(),
                time_ms: ms_dec16,
                index: 0,
            },
            HistoryStatsInput {
                id: "b2".into(),
                kind: "book".into(),
                time_ms: ms_dec16,
                index: 1,
            },
            HistoryStatsInput {
                id: "m1".into(),
                kind: "manga".into(),
                time_ms: ms_dec16,
                index: 2,
            },
        ];
        let summary = compute_reading_stats(&read_time, &history, 2026, 12, 19, 0);
        // Today (19) empty, yesterday (18) 30m, 17 10m, 16 20m (b2 + m1 legacy)
        assert_eq!(summary.streak_days, 3);
        assert_eq!(summary.active_days, 3);
        assert!((summary.total_minutes - 60.0).abs() < 1e-9);
        assert!((summary.listening_minutes - 10.0).abs() < 1e-9);
        // manga excluded from rank (b1, audio:a1, b2)
        assert_eq!(summary.rank.len(), 3);
        assert_eq!(summary.rank[0].id, "b1");
        assert!((summary.rank[0].minutes - 30.0).abs() < 1e-9);
        assert!((summary.heatmap_max_minutes - 30.0).abs() < 1e-9);
        assert_eq!(summary.rolling_7_averages.len(), 30);
    }
}
