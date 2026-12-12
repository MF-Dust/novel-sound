/// Maximum sentence length in UTF-16 code units (matching Dart `String.length`).
pub const MAX_SENTENCE_CHARS: usize = 60;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubtitleAnchorInput {
    pub start_para: i32,
    pub start_para_off: i32,
    pub start_time_ms: i32,
    pub is_title: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SubtitleCue {
    pub start_ms: i32,
    pub text: String,
}

#[inline]
fn utf16_len(s: &str) -> usize {
    if s.is_ascii() {
        s.len()
    } else {
        s.encode_utf16().count()
    }
}

#[inline]
fn is_sentence_end(ch: char) -> bool {
    matches!(
        ch,
        '\u{3002}' // 。
        | '\u{FF01}' // ！
        | '\u{FF1F}' // ？
        | '!'
        | '?'
        | '\u{2026}' // …
    )
}

#[inline]
fn is_closing_quote(ch: char) -> bool {
    matches!(
        ch,
        '\u{201D}' // ”
        | '\u{2019}' // ’
        | '\u{300D}' // 」
        | '\u{300F}' // 』
        | '\u{FF09}' // ）
        | ')'
        | ']'
        | '}'
    )
}

#[inline]
fn is_soft_unit(ch: char) -> bool {
    matches!(
        ch,
        '\u{FF0C}' // ，
        | ','
        | '\u{3001}' // 、
        | '\u{FF1B}' // ；
        | ';'
        | '\u{FF1A}' // ：
        | ':'
    )
}

#[inline]
fn dart_trim(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}')
}

/// Splits text into sentences at terminal punctuation while keeping trailing
/// runs of terminal marks and closing quotes attached, and subdivides sentences
/// longer than `MAX_SENTENCE_CHARS` UTF-16 code units at secondary punctuation.
pub fn split_sentences(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut buffer = String::new();
    let mut pending_end = false;

    let flush = |buffer: &mut String, pending_end: &mut bool, out: &mut Vec<String>| {
        let value = dart_trim(buffer);
        if !value.is_empty() {
            split_long(value, out);
        }
        buffer.clear();
        *pending_end = false;
    };

    for ch in text.chars() {
        if ch == '\n' || ch == '\r' {
            flush(&mut buffer, &mut pending_end, &mut out);
            continue;
        }
        if pending_end {
            if is_sentence_end(ch) || is_closing_quote(ch) {
                buffer.push(ch);
                continue;
            }
            flush(&mut buffer, &mut pending_end, &mut out);
        }
        buffer.push(ch);
        if is_sentence_end(ch) {
            pending_end = true;
        }
    }
    flush(&mut buffer, &mut pending_end, &mut out);
    out
}

/// Splits a sentence exceeding `MAX_SENTENCE_CHARS` at secondary punctuation,
/// keeping the delimiter attached to the preceding chunk.
fn split_long(value: &str, out: &mut Vec<String>) {
    if utf16_len(value) <= MAX_SENTENCE_CHARS {
        out.push(value.to_string());
        return;
    }

    let mut chunk = String::new();
    let mut chunk_u16 = 0usize;
    let mut start_byte = 0usize;

    for (idx, ch) in value.char_indices() {
        if !is_soft_unit(ch) {
            continue;
        }
        let end_byte = idx + ch.len_utf8();
        let candidate = &value[start_byte..end_byte];
        let cand_u16 = utf16_len(candidate);
        if !chunk.is_empty() && chunk_u16 + cand_u16 > MAX_SENTENCE_CHARS {
            out.push(std::mem::take(&mut chunk));
            chunk_u16 = 0;
        }
        chunk.push_str(candidate);
        chunk_u16 += cand_u16;
        start_byte = end_byte;
    }

    let rest = &value[start_byte..];
    let rest_u16 = utf16_len(rest);
    if !chunk.is_empty() && chunk_u16 + rest_u16 > MAX_SENTENCE_CHARS {
        out.push(std::mem::take(&mut chunk));
    }
    chunk.push_str(rest);
    if !chunk.is_empty() {
        out.push(chunk);
    }
}

