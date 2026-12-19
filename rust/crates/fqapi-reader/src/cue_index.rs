//! Builds a monotonic chapter-offset <-> audio-time index (`CueSpan` list)
//! matching `lib/widgets/reader/cue_index.dart`.

use std::sync::LazyLock;

use regex::Regex;

const COMMA_SPLIT_THRESHOLD: usize = 20;
const MIN_PIECE_CHARS: usize = 5;
const PIECE_BASE_MS: i64 = 140;

static CUE_NOISE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"[\s，。！？；：、“”‘’（）《》〈〉…—·,.!?;:"()\[\]{}]"#)
        .expect("valid cue noise regex")
});

#[derive(Debug, Clone)]
pub struct CueLayoutBlockInput {
    pub start: i32,
    pub end: i32,
    pub text: String,
    pub is_image: bool,
}

#[derive(Debug, Clone)]
pub struct CueEntryInput {
    pub start_ms: i32,
    pub end_ms: i32,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CueSpanOutput {
    pub start: i32,
    pub end: i32,
    pub cue_index: i32,
    pub start_ms: i32,
    pub end_ms: i32,
}

#[inline]
fn is_noise(ch: char) -> bool {
    ch.is_whitespace()
        || matches!(
            ch,
            '，' | '。'
                | '！'
                | '？'
                | '；'
                | '：'
                | '、'
                | '“'
                | '”'
                | '‘'
                | '’'
                | '（'
                | '）'
                | '《'
                | '》'
                | '〈'
                | '〉'
                | '…'
                | '—'
                | '·'
                | ','
                | '.'
                | '!'
                | '?'
                | ';'
                | ':'
                | '"'
                | '('
                | ')'
                | '['
                | ']'
                | '{'
                | '}'
        )
}

#[inline]
fn is_comma_split(ch: char) -> bool {
    matches!(ch, '，' | '。' | '！' | '？' | '…' | '—' | '：' | '；')
}

#[inline]
fn is_closing_mark(ch: char) -> bool {
    matches!(ch, '”' | '’' | '」' | '』' | '）' | '】' | ']')
}

#[inline]
fn is_strong_boundary(ch: char) -> bool {
    matches!(ch, '。' | '！' | '？' | '…' | '—' | '；' | '!' | '?' | ';')
}

#[inline]
fn weight_of(ch: char) -> i64 {
    if matches!(ch, '…' | '—' | '。' | '！' | '？' | '；' | '!' | '?' | ';') {
        4
    } else if matches!(ch, '，' | '、' | '：' | ',' | ':') {
        2
    } else {
        1
    }
}

fn at_or_after(sorted: &[i32], value: i32) -> usize {
    sorted.partition_point(|&v| v < value)
}

fn block_end_for_offset(blocks: &[CueLayoutBlockInput], offset: i32) -> i32 {
    for b in blocks.iter().skip(1) {
        if b.start <= offset && offset < b.end {
            return b.end;
        }
    }
    blocks.get(1).map_or(i32::MAX, |b| b.end)
}

/// Flattens a `String` into UTF-16 code-unit slots mapped to their `char` (with
/// surrogate trailing halves kept distinct so indexing matches Dart UTF-16 slices).
#[derive(Clone, Copy)]
struct U16Unit {
    unit: u16,
    origin: i32,
    ch: Option<char>,
}

fn find_u16_subslice(haystack: &[u16], needle: &[u16], from: usize) -> Option<usize> {
    if needle.is_empty() {
        return Some(from.min(haystack.len()));
    }
    if from >= haystack.len() || needle.len() > haystack.len() - from {
        return None;
    }
    let first = needle[0];
    let last = haystack.len() - needle.len();
    let mut i = from;
    while i <= last {
        if haystack[i] == first && haystack[i..i + needle.len()] == *needle {
            return Some(i);
        }
        i += 1;
    }
    None
}

fn visible_count(units: &[U16Unit], from: usize, to: usize) -> usize {
    let mut n = 0usize;
    for item in &units[from..to] {
        if let Some(ch) = item.ch {
            if !is_noise(ch) {
                n += 1;
            }
        } else {
            // Trailing surrogate half belongs to a non-BMP symbol (e.g. emoji),
            // which Dart's regex also treats as a non-noise UTF-16 unit.
            n += 1;
        }
    }
    n
}

/// Builds the monotonic `CueSpan` table matching `CueIndex.build` in UTF-16 coordinates.
pub fn build_cue_index(
    blocks: &[CueLayoutBlockInput],
    cues: &[CueEntryInput],
) -> Vec<CueSpanOutput> {
    if cues.is_empty() || blocks.len() <= 1 {
        return Vec::new();
    }

    let mut combined: Vec<U16Unit> = Vec::new();
    let mut combined_u16: Vec<u16> = Vec::new();
    let mut origin: Vec<i32> = Vec::new();

    for block in blocks.iter().skip(1) {
        if block.is_image || block.text.is_empty() {
            continue;
        }
        let mut local_u16 = 0i32;
        for ch in block.text.chars() {
            let mut buf = [0u16; 2];
            let encoded = ch.encode_utf16(&mut buf);
            for (idx, &unit) in encoded.iter().enumerate() {
                let off = block.start + local_u16;
                combined.push(U16Unit {
                    unit,
                    origin: off,
                    ch: if idx == 0 { Some(ch) } else { None },
                });
                combined_u16.push(unit);
                origin.push(off);
                local_u16 += 1;
            }
        }
    }
    if origin.is_empty() {
        return Vec::new();
    }

    // Lazily constructed stripped representation (noise chars removed).
    let mut stripped_cache: Option<(Vec<u16>, Vec<i32>)> = None;
    let mut spans: Vec<CueSpanOutput> = Vec::new();
    let mut last_end: i32 = 0;

    for (cue_idx, cue) in cues.iter().enumerate() {
        let needle_str = cue.text.trim();
        if needle_str.is_empty() {
            continue;
        }
        let needle_u16: Vec<u16> = needle_str.encode_utf16().collect();

        let mut seg_start: Option<usize> = None;
        let mut seg_end: Option<usize> = None;
        let mut start: i32 = -1;
        let mut end: i32 = -1;

        let exact_pos =
            find_u16_subslice(&combined_u16, &needle_u16, at_or_after(&origin, last_end));
        if let Some(at) = exact_pos {
            seg_start = Some(at);
            seg_end = Some(at + needle_u16.len());
            start = origin[at];
            end = origin[at + needle_u16.len() - 1] + 1;
        } else {
            let bare_str = CUE_NOISE.replace_all(needle_str, "");
            if !bare_str.is_empty() {
                let (stripped_u16, stripped_origin) = stripped_cache.get_or_insert_with(|| {
                    let mut su = Vec::with_capacity(combined.len());
                    let mut so = Vec::with_capacity(combined.len());
                    for item in &combined {
                        let skip = item.ch.is_some_and(is_noise);
                        if !skip {
                            su.push(item.unit);
                            so.push(item.origin);
                        }
                    }
                    (su, so)
                });
                let bare_u16: Vec<u16> = bare_str.encode_utf16().collect();
                let search_from = at_or_after(stripped_origin, last_end);
                if let Some(at2) = find_u16_subslice(stripped_u16, &bare_u16, search_from) {
                    start = stripped_origin[at2];
                    end = stripped_origin[at2 + bare_u16.len() - 1] + 1;
                    let s_idx = at_or_after(&origin, start).min(origin.len() - 1);
                    let e_idx = at_or_after(&origin, end - 1).min(origin.len() - 1);
                    seg_start = Some(s_idx);
                    seg_end = Some(e_idx + 1);
                }
            }
        }

        if start < 0 || end <= start {
            continue;
        }

        // Expand noisy match tail to the next punctuation boundary (max 8 units, within block).
        if exact_pos.is_none() {
            if let Some(seg_tail) = seg_end {
                let block_end = block_end_for_offset(blocks, end - 1);
                let mut probe = seg_tail;
                while probe < combined.len() && origin[probe] < block_end && probe - seg_tail <= 8 {
                    if combined[probe].ch.is_some_and(is_comma_split) {
                        let mut e = probe + 1;
                        while e < combined.length_checked()
                            && origin[e] < block_end
                            && combined[e]
                                .ch
                                .is_some_and(|c| is_comma_split(c) || is_closing_mark(c))
                        {
                            e += 1;
                        }
                        seg_end = Some(e);
                        end = origin[e - 1] + 1;
                        break;
                    }
                    probe += 1;
                }
            }
        }

        if start < last_end {
            continue;
        }
        last_end = end;

        if let (Some(ss), Some(se)) = (seg_start, seg_end) {
            if se.saturating_sub(ss) >= COMMA_SPLIT_THRESHOLD {
                let mut pieces: Vec<(usize, usize, bool)> = Vec::new();
                let mut piece_start = ss;
                let mut k = ss;
                while k < se {
                    if let Some(ch) = combined[k].ch.filter(|&c| is_comma_split(c)) {
                        let mut e = k + 1;
                        let mut strong = is_strong_boundary(ch);
                        while e < se {
                            if let Some(next_ch) = combined[e].ch {
                                if is_comma_split(next_ch) || is_closing_mark(next_ch) {
                                    if is_strong_boundary(next_ch) {
                                        strong = true;
                                    }
                                    e += 1;
                                    continue;
                                }
                            }
                            break;
                        }
                        if strong || visible_count(&combined, piece_start, e) >= MIN_PIECE_CHARS {
                            pieces.push((piece_start, e, strong));
                            piece_start = e;
                        }
                        k = e;
                        continue;
                    }
                    k += 1;
                }
                if piece_start < se {
                    pieces.push((piece_start, se, true));
                }

                // Merge short trailing pieces back across weak boundaries only.
                let mut merged: Vec<(usize, usize)> = Vec::with_capacity(pieces.len());
                for (p, &(from, to, _)) in pieces.iter().enumerate() {
                    let prev_weak = p > 0 && !pieces[p - 1].2;
                    if !merged.is_empty()
                        && prev_weak
                        && visible_count(&combined, from, to) < MIN_PIECE_CHARS
                    {
                        if let Some(last) = merged.last_mut() {
                            last.1 = to;
                        }
                    } else {
                        merged.push((from, to));
                    }
                }

                if merged.len() > 1 {
                    let cue_start_ms = cue.start_ms as i64;
                    let cue_end_ms = cue.end_ms as i64;
                    let mut weights: Vec<i64> = Vec::with_capacity(merged.len());
                    for &(from, to) in &merged {
                        let mut w = 0i64;
                        for item in &combined[from..to] {
                            w += item.ch.map_or(1, weight_of);
                        }
                        weights.push(w.max(1));
                    }
                    let total: i64 = weights.iter().sum();
                    let duration = (cue_end_ms - cue_start_ms).clamp(0, 1 << 30);
                    let n = merged.len() as i64;
                    let flexible = duration - n * PIECE_BASE_MS;
                    let mut elapsed = 0i64;
                    for (p, &(from, to)) in merged.iter().enumerate() {
                        let pi = p as i64;
                        let piece_start_ms = cue_start_ms
                            + if flexible > 0 {
                                elapsed
                            } else {
                                duration * pi / n
                            };
                        if flexible > 0 {
                            elapsed += PIECE_BASE_MS + flexible * weights[p] / total;
                        }
                        let piece_end_ms = if p + 1 == merged.len() {
                            cue_end_ms
                        } else {
                            cue_start_ms
                                + if flexible > 0 {
                                    elapsed
                                } else {
                                    duration * (pi + 1) / n
                                }
                        };
                        spans.push(CueSpanOutput {
                            start: origin[from],
                            end: origin[to - 1] + 1,
                            cue_index: cue_idx as i32,
                            start_ms: piece_start_ms as i32,
                            end_ms: piece_end_ms as i32,
                        });
                    }
                    continue;
                }
            }
        }

        spans.push(CueSpanOutput {
            start,
            end,
            cue_index: cue_idx as i32,
            start_ms: cue.start_ms,
            end_ms: cue.end_ms,
        });
    }

    spans
}

trait SliceLen {
    fn length_checked(&self) -> usize;
}

impl<T> SliceLen for Vec<T> {
    #[inline]
    fn length_checked(&self) -> usize {
        self.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_utf16_emoji_and_punctuation_fallback() {
        let blocks = vec![
            CueLayoutBlockInput {
                start: 0,
                end: 5,
                text: "Title".into(),
                is_image: false,
            },
            CueLayoutBlockInput {
                start: 6,
                end: 9,
                text: "开头。".into(),
                is_image: false,
            },
            CueLayoutBlockInput {
                start: 10,
                end: 16,
                text: "你好，🌙！".into(),
                is_image: false,
            },
            CueLayoutBlockInput {
                start: 17,
                end: 21,
                text: "再 见。".into(),
                is_image: false,
            },
        ];
        let cues = vec![
            CueEntryInput {
                start_ms: 0,
                end_ms: 100,
                text: "开头。".into(),
            },
            CueEntryInput {
                start_ms: 100,
                end_ms: 200,
                text: "你好🌙".into(),
            },
            CueEntryInput {
                start_ms: 200,
                end_ms: 300,
                text: "再见".into(),
            },
        ];
        let spans = build_cue_index(&blocks, &cues);
        assert_eq!(spans.len(), 3);
        assert_eq!((spans[0].start, spans[0].end), (6, 9));
        assert_eq!((spans[1].start, spans[1].end), (10, 16));
        assert_eq!((spans[2].start, spans[2].end), (17, 21));
    }

    #[test]
    fn splits_long_cue_with_pause_weights() {
        let text = "鎏金梁柱，灵气充沛，天地之间一片寂静！众人纷纷抬头望去。";
        let len_u16 = text.encode_utf16().count() as i32;
        let blocks = vec![
            CueLayoutBlockInput {
                start: 0,
                end: 0,
                text: String::new(),
                is_image: false,
            },
            CueLayoutBlockInput {
                start: 0,
                end: len_u16,
                text: text.into(),
                is_image: false,
            },
        ];
        let cues = vec![CueEntryInput {
            start_ms: 0,
            end_ms: 5000,
            text: text.into(),
        }];
        let spans = build_cue_index(&blocks, &cues);
        assert!(spans.len() >= 2);
        assert_eq!(spans.first().unwrap().start_ms, 0);
        assert_eq!(spans.last().unwrap().end_ms, 5000);
        assert_eq!(spans.last().unwrap().end, len_u16);
    }
}
