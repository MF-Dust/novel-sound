//! Sentence-level UTF-16 range slicing for system TTS narration
//! (matching `lib/services/narration_sentence.dart`).

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TextRangeU16 {
    pub start: i32,
    pub end: i32,
}

#[inline]
fn is_sentence_ender(u: u16) -> bool {
    matches!(
        u,
        0x3002 // 。
        | 0xFF01 // ！
        | 0xFF1F // ？
        | 0x0021 // !
        | 0x003F // ?
        | 0xFF1B // ；
        | 0x003B // ;
        | 0x000A // \n
    )
}

#[inline]
fn is_sentence_trailer(u: u16) -> bool {
    matches!(
        u,
        0x300D // 」
        | 0x300F // 』
        | 0x201D // ”
        | 0x2019 // ’
        | 0x0022 // "
        | 0x0027 // '
        | 0xFF09 // ）
        | 0x0029 // )
        | 0x300B // 》
        | 0x3009 // 〉
        | 0x3011 // 】
    )
}

#[inline]
fn is_whitespace_u16(u: u16) -> bool {
    matches!(
        u,
        0x0009..=0x000D
            | 0x0020
            | 0x0085
            | 0x00A0
            | 0x1680
            | 0x2000..=0x200A
            | 0x2028
            | 0x2029
            | 0x202F
            | 0x205F
            | 0x3000
            | 0xFEFF
    )
}

/// Returns the next utterance UTF-16 range starting at `cursor` (surrogate-safe).
pub fn next_sentence_range(text: &str, cursor: i32, max_length: i32) -> Option<TextRangeU16> {
    let units: Vec<u16> = text.encode_utf16().collect();
    let len = units.len();
    let mut start = cursor.max(0) as usize;
    if start > len {
        start = len;
    }
    while start < len && is_whitespace_u16(units[start]) {
        start += 1;
    }
    if start >= len {
        return None;
    }
    let cap = max_length.max(1) as usize;
    let limit = start.saturating_add(cap);
    let mut end = start;
    while end < len && end < limit && !is_sentence_ender(units[end]) {
        end += 1;
    }
    if end < len && is_sentence_ender(units[end]) {
        end += 1;
        while end < len && is_sentence_trailer(units[end]) {
            end += 1;
        }
    }
    if end > start && end < len && (0xDC00..=0xDFFF).contains(&units[end]) {
        end -= 1;
    }
    if end <= start {
        return None;
    }
    Some(TextRangeU16 {
        start: start as i32,
        end: end as i32,
    })
}

/// Returns the sentence UTF-16 range containing `offset`, clamped to `[lower, upper)`.
pub fn sentence_range_at(
    text: &str,
    offset: i32,
    lower: i32,
    upper: i32,
) -> Option<TextRangeU16> {
    let units: Vec<u16> = text.encode_utf16().collect();
    let len = units.len();
    let from = (lower.max(0) as usize).min(len);
    let to = (upper.max(0) as usize).clamp(from, len);
    if to <= from {
        return None;
    }
    let at = (offset.max(0) as usize).clamp(from, to - 1);
    let mut start = at;
    while start > from && !is_sentence_ender(units[start - 1]) {
        start -= 1;
    }
    while start < at
        && !is_sentence_ender(units[start])
        && (is_sentence_trailer(units[start]) || is_whitespace_u16(units[start]))
    {
        start += 1;
    }
    let mut end = start;
    while end < to && !is_sentence_ender(units[end]) {
        end += 1;
    }
    if end < to {
        end += 1;
        while end < to && is_sentence_trailer(units[end]) {
            end += 1;
        }
    }
    if end <= start {
        return None;
    }
    Some(TextRangeU16 {
        start: start as i32,
        end: end as i32,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn title_is_separate_from_body() {
        let text = "第一章\n第一句。第二句。";
        let first = next_sentence_range(text, 0, 300).unwrap();
        assert_eq!((first.start, first.end), (0, 4));
        let second = next_sentence_range(text, first.end, 300).unwrap();
        assert_eq!((second.start, second.end), (4, 8));
    }

    #[test]
    fn avoids_splitting_surrogate_pair() {
        let text = "a😀b";
        let first = next_sentence_range(text, 0, 2).unwrap();
        // 'a' (1) + half of 😀 (2) would split surrogate pair, so back off to 1.
        assert_eq!((first.start, first.end), (0, 1));
    }

    #[test]
    fn sentence_range_at_respects_closing_quotes() {
        let text = "他说：“你好。”然后走了。";
        let r = sentence_range_at(text, 10, 0, text.encode_utf16().count() as i32).unwrap();
        assert_eq!(r.start, 8);
    }
}
