use std::collections::BTreeMap;

use fqapi_reader::AiSnapshotDto;
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// One edit returned by the model.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AiRawEdit {
    pub original: String,
    pub replacement: String,
    pub category: String,
    pub reason: String,
}

/// A validated, located edit in UTF-16 `request_text` and composed display coordinates.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiEditSpan {
    pub edit_index: usize,
    pub block_index: u32,
    pub paragraph_index: usize,
    pub source_start: u32,
    pub source_end: u32,
    pub display_start: u32,
    pub display_end: u32,
    pub original: String,
    pub replacement: String,
    pub category: String,
    pub reason: String,
    #[serde(default, skip_serializing_if = "is_false")]
    pub approved: bool,
}

fn is_false(v: &bool) -> bool {
    !*v
}

impl AiEditSpan {
    pub fn source_length(&self) -> u32 {
        self.source_end.saturating_sub(self.source_start)
    }

    pub fn display_length(&self) -> u32 {
        self.display_end.saturating_sub(self.display_start)
    }

    pub fn is_deletion(&self) -> bool {
        self.replacement.is_empty()
    }
}

/// One validation error reported by [`AiValidator`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiValidationIssue {
    pub code: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub edit_index: Option<usize>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub edit_indices: Vec<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub occurrences: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail_key: Option<String>,
}

impl AiValidationIssue {
    fn code(code: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            path: None,
            edit_index: None,
            edit_indices: Vec::new(),
            start: None,
            end: None,
            occurrences: None,
            detail_key: None,
        }
    }
}

/// Result of [`AiValidator::validate_content`] or [`AiValidator::validate_edits`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AiValidationResult {
    pub valid: bool,
    pub edits: Vec<AiRawEdit>,
    pub spans: Vec<AiEditSpan>,
    pub errors: Vec<AiValidationIssue>,
}

impl AiValidationResult {
    pub fn success(edits: Vec<AiRawEdit>, spans: Vec<AiEditSpan>) -> Self {
        Self {
            valid: true,
            edits,
            spans,
            errors: Vec::new(),
        }
    }

    pub fn failure(errors: Vec<AiValidationIssue>) -> Self {
        Self {
            valid: false,
            edits: Vec::new(),
            spans: Vec::new(),
            errors,
        }
    }

    pub fn has_errors(&self) -> bool {
        !self.errors.is_empty()
    }
}

/// Strict parser and locator for the model's `{"edits":[...]}` JSON output.
#[derive(Debug, Clone, Copy)]
pub struct AiValidator {
    pub max_edits: usize,
    pub max_input_bytes: usize,
}

impl Default for AiValidator {
    fn default() -> Self {
        Self {
            max_edits: 512,
            max_input_bytes: 128 * 1024,
        }
    }
}

#[derive(Debug, Clone)]
struct LocatedEdit {
    edit_index: usize,
    start: u32,
    end: u32,
    paragraph_index: usize,
    block_index: u32,
    edit: AiRawEdit,
}

impl AiValidator {
    pub const fn new(max_edits: usize, max_input_bytes: usize) -> Self {
        Self {
            max_edits,
            max_input_bytes,
        }
    }

