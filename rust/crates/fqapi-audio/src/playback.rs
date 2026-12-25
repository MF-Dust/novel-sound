//! Chapter title matching and paragraph-to-audio start time estimation helpers,
//! mirroring `lib/services/audio_playback_controller.dart` and
//! `lib/services/audio_time_point_lookup.dart`.

use std::collections::HashMap;

/// Paragraph ids at or above this threshold represent chapter title rows rather than body text
/// (upstream `AudioSyncPoint._titleParaBase`).
pub const TITLE_PARA_BASE: i64 = 10_000;

/// One `/timepoints` sync entry used for paragraph-to-audio start lookup.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioTimePointInput {
    pub start_time_ms: i64,
    pub start_para: i64,
    pub is_title: bool,
}

/// Subtitle cue used when aligning playback position across TTS voices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceSwitchCueInput {
    pub start_ms: i64,
    pub text: String,
}

/// Timepoint entry used when aligning playback position across TTS voices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceSwitchPointInput {
    pub start_ms: i64,
    pub start_para: i64,
    pub start_para_off: i64,
    pub end_para: i64,
    pub end_para_off: i64,
    pub is_title: bool,
    pub novel_item_id: String,
}

/// Result of aligning playback position when switching TTS voices in one chapter.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoiceSwitchMatchResult {
    pub position_ms: i64,
    pub mode: String,
}

impl AudioTimePointInput {
    /// Returns `true` when this point addresses body text rather than the chapter title.
    pub fn is_body(&self) -> bool {
        !self.is_title && self.start_para >= 0 && self.start_para < TITLE_PARA_BASE
    }
}

fn is_chapter_num_char(ch: char) -> bool {
    ch.is_ascii_digit()
        || matches!(
            ch,
            '零' | '〇'
                | '一'
                | '二'
                | '三'
                | '四'
                | '五'
                | '六'
                | '七'
                | '八'
                | '九'
                | '十'
                | '百'
                | '千'
                | '万'
                | '两'
        )
}

fn is_chapter_unit_char(ch: char) -> bool {
    matches!(ch, '章' | '节' | '集' | '回' | '话')
}

fn is_title_sep_char(ch: char) -> bool {
    matches!(ch, '、' | '.' | '，' | ',' | '：' | ':' | '·' | '-')
}

fn trim_dart_whitespace(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}')
}

/// Strips the leading chapter ordinal prefix so titles from different audio/text versions
/// (e.g. `第一章合着，我是出生头子！？` and `001 合着，我是出生头子！？`) compare equal.
pub fn chapter_core_title(title: &str) -> String {
    let trimmed = trim_dart_whitespace(title);
    let mut rest = None;

    if let Some(after_di) = trimmed.strip_prefix('第') {
        let mut s = after_di.trim_start_matches(char::is_whitespace);
        let num_end = s
            .char_indices()
            .take_while(|&(_, ch)| is_chapter_num_char(ch))
            .last()
            .map(|(idx, ch)| idx + ch.len_utf8());
        if let Some(end) = num_end {
            s = s[end..].trim_start_matches(char::is_whitespace);
            if let Some(first) = s.chars().next() {
                if is_chapter_unit_char(first) {
                    s = &s[first.len_utf8()..];
                }
            }
            rest = Some(s);
        }
    } else {
        let num_end = trimmed
            .char_indices()
            .take_while(|&(_, ch)| ch.is_ascii_digit())
            .last()
            .map(|(idx, ch)| idx + ch.len_utf8());
        if let Some(end) = num_end {
            rest = Some(&trimmed[end..]);
        }
    }

    let Some(mut tail) = rest else {
        return trimmed.to_string();
    };

    tail = tail.trim_start_matches(char::is_whitespace);
    if let Some(first) = tail.chars().next() {
        if is_title_sep_char(first) {
            tail = &tail[first.len_utf8()..];
        }
    }
    trim_dart_whitespace(tail).to_string()
}

fn chinese_digit(ch: char) -> Option<i64> {
    match ch {
        '零' | '〇' => Some(0),
        '一' => Some(1),
        '二' | '两' => Some(2),
        '三' => Some(3),
        '四' => Some(4),
        '五' => Some(5),
        '六' => Some(6),
        '七' => Some(7),
        '八' => Some(8),
        '九' => Some(9),
        _ => None,
    }
}

