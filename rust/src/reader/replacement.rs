use std::collections::{HashSet, VecDeque};

use once_cell::sync::Lazy;
use regex::{Captures, Regex};
use std::sync::Mutex;

use super::html_parser::leading_title_index;
use super::{
    BlockReplacementDto, ParsedChapterBlock, ReplacementRuleInput, RuleValidationOutcome,
    TextOffsetEditDto, TextOffsetStageDto,
};

const MAX_RULES: usize = 50;
const MAX_RULE_UTF16_LEN: usize = 2048;
const MIN_CHAPTER_UTF16_LIMIT: usize = 65_536;
const MAX_EDIT_COUNT: usize = 200_000;
const REGEX_CACHE_CAPACITY: usize = 128;

static REGEX_CACHE: Lazy<Mutex<VecDeque<(String, Regex)>>> =
    Lazy::new(|| Mutex::new(VecDeque::with_capacity(REGEX_CACHE_CAPACITY)));

pub(crate) enum ReplacementOutcome {
    Applied(Vec<BlockReplacementDto>),
    FallbackToDart,
    Error(String),
}

enum CompileResult {
    Literal,
    Regex(Regex),
    FallbackToDart,
    Error(String),
}

enum Utf16Mapper {
    Ascii,
    Prefix(Vec<u32>),
}

impl Utf16Mapper {
    fn new(text: &str) -> Self {
        if text.is_ascii() {
            Self::Ascii
        } else {
            let mut prefix = vec![0u32; text.len() + 1];
            let mut acc = 0u32;
            for (byte_idx, ch) in text.char_indices() {
                prefix[byte_idx] = acc;
                acc += ch.len_utf16() as u32;
            }
            prefix[text.len()] = acc;
            Self::Prefix(prefix)
        }
    }

    #[inline]
    fn to_utf16(&self, byte_idx: usize) -> usize {
        match self {
            Self::Ascii => byte_idx,
            Self::Prefix(prefix) => prefix[byte_idx] as usize,
        }
    }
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
fn has_line_break(s: &str) -> bool {
    s.contains(['\r', '\n', '\u{0085}', '\u{2028}', '\u{2029}'])
}

fn validate_rule_structure(rule: &ReplacementRuleInput) -> Result<(), String> {
    if rule.id.is_empty() || rule.pattern.is_empty() {
        return Err("匹配内容不能为空".to_string());
    }
    if utf16_len(&rule.pattern) > MAX_RULE_UTF16_LEN
        || utf16_len(&rule.replacement) > MAX_RULE_UTF16_LEN
    {
        return Err("匹配内容和替换内容各不能超过 2048 个字符".to_string());
    }
    if has_line_break(&rule.replacement) {
        return Err("替换内容不能包含换行".to_string());
    }
    Ok(())
}

/// Detects lookaround or backreference syntax unsupported by Rust `regex` so
/// those patterns fall back cleanly to Dart `RegExp`.
fn needs_dart_regex_fallback(pattern: &str) -> bool {
    let mut chars = pattern.char_indices().peekable();
    let mut escaped = false;
    let mut in_char_class = false;

    while let Some((idx, ch)) = chars.next() {
        if escaped {
            if !in_char_class && matches!(ch, '1'..='9') {
                return true;
            }
            escaped = false;
            continue;
        }
        if ch == '\\' {
            escaped = true;
            continue;
        }
        if in_char_class {
            if ch == ']' {
                in_char_class = false;
            }
            continue;
        }
        if ch == '[' {
            in_char_class = true;
            continue;
        }
        let rest = &pattern[idx..];
        if rest.starts_with("(?=")
            || rest.starts_with("(?!")
            || rest.starts_with("(?<=")
            || rest.starts_with("(?<!")
        {
            return true;
        }
    }
    false
}

fn get_or_compile_regex(pattern: &str) -> Result<Regex, regex::Error> {
    if let Ok(mut cache) = REGEX_CACHE.lock() {
        if let Some(pos) = cache.iter().position(|(k, _)| k == pattern) {
            let entry = cache.remove(pos).expect("valid pos");
            let re = entry.1.clone();
            cache.push_back(entry);
            return Ok(re);
        }
    }

    let compiled = Regex::new(pattern)?;

    if let Ok(mut cache) = REGEX_CACHE.lock() {
        if let Some(pos) = cache.iter().position(|(k, _)| k == pattern) {
            let entry = cache.remove(pos).expect("valid pos");
            cache.push_back(entry);
        } else {
            if cache.len() >= REGEX_CACHE_CAPACITY {
                cache.pop_front();
            }
            cache.push_back((pattern.to_string(), compiled.clone()));
        }
    }

    Ok(compiled)
}

fn expand_template<'a, F>(
    template: &str,
    groups: usize,
    mut group: F,
    max_utf16_len: Option<usize>,
) -> Result<(String, usize), String>
where
    F: FnMut(usize) -> &'a str,
{
    let mut out = String::with_capacity(template.len());
    let mut out_u16 = 0usize;

    let append = |out: &mut String, out_u16: &mut usize, value: &str| -> Result<(), String> {
        let v_u16 = utf16_len(value);
        if let Some(limit) = max_utf16_len {
            if *out_u16 + v_u16 > limit {
                return Err("替换结果超过大小限制".to_string());
            }
        }
        out.push_str(value);
        *out_u16 += v_u16;
        Ok(())
    };

    let mut chars = template.chars().peekable();
    while let Some(ch) = chars.next() {
        if ch != '$' {
            let mut buf = [0u8; 4];
            let s = ch.encode_utf8(&mut buf);
            append(&mut out, &mut out_u16, s)?;
            continue;
        }
        let Some(next) = chars.next() else {
            return Err("美元符请写为 $$".to_string());
        };
        if next == '$' {
            append(&mut out, &mut out_u16, "$")?;
            continue;
        }
        let Some(first_digit) = next.to_digit(10) else {
            return Err("替换模板仅支持 $0…$99 和 $$".to_string());
        };
        let mut number = first_digit as usize;
        if let Some(&second) = chars.peek() {
            if let Some(second_digit) = second.to_digit(10) {
                number = number * 10 + second_digit as usize;
                chars.next();
            }
        }
        if number > groups {
            return Err("替换模板引用了不存在的捕获组".to_string());
        }
        append(&mut out, &mut out_u16, group(number))?;
    }

    Ok((out, out_u16))
}