    /// Parses and validates raw JSON model output against `snapshot`.
    pub fn validate_content(&self, content: &str, snapshot: &AiSnapshotDto) -> AiValidationResult {
        if content.trim().is_empty() {
            return AiValidationResult::failure(vec![AiValidationIssue::code("RESPONSE_EMPTY")]);
        }

        let raw: Value = match serde_json::from_str(content) {
            Ok(v) => v,
            Err(err) => {
                let offset = line_col_to_utf16_offset(content, err.line(), err.column());
                let mut issue = AiValidationIssue::code("JSON_PARSE_FAILED");
                issue.path = Some("$".to_string());
                issue.start = Some(offset);
                return AiValidationResult::failure(vec![issue]);
            }
        };

        let Some(map) = raw.as_object() else {
            return AiValidationResult::failure(vec![AiValidationIssue::code("ROOT_NOT_OBJECT")]);
        };

        let mut errors = Vec::new();
        for key in map.keys() {
            if key != "edits" {
                let mut issue = AiValidationIssue::code("EXTRA_FIELD");
                issue.path = Some(format!("$.{key}"));
                errors.push(issue);
            }
        }

        let Some(raw_edits_val) = map.get("edits") else {
            let mut issue = AiValidationIssue::code("EDITS_MISSING");
            issue.path = Some("$.edits".to_string());
            errors.push(issue);
            return AiValidationResult::failure(errors);
        };

        let Some(raw_edits) = raw_edits_val.as_array() else {
            let mut issue = AiValidationIssue::code("EDITS_NOT_ARRAY");
            issue.path = Some("$.edits".to_string());
            errors.push(issue);
            return AiValidationResult::failure(errors);
        };

        if raw_edits.len() > self.max_edits {
            let mut issue = AiValidationIssue::code("TOO_MANY_EDITS");
            issue.path = Some("$.edits".to_string());
            issue.occurrences = Some(raw_edits.len());
            errors.push(issue);
        }

        let mut parsed_edits: Vec<(usize, AiRawEdit)> = Vec::with_capacity(raw_edits.len());
        for (i, raw_item) in raw_edits.iter().enumerate() {
            let path = format!("$.edits[{i}]");
            let Some(item) = raw_item.as_object() else {
                let mut issue = AiValidationIssue::code("EDIT_NOT_OBJECT");
                issue.path = Some(path);
                issue.edit_index = Some(i);
                errors.push(issue);
                continue;
            };
            for key in item.keys() {
                if !matches!(
                    key.as_str(),
                    "original" | "replacement" | "category" | "reason"
                ) {
                    let mut issue = AiValidationIssue::code("EXTRA_FIELD");
                    issue.path = Some(format!("{path}.{key}"));
                    issue.edit_index = Some(i);
                    errors.push(issue);
                }
            }
            if let Some(parsed) = parse_edit_object(item, &path, i, &mut errors) {
                parsed_edits.push((i, parsed));
            }
        }

        self.validate_located_edits(&parsed_edits, snapshot, errors)
    }

    /// Validates pre-parsed `AiRawEdit` items against `snapshot`.
    pub fn validate_edits(
        &self,
        edits: &[AiRawEdit],
        snapshot: &AiSnapshotDto,
    ) -> AiValidationResult {
        let mut errors = Vec::new();
        if edits.len() > self.max_edits {
            let mut issue = AiValidationIssue::code("TOO_MANY_EDITS");
            issue.path = Some("$.edits".to_string());
            issue.occurrences = Some(edits.len());
            errors.push(issue);
        }

        let mut valid_inputs = Vec::with_capacity(edits.len());
        for (i, edit) in edits.iter().enumerate() {
            let path = format!("$.edits[{i}]");
            let before = errors.len();
            if edit.original.is_empty() {
                let mut issue = AiValidationIssue::code("ORIGINAL_EMPTY");
                issue.path = Some(path.clone());
                issue.edit_index = Some(i);
                errors.push(issue);
            }
            if edit.category.is_empty() {
                let mut issue = AiValidationIssue::code("CATEGORY_EMPTY");
                issue.path = Some(path.clone());
                issue.edit_index = Some(i);
                errors.push(issue);
            }
            if edit.reason.is_empty() {
                let mut issue = AiValidationIssue::code("REASON_EMPTY");
                issue.path = Some(path);
                issue.edit_index = Some(i);
                errors.push(issue);
            }
            if errors.len() == before {
                valid_inputs.push((i, edit.clone()));
            }
        }

        self.validate_located_edits(&valid_inputs, snapshot, errors)
    }