fn chinese_unit(ch: char) -> Option<i64> {
    match ch {
        '十' => Some(10),
        '百' => Some(100),
        '千' => Some(1000),
        '万' => Some(10_000),
        _ => None,
    }
}

fn parse_chinese_numeral(s: &str) -> Option<i64> {
    if s.is_empty() {
        return None;
    }
    let has_unit = s.chars().any(|ch| chinese_unit(ch).is_some());
    if !has_unit {
        let mut val: i64 = 0;
        for ch in s.chars() {
            let d = chinese_digit(ch)?;
            val = val.checked_mul(10)?.checked_add(d)?;
        }
        return Some(val);
    }

    let mut total: i64 = 0;
    let mut section: i64 = 0;
    let mut current: Option<i64> = None;

    for ch in s.chars() {
        if let Some(d) = chinese_digit(ch) {
            current = if d == 0 { None } else { Some(d) };
        } else {
            let unit = chinese_unit(ch)?;
            if unit == 10_000 {
                section = section.checked_add(current.take().unwrap_or(0))?;
                if section == 0 {
                    section = 1;
                }
                total = total.checked_add(section.checked_mul(unit)?)?;
                section = 0;
            } else {
                let factor = current.take().unwrap_or(1);
                section = section.checked_add(factor.checked_mul(unit)?)?;
            }
        }
    }

    total
        .checked_add(section)?
        .checked_add(current.unwrap_or(0))
}

fn parse_numeral_token(token: &str) -> Option<i64> {
    if token.is_empty() {
        return None;
    }
    if token.chars().all(|c| c.is_ascii_digit()) {
        return token.parse::<i64>().ok();
    }
    if token.chars().all(|c| !c.is_ascii_digit()) {
        return parse_chinese_numeral(token);
    }
    None
}

fn find_di_ordinal(title: &str, require_unit: bool) -> Option<i64> {
    let mut search = title;
    while let Some(pos) = search.find('第') {
        let after_di = &search[pos + '第'.len_utf8()..];
        let trimmed = after_di.trim_start_matches(char::is_whitespace);
        let token_end = trimmed
            .char_indices()
            .take_while(|&(_, ch)| is_chapter_num_char(ch))
            .last()
            .map(|(idx, ch)| idx + ch.len_utf8());
        if let Some(end) = token_end {
            let token = &trimmed[..end];
            let after_token = trimmed[end..].trim_start_matches(char::is_whitespace);
            let has_unit = after_token.chars().next().is_some_and(is_chapter_unit_char);
            if (!require_unit || has_unit) && !token.is_empty() {
                if let Some(val) = parse_numeral_token(token) {
                    return Some(val);
                }
            }
        }
        search = after_di;
    }
    None
}

/// Extracts the chapter ordinal from `title`, supporting both `第…[章节集回话]` forms
/// (Chinese numerals and Arabic digits) and Arabic numbers (`001 …`, `麻衣风水师01`),
/// plus leading Chinese numerals followed by whitespace or a chapter/separator marker.
pub fn chapter_ordinal(title: &str) -> Option<i64> {
    // 1. Prefer explicit `第...章/节/集/回/话` (e.g. `第一卷 第2章` -> 2, `第一章 1999年` -> 1).
    if let Some(n) = find_di_ordinal(title, true) {
        return Some(n);
    }
    // 2. Next check `第<num>` without unit suffix (e.g. `第12 标题`, `第十二 标题`).
    if let Some(n) = find_di_ordinal(title, false) {
        return Some(n);
    }
    // 3. Fall back to the first Arabic digit run anywhere in the title (`001 …`, `麻衣风水师01`).
    if let Some(start) = title.find(|c: char| c.is_ascii_digit()) {
        let tail = &title[start..];
        let end = tail
            .find(|c: char| !c.is_ascii_digit())
            .unwrap_or(tail.len());
        if let Ok(n) = tail[..end].parse::<i64>() {
            return Some(n);
        }
    }
    // 4. Finally check a leading Chinese numeral followed by end/whitespace/unit/separator
    //    (e.g. `十二、归来`), avoiding false positives on book words like `八鬼抬轿`.
    let trimmed = trim_dart_whitespace(title);
    let end = trimmed
        .char_indices()
        .take_while(|&(_, ch)| chinese_digit(ch).is_some() || chinese_unit(ch).is_some())
        .last()
        .map(|(idx, ch)| idx + ch.len_utf8())?;
    let next = trimmed[end..].chars().next();
    let valid_boundary = next
        .is_none_or(|ch| ch.is_whitespace() || is_chapter_unit_char(ch) || is_title_sep_char(ch));
    if !valid_boundary {
        return None;
    }
    parse_chinese_numeral(&trimmed[..end])
}

