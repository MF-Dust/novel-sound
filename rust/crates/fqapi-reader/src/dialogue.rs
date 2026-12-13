use std::collections::HashMap;

use super::html_parser::leading_title_index;
use super::{BlockDialogueRangesDto, DialogueRangeDto, ParsedChapterBlock};

#[inline]
fn closing_quote_for(unit: u16) -> Option<u16> {
    match unit {
        0x201C => Some(0x201D),
        0x2018 => Some(0x2019),
        0x300C => Some(0x300D),
        0x300E => Some(0x300F),
        0x0022 => Some(0x0022),
        _ => None,
    }
}

/// Scans balanced quoted passages in UTF-16 display-text coordinates matching `readerDialogueRanges`.
#[cfg(test)]
pub(crate) fn reader_dialogue_ranges(text: &str) -> Vec<(u32, u32)> {
    struct OpenQuote {
        start: u32,
        close: u16,
    }

    let mut open: Vec<OpenQuote> = Vec::new();
    let mut pairs: Vec<(u32, u32)> = Vec::new();
    let mut escaped = false;

    for (index, unit) in text.encode_utf16().enumerate() {
        if unit == 0x005C {
            escaped = !escaped;
            continue;
        }
        let escaped_quote = escaped && unit == 0x0022;
        escaped = false;
        if escaped_quote {
            continue;
        }
        if open.last().map(|o| o.close) == Some(unit) {
            let start = open.pop().expect("non-empty").start;
            pairs.push((start, index as u32 + 1));
        } else if let Some(close) = closing_quote_for(unit) {
            open.push(OpenQuote {
                start: index as u32,
                close,
            });
        }
    }

    if pairs.is_empty() {
        return Vec::new();
    }
    pairs.sort_by_key(|p| p.0);

    let mut ranges: Vec<(u32, u32)> = Vec::with_capacity(pairs.len());
    for pair in pairs {
        match ranges.last_mut() {
            None => ranges.push(pair),
            Some(last) if pair.0 > last.1 => ranges.push(pair),
            Some(last) if pair.1 > last.1 => last.1 = pair.1,
            Some(_) => {}
        }
    }
    ranges
}

/// Streams balanced quoted passages directly across block slices (virtual `\n`
/// between blocks) without materializing a joined copy of the entire chapter.
pub fn scan_dialogue_ranges(
    blocks: &[ParsedChapterBlock],
    chapter_title: &str,
    replaced_texts: &HashMap<usize, &str>,
) -> Vec<BlockDialogueRangesDto> {
    let title_idx = leading_title_index(blocks, chapter_title);

    struct BodySpan {
        block_index: usize,
        is_image: bool,
        start: u32,
        end: u32,
    }
    struct OpenQuote {
        start: u32,
        close: u16,
    }

    let mut body_spans: Vec<BodySpan> = Vec::with_capacity(blocks.len());
    let mut open: Vec<OpenQuote> = Vec::new();
    let mut pairs: Vec<(u32, u32)> = Vec::new();
    let mut escaped = false;
    let mut index: u32 = 0;

    for (idx, block) in blocks.iter().enumerate() {
        if Some(idx) == title_idx {
            continue;
        }
        if !body_spans.is_empty() {
            // Virtual '\n' separator between blocks resets backslash escaping.
            escaped = false;
            index += 1;
        }
        let text = if block.is_image {
            "\u{FFFC}"
        } else if let Some(&replaced) = replaced_texts.get(&idx) {
            replaced
        } else {
            block.text.as_str()
        };
        let start = index;
        for unit in text.encode_utf16() {
            if unit == 0x005C {
                escaped = !escaped;
                index += 1;
                continue;
            }
            let escaped_quote = escaped && unit == 0x0022;
            escaped = false;
            if !escaped_quote {
                if open.last().map(|o| o.close) == Some(unit) {
                    let q_start = open.pop().expect("non-empty").start;
                    pairs.push((q_start, index + 1));
                } else if let Some(close) = closing_quote_for(unit) {
                    open.push(OpenQuote {
                        start: index,
                        close,
                    });
                }
            }
            index += 1;
        }
        body_spans.push(BodySpan {
            block_index: idx,
            is_image: block.is_image,
            start,
            end: index,
        });
    }

    if body_spans.is_empty() || pairs.is_empty() {
        return Vec::new();
    }

    pairs.sort_by_key(|p| p.0);
    let mut ranges: Vec<(u32, u32)> = Vec::with_capacity(pairs.len());
    for pair in pairs {
        match ranges.last_mut() {
            None => ranges.push(pair),
            Some(last) if pair.0 > last.1 => ranges.push(pair),
            Some(last) if pair.1 > last.1 => last.1 = pair.1,
            Some(_) => {}
        }
    }

    let mut out = Vec::new();
    let mut first = 0usize;
    for span in &body_spans {
        if span.is_image || span.start == span.end {
            continue;
        }
        while first < ranges.len() && ranges[first].1 <= span.start {
            first += 1;
        }
        let mut local = Vec::new();
        for &(r_start, r_end) in &ranges[first..] {
            if r_start >= span.end {
                break;
            }
            local.push(DialogueRangeDto {
                start: r_start.max(span.start) - span.start,
                end: r_end.min(span.end) - span.start,
            });
        }
        if !local.is_empty() {
            out.push(BlockDialogueRangesDto {
                block_index: span.block_index as u32,
                ranges: local,
            });
        }
    }
    out
}