    fn validate_located_edits(
        &self,
        edits: &[(usize, AiRawEdit)],
        snapshot: &AiSnapshotDto,
        mut errors: Vec<AiValidationIssue>,
    ) -> AiValidationResult {
        let paragraphs = snapshot_paragraphs(snapshot);
        let u16_map = TextUtf16Index::new(&snapshot.request_text);
        let mut locations: Vec<LocatedEdit> = Vec::with_capacity(edits.len());

        for (i, parsed) in edits {
            let i = *i;
            let original = &parsed.original;
            if original.contains('\n') {
                let mut issue = AiValidationIssue::code("PARAGRAPH_BREAK");
                issue.edit_index = Some(i);
                issue.detail_key = Some("original contains newline".to_string());
                errors.push(issue);
                continue;
            }

            let mut found_bytes: Vec<usize> = Vec::new();
            let mut search_from = 0usize;
            while search_from <= snapshot.request_text.len() {
                let Some(rel) = snapshot.request_text[search_from..].find(original.as_str()) else {
                    break;
                };
                let at = search_from + rel;
                found_bytes.push(at);
                if found_bytes.len() > 64 {
                    break;
                }
                let Some(first_ch) = snapshot.request_text[at..].chars().next() else {
                    break;
                };
                search_from = at + first_ch.len_utf8();
            }

            if found_bytes.is_empty() {
                let mut issue = AiValidationIssue::code("ORIGINAL_NOT_FOUND");
                issue.edit_index = Some(i);
                issue.detail_key = Some(truncate_utf16_preview(original, 40));
                errors.push(issue);
                continue;
            }
            if found_bytes.len() != 1 {
                let mut issue = AiValidationIssue::code("ORIGINAL_NOT_UNIQUE");
                issue.edit_index = Some(i);
                issue.occurrences = Some(found_bytes.len());
                errors.push(issue);
                continue;
            }

            let start_byte = found_bytes[0];
            let end_byte = start_byte + original.len();
            let start = u16_map.byte_to_utf16(start_byte);
            let end = u16_map.byte_to_utf16(end_byte);

            let Some(paragraph) = paragraph_index_at(snapshot, &paragraphs, start, false) else {
                let mut issue = AiValidationIssue::code("EDIT_OUT_OF_RANGE");
                issue.edit_index = Some(i);
                issue.start = Some(start);
                issue.end = Some(end);
                errors.push(issue);
                continue;
            };

            let paragraph_end =
                snapshot.paragraph_starts[paragraph] + utf16_len(paragraphs[paragraph]);
            if end > paragraph_end {
                let mut issue = AiValidationIssue::code("PARAGRAPH_BREAK");
                issue.edit_index = Some(i);
                issue.start = Some(start);
                issue.end = Some(end);
                errors.push(issue);
                continue;
            }

            if !is_grapheme_boundary(&snapshot.request_text, start_byte)
                || !is_grapheme_boundary(&snapshot.request_text, end_byte)
            {
                let mut issue = AiValidationIssue::code("UNICODE_BOUNDARY_INVALID");
                issue.edit_index = Some(i);
                issue.start = Some(start);
                issue.end = Some(end);
                errors.push(issue);
                continue;
            }

            if original == &parsed.replacement {
                let mut issue = AiValidationIssue::code("UNCHANGED_EDIT");
                issue.edit_index = Some(i);
                issue.start = Some(start);
                issue.end = Some(end);
                errors.push(issue);
                continue;
            }

            locations.push(LocatedEdit {
                edit_index: i,
                start,
                end,
                paragraph_index: paragraph,
                block_index: snapshot.paragraph_block_indices[paragraph],
                edit: parsed.clone(),
            });
        }

        locations.sort_by(|a, b| a.start.cmp(&b.start).then_with(|| a.end.cmp(&b.end)));

        for i in 0..locations.len() {
            for j in (i + 1)..locations.len() {
                let a = &locations[i];
                let b = &locations[j];
                if b.start >= a.end {
                    break;
                }
                let same = a.start == b.start && a.end == b.end;
                let mut issue = AiValidationIssue::code(if same {
                    "DUPLICATE_EDIT"
                } else {
                    "EDIT_RANGES_OVERLAP"
                });
                issue.edit_indices = vec![a.edit_index, b.edit_index];
                issue.start = Some(b.start);
                issue.end = Some(b.end);
                errors.push(issue);

                if same && a.edit.replacement != b.edit.replacement {
                    let mut conflict = AiValidationIssue::code("CONFLICTING_EDIT");
                    conflict.edit_indices = vec![a.edit_index, b.edit_index];
                    conflict.start = Some(b.start);
                    conflict.end = Some(b.end);
                    errors.push(conflict);
                }
            }
        }

        if !errors.is_empty() {
            return AiValidationResult::failure(errors);
        }

        let spans = spans_for(snapshot, &paragraphs, &locations);
        let final_edits = locations.into_iter().map(|loc| loc.edit).collect();
        AiValidationResult::success(final_edits, spans)
    }
}