/// Converts `/timepoints` `(start_para, start_para_off, start_time_ms)` anchors
/// into monotonically increasing `(utf16_offset, start_ms)` pairs, verifying a
/// full `0..paragraphs.len()-1` bijection before trusting paragraph indices.
fn anchor_pairs(text: &str, anchors: &[SubtitleAnchorInput]) -> Vec<(usize, i32)> {
    if anchors.is_empty() {
        return Vec::new();
    }

    let normalized: std::borrow::Cow<'_, str> = if text.contains("\r\n") {
        std::borrow::Cow::Owned(text.replace("\r\n", "\n"))
    } else {
        std::borrow::Cow::Borrowed(text)
    };
    let mut starts = Vec::new();
    let mut para_u16_lens = Vec::new();
    let mut acc = 0usize;
    for paragraph in normalized.split('\n') {
        let len_u16 = utf16_len(paragraph);
        starts.push(acc);
        para_u16_lens.push(len_u16);
        acc += len_u16 + 1;
    }

    let para_count = starts.len();
    let words = para_count.div_ceil(64);
    let mut seen = vec![0u64; words];
    let mut distinct_valid = 0usize;
    let mut has_negative_or_oob = false;
    let mut body_count = 0usize;
    // Note: original inserts every non-title `point.start_para` into HashSet and compares len == para_count.
    // Track extra negative/oob values only in the rare error case via a tiny fallback Vec.
    let mut extras = Vec::new();
    for point in anchors {
        if point.is_title {
            continue;
        }
        body_count += 1;
        let idx = point.start_para;
        if idx >= 0 && (idx as usize) < para_count {
            let u = idx as usize;
            let w = u >> 6;
            let bit = 1u64 << (u & 63);
            if seen[w] & bit == 0 {
                seen[w] |= bit;
                distinct_valid += 1;
            }
        } else {
            has_negative_or_oob = true;
            if !extras.contains(&idx) {
                extras.push(idx);
            }
        }
    }
    if body_count == 0 {
        return Vec::new();
    }
    let total_distinct = distinct_valid + if has_negative_or_oob { extras.len() } else { 0 };
    if total_distinct != para_count || (seen[0] & 1) == 0 {
        return Vec::new();
    }

    let total_text_u16 = utf16_len(text);
    let mut pairs: Vec<(usize, i32)> = Vec::with_capacity(body_count);
    for point in anchors {
        if point.is_title || point.start_para < 0 {
            continue;
        }
        let para = point.start_para as usize;
        if para >= starts.len() {
            continue;
        }
        let clamped_off = point.start_para_off.clamp(0, para_u16_lens[para] as i32) as usize;
        let offset = starts[para] + clamped_off;
        if offset > total_text_u16 {
            continue;
        }
        if let Some(&(prev_off, prev_ms)) = pairs.last() {
            if offset <= prev_off || point.start_time_ms < prev_ms {
                continue;
            }
        }
        pairs.push((offset, point.start_time_ms));
    }
    pairs
}

#[inline]
fn interpolate_between(prev: (usize, i32), curr: (usize, i32), offset: usize) -> i32 {
    let span = curr.0 as isize - prev.0 as isize;
    if span <= 0 {
        return curr.1;
    }
    let ratio = (offset as f64 - prev.0 as f64) / (span as f64);
    (prev.1 as f64 + (curr.1 - prev.1) as f64 * ratio).round() as i32
}