/// Finds the best-matching chapter index in `candidate_titles` for `text_title`.
///
/// Mirrors `AudioPlaybackController._narratorChapterIndex`:
/// 1. Match normalized core title (`chapter_core_title`) when non-empty.
/// 2. Otherwise fall back to matching `chapter_ordinal`.
/// 3. Returns `None` when neither matches (caller falls back to positional index).
pub fn match_narrator_chapter_index(
    text_title: &str,
    candidate_titles: &[String],
) -> Option<usize> {
    if candidate_titles.is_empty() {
        return None;
    }
    let want = chapter_core_title(text_title);
    if !want.is_empty() {
        for (i, candidate) in candidate_titles.iter().enumerate() {
            if chapter_core_title(candidate) == want {
                return Some(i);
            }
        }
    }
    if let Some(ordinal) = chapter_ordinal(text_title) {
        for (i, candidate) in candidate_titles.iter().enumerate() {
            if chapter_ordinal(candidate) == Some(ordinal) {
                return Some(i);
            }
        }
    }
    None
}

/// Resolves the start millisecond from `/timepoints` for a paragraph by `para_index`
/// or display `ordinal`, matching `startMsForParagraph` in `audio_time_point_lookup.dart`.
///
/// Tries `para_index` first, then `ordinal` (title excluded from numbering) and
/// `ordinal + 1` (title counted as paragraph 0).
pub fn lookup_start_ms_for_paragraph(
    points: &[AudioTimePointInput],
    para_index: Option<i64>,
    ordinal: i64,
) -> Option<i64> {
    if points.is_empty() {
        return None;
    }
    let mut starts: HashMap<i64, i64> = HashMap::new();
    for point in points {
        if !point.is_body() || point.start_time_ms < 0 {
            continue;
        }
        starts
            .entry(point.start_para)
            .and_modify(|existing| {
                if point.start_time_ms < *existing {
                    *existing = point.start_time_ms;
                }
            })
            .or_insert(point.start_time_ms);
    }
    if starts.is_empty() {
        return None;
    }
    if let Some(idx) = para_index {
        if let Some(&exact) = starts.get(&idx) {
            return Some(exact);
        }
    }
    if ordinal < 0 {
        return None;
    }
    if let Some(&ms) = starts.get(&ordinal) {
        return Some(ms);
    }
    ordinal
        .checked_add(1)
        .and_then(|next| starts.get(&next).copied())
}

/// Estimates start milliseconds from a reading-progress `fraction` (`0.0..=1.0`) and
/// total chapter `duration_ms`, matching `AudioPlaybackController._estimatedFromFraction`.
pub fn estimate_start_ms_from_fraction(fraction: Option<f64>, duration_ms: i64) -> Option<i64> {
    let f = fraction?;
    if !f.is_finite() || duration_ms <= 0 {
        return None;
    }
    let clamped = f.clamp(0.0, 1.0);
    if clamped <= 0.0 {
        return None;
    }
    let ms = ((duration_ms as f64) * clamped).round() as i64;
    Some(ms.clamp(0, duration_ms))
}

/// Resolves or estimates the playback start millisecond for a paragraph,
/// trying exact `/timepoints` lookup first and falling back to fraction estimation.
pub fn estimate_start_ms_for_paragraph(
    points: &[AudioTimePointInput],
    para_index: Option<i64>,
    ordinal: i64,
    fraction: Option<f64>,
    duration_ms: i64,
) -> Option<i64> {
    lookup_start_ms_for_paragraph(points, para_index, ordinal)
        .or_else(|| estimate_start_ms_from_fraction(fraction, duration_ms))
}