fn compile_rule(rule: &ReplacementRuleInput) -> CompileResult {
    if let Err(err) = validate_rule_structure(rule) {
        return CompileResult::Error(err);
    }
    if !rule.is_regex {
        return CompileResult::Literal;
    }
    match get_or_compile_regex(&rule.pattern) {
        Ok(re) => {
            let groups = re.captures_len().saturating_sub(1);
            if let Err(err) = expand_template(&rule.replacement, groups, |_| "", None) {
                return CompileResult::Error(err);
            }
            CompileResult::Regex(re)
        }
        Err(err) => {
            if needs_dart_regex_fallback(&rule.pattern) {
                CompileResult::FallbackToDart
            } else {
                CompileResult::Error(format!("替换规则无效：{err}"))
            }
        }
    }
}

/// Validates replacement rules matching Dart `TextReplacementEngine.validateRules`.
pub(crate) fn validate_replacement_rules(rules: &[ReplacementRuleInput]) -> RuleValidationOutcome {
    if rules.len() > MAX_RULES {
        return RuleValidationOutcome {
            ok: false,
            fallback_to_dart: false,
            error: Some("最多添加 50 条规则".to_string()),
        };
    }

    let mut ids = HashSet::with_capacity(rules.len());
    for rule in rules {
        if let Err(err) = validate_rule_structure(rule) {
            return RuleValidationOutcome {
                ok: false,
                fallback_to_dart: false,
                error: Some(err),
            };
        }
        if !ids.insert(rule.id.as_str()) {
            return RuleValidationOutcome {
                ok: false,
                fallback_to_dart: false,
                error: Some("规则标识重复".to_string()),
            };
        }
    }

    let mut saw_fallback = false;
    for rule in rules {
        if !rule.is_regex {
            continue;
        }
        match compile_rule(rule) {
            CompileResult::Literal | CompileResult::Regex(_) => {}
            CompileResult::FallbackToDart => {
                saw_fallback = true;
            }
            CompileResult::Error(err) => {
                return RuleValidationOutcome {
                    ok: false,
                    fallback_to_dart: false,
                    error: Some(err),
                };
            }
        }
    }

    if saw_fallback {
        RuleValidationOutcome {
            ok: false,
            fallback_to_dart: true,
            error: None,
        }
    } else {
        RuleValidationOutcome {
            ok: true,
            fallback_to_dart: false,
            error: None,
        }
    }
}

