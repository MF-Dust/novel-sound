use std::borrow::Cow;
use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{LazyLock, Mutex};

use regex::Regex;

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

#[derive(Clone)]
enum CompiledRegex {
    Standard(Regex),
    Fancy(fancy_regex::Regex),
}

impl CompiledRegex {
    fn captures_len(&self) -> usize {
        match self {
            Self::Standard(re) => re.captures_len(),
            Self::Fancy(re) => re.captures_len(),
        }
    }

    fn has_named_group(&self, name: &str) -> bool {
        match self {
            Self::Standard(re) => re.capture_names().flatten().any(|n| n == name),
            Self::Fancy(re) => re.capture_names().flatten().any(|n| n == name),
        }
    }
}

type RegexCache = (HashMap<String, CompiledRegex>, VecDeque<String>);
static REGEX_CACHE: LazyLock<Mutex<RegexCache>> = LazyLock::new(|| {
    Mutex::new((
        HashMap::with_capacity(REGEX_CACHE_CAPACITY),
        VecDeque::with_capacity(REGEX_CACHE_CAPACITY),
    ))
});

pub enum ReplacementOutcome {
    Applied(Vec<BlockReplacementDto>),
    #[allow(dead_code)]
    FallbackToDart,
    Error(String),
}

enum CompileResult {
    Literal,
    Regex(CompiledRegex),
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
/// those patterns compile with `fancy_regex::Regex` while keeping `regex::Regex`
/// as the fast path for standard patterns.
fn needs_dart_regex_fallback(pattern: &str) -> bool {
    let mut escaped = false;
    let mut in_char_class = false;

    for (idx, ch) in pattern.char_indices() {
        if escaped {
            if !in_char_class
                && (matches!(ch, '1'..='9') || (ch == 'k' && pattern[idx..].starts_with("k<")))
            {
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

fn cache_key(pattern: &str, fancy: bool) -> String {
    if fancy {
        format!("F:{pattern}")
    } else {
        format!("R:{pattern}")
    }
}

fn get_or_compile_regex(pattern: &str) -> Result<CompiledRegex, String> {
    let use_fancy = needs_dart_regex_fallback(pattern);
    let key = cache_key(pattern, use_fancy);

    if let Ok(cache) = REGEX_CACHE.lock() {
        if let Some(re) = cache.0.get(&key) {
            return Ok(re.clone());
        }
    }

    let compiled = if use_fancy {
        fancy_regex::Regex::new(pattern)
            .map(CompiledRegex::Fancy)
            .map_err(|err| format!("替换规则无效：{err}"))?
    } else {
        Regex::new(pattern)
            .map(CompiledRegex::Standard)
            .map_err(|err| format!("替换规则无效：{err}"))?
    };

    if let Ok(mut cache) = REGEX_CACHE.lock() {
        if !cache.0.contains_key(&key) {
            if cache.0.len() >= REGEX_CACHE_CAPACITY {
                if let Some(evicted) = cache.1.pop_front() {
                    cache.0.remove(&evicted);
                }
            }
            cache.0.insert(key.clone(), compiled.clone());
            cache.1.push_back(key);
        }
    }

    Ok(compiled)
}

fn expand_template<'a, F, N, H>(
    template: &str,
    groups: usize,
    has_named_group: H,
    mut group_by_index: F,
    mut group_by_name: N,
    max_utf16_len: Option<usize>,
) -> Result<(String, usize), String>
where
    H: Fn(&str) -> bool,
    F: FnMut(usize) -> &'a str,
    N: FnMut(&str) -> &'a str,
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
        if next == '{' {
            let mut spec = String::new();
            let mut closed = false;
            for c in chars.by_ref() {
                if c == '}' {
                    closed = true;
                    break;
                }
                spec.push(c);
            }
            if !closed {
                return Err("替换模板中 ${...} 缺少右花括号".to_string());
            }
            if spec.is_empty() {
                return Err("替换模板中的捕获组名不能为空".to_string());
            }
            if spec.bytes().all(|b| b.is_ascii_digit()) {
                let number = spec
                    .parse::<usize>()
                    .map_err(|_| "替换模板引用了不存在的捕获组".to_string())?;
                if number > 99 || number > groups {
                    return Err("替换模板引用了不存在的捕获组".to_string());
                }
                append(&mut out, &mut out_u16, group_by_index(number))?;
            } else {
                if !has_named_group(&spec) {
                    return Err("替换模板引用了不存在的捕获组".to_string());
                }
                append(&mut out, &mut out_u16, group_by_name(&spec))?;
            }
            continue;
        }
        let Some(first_digit) = next.to_digit(10) else {
            return Err("替换模板仅支持 $0…$99、${name} 和 $$".to_string());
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
        append(&mut out, &mut out_u16, group_by_index(number))?;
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
            if let Err(err) = expand_template(
                &rule.replacement,
                groups,
                |name| re.has_named_group(name),
                |_| "",
                |_| "",
                None,
            ) {
                return CompileResult::Error(err);
            }
            CompileResult::Regex(re)
        }
        Err(err) => CompileResult::Error(err),
    }
}

/// Validates replacement rules matching Dart `TextReplacementEngine.validateRules`.
pub fn validate_replacement_rules(rules: &[ReplacementRuleInput]) -> RuleValidationOutcome {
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

    for rule in rules {
        if !rule.is_regex {
            continue;
        }
        if let CompileResult::Error(err) = compile_rule(rule) {
            return RuleValidationOutcome {
                ok: false,
                fallback_to_dart: false,
                error: Some(err),
            };
        }
    }

    RuleValidationOutcome {
        ok: true,
        fallback_to_dart: false,
        error: None,
    }
}

/// Applies replacement rules across chapter blocks matching Dart `TextReplacementEngine`.
pub fn apply_replacements(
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
    let mut compiled: Vec<(&ReplacementRuleInput, Option<CompiledRegex>)> =
        Vec::with_capacity(rules.len());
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
            CompileResult::Error(err) => return ReplacementOutcome::Error(err),
        }
    }