fn cue_index_at(cues: &[VoiceSwitchCueInput], position_ms: i64) -> Option<usize> {
    if cues.is_empty() || position_ms < 0 {
        return None;
    }
    let mut found = None;
    for (i, cue) in cues.iter().enumerate() {
        if cue.start_ms <= position_ms {
            found = Some(i);
        } else {
            break;
        }
    }
    found
}

fn unique_cue_boundary(track: &[VoiceSwitchCueInput], sentence: &str) -> Option<usize> {
    let mut found = None;
    for (i, cue) in track.iter().enumerate() {
        let first = cue.text.as_str();
        if first.is_empty() || !sentence.starts_with(first) {
            continue;
        }
        if first.len() < sentence.len() {
            let Some(second) = track.get(i + 1).map(|c| c.text.as_str()) else {
                continue;
            };
            if first.len() + second.len() != sentence.len() || &sentence[first.len()..] != second {
                continue;
            }
        }
        if found.is_some() {
            return None;
        }
        found = Some(i);
    }
    found
}

fn matching_cue_start_ms(
    from: &[VoiceSwitchCueInput],
    position_ms: i64,
    to: &[VoiceSwitchCueInput],
) -> Option<i64> {
    let index = cue_index_at(from, position_ms)?;
    if to.is_empty() {
        return None;
    }
    let text = from[index].text.as_str();
    if text.is_empty() {
        return None;
    }
    fn cue_line(track: &[VoiceSwitchCueInput], i: isize) -> Option<&str> {
        if i < 0 {
            None
        } else {
            track.get(i as usize).map(|c| c.text.as_str())
        }
    }
    let before = cue_line(from, index as isize - 1);
    let after = cue_line(from, index as isize + 1);
    let context_matches = |track: &[VoiceSwitchCueInput], i: usize| -> bool {
        before == cue_line(track, i as isize - 1) && after == cue_line(track, i as isize + 1)
    };

    let mut repeated = false;
    for (i, cue) in from.iter().enumerate() {
        if i != index && cue.text == text {
            if context_matches(from, i) {
                return None;
            }
            repeated = true;
        }
    }
    let mut exact: Option<i64> = None;
    let mut contextual: Option<i64> = None;
    for (i, cue) in to.iter().enumerate() {
        if cue.text != text {
            continue;
        }
        if exact.is_some() {
            repeated = true;
        }
        exact = Some(cue.start_ms);
        if !context_matches(to, i) {
            continue;
        }
        if contextual.is_some() {
            return None;
        }
        contextual = Some(cue.start_ms);
    }
    if repeated || exact.is_some() {
        return if repeated { contextual } else { exact };
    }

    // Some voices divide one sentence into two cues or merge two cues into one.
    // Require the entire sentence on both sides at unique cue boundaries.
    if text.chars().count() > 256 {
        return None;
    }
    let grouped = |sentence: &str| -> Option<i64> {
        if sentence.chars().count() < 8 {
            return None;
        }
        let target = unique_cue_boundary(to, sentence)?;
        if unique_cue_boundary(from, sentence)? != index {
            return None;
        }
        Some(to[target].start_ms)
    };

    let split = grouped(text);
    let Some(next) = after else {
        return split;
    };
    if next.is_empty() || text.chars().count() + next.chars().count() > 256 {
        return split;
    }
    let merged_sentence = format!("{text}{next}");
    let merged = grouped(&merged_sentence);
    if let (Some(a), Some(b)) = (split, merged) {
        if a != b {
            return None;
        }
    }
    split.or(merged)
}