/// Applies replacement rules across chapter blocks matching Dart `TextReplacementEngine`.
pub(crate) fn apply_replacements(
    blocks: &[ParsedChapterBlock],
    chapter_title: &str,
    enabled: bool,
    rules: &[ReplacementRuleInput],
) -> ReplacementOutcome {
    if !enabled || !rules.iter().any(|r| r.enabled) {
        return ReplacementOutcome::Applied(Vec::new());
    }
    if rules.len() > MAX_RULES {
        return ReplacementOutcome::Error("最多添加 50 条规则".to_string());
    }

    let mut ids = HashSet::with_capacity(rules.len());
    let mut compiled: Vec<(&ReplacementRuleInput, Option<Regex>)> = Vec::with_capacity(rules.len());
    let mut saw_fallback = false;
    for rule in rules {
        if let Err(err) = validate_rule_structure(rule) {
            return ReplacementOutcome::Error(err);
        }
        if !ids.insert(rule.id.as_str()) {
            return ReplacementOutcome::Error("规则标识重复".to_string());
        }
        match compile_rule(rule) {
            CompileResult::Literal => compiled.push((rule, None)),
            CompileResult::Regex(re) => compiled.push((rule, Some(re))),
            CompileResult::FallbackToDart => {
                saw_fallback = true;
            }
            CompileResult::Error(err) => return ReplacementOutcome::Error(err),
        }
    }
    if saw_fallback {
        return ReplacementOutcome::FallbackToDart;
    }

    let title_idx = leading_title_index(blocks, chapter_title);
    let original_utf16_len: usize = blocks
        .iter()
        .filter(|b| !b.is_image)
        .map(|b| utf16_len(&b.text))
        .sum();
    let limit = (original_utf16_len * 4).max(MIN_CHAPTER_UTF16_LIMIT);
    let mut chapter_utf16_len = original_utf16_len;
    let mut edit_count = 0usize;
    let mut results = Vec::new();

    for (index, block) in blocks.iter().enumerate() {
        if block.is_image || block.is_image_caption || Some(index) == title_idx {
            continue;
        }
        let source_utf16_len = utf16_len(&block.text);
        let mut text = block.text.clone();
        let mut current_utf16_len = source_utf16_len;
        let mut stages: Vec<TextOffsetStageDto> = Vec::new();

        for &(rule, ref maybe_regex) in &compiled {
            if !rule.enabled {
                continue;
            }
            let stage_result = if let Some(regex) = maybe_regex {
                apply_regex_rule(
                    &text,
                    current_utf16_len,
                    regex,
                    &rule.replacement,
                    chapter_utf16_len,
                    limit,
                    &mut edit_count,
                )
            } else {
                apply_literal_rule(
                    &text,
                    current_utf16_len,
                    &rule.pattern,
                    &rule.replacement,
                    chapter_utf16_len,
                    limit,
                    &mut edit_count,
                )
            };

            match stage_result {
                Ok(Some((next_text, next_u16_len, stage))) => {
                    chapter_utf16_len = chapter_utf16_len + next_u16_len - current_utf16_len;
                    current_utf16_len = next_u16_len;
                    text = next_text;
                    stages.push(stage);
                }
                Ok(None) => {}
                Err(err) => return ReplacementOutcome::Error(err),
            }
        }

        if !stages.is_empty() {
            results.push(BlockReplacementDto {
                block_index: index as u32,
                text,
                source_utf16_len: source_utf16_len as u32,
                display_utf16_len: current_utf16_len as u32,
                stages,
            });
        }
    }

    ReplacementOutcome::Applied(results)
}