/// Synthesizes approximate subtitle cues across `[0, duration_ms]` from chapter
/// text and optional `/timepoints` anchors, matching Dart `SubtitleSynthesis.build`.
pub fn synthesize_subtitles(
    text: &str,
    duration_ms: i32,
    anchors: &[SubtitleAnchorInput],
) -> Vec<SubtitleCue> {
    if duration_ms <= 0 {
        return Vec::new();
    }
    let sentences = split_sentences(text);
    if sentences.is_empty() {
        return Vec::new();
    }

    let mut offsets = Vec::with_capacity(sentences.len());
    let mut cursor = 0usize;
    for sentence in &sentences {
        offsets.push(cursor);
        cursor += utf16_len(sentence);
    }
    let total_chars = cursor;
    if total_chars == 0 {
        return Vec::new();
    }

    let pairs = anchor_pairs(text, anchors);
    let mut cues = Vec::with_capacity(sentences.len());
    let mut last_ms = -1i32;

    if pairs.is_empty() {
        for (sentence, offset) in sentences.into_iter().zip(offsets) {
            let start_ms =
                ((duration_ms as f64) * (offset as f64) / (total_chars as f64)).round() as i32;
            let clamped = start_ms.max(last_ms);
            cues.push(SubtitleCue {
                start_ms: clamped,
                text: sentence,
            });
            last_ms = clamped;
        }
        return cues;
    }

    let first = pairs[0];
    let last = pairs[pairs.len() - 1];
    let remaining_chars = total_chars as isize - last.0 as isize;
    let remaining_ms = duration_ms - last.1;
    let mut pair_index = 1usize;

    for (sentence, offset) in sentences.into_iter().zip(offsets) {
        let start_ms = if offset <= first.0 {
            let ratio = if first.0 == 0 {
                0.0
            } else {
                offset as f64 / first.0 as f64
            };
            ((first.1 as f64) * ratio)
                .round()
                .clamp(0.0, duration_ms as f64) as i32
        } else {
            while pair_index < pairs.len() && offset > pairs[pair_index].0 {
                pair_index += 1;
            }
            if pair_index < pairs.len() {
                interpolate_between(pairs[pair_index - 1], pairs[pair_index], offset)
            } else if remaining_chars <= 0 || remaining_ms <= 0 {
                last.1.clamp(0, duration_ms)
            } else {
                let ratio = (offset - last.0) as f64 / remaining_chars as f64;
                (last.1 as f64 + remaining_ms as f64 * ratio)
                    .round()
                    .clamp(0.0, duration_ms as f64) as i32
            }
        };
        let clamped = start_ms.max(last_ms);
        cues.push(SubtitleCue {
            start_ms: clamped,
            text: sentence,
        });
        last_ms = clamped;
    }

    cues
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_sentences_with_closing_quotes_and_ellipsis() {
        let text = "“你好……？”他问道。\r\n第二句！「真的吗！」\n第三句";
        assert_eq!(
            split_sentences(text),
            vec![
                "“你好……？”".to_string(),
                "他问道。".to_string(),
                "第二句！".to_string(),
                "「真的吗！」".to_string(),
                "第三句".to_string(),
            ]
        );
    }

    #[test]
    fn splits_long_sentence_at_soft_punctuation_by_utf16_length() {
        // 30 BMP chars + comma + 35 BMP chars -> exceeds 60 UTF-16 code units.
        let part1 = "一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十，"; // 31 units
        let part2 = "甲乙丙丁戊己庚辛壬癸甲乙丙丁戊己庚辛壬癸甲乙丙丁戊己庚辛壬癸甲乙丙丁戊"; // 35 units
        let text = format!("{part1}{part2}。");
        let sentences = split_sentences(&text);
        assert_eq!(sentences, vec![part1.to_string(), format!("{part2}。")]);

        // Verify emoji (2 UTF-16 code units each) count towards MAX_SENTENCE_CHARS = 60.
        let emojis = "😀".repeat(20); // 40 UTF-16 units
        let after = "甲".repeat(25); // 25 UTF-16 units -> total 66 with comma
        let emoji_text = format!("{emojis}，{after}。");
        let split_emoji = split_sentences(&emoji_text);
        assert_eq!(
            split_emoji,
            vec![format!("{emojis}，"), format!("{after}。")]
        );
    }

    #[test]
    fn uniform_fallback_when_anchors_empty_or_bijection_fails() {
        let text = "第一句。\n第二句。\n第三句。";
        // Empty anchors -> uniform spacing
        let cues = synthesize_subtitles(text, 6000, &[]);
        assert_eq!(cues.len(), 3);
        assert_eq!(
            cues[0],
            SubtitleCue {
                start_ms: 0,
                text: "第一句。".to_string()
            }
        );
        assert_eq!(
            cues[1],
            SubtitleCue {
                start_ms: 2000,
                text: "第二句。".to_string()
            }
        );
        assert_eq!(
            cues[2],
            SubtitleCue {
                start_ms: 4000,
                text: "第三句。".to_string()
            }
        );

        // Missing para 1 (hole in 0..2) -> fails bijection and falls back to uniform
        let broken_anchors = vec![
            SubtitleAnchorInput {
                start_para: 0,
                start_para_off: 0,
                start_time_ms: 500,
                is_title: false,
            },
            SubtitleAnchorInput {
                start_para: 2,
                start_para_off: 0,
                start_time_ms: 5000,
                is_title: false,
            },
        ];
        let fallback_cues = synthesize_subtitles(text, 6000, &broken_anchors);
        assert_eq!(fallback_cues, cues);
    }

    #[test]
    fn anchored_linear_interpolation_and_monotonic_clamping() {
        let text = "甲乙丙。\n丁戊己。\n庚辛壬。";
        // Paragraph starts (with +1 for \n): para 0 -> 0 (len 4), para 1 -> 5 (len 4), para 2 -> 10 (len 4)
        // Sentence offsets (concatenated sentences without \n): 0, 4, 8; total_chars = 12.
        let anchors = vec![
            SubtitleAnchorInput {
                start_para: 0,
                start_para_off: 0,
                start_time_ms: 0,
                is_title: true,
            },
            SubtitleAnchorInput {
                start_para: 0,
                start_para_off: 1,
                start_time_ms: 1000,
                is_title: false,
            },
            SubtitleAnchorInput {
                start_para: 1,
                start_para_off: 2,
                start_time_ms: 4000,
                is_title: false,
            },
            SubtitleAnchorInput {
                start_para: 2,
                start_para_off: 0,
                start_time_ms: 7000,
                is_title: false,
            },
        ];
        let cues = synthesize_subtitles(text, 10000, &anchors);
        assert_eq!(cues.len(), 3);
        // offset 0 <= first.offset (1) -> ratio = 0 -> 0ms
        assert_eq!(cues[0].start_ms, 0);
        // offset 4 between (1, 1000) and (7, 4000): 1000 + 3000 * (3/6) = 2500ms
        assert_eq!(cues[1].start_ms, 2500);
        // offset 8 between (7, 4000) and (10, 7000): 4000 + 3000 * (1/3) = 5000ms
        assert_eq!(cues[2].start_ms, 5000);
    }
}