fn matching_point_start_ms(
    from: &[VoiceSwitchPointInput],
    position_ms: i64,
    to: &[VoiceSwitchPointInput],
    chapter_id: &str,
) -> Option<i64> {
    if from.is_empty() || to.is_empty() || position_ms < 0 {
        return None;
    }
    let active = from
        .iter()
        .filter(|p| {
            !p.is_title
                && p.start_para >= 0
                && p.start_para < TITLE_PARA_BASE
                && p.start_ms >= 0
                && p.start_ms <= position_ms
                && (chapter_id.is_empty()
                    || p.novel_item_id.is_empty()
                    || p.novel_item_id == chapter_id)
        })
        .max_by_key(|p| p.start_ms)?;

    let mut exact: Option<i64> = None;
    let mut same_para: Option<i64> = None;
    for candidate in to {
        if candidate.is_title
            || candidate.start_para < 0
            || candidate.start_para >= TITLE_PARA_BASE
            || candidate.start_ms < 0
        {
            continue;
        }
        if !chapter_id.is_empty()
            && !candidate.novel_item_id.is_empty()
            && candidate.novel_item_id != chapter_id
        {
            continue;
        }
        if candidate.start_para == active.start_para {
            if same_para.is_none_or(|ms| candidate.start_ms < ms) {
                same_para = Some(candidate.start_ms);
            }
            let covers_offset = active.start_para_off >= candidate.start_para_off
                && (candidate.end_para > candidate.start_para
                    || active.start_para_off <= candidate.end_para_off);
            if covers_offset && exact.is_none_or(|ms| candidate.start_ms < ms) {
                exact = Some(candidate.start_ms);
            }
        }
    }
    exact.or(same_para)
}

