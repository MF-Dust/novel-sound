use std::collections::HashMap;

use sha2::{Digest, Sha256};

use super::html_parser::leading_title_index;
use super::{AiSnapshotDto, BlockDialogueRangesDto, DialogueRangeDto, ParsedChapterBlock};

#[inline]
fn utf16_len(s: &str) -> u32 {
    if s.is_ascii() {
        s.len() as u32
    } else {
        s.encode_utf16().count() as u32
    }
}

/// Builds the `canonical_text_v1` AI snapshot matching Dart `AiChapterSnapshotBuilder.fromContent`.
///
/// Excludes `leading_title_index` and image blocks (`is_image == true`), while keeping
/// non-title image caption paragraphs, and hashes UTF-8 paragraph payloads identically.
pub(crate) fn build_ai_snapshot(
    blocks: &[ParsedChapterBlock],
    chapter_title: &str,
) -> Result<AiSnapshotDto, String> {
    let title_idx = leading_title_index(blocks, chapter_title);

    let mut paragraphs: Vec<&str> = Vec::with_capacity(blocks.len());
    let mut block_indices: Vec<u32> = Vec::with_capacity(blocks.len());
    for (i, block) in blocks.iter().enumerate() {
        if Some(i) == title_idx || block.is_image {
            continue;
        }
        if block.text.contains('\n') {
            return Err("章节段落包含换行，无法建立规范正文".to_string());
        }
        if block.text.contains('\u{FFFC}') {
            return Err("章节正文包含图片占位符，已跳过 AI 校对".to_string());
        }
        paragraphs.push(&block.text);
        block_indices.push(i as u32);
    }

    let mut starts = Vec::with_capacity(paragraphs.len());
    let mut offset: u32 = 0;
    let mut total_bytes: usize = paragraphs.len().saturating_sub(1);
    for &p in &paragraphs {
        starts.push(offset);
        offset += utf16_len(p) + 1;
        total_bytes += p.len();
    }

    let mut request_text = String::with_capacity(total_bytes);
    for (idx, &p) in paragraphs.iter().enumerate() {
        if idx > 0 {
            request_text.push('\n');
        }
        request_text.push_str(p);
    }
    let source_utf16_length = utf16_len(&request_text);

    let mut canonical_hasher = Sha256::new();
    canonical_hasher.update(b"fqapp-ai-paragraphs-v1\x00");
    canonical_hasher.update((paragraphs.len() as u32).to_be_bytes());

    let mut fp_hasher = Sha256::new();
    fp_hasher.update((paragraphs.len() as u32).to_be_bytes());

    for &p in &paragraphs {
        let len_bytes = (p.len() as u64).to_be_bytes();
        canonical_hasher.update(len_bytes);
        canonical_hasher.update(p.as_bytes());
        fp_hasher.update(len_bytes);
    }

    let canonical_hash = hex::encode(canonical_hasher.finalize());
    let paragraph_boundary_fingerprint = hex::encode(fp_hasher.finalize());

    Ok(AiSnapshotDto {
        paragraph_block_indices: block_indices,
        paragraph_starts: starts,
        request_text,
        canonical_hash,
        source_utf16_length,
        paragraph_boundary_fingerprint,
    })
}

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