fn parse_edit_object(
    item: &serde_json::Map<String, Value>,
    path: &str,
    index: usize,
    errors: &mut Vec<AiValidationIssue>,
) -> Option<AiRawEdit> {
    let make_issue = |code: &str, suffix: Option<&str>| AiValidationIssue {
        code: code.to_string(),
        path: Some(match suffix {
            Some(s) => format!("{path}.{s}"),
            None => path.to_string(),
        }),
        edit_index: Some(index),
        edit_indices: Vec::new(),
        start: None,
        end: None,
        occurrences: None,
        detail_key: None,
    };

    let before = errors.len();
    for key in ["original", "replacement", "category", "reason"] {
        if !item.contains_key(key) {
            errors.push(make_issue("FIELD_MISSING", Some(key)));
        }
    }

    let mut read_str = |key: &str| -> Option<String> {
        let val = item.get(key)?;
        if val.is_null() {
            return None;
        }
        match val.as_str() {
            Some(s) => Some(s.to_string()),
            None => {
                errors.push(make_issue("FIELD_NOT_STRING", Some(key)));
                None
            }
        }
    };

    let original = read_str("original");
    let replacement = read_str("replacement");
    let category = read_str("category");
    let reason = read_str("reason");

    if original.as_deref().is_some_and(str::is_empty) {
        errors.push(make_issue("ORIGINAL_EMPTY", None));
    }
    if category.as_deref().is_some_and(str::is_empty) {
        errors.push(make_issue("CATEGORY_EMPTY", None));
    }
    if reason.as_deref().is_some_and(str::is_empty) {
        errors.push(make_issue("REASON_EMPTY", None));
    }

    if errors.len() != before {
        return None;
    }

    Some(AiRawEdit {
        original: original?,
        replacement: replacement?,
        category: category?,
        reason: reason?,
    })
}

fn spans_for(
    snapshot: &AiSnapshotDto,
    paragraphs: &[&str],
    locations: &[LocatedEdit],
) -> Vec<AiEditSpan> {
    let mut by_paragraph: BTreeMap<usize, Vec<&LocatedEdit>> = BTreeMap::new();
    for loc in locations {
        by_paragraph
            .entry(loc.paragraph_index)
            .or_default()
            .push(loc);
    }

    let mut paragraph_display_starts: Vec<u32> = Vec::with_capacity(paragraphs.len());
    let mut display_offset: u32 = 0;

    for (i, &source) in paragraphs.iter().enumerate() {
        paragraph_display_starts.push(display_offset);
        let Some(edits) = by_paragraph.get(&i) else {
            display_offset += utf16_len(source) + 1;
            continue;
        };
        let mut sorted = edits.clone();
        sorted.sort_by_key(|e| e.start);
        let mut edited_u16_len = utf16_len(source) as i64;
        for edit in sorted {
            let orig_len = (edit.end - edit.start) as i64;
            let repl_len = utf16_len(&edit.edit.replacement) as i64;
            edited_u16_len += repl_len - orig_len;
        }
        display_offset += (edited_u16_len.max(0) as u32) + 1;
    }

    let mut spans = Vec::with_capacity(locations.len());
    for loc in locations {
        let local_source_start = loc.start - snapshot.paragraph_starts[loc.paragraph_index];
        let paragraph_edits = &by_paragraph[&loc.paragraph_index];
        let mut delta: i64 = 0;
        for other in paragraph_edits {
            if other.start >= loc.start {
                break;
            }
            delta += utf16_len(&other.edit.replacement) as i64 - (other.end - other.start) as i64;
        }
        let display_local_start = (local_source_start as i64 + delta).max(0) as u32;
        let display_start = paragraph_display_starts[loc.paragraph_index] + display_local_start;
        let repl_u16 = utf16_len(&loc.edit.replacement);
        spans.push(AiEditSpan {
            edit_index: loc.edit_index,
            block_index: loc.block_index,
            paragraph_index: loc.paragraph_index,
            source_start: loc.start,
            source_end: loc.end,
            display_start,
            display_end: display_start + repl_u16,
            original: loc.edit.original.clone(),
            replacement: loc.edit.replacement.clone(),
            category: loc.edit.category.clone(),
            reason: loc.edit.reason.clone(),
            approved: false,
        });
    }

    spans.sort_by_key(|s| s.source_start);
    spans
}