/// Resolves the target playback position when switching TTS voices inside the
/// same unfinished chapter (port of upstream #927 matching logic):
/// 1. `text_range` via `/timepoints` paragraph/offset alignment;
/// 2. `subtitle` via exact/contextual/split/merged cue matching;
/// 3. `chapter_fraction` via same-chapter duration ratio;
/// 4. `elapsed` preserving `old_position_ms` when target duration is unknown.
#[allow(clippy::too_many_arguments)]
pub fn match_voice_switch_position(
    from_points: &[VoiceSwitchPointInput],
    to_points: &[VoiceSwitchPointInput],
    from_cues: &[VoiceSwitchCueInput],
    to_cues: &[VoiceSwitchCueInput],
    old_position_ms: i64,
    old_duration_ms: i64,
    new_duration_ms: i64,
    chapter_id: &str,
) -> VoiceSwitchMatchResult {
    let clamped_old = old_position_ms.max(0);
    let clamp_new = |ms: i64| -> i64 {
        let non_neg = ms.max(0);
        if new_duration_ms > 0 {
            non_neg.min(new_duration_ms)
        } else {
            non_neg
        }
    };
    if let Some(ms) = matching_point_start_ms(from_points, clamped_old, to_points, chapter_id) {
        if new_duration_ms <= 0 || ms < new_duration_ms {
            return VoiceSwitchMatchResult {
                position_ms: clamp_new(ms),
                mode: "text_range".to_string(),
            };
        }
    }
    if let Some(ms) = matching_cue_start_ms(from_cues, clamped_old, to_cues) {
        if ms >= 0 && (new_duration_ms <= 0 || ms < new_duration_ms) {
            return VoiceSwitchMatchResult {
                position_ms: clamp_new(ms),
                mode: "subtitle".to_string(),
            };
        }
    }
    if old_duration_ms > 0 && new_duration_ms > 0 {
        let fraction = (clamped_old as f64) / (old_duration_ms as f64);
        if let Some(est) = estimate_start_ms_from_fraction(Some(fraction), new_duration_ms) {
            return VoiceSwitchMatchResult {
                position_ms: est,
                mode: "chapter_fraction".to_string(),
            };
        }
    }
    VoiceSwitchMatchResult {
        position_ms: clamp_new(clamped_old),
        mode: "elapsed".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_title_normalizes_chinese_and_arabic_prefixes() {
        assert_eq!(
            chapter_core_title("第一章合着，我是出生头子！？"),
            "合着，我是出生头子！？"
        );
        assert_eq!(
            chapter_core_title("  001 合着，我是出生头子！？  "),
            "合着，我是出生头子！？"
        );
        assert_eq!(chapter_core_title("第 12 章 ： 风起云涌"), "风起云涌");
        assert_eq!(chapter_core_title("第十二集·归来"), "归来");
        assert_eq!(chapter_core_title("001-起航"), "起航");
        assert_eq!(chapter_core_title("第1章"), "");
        assert_eq!(chapter_core_title("序章"), "序章");
    }

    #[test]
    fn chapter_ordinal_parses_arabic_and_chinese_numerals() {
        assert_eq!(chapter_ordinal("第1章 起航"), Some(1));
        assert_eq!(chapter_ordinal("001 起航"), Some(1));
        assert_eq!(chapter_ordinal("麻衣风水师01"), Some(1));
        assert_eq!(chapter_ordinal("麻衣风水师00片花"), Some(0));
        assert_eq!(chapter_ordinal("九霄神帝02"), Some(2));

        assert_eq!(chapter_ordinal("第一章 合着"), Some(1));
        assert_eq!(chapter_ordinal("第十章"), Some(10));
        assert_eq!(chapter_ordinal("第十二回 归来"), Some(12));
        assert_eq!(chapter_ordinal("第二十三集"), Some(23));
        assert_eq!(chapter_ordinal("第一百零五章 1999年"), Some(105));
        assert_eq!(chapter_ordinal("第一千零一章"), Some(1001));
        assert_eq!(chapter_ordinal("第一万两千三百四十五章"), Some(12345));
        assert_eq!(chapter_ordinal("第零章 楔子"), Some(0));
        assert_eq!(chapter_ordinal("第一部 第2章"), Some(2));
        assert_eq!(chapter_ordinal("十二、归来"), Some(12));

        assert_eq!(chapter_ordinal("序章"), None);
        assert_eq!(chapter_ordinal("八鬼抬轿"), None);
        assert_eq!(chapter_ordinal("三体"), None);
    }

    #[test]
    fn match_narrator_chapter_index_matches_core_then_ordinal() {
        let candidates = vec![
            "麻衣风水师00片花".to_string(),
            "麻衣风水师01".to_string(),
            "002 合着，我是出生头子！？".to_string(),
        ];

        // Exact core title match beats ordinal mismatch
        assert_eq!(
            match_narrator_chapter_index("第99章 合着，我是出生头子！？", &candidates),
            Some(2)
        );
        // Core mismatch falls back to ordinal (1 -> index 1, skipping teaser 00)
        assert_eq!(
            match_narrator_chapter_index("第1章 八鬼抬轿", &candidates),
            Some(1)
        );
        // Chinese ordinal matches Arabic ordinal in narrator title
        assert_eq!(
            match_narrator_chapter_index("第一章 八鬼抬轿", &candidates),
            Some(1)
        );
        // No match
        assert_eq!(match_narrator_chapter_index("番外 尾声", &candidates), None);
        assert_eq!(match_narrator_chapter_index("第1章", &[]), None);
    }

    #[test]
    fn estimate_start_ms_for_paragraph_mirrors_lookup_and_fraction_fallback() {
        let points = vec![
            AudioTimePointInput {
                start_time_ms: 0,
                start_para: TITLE_PARA_BASE,
                is_title: true,
            },
            AudioTimePointInput {
                start_time_ms: 1200,
                start_para: 0,
                is_title: false,
            },
            AudioTimePointInput {
                start_time_ms: 2500,
                start_para: 0,
                is_title: false,
            },
            AudioTimePointInput {
                start_time_ms: 4800,
                start_para: 2,
                is_title: false,
            },
        ];

        // Exact para_index picks earliest point for that paragraph
        assert_eq!(
            estimate_start_ms_for_paragraph(&points, Some(0), 5, Some(0.5), 10_000),
            Some(1200)
        );
        // Ordinal fallback tries `ordinal` then `ordinal + 1`
        assert_eq!(
            estimate_start_ms_for_paragraph(&points, None, 1, Some(0.5), 10_000),
            Some(4800)
        );
        // Missing paragraph falls back to fraction * duration
        assert_eq!(
            estimate_start_ms_for_paragraph(&points, Some(99), 99, Some(0.25), 10_000),
            Some(2500)
        );
        // Invalid/zero fraction or non-positive duration yields None
        assert_eq!(
            estimate_start_ms_for_paragraph(&[], None, -1, Some(0.0), 10_000),
            None
        );
        assert_eq!(
            estimate_start_ms_for_paragraph(&[], None, -1, Some(f64::NAN), 10_000),
            None
        );
        assert_eq!(
            estimate_start_ms_for_paragraph(&[], None, -1, Some(0.5), 0),
            None
        );
        // Fraction > 1 clamps to duration_ms
        assert_eq!(
            estimate_start_ms_for_paragraph(&[], None, -1, Some(1.5), 10_000),
            Some(10_000)
        );
    }

    fn cue(start_ms: i64, text: &str) -> VoiceSwitchCueInput {
        VoiceSwitchCueInput {
            start_ms,
            text: text.to_string(),
        }
    }

    fn vpoint(
        start_ms: i64,
        start_para: i64,
        start_para_off: i64,
        end_para: i64,
        end_para_off: i64,
        novel_item_id: &str,
    ) -> VoiceSwitchPointInput {
        VoiceSwitchPointInput {
            start_ms,
            start_para,
            start_para_off,
            end_para,
            end_para_off,
            is_title: false,
            novel_item_id: novel_item_id.to_string(),
        }
    }

    #[test]
    fn match_voice_switch_prefers_timepoints_then_contextual_and_split_cues() {
        // 1. Timepoints win over subtitles
        let res = match_voice_switch_position(
            &[
                vpoint(20_000, 4, 0, 4, 9, "c1"),
                vpoint(25_000, 4, 10, 4, 19, "c1"),
            ],
            &[
                vpoint(38_000, 4, 0, 4, 9, "c1"),
                vpoint(43_000, 4, 10, 4, 19, "c1"),
            ],
            &[cue(20_000, "旧句子")],
            &[cue(35_000, "旧句子")],
            25_552,
            60_000,
            120_000,
            "c1",
        );
        assert_eq!(res.position_ms, 43_000);
        assert_eq!(res.mode, "text_range");

        // 2. Repeated cue uses surrounding context
        let old = [
            cue(1_000, "好"),
            cue(20_000, "门开了"),
            cue(25_000, "好"),
            cue(30_000, "他走出门"),
        ];
        let target = [
            cue(1_000, "好"),
            cue(31_000, "门开了"),
            cue(35_000, "好"),
            cue(41_000, "他走出门"),
        ];
        let res =
            match_voice_switch_position(&[], &[], &old, &target, 25_552, 60_000, 120_000, "c1");
        assert_eq!(res.position_ms, 35_000);
        assert_eq!(res.mode, "subtitle");

        // 3. Ambiguous target falls back to chapter fraction
        let ambig = [cue(0, "好"), cue(1_000, "好")];
        let res =
            match_voice_switch_position(&[], &[], &old, &ambig, 25_552, 60_000, 120_000, "c1");
        assert_eq!(res.position_ms, 51_104);
        assert_eq!(res.mode, "chapter_fraction");

        // 4. Split 1->2 cues and merged 2->1 cues match exact sentence
        let one = [cue(25_000, "打开窗户，远处传来一阵清脆的鸟鸣。")];
        let two = [
            cue(35_000, "打开窗户，"),
            cue(36_800, "远处传来一阵清脆的鸟鸣。"),
        ];
        let res_split =
            match_voice_switch_position(&[], &[], &one, &two, 25_552, 60_000, 120_000, "c1");
        assert_eq!(res_split.position_ms, 35_000);
        assert_eq!(res_split.mode, "subtitle");
        let two_src = [
            cue(25_000, "打开窗户，"),
            cue(26_800, "远处传来一阵清脆的鸟鸣。"),
        ];
        let one_dst = [cue(35_000, "打开窗户，远处传来一阵清脆的鸟鸣。")];
        let res_merged = match_voice_switch_position(
            &[],
            &[],
            &two_src,
            &one_dst,
            25_552,
            60_000,
            120_000,
            "c1",
        );
        assert_eq!(res_merged.position_ms, 35_000);
        assert_eq!(res_merged.mode, "subtitle");

        // 5. Different ending or repeated split falls back to fraction
        let bad_end = [cue(35_000, "打开窗户，"), cue(36_800, "屋外下着大雨。")];
        let res_bad =
            match_voice_switch_position(&[], &[], &one, &bad_end, 25_552, 60_000, 120_000, "c1");
        assert_eq!(res_bad.mode, "chapter_fraction");

        // 6. Unknown new duration preserves elapsed time
        let res_elapsed = match_voice_switch_position(&[], &[], &[], &[], 37_500, 60_000, 0, "c1");
        assert_eq!(res_elapsed.position_ms, 37_500);
        assert_eq!(res_elapsed.mode, "elapsed");
    }
}