fn apply_literal_rule(
    text: &str,
    current_utf16_len: usize,
    pattern: &str,
    replacement: &str,
    chapter_utf16_len: usize,
    limit: usize,
    edit_count: &mut usize,
) -> Result<Option<(String, usize, TextOffsetStageDto)>, String> {
    let mut matches = text.match_indices(pattern).peekable();
    if matches.peek().is_none() {
        return Ok(None);
    }

    let mapper = Utf16Mapper::new(text);
    let repl_u16 = utf16_len(replacement);
    let mut buffer = String::with_capacity(text.len());
    let mut buf_u16 = 0usize;
    let mut edits = Vec::new();
    let mut cursor_byte = 0usize;
    let mut cursor_u16 = 0usize;

    for (m_start, matched) in matches {
        let m_end = m_start + matched.len();
        let m_start_u16 = mapper.to_utf16(m_start);
        let m_end_u16 = mapper.to_utf16(m_end);
        let gap_u16 = m_start_u16 - cursor_u16;
        let tail_u16 = current_utf16_len - m_end_u16;
        let projected =
            (chapter_utf16_len - current_utf16_len) + buf_u16 + gap_u16 + repl_u16 + tail_u16;
        *edit_count += 1;
        if projected > limit || *edit_count > MAX_EDIT_COUNT {
            return Err("替换结果超过大小限制".to_string());
        }

        buffer.push_str(&text[cursor_byte..m_start]);
        buf_u16 += gap_u16;
        let out_start = buf_u16 as u32;
        buffer.push_str(replacement);
        buf_u16 += repl_u16;
        let out_end = buf_u16 as u32;
        edits.push(TextOffsetEditDto {
            start: m_start_u16 as u32,
            end: m_end_u16 as u32,
            output_start: out_start,
            output_end: out_end,
        });
        cursor_byte = m_end;
        cursor_u16 = m_end_u16;
    }

    buffer.push_str(&text[cursor_byte..]);
    buf_u16 += current_utf16_len - cursor_u16;
    Ok(Some((buffer, buf_u16, TextOffsetStageDto { edits })))
}

fn apply_regex_rule(
    text: &str,
    current_utf16_len: usize,
    regex: &Regex,
    template: &str,
    chapter_utf16_len: usize,
    limit: usize,
    edit_count: &mut usize,
) -> Result<Option<(String, usize, TextOffsetStageDto)>, String> {
    let mut captures = regex.captures_iter(text).peekable();
    if captures.peek().is_none() {
        return Ok(None);
    }

    let mapper = Utf16Mapper::new(text);
    let groups = regex.captures_len().saturating_sub(1);
    let mut buffer = String::with_capacity(text.len());
    let mut buf_u16 = 0usize;
    let mut edits = Vec::new();
    let mut cursor_byte = 0usize;
    let mut cursor_u16 = 0usize;

    for caps in captures {
        let m = caps.get(0).expect("group 0 always present");
        let m_start = m.start();
        let m_end = m.end();
        let m_start_u16 = mapper.to_utf16(m_start);
        let m_end_u16 = mapper.to_utf16(m_end);
        let gap_u16 = m_start_u16 - cursor_u16;
        let tail_u16 = current_utf16_len - m_end_u16;
        let base_u16 = (chapter_utf16_len - current_utf16_len) + buf_u16 + gap_u16 + tail_u16;
        let max_repl_u16 = limit as isize - base_u16 as isize;
        if max_repl_u16 < 0 {
            return Err("替换结果超过大小限制".to_string());
        }

        let (replacement, repl_u16) =
            expand_template_for_captures(template, groups, &caps, Some(max_repl_u16 as usize))?;
        if has_line_break(&replacement) {
            return Err("替换结果不能包含换行".to_string());
        }
        let projected = base_u16 + repl_u16;
        *edit_count += 1;
        if projected > limit || *edit_count > MAX_EDIT_COUNT {
            return Err("替换结果超过大小限制".to_string());
        }

        buffer.push_str(&text[cursor_byte..m_start]);
        buf_u16 += gap_u16;
        let out_start = buf_u16 as u32;
        buffer.push_str(&replacement);
        buf_u16 += repl_u16;
        let out_end = buf_u16 as u32;
        edits.push(TextOffsetEditDto {
            start: m_start_u16 as u32,
            end: m_end_u16 as u32,
            output_start: out_start,
            output_end: out_end,
        });
        cursor_byte = m_end;
        cursor_u16 = m_end_u16;
    }

    buffer.push_str(&text[cursor_byte..]);
    buf_u16 += current_utf16_len - cursor_u16;
    Ok(Some((buffer, buf_u16, TextOffsetStageDto { edits })))
}

fn expand_template_for_captures(
    template: &str,
    groups: usize,
    caps: &Captures<'_>,
    max_utf16_len: Option<usize>,
) -> Result<(String, usize), String> {
    expand_template(
        template,
        groups,
        |idx| caps.get(idx).map(|m| m.as_str()).unwrap_or(""),
        max_utf16_len,
    )
}