pub(crate) fn snapshot_paragraphs(snapshot: &AiSnapshotDto) -> Vec<&str> {
    if snapshot.paragraph_starts.is_empty() {
        Vec::new()
    } else {
        snapshot.request_text.split('\n').collect()
    }
}

pub(crate) fn paragraph_index_at(
    snapshot: &AiSnapshotDto,
    paragraphs: &[&str],
    offset: u32,
    end_bias: bool,
) -> Option<usize> {
    if paragraphs.is_empty() {
        return None;
    }
    let total_u16 = utf16_len(&snapshot.request_text);
    let target = offset.min(total_u16);
    for (i, &p) in paragraphs.iter().enumerate() {
        let start = snapshot.paragraph_starts[i];
        let end = start + utf16_len(p);
        if target >= start && (target < end || (end_bias && target == end)) {
            return Some(i);
        }
    }
    if target == total_u16 {
        return Some(paragraphs.len() - 1);
    }
    None
}

#[inline]
pub(crate) fn utf16_len(s: &str) -> u32 {
    if s.is_ascii() {
        s.len() as u32
    } else {
        s.encode_utf16().count() as u32
    }
}

struct TextUtf16Index {
    ascii: bool,
    prefix: Vec<u32>,
}

impl TextUtf16Index {
    fn new(text: &str) -> Self {
        if text.is_ascii() {
            Self {
                ascii: true,
                prefix: Vec::new(),
            }
        } else {
            let mut prefix = vec![0u32; text.len() + 1];
            let mut acc = 0u32;
            for (byte_idx, ch) in text.char_indices() {
                prefix[byte_idx] = acc;
                acc += ch.len_utf16() as u32;
            }
            prefix[text.len()] = acc;
            Self {
                ascii: false,
                prefix,
            }
        }
    }

    #[inline]
    fn byte_to_utf16(&self, byte_idx: usize) -> u32 {
        if self.ascii {
            byte_idx as u32
        } else {
            self.prefix[byte_idx]
        }
    }
}

fn line_col_to_utf16_offset(text: &str, line_1: usize, col_1: usize) -> u32 {
    let mut cur_line = 1usize;
    let mut cur_col = 1usize;
    let mut utf16 = 0u32;
    for ch in text.chars() {
        if cur_line > line_1 || (cur_line == line_1 && cur_col >= col_1) {
            break;
        }
        utf16 += ch.len_utf16() as u32;
        if ch == '\n' {
            cur_line += 1;
            cur_col = 1;
        } else {
            cur_col += 1;
        }
    }
    utf16
}

fn truncate_utf16_preview(s: &str, max_u16: usize) -> String {
    let mut out = String::new();
    let mut count = 0usize;
    for ch in s.chars() {
        let len = ch.len_utf16();
        if count + len > max_u16 {
            break;
        }
        out.push(ch);
        count += len;
    }
    out
}