    let title_idx = leading_title_index(blocks, chapter_title);
    let mut block_u16_lens = Vec::with_capacity(blocks.len());
    let mut original_utf16_len = 0usize;
    for b in blocks {
        let len = if b.is_image { 0 } else { utf16_len(&b.text) };
        block_u16_lens.push(len);
        original_utf16_len += len;
    }
    let limit = (original_utf16_len * 4).max(MIN_CHAPTER_UTF16_LIMIT);
    let mut chapter_utf16_len = original_utf16_len;
    let mut edit_count = 0usize;
    let mut results = Vec::new();

    for (index, block) in blocks.iter().enumerate() {
        if block.is_image || block.is_image_caption || Some(index) == title_idx {
            continue;
        }
        let source_utf16_len = block_u16_lens[index];
        // Borrow block text until a rule actually matches to avoid cloning unmatched paragraphs.
        let mut text: Cow<'_, str> = Cow::Borrowed(&block.text);
        let mut current_utf16_len = source_utf16_len;
        let mut stages: Vec<TextOffsetStageDto> = Vec::new();

        for &(rule, ref maybe_regex) in &compiled {
            if !rule.enabled {
                continue;
            }
            let stage_result = match maybe_regex {
                Some(CompiledRegex::Standard(regex)) => apply_standard_regex_rule(
                    &text,
                    current_utf16_len,
                    regex,
                    &rule.replacement,
                    chapter_utf16_len,
                    limit,
                    &mut edit_count,
                ),
                Some(CompiledRegex::Fancy(regex)) => apply_fancy_regex_rule(
                    &text,
                    current_utf16_len,
                    regex,
                    &rule.replacement,
                    chapter_utf16_len,
                    limit,
                    &mut edit_count,
                ),
                None => apply_literal_rule(
                    &text,
                    current_utf16_len,
                    &rule.pattern,
                    &rule.replacement,
                    chapter_utf16_len,
                    limit,
                    &mut edit_count,
                ),
            };

            match stage_result {
                Ok(Some((next_text, next_u16_len, stage))) => {
                    chapter_utf16_len = chapter_utf16_len + next_u16_len - current_utf16_len;
                    current_utf16_len = next_u16_len;
                    text = Cow::Owned(next_text);
                    stages.push(stage);
                }
                Ok(None) => {}
                Err(err) => return ReplacementOutcome::Error(err),
            }
        }

        if !stages.is_empty() {
            results.push(BlockReplacementDto {
                block_index: index as u32,
                text: text.into_owned(),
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

fn apply_standard_regex_rule(
    text: &str,
    current_utf16_len: usize,
    regex: &Regex,
    template: &str,
    chapter_utf16_len: usize,
    limit: usize,
    edit_count: &mut usize,
) -> Result<Option<(String, usize, TextOffsetStageDto)>, String> {
    apply_regex_matches(
        text,
        current_utf16_len,
        template,
        regex.captures_len().saturating_sub(1),
        |name| regex.capture_names().flatten().any(|n| n == name),
        regex.captures_iter(text).map(Ok),
        chapter_utf16_len,
        limit,
        edit_count,
        |caps| {
            let m = caps.get(0).expect("group 0 always present");
            (m.start(), m.end())
        },
        |caps, idx| caps.get(idx).map(|m| m.as_str()).unwrap_or(""),
        |caps, name| caps.name(name).map(|m| m.as_str()).unwrap_or(""),
    )
}

fn apply_fancy_regex_rule(
    text: &str,
    current_utf16_len: usize,
    regex: &fancy_regex::Regex,
    template: &str,
    chapter_utf16_len: usize,
    limit: usize,
    edit_count: &mut usize,
) -> Result<Option<(String, usize, TextOffsetStageDto)>, String> {
    // Drive `captures_from_pos` explicitly so zero-length matches always advance
    // by one Unicode scalar value (preventing infinite loops on lookarounds).
    let mut pos = 0usize;
    let mut last_match_end: Option<usize> = None;
    let iter = std::iter::from_fn(move || {
        while pos <= text.len() {
            let caps = match regex.captures_from_pos(text, pos) {
                Ok(Some(c)) => c,
                Ok(None) => {
                    pos = text.len() + 1;
                    return None;
                }
                Err(err) => {
                    pos = text.len() + 1;
                    return Some(Err(format!("替换规则执行失败：{err}")));
                }
            };
            let m = caps.get(0).expect("group 0 always present");
            if m.start() == m.end() {
                pos = next_char_pos(text, m.end());
                if last_match_end == Some(m.end()) {
                    continue;
                }
            } else {
                pos = m.end();
            }
            last_match_end = Some(m.end());
            return Some(Ok(caps));
        }
        None
    });

    apply_regex_matches(
        text,
        current_utf16_len,
        template,
        regex.captures_len().saturating_sub(1),
        |name| regex.capture_names().flatten().any(|n| n == name),
        iter,
        chapter_utf16_len,
        limit,
        edit_count,
        |caps| {
            let m = caps.get(0).expect("group 0 always present");
            (m.start(), m.end())
        },
        |caps, idx| caps.get(idx).map(|m| m.as_str()).unwrap_or(""),
        |caps, name| caps.name(name).map(|m| m.as_str()).unwrap_or(""),
    )
}

#[inline]
fn next_char_pos(text: &str, byte_idx: usize) -> usize {
    if byte_idx >= text.len() {
        return text.len() + 1;
    }
    text[byte_idx..]
        .chars()
        .next()
        .map(|c| byte_idx + c.len_utf8())
        .unwrap_or(text.len() + 1)
}

#[allow(clippy::too_many_arguments)]
fn apply_regex_matches<'a, C, I, H, S, GI, GN>(
    text: &'a str,
    current_utf16_len: usize,
    template: &str,
    groups: usize,
    has_named_group: H,
    matches: I,
    chapter_utf16_len: usize,
    limit: usize,
    edit_count: &mut usize,
    span_of: S,
    group_by_index: GI,
    group_by_name: GN,
) -> Result<Option<(String, usize, TextOffsetStageDto)>, String>
where
    I: Iterator<Item = Result<C, String>>,
    H: Fn(&str) -> bool,
    S: Fn(&C) -> (usize, usize),
    GI: Fn(&C, usize) -> &'a str,
    GN: Fn(&C, &str) -> &'a str,
{
    let mut mapper: Option<Utf16Mapper> = None;
    let mut buffer = String::new();
    let mut buf_u16 = 0usize;
    let mut edits = Vec::new();
    let mut cursor_byte = 0usize;
    let mut cursor_u16 = 0usize;

    for item in matches {
        let caps = item?;
        let (m_start, m_end) = span_of(&caps);
        if m_start < cursor_byte {
            continue;
        }
        let mapper_ref = mapper.get_or_insert_with(|| {
            buffer.reserve(text.len());
            Utf16Mapper::new(text)
        });
        let m_start_u16 = mapper_ref.to_utf16(m_start);
        let m_end_u16 = mapper_ref.to_utf16(m_end);
        let gap_u16 = m_start_u16 - cursor_u16;
        let tail_u16 = current_utf16_len - m_end_u16;
        let base_u16 = (chapter_utf16_len - current_utf16_len) + buf_u16 + gap_u16 + tail_u16;
        let max_repl_u16 = limit as isize - base_u16 as isize;
        if max_repl_u16 < 0 {
            return Err("替换结果超过大小限制".to_string());
        }

        let (replacement, repl_u16) = expand_template(
            template,
            groups,
            &has_named_group,
            |idx| group_by_index(&caps, idx),
            |name| group_by_name(&caps, name),
            Some(max_repl_u16 as usize),
        )?;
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

    if edits.is_empty() {
        return Ok(None);
    }

    buffer.push_str(&text[cursor_byte..]);
    buf_u16 += current_utf16_len - cursor_u16;
    Ok(Some((buffer, buf_u16, TextOffsetStageDto { edits })))
}