/// Pure-Rust UAX #29 Extended Grapheme Cluster boundary check (avoiding extra
/// external dependencies outside `rust/Cargo.lock`).
///
/// Handles CR×LF, Control/CR/LF breaks, Hangul Jamo composition (L/V/LV/LVT/T),
/// Extend/ZWJ/SpacingMark/Prepend rules, Extended_Pictographic ZWJ emoji sequences,
/// and Regional Indicator flag pairs.
pub(crate) fn is_grapheme_boundary(text: &str, byte_offset: usize) -> bool {
    if byte_offset == 0 || byte_offset >= text.len() {
        return true;
    }
    if !text.is_char_boundary(byte_offset) {
        return false;
    }

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Gcb {
        Other,
        Cr,
        Lf,
        Control,
        Extend,
        Zwj,
        SpacingMark,
        Prepend,
        L,
        V,
        T,
        Lv,
        Lvt,
        RegionalIndicator,
        ExtPict,
    }

    fn classify(ch: char) -> Gcb {
        let cp = ch as u32;
        match cp {
            0x000D => Gcb::Cr,
            0x000A => Gcb::Lf,
            0x200D => Gcb::Zwj,
            0x0000..=0x001F
            | 0x007F..=0x009F
            | 0x00AD
            | 0x061C
            | 0x180E
            | 0x200B
            | 0x200E..=0x200F
            | 0x2028..=0x202E
            | 0x2060..=0x206F
            | 0xFEFF
            | 0xFFF9..=0xFFFB => Gcb::Control,
            0x0600..=0x0605
            | 0x06DD
            | 0x070F
            | 0x0890..=0x0891
            | 0x08E2
            | 0x0D4E
            | 0x110BD
            | 0x110CD => Gcb::Prepend,
            0x1100..=0x115F | 0xA960..=0xA97C => Gcb::L,
            0x1160..=0x11A7 | 0xD7B0..=0xD7C6 => Gcb::V,
            0x11A8..=0x11FF | 0xD7CB..=0xD7FB => Gcb::T,
            0xAC00..=0xD7A3 => {
                if (cp - 0xAC00).is_multiple_of(28) {
                    Gcb::Lv
                } else {
                    Gcb::Lvt
                }
            }
            0x1F1E6..=0x1F1FF => Gcb::RegionalIndicator,
            // Common combining marks, variation selectors, skin tone modifiers, keycap enclosing.
            0x0300..=0x036F
            | 0x0483..=0x0489
            | 0x0591..=0x05BD
            | 0x05BF
            | 0x05C1..=0x05C2
            | 0x05C4..=0x05C5
            | 0x05C7
            | 0x0610..=0x061A
            | 0x064B..=0x065F
            | 0x0670
            | 0x06D6..=0x06DC
            | 0x06DF..=0x06E4
            | 0x06E7..=0x06E8
            | 0x06EA..=0x06ED
            | 0x1AB0..=0x1AFF
            | 0x1DC0..=0x1DFF
            | 0x200C
            | 0x20D0..=0x20FF
            | 0x302A..=0x302F
            | 0x3099..=0x309A
            | 0xFE00..=0xFE0F
            | 0xFE20..=0xFE2F
            | 0x1F3FB..=0x1F3FF
            | 0xE0020..=0xE007F
            | 0xE0100..=0xE01EF => Gcb::Extend,
            // Common Indic/CJK spacing combining marks.
            0x0903
            | 0x093B
            | 0x093E..=0x0940
            | 0x0949..=0x094C
            | 0x094E..=0x094F
            | 0x0982..=0x0983
            | 0x09BF..=0x09C0 => Gcb::SpacingMark,
            // Extended_Pictographic core ranges (emoji blocks + pictographs).
            0x231A..=0x231B
            | 0x23E9..=0x23F3
            | 0x23F8..=0x23FA
            | 0x25FD..=0x25FE
            | 0x2600..=0x27BF
            | 0x2934..=0x2935
            | 0x2B05..=0x2B07
            | 0x2B1B..=0x2B1C
            | 0x2B50
            | 0x2B55
            | 0x3030
            | 0x303D
            | 0x3297
            | 0x3299
            | 0x1F000..=0x1FAFF => Gcb::ExtPict,
            _ => Gcb::Other,
        }
    }

    let mut prev: Option<Gcb> = None;
    let mut ri_run = 0usize;
    let mut ext_pict_zwj_state = 0u8; // 0: none, 1: ExtPict Extend*, 2: ExtPict Extend* ZWJ

    for (idx, ch) in text.char_indices() {
        let cur = classify(ch);
        let is_break = match prev {
            None => true,
            Some(p) => {
                let no_break = (p == Gcb::Cr && cur == Gcb::Lf) // GB3
                    || (p != Gcb::Control && p != Gcb::Cr && p != Gcb::Lf
                        && cur != Gcb::Control && cur != Gcb::Cr && cur != Gcb::Lf
                        && (
                            (p == Gcb::L && matches!(cur, Gcb::L | Gcb::V | Gcb::Lv | Gcb::Lvt)) // GB6
                            || (matches!(p, Gcb::Lv | Gcb::V) && matches!(cur, Gcb::V | Gcb::T)) // GB7
                            || (matches!(p, Gcb::Lvt | Gcb::T) && cur == Gcb::T) // GB8
                            || matches!(cur, Gcb::Extend | Gcb::Zwj) // GB9
                            || cur == Gcb::SpacingMark // GB9a
                            || p == Gcb::Prepend // GB9b
                            || (ext_pict_zwj_state == 2 && cur == Gcb::ExtPict) // GB11
                            || (p == Gcb::RegionalIndicator && cur == Gcb::RegionalIndicator && ri_run % 2 == 1) // GB12/13
                        ));
                !no_break
            }
        };

        if idx == byte_offset {
            return is_break;
        }
        if idx > byte_offset {
            return false;
        }

        if cur == Gcb::RegionalIndicator {
            ri_run = if is_break { 1 } else { ri_run + 1 };
        } else {
            ri_run = 0;
        }

        ext_pict_zwj_state = match (ext_pict_zwj_state, cur) {
            (_, Gcb::ExtPict) => 1,
            (1, Gcb::Extend) => 1,
            (1, Gcb::Zwj) => 2,
            _ => 0,
        };

        prev = Some(cur);
    }

    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use fqapi_reader::prepare_chapter;

    fn snap(text: &str) -> AiSnapshotDto {
        prepare_chapter(text, "", false, &[], true, false)
            .unwrap()
            .ai_snapshot
            .unwrap()
    }

    #[test]
    fn validates_happy_path_and_computes_utf16_spans() {
        let s = snap("第一段😀有错字。\n第二段也有误字。");
        let validator = AiValidator::default();
        let json = r#"{
            "edits": [
                {"original": "错字", "replacement": "正字", "category": "错别字", "reason": "修正错字"},
                {"original": "误字", "replacement": "对字字", "category": "错别字", "reason": "修正误字"}
            ]
        }"#;
        let res = validator.validate_content(json, &s);
        assert!(res.valid, "errors: {:?}", res.errors);
        assert_eq!(res.edits.len(), 2);
        assert_eq!(res.spans.len(), 2);
        // 第一段(3) + 😀(2) + 有(1) = 6; "错字" is [6, 8)
        assert_eq!(res.spans[0].paragraph_index, 0);
        assert_eq!(res.spans[0].source_start, 6);
        assert_eq!(res.spans[0].source_end, 8);
        assert_eq!(res.spans[0].display_start, 6);
        assert_eq!(res.spans[0].display_end, 8);
        // 第二段 starts at 3+2+4+1 = 10; "第二段也有" = 5 -> 15..17
        assert_eq!(res.spans[1].paragraph_index, 1);
        assert_eq!(res.spans[1].source_start, 15);
        assert_eq!(res.spans[1].source_end, 17);
    }

    #[test]
    fn collects_structural_and_location_errors() {
        let s = snap("重复词重复词\n第一段\n第二段");
        let validator = AiValidator::default();

        assert_eq!(
            validator.validate_content("   ", &s).errors[0].code,
            "RESPONSE_EMPTY"
        );
        assert_eq!(
            validator.validate_content("{bad", &s).errors[0].code,
            "JSON_PARSE_FAILED"
        );
        assert_eq!(
            validator.validate_content("[]", &s).errors[0].code,
            "ROOT_NOT_OBJECT"
        );

        let extra_missing = validator.validate_content(r#"{"foo": 1}"#, &s);
        assert!(!extra_missing.valid);
        assert!(extra_missing.errors.iter().any(|e| e.code == "EXTRA_FIELD"));
        assert!(extra_missing
            .errors
            .iter()
            .any(|e| e.code == "EDITS_MISSING"));

        let multi = validator.validate_content(
            r#"{
                "edits": [
                    {"original": "重复词", "replacement": "词", "category": "测试", "reason": "不唯一"},
                    {"original": "第一段\n第二段", "replacement": "x", "category": "测试", "reason": "跨段"},
                    {"original": "不存在", "replacement": "x", "category": "测试", "reason": "未找到"},
                    {"original": "第一段", "replacement": "第一段", "category": "测试", "reason": "未变化"}
                ]
            }"#,
            &s,
        );
        let codes: Vec<&str> = multi.errors.iter().map(|e| e.code.as_str()).collect();
        assert!(codes.contains(&"ORIGINAL_NOT_UNIQUE"));
        assert!(codes.contains(&"PARAGRAPH_BREAK"));
        assert!(codes.contains(&"ORIGINAL_NOT_FOUND"));
        assert!(codes.contains(&"UNCHANGED_EDIT"));
    }

    #[test]
    fn detects_overlapping_duplicate_and_conflicting_edits() {
        let s = snap("甲乙丙丁");
        let validator = AiValidator::default();
        let res = validator.validate_content(
            r#"{
                "edits": [
                    {"original": "甲乙丙", "replacement": "一二三", "category": "测试", "reason": "r1"},
                    {"original": "乙丙丁", "replacement": "二三四", "category": "测试", "reason": "r2"}
                ]
            }"#,
            &s,
        );
        assert!(!res.valid);
        assert_eq!(res.errors[0].code, "EDIT_RANGES_OVERLAP");

        let dup = validator.validate_content(
            r#"{
                "edits": [
                    {"original": "甲乙", "replacement": "一二", "category": "测试", "reason": "r1"},
                    {"original": "甲乙", "replacement": "三四", "category": "测试", "reason": "r2"}
                ]
            }"#,
            &s,
        );
        let codes: Vec<&str> = dup.errors.iter().map(|e| e.code.as_str()).collect();
        assert!(codes.contains(&"DUPLICATE_EDIT"));
        assert!(codes.contains(&"CONFLICTING_EDIT"));
    }

    #[test]
    fn rejects_splitting_combining_grapheme_or_zwj_emoji() {
        // 'e' + combining acute accent U+0301
        let s = snap("cafe\u{0301}好");
        let validator = AiValidator::default();
        let res = validator.validate_content(
            r#"{"edits":[{"original":"cafe","replacement":"tea","category":"测试","reason":"拆开组合字符"}]}"#,
            &s,
        );
        assert!(!res.valid);
        assert_eq!(res.errors[0].code, "UNICODE_BOUNDARY_INVALID");

        // Family ZWJ emoji
        let s2 = snap("家👨\u{200D}👩\u{200D}👧好");
        let res2 = validator.validate_content(
            r#"{"edits":[{"original":"👨","replacement":"🧑","category":"测试","reason":"拆开ZWJ"}]}"#,
            &s2,
        );
        assert!(!res2.valid);
        assert_eq!(res2.errors[0].code, "UNICODE_BOUNDARY_INVALID");
    }
}
