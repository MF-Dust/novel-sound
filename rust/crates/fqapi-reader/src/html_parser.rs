use std::borrow::Cow;
use std::sync::LazyLock;

use memchr::memchr;
use regex::Regex;
use serde::Deserialize;
use url::Url;

use super::{ParsedBlkSpan, ParsedChapter, ParsedChapterBlock};

const CACHE_PREFIX: &str = "\u{001E}fqapp:chapter:2\n";
const PARAGRAPH_PARSER_REVISION: i64 = 2;

static RE_COMMENT_CURLY: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\{!--[^\r\n\u{2028}\u{2029}]*?--\}").expect("valid regex"));
static RE_COMMENT_HTML: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"<!--[^\r\n\u{2028}\u{2029}]*?-->").expect("valid regex"));
static RE_TRUNCATED_PGC: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)\{!--\s*PGC_[A-Z_]+:[^\n]*$").expect("valid regex"));

fn is_paragraph_tag(tag: &str) -> bool {
    matches!(
        tag,
        "address"
            | "article"
            | "aside"
            | "blockquote"
            | "dd"
            | "div"
            | "dl"
            | "dt"
            | "figcaption"
            | "figure"
            | "footer"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "header"
            | "li"
            | "main"
            | "ol"
            | "p"
            | "pre"
            | "section"
            | "table"
            | "tr"
            | "ul"
    )
}

fn is_hidden_tag(tag: &str) -> bool {
    matches!(
        tag,
        "head" | "script" | "style" | "template" | "noscript" | "title"
    )
}

fn is_rawtext_hidden_tag(tag: &str) -> bool {
    matches!(tag, "script" | "style" | "title")
}

pub fn is_void_tag(tag: &str) -> bool {
    matches!(
        tag,
        "area"
            | "base"
            | "br"
            | "col"
            | "embed"
            | "hr"
            | "img"
            | "input"
            | "link"
            | "meta"
            | "param"
            | "source"
            | "track"
            | "wbr"
    )
}

fn implicitly_closes_p(tag: &str) -> bool {
    matches!(
        tag,
        "address"
            | "article"
            | "aside"
            | "blockquote"
            | "dd"
            | "div"
            | "dl"
            | "dt"
            | "figcaption"
            | "figure"
            | "footer"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "header"
            | "hr"
            | "li"
            | "main"
            | "ol"
            | "p"
            | "pre"
            | "section"
            | "table"
            | "ul"
    )
}

fn is_p_scope_boundary(tag: &str) -> bool {
    matches!(
        tag,
        "address"
            | "article"
            | "aside"
            | "blockquote"
            | "dd"
            | "div"
            | "dl"
            | "dt"
            | "figcaption"
            | "figure"
            | "footer"
            | "header"
            | "li"
            | "main"
            | "ol"
            | "section"
            | "table"
            | "td"
            | "th"
            | "ul"
    )
}

/// Strips inline content markers (like `{!-- PGC_VOICE:{...} --}`) line-bounded.
pub(crate) fn strip_content_markers(text: &str) -> Cow<'_, str> {
    if !text.contains("--") {
        return Cow::Borrowed(text);
    }
    let out1 = RE_COMMENT_CURLY.replace_all(text, " ");
    let out2 = RE_COMMENT_HTML.replace_all(&out1, " ");
    let out3 = RE_TRUNCATED_PGC.replace_all(&out2, " ");
    Cow::Owned(out3.into_owned())
}

/// Splits text into trimmed, non-empty chapter paragraphs matching Dart `splitChapterParagraphs`.
pub fn split_chapter_paragraphs(text: &str) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
    }
    if !text.contains(['\n', '\r', '\u{0085}', '\u{2028}', '\u{2029}', '\u{00A0}']) {
        let trimmed = text
            .trim()
            .trim_matches(|c| c == '\u{200B}' || c == '\u{FEFF}')
            .trim();
        return if trimmed.is_empty() {
            Vec::new()
        } else {
            vec![trimmed.to_string()]
        };
    }
    let normalized = normalize_line_breaks_and_nbsp(text);
    normalized
        .split('\n')
        .filter_map(|line| {
            let trimmed = line
                .trim()
                .trim_matches(|c| c == '\u{200B}' || c == '\u{FEFF}')
                .trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        })
        .collect()
}

fn normalize_line_breaks_and_nbsp(text: &str) -> Cow<'_, str> {
    if !text.contains(['\r', '\u{0085}', '\u{2028}', '\u{2029}', '\u{00A0}']) {
        return Cow::Borrowed(text);
    }
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next();
                }
                out.push('\n');
            }
            '\u{0085}' | '\u{2028}' | '\u{2029}' => out.push('\n'),
            '\u{00A0}' => out.push(' '),
            _ => out.push(ch),
        }
    }
    Cow::Owned(out)
}

/// Strips all whitespace from a string for chapter title matching.
pub fn strip_all_whitespace(text: &str) -> String {
    text.chars().filter(|c| !c.is_whitespace()).collect()
}

/// Returns the index of the leading title block in `blocks` when it matches `title`.
pub fn leading_title_index(blocks: &[ParsedChapterBlock], title: &str) -> Option<usize> {
    let wanted = strip_all_whitespace(title);
    if wanted.is_empty() {
        return None;
    }
    for (i, block) in blocks.iter().enumerate() {
        if block.is_image || block.is_image_caption {
            continue;
        }
        return if strip_all_whitespace(&block.text) == wanted {
            Some(i)
        } else {
            None
        };
    }
    None
}

/// Decodes HTML entities (`&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;`, `&#DEC;`, `&#xHEX;`).
fn decode_html_entities(input: &str) -> Cow<'_, str> {
    decode_entities(input, decode_single_entity)
}

/// EPUB also accepts named punctuation that the chapter parser leaves literal.
pub fn decode_xhtml_entities(input: &str) -> Cow<'_, str> {
    decode_entities(input, |entity| match entity {
        "mdash" => Some('—'),
        "ndash" => Some('–'),
        "hellip" => Some('…'),
        "ldquo" => Some('“'),
        "rdquo" => Some('”'),
        "lsquo" => Some('‘'),
        "rsquo" => Some('’'),
        "middot" => Some('·'),
        _ => decode_single_entity(entity),
    })
}

fn decode_entities(input: &str, decode: impl Fn(&str) -> Option<char>) -> Cow<'_, str> {
    let bytes = input.as_bytes();
    let Some(first_amp) = memchr(b'&', bytes) else {
        return Cow::Borrowed(input);
    };
    let mut out = String::new();
    let mut i = first_amp;
    let mut last = 0;
    while i < bytes.len() {
        let Some(rel) = memchr(b'&', &bytes[i..]) else {
            break;
        };
        i += rel;
        let search_start = i + 1;
        let window_end = (search_start + 13).min(bytes.len());
        if let Some(semi_rel) = memchr(b';', &bytes[search_start..window_end]) {
            if semi_rel > 0 && semi_rel <= 12 {
                let entity = &input[search_start..search_start + semi_rel];
                if let Some(decoded) = decode(entity) {
                    if last == 0 {
                        out.reserve(input.len());
                    }
                    out.push_str(&input[last..i]);
                    out.push(decoded);
                    i = search_start + semi_rel + 1;
                    last = i;
                    continue;
                }
            }
        }
        i += 1;
    }
    if last == 0 {
        return Cow::Borrowed(input);
    }
    out.push_str(&input[last..]);
    Cow::Owned(out)
}

#[test]
fn epub_punctuation_is_not_decoded_in_regular_chapters() {
    let input = "&mdash;&amp;&#x1F600;&unknown;";
    assert_eq!(decode_html_entities(input), "&mdash;&😀&unknown;");
    assert_eq!(decode_xhtml_entities(input), "—&😀&unknown;");
}

fn decode_single_entity(entity: &str) -> Option<char> {
    match entity {
        "amp" => Some('&'),
        "lt" => Some('<'),
        "gt" => Some('>'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        "nbsp" => Some('\u{00A0}'),
        _ if entity.starts_with('#') => {
            let body = &entity[1..];
            let cp = if let Some(hex) = body.strip_prefix('x').or_else(|| body.strip_prefix('X')) {
                if hex.is_empty() || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
                    return None;
                }
                u32::from_str_radix(hex, 16).ok()?
            } else {
                if body.is_empty() || !body.bytes().all(|b| b.is_ascii_digit()) {
                    return None;
                }
                body.parse::<u32>().ok()?
            };
            if cp == 0 {
                Some('\u{FFFD}')
            } else {
                Some(char::from_u32(cp).unwrap_or('\u{FFFD}'))
            }
        }
        _ => None,
    }
}

/// Resolves a backend-relative resource URL matching Dart `resolveBackendResource`.
fn resolve_backend_resource(base: &str, raw: &str) -> Option<Url> {
    let base_url = Url::parse(base).ok()?;
    if raw.starts_with("//") {
        return base_url.join(raw).ok();
    }
    let trimmed = raw.trim_start_matches('/');
    base_url.join(trimmed).ok()
}

pub fn has_uri_scheme(raw: &str) -> bool {
    let mut bytes = raw.bytes();
    let Some(first) = bytes.next() else {
        return false;
    };
    if !first.is_ascii_alphabetic() {
        return false;
    }
    for b in bytes {
        if b == b':' {
            return true;
        }
        if !(b.is_ascii_alphanumeric() || b == b'+' || b == b'-' || b == b'.') {
            return false;
        }
    }
    false
}

/// Validates and optionally resolves a chapter image URL matching Dart `_chapterImageUrl`.
pub(crate) fn validate_chapter_image_url(
    value: Option<&str>,
    base_url: Option<&str>,
) -> Option<String> {
    let raw = value?.trim();
    if raw.is_empty() {
        return None;
    }
    let has_scheme = has_uri_scheme(raw);
    let resolved = if has_scheme {
        // Reject raw whitespace/control chars that Dart Uri.parse throws FormatException on.
        if raw.bytes().any(|b| b <= b' ' || b == 0x7f) {
            return None;
        }
        Url::parse(raw).ok()?
    } else {
        let base = base_url?;
        resolve_backend_resource(base, raw)?
    };
    let scheme = resolved.scheme();
    if scheme != "https" && scheme != "http" {
        return None;
    }
    if resolved.host_str().map(|h| h.is_empty()).unwrap_or(true) {
        return None;
    }
    if !resolved.username().is_empty() || resolved.password().is_some() {
        return None;
    }
    if has_scheme {
        Some(raw.to_string())
    } else {
        Some(resolved.to_string())
    }
}

fn parse_image_dimension(value: Option<&str>) -> Option<f64> {
    let s = value?.trim();
    if s.is_empty() {
        return None;
    }
    let dim = s.parse::<f64>().ok()?;
    if dim.is_finite() && dim > 0.0 && dim <= 100000.0 {
        Some(dim)
    } else {
        None
    }
}

struct OpenBlk {
    e_idx: i32,
    start_pos: Option<i32>,
    byte_start: usize,
}

struct RawBlkSpan {
    e_idx: i32,
    start_pos: Option<i32>,
    text: String,
}

fn remap_blk_spans(raw: &[RawBlkSpan], paragraph: &str) -> Vec<ParsedBlkSpan> {
    if raw.is_empty() || paragraph.is_empty() {
        return Vec::new();
    }
    let is_ascii = paragraph.is_ascii();
    let mut spans = Vec::with_capacity(raw.len());
    let mut cursor = 0usize;
    for element in raw {
        let needle = element.text.trim();
        if needle.is_empty() {
            continue;
        }
        let Some(rel) = paragraph[cursor..].find(needle) else {
            continue;
        };
        let byte_start = cursor + rel;
        let byte_end = byte_start + needle.len();
        let (utf16_start, utf16_len) = if is_ascii {
            (byte_start as u32, needle.len() as u32)
        } else {
            (
                paragraph[..byte_start].encode_utf16().count() as u32,
                needle.encode_utf16().count() as u32,
            )
        };
        spans.push(ParsedBlkSpan {
            element_index: element.e_idx,
            start: utf16_start,
            length: utf16_len,
            start_offset_in_para: element.start_pos,
        });
        cursor = byte_end;
    }
    spans
}

/// Lowercases an ASCII tag token onto the stack without heap allocation.
#[inline]
fn lower_tag_stack(raw: &str) -> ([u8; 32], usize) {
    let bytes = raw.as_bytes();
    let len = bytes.len().min(32);
    let mut buf = [0u8; 32];
    for (dst, &src) in buf[..len].iter_mut().zip(&bytes[..len]) {
        *dst = src.to_ascii_lowercase();
    }
    (buf, len)
}

#[derive(Default)]
struct TagAttrs<'a> {
    idx: Option<Cow<'a, str>>,
    start_time: Option<Cow<'a, str>>,
    e_idx: Option<Cow<'a, str>>,
    e_start_position: Option<Cow<'a, str>>,
    data_src: Option<Cow<'a, str>>,
    data_original: Option<Cow<'a, str>>,
    src: Option<Cow<'a, str>>,
    alt: Option<Cow<'a, str>>,
    img_width: Option<Cow<'a, str>>,
    width: Option<Cow<'a, str>>,
    data_width: Option<Cow<'a, str>>,
    img_height: Option<Cow<'a, str>>,
    height: Option<Cow<'a, str>>,
    data_height: Option<Cow<'a, str>>,
}

struct StreamParser<'a> {
    base_url: Option<&'a str>,
    blocks: Vec<ParsedChapterBlock>,
    pending: String,
    legacy_buf: String,
    active_index: Option<i32>,
    active_start_ms: Option<i32>,
    blk_stack: Vec<OpenBlk>,
    active_blk_spans: Vec<RawBlkSpan>,
    open_tags: Vec<([u8; 32], usize)>,
}

impl<'a> StreamParser<'a> {
    fn new(source_len: usize, base_url: Option<&'a str>) -> Self {
        Self {
            base_url,
            blocks: Vec::new(),
            pending: String::with_capacity(256),
            legacy_buf: String::with_capacity(source_len / 2 + 16),
            active_index: None,
            active_start_ms: None,
            blk_stack: Vec::new(),
            active_blk_spans: Vec::new(),
            open_tags: Vec::new(),
        }
    }

    fn write_text(&mut self, raw: &str) {
        if raw.is_empty() {
            return;
        }
        let decoded = decode_html_entities(raw);
        self.pending.push_str(&decoded);
        self.legacy_buf.push_str(&decoded);
    }

    fn write_both_char(&mut self, ch: char) {
        self.pending.push(ch);
        self.legacy_buf.push(ch);
    }

    fn close_blk(&mut self) {
        let Some(open) = self.blk_stack.pop() else {
            return;
        };
        if self.pending.len() <= open.byte_start {
            return;
        }
        let text = self.pending[open.byte_start..].to_string();
        self.active_blk_spans.push(RawBlkSpan {
            e_idx: open.e_idx,
            start_pos: open.start_pos,
            text,
        });
    }

    fn flush(&mut self) {
        if self.pending.is_empty() {
            self.blk_stack.clear();
            self.active_blk_spans.clear();
            return;
        }
        let stripped = strip_content_markers(&self.pending);
        let paragraphs = split_chapter_paragraphs(&stripped);
        let single = paragraphs.len() == 1;
        for (i, para) in paragraphs.iter().enumerate() {
            let blk_spans = if single {
                remap_blk_spans(&self.active_blk_spans, para)
            } else {
                Vec::new()
            };
            self.blocks.push(ParsedChapterBlock {
                is_image: false,
                text: para.clone(),
                para_index: if i == 0 { self.active_index } else { None },
                start_ms: self.active_start_ms,
                is_image_caption: false,
                blk_spans,
                url: String::new(),
                alt: String::new(),
                width: None,
                height: None,
            });
        }
        self.pending.clear();
        self.blk_stack.clear();
        self.active_blk_spans.clear();
        if !paragraphs.is_empty() {
            self.active_index = None;
            self.active_start_ms = None;
        }
    }

    fn close_tag_action(&mut self, tag: &str) {
        if tag == "blk" {
            self.close_blk();
            return;
        }
        if is_paragraph_tag(tag) {
            self.flush();
            self.active_index = None;
            self.active_start_ms = None;
            self.legacy_buf.push('\n');
        }
        if tag == "td" || tag == "th" {
            self.write_both_char(' ');
        }
    }

    fn implicit_close_open_p(&mut self) {
        let mut p_pos = None;
        for (idx, (buf, len)) in self.open_tags.iter().enumerate().rev() {
            let t = std::str::from_utf8(&buf[..*len]).unwrap_or("");
            if t == "p" {
                p_pos = Some(idx);
                break;
            }
            if is_p_scope_boundary(t) {
                break;
            }
        }
        if let Some(pos) = p_pos {
            while self.open_tags.len() > pos {
                let (buf, len) = self.open_tags.pop().expect("len > pos");
                let popped = std::str::from_utf8(&buf[..len]).unwrap_or("");
                self.close_tag_action(popped);
            }
        }
    }

    fn handle_open_tag(&mut self, tag_buf: [u8; 32], tag_len: usize, attrs: &TagAttrs<'_>) {
        let tag = std::str::from_utf8(&tag_buf[..tag_len]).unwrap_or("");
        if tag == "img" {
            self.flush();
            let url = [
                attrs.data_src.as_deref(),
                attrs.data_original.as_deref(),
                attrs.src.as_deref(),
            ]
            .into_iter()
            .find_map(|candidate| validate_chapter_image_url(candidate, self.base_url));
            let alt = attrs.alt.as_deref().map(str::trim).unwrap_or("");
            if let Some(url) = url {
                let width = parse_image_dimension(
                    attrs
                        .img_width
                        .as_deref()
                        .or(attrs.width.as_deref())
                        .or(attrs.data_width.as_deref()),
                );
                let height = parse_image_dimension(
                    attrs
                        .img_height
                        .as_deref()
                        .or(attrs.height.as_deref())
                        .or(attrs.data_height.as_deref()),
                );
                self.blocks.push(ParsedChapterBlock {
                    is_image: true,
                    text: String::new(),
                    para_index: None,
                    start_ms: None,
                    is_image_caption: false,
                    blk_spans: Vec::new(),
                    url,
                    alt: alt.to_string(),
                    width,
                    height,
                });
            } else if !alt.is_empty() {
                self.blocks.push(ParsedChapterBlock {
                    is_image: false,
                    text: alt.to_string(),
                    para_index: None,
                    start_ms: None,
                    is_image_caption: true,
                    blk_spans: Vec::new(),
                    url: String::new(),
                    alt: String::new(),
                    width: None,
                    height: None,
                });
                self.legacy_buf.push('\n');
                self.legacy_buf.push_str(alt);
                self.legacy_buf.push('\n');
            }
            return;
        }

        if implicitly_closes_p(tag) {
            self.implicit_close_open_p();
        }

        let paragraph = is_paragraph_tag(tag);
        if paragraph || tag == "br" || tag == "hr" {
            self.flush();
            self.legacy_buf.push('\n');
        }
        if paragraph {
            self.active_index = attrs
                .idx
                .as_deref()
                .and_then(|s| s.trim().parse::<i32>().ok());
            self.active_start_ms = None;
        }
        if tag == "span" && self.active_start_ms.is_none() {
            self.active_start_ms = attrs.start_time.as_deref().and_then(|s| {
                let t = s.trim();
                if t.is_empty() {
                    None
                } else {
                    t.parse::<i32>().ok()
                }
            });
        }
        if tag == "blk" {
            let e_idx = attrs
                .e_idx
                .as_deref()
                .and_then(|s| s.trim().parse::<i32>().ok())
                .unwrap_or(-1);
            let start_pos = attrs
                .e_start_position
                .as_deref()
                .and_then(|s| s.trim().parse::<i32>().ok());
            self.blk_stack.push(OpenBlk {
                e_idx,
                start_pos,
                byte_start: self.pending.len(),
            });
        }
        if !is_void_tag(tag) {
            self.open_tags.push((tag_buf, tag_len));
        }
    }

    fn handle_close_tag(&mut self, tag: &str) {
        if is_void_tag(tag) {
            return;
        }
        if let Some(pos) = self
            .open_tags
            .iter()
            .rposition(|(buf, len)| &buf[..*len] == tag.as_bytes())
        {
            while self.open_tags.len() > pos {
                let (buf, len) = self.open_tags.pop().expect("len > pos");
                let popped = std::str::from_utf8(&buf[..len]).unwrap_or("");
                self.close_tag_action(popped);
            }
        } else if is_paragraph_tag(tag) {
            // Stray </p> etc. still flushes and terminates paragraph scope.
            self.close_tag_action(tag);
        }
    }

    fn parse(&mut self, source: &str) {
        let bytes = source.as_bytes();
        let len = bytes.len();
        let mut i = 0usize;
        let mut text_start = 0usize;

        while i < len {
            let Some(rel) = memchr(b'<', &bytes[i..]) else {
                break;
            };
            i += rel;

            if i + 1 >= len {
                break;
            }
            let next = bytes[i + 1];

            // HTML comment <!-- ... -->
            if source[i..].starts_with("<!--") {
                self.write_text(&source[text_start..i]);
                let after = i + 4;
                if let Some(end_rel) = source[after..].find("-->") {
                    i = after + end_rel + 3;
                } else if source[after..].starts_with('>') {
                    i = after + 1;
                } else if source[after..].starts_with("->") {
                    i = after + 2;
                } else {
                    i = len;
                }
                text_start = i;
                continue;
            }

            // Doctype / bogus declaration <!...> or processing instruction <?...>
            if next == b'!' || next == b'?' {
                self.write_text(&source[text_start..i]);
                if let Some(gt_rel) = memchr(b'>', &bytes[i + 2..]) {
                    i = i + 2 + gt_rel + 1;
                } else {
                    i = len;
                }
                text_start = i;
                continue;
            }

            // Close tag </tag...>
            if next == b'/' {
                if i + 2 < len && bytes[i + 2].is_ascii_alphabetic() {
                    self.write_text(&source[text_start..i]);
                    let mut name_end = i + 2;
                    while name_end < len
                        && !bytes[name_end].is_ascii_whitespace()
                        && bytes[name_end] != b'>'
                        && bytes[name_end] != b'/'
                    {
                        name_end += 1;
                    }
                    let (tag_buf, tag_len) = lower_tag_stack(&source[i + 2..name_end]);
                    let tag = std::str::from_utf8(&tag_buf[..tag_len]).unwrap_or("");
                    i = skip_to_tag_end(bytes, name_end);
                    text_start = i;
                    self.handle_close_tag(tag);
                    continue;
                }
                // `</` not followed by ASCII alpha: literal text unless HTML5 bogus comment;
                // keeping `</` literal when non-alpha avoids dropping prose like `</3`.
                i += 1;
                continue;
            }

            // Open tag <tag ...>
            if next.is_ascii_alphabetic() {
                self.write_text(&source[text_start..i]);
                let mut name_end = i + 1;
                while name_end < len
                    && !bytes[name_end].is_ascii_whitespace()
                    && bytes[name_end] != b'>'
                    && bytes[name_end] != b'/'
                {
                    name_end += 1;
                }
                let (tag_buf, tag_len) = lower_tag_stack(&source[i + 1..name_end]);
                let tag = std::str::from_utf8(&tag_buf[..tag_len]).unwrap_or("");
                let extract_attrs =
                    tag == "img" || tag == "span" || tag == "blk" || is_paragraph_tag(tag);
                let (attrs, after_tag) = parse_attributes(source, name_end, extract_attrs);
                i = after_tag;

                if is_hidden_tag(tag) {
                    i = skip_hidden_subtree(source, i, tag);
                    text_start = i;
                    continue;
                }

                text_start = i;
                self.handle_open_tag(tag_buf, tag_len, &attrs);
                continue;
            }

            i += 1;
        }

        if text_start < len {
            self.write_text(&source[text_start..len]);
        }

        // Unwind any unclosed elements at EOF (matches DOM tree builder closing at EOF).
        while let Some((buf, len)) = self.open_tags.pop() {
            let popped = std::str::from_utf8(&buf[..len]).unwrap_or("");
            self.close_tag_action(popped);
        }
        self.flush();
    }

    fn finish(mut self) -> ParsedChapter {
        let stripped_legacy = strip_content_markers(&self.legacy_buf);
        let legacy_text = split_chapter_paragraphs(&stripped_legacy).join("\n");
        // Free scratch buffers before returning.
        self.legacy_buf.clear();
        ParsedChapter {
            blocks: self.blocks,
            legacy_text,
            illustrations_checked: true,
            paragraph_ids_checked: true,
            timeline_checked: true,
        }
    }
}

fn skip_to_tag_end(bytes: &[u8], mut i: usize) -> usize {
    let mut quote: Option<u8> = None;
    while i < bytes.len() {
        let b = bytes[i];
        if let Some(q) = quote {
            if b == q {
                quote = None;
            }
        } else if b == b'"' || b == b'\'' {
            quote = Some(b);
        } else if b == b'>' {
            return i + 1;
        }
        i += 1;
    }
    bytes.len()
}

fn parse_attributes<'a>(
    source: &'a str,
    mut i: usize,
    extract_attrs: bool,
) -> (TagAttrs<'a>, usize) {
    let bytes = source.as_bytes();
    let len = bytes.len();
    let mut attrs = TagAttrs::default();

    if i < len && bytes[i] == b'>' {
        return (attrs, i + 1);
    }
    if !extract_attrs {
        return (attrs, skip_to_tag_end(bytes, i));
    }

    loop {
        while i < len && (bytes[i].is_ascii_whitespace() || bytes[i] == b'/') {
            i += 1;
        }
        if i >= len {
            return (attrs, len);
        }
        if bytes[i] == b'>' {
            return (attrs, i + 1);
        }

        let name_start = i;
        while i < len
            && !bytes[i].is_ascii_whitespace()
            && bytes[i] != b'='
            && bytes[i] != b'>'
            && bytes[i] != b'/'
        {
            i += 1;
        }
        let raw_name = &source[name_start..i];

        while i < len && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        let raw_val = if i < len && bytes[i] == b'=' {
            i += 1;
            while i < len && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < len && (bytes[i] == b'"' || bytes[i] == b'\'') {
                let quote = bytes[i];
                i += 1;
                let val_start = i;
                if let Some(end_rel) = memchr(quote, &bytes[val_start..]) {
                    i = val_start + end_rel;
                    let raw = &source[val_start..i];
                    i += 1;
                    Some(raw)
                } else {
                    i = len;
                    Some(&source[val_start..len])
                }
            } else {
                let val_start = i;
                while i < len && !bytes[i].is_ascii_whitespace() && bytes[i] != b'>' {
                    i += 1;
                }
                Some(&source[val_start..i])
            }
        } else {
            None
        };

        if !raw_name.is_empty() {
            let slot = if raw_name.eq_ignore_ascii_case("idx") {
                Some(&mut attrs.idx)
            } else if raw_name.eq_ignore_ascii_case("start_time") {
                Some(&mut attrs.start_time)
            } else if raw_name.eq_ignore_ascii_case("e_idx") {
                Some(&mut attrs.e_idx)
            } else if raw_name.eq_ignore_ascii_case("e_start_position") {
                Some(&mut attrs.e_start_position)
            } else if raw_name.eq_ignore_ascii_case("data-src") {
                Some(&mut attrs.data_src)
            } else if raw_name.eq_ignore_ascii_case("data-original") {
                Some(&mut attrs.data_original)
            } else if raw_name.eq_ignore_ascii_case("src") {
                Some(&mut attrs.src)
            } else if raw_name.eq_ignore_ascii_case("alt") {
                Some(&mut attrs.alt)
            } else if raw_name.eq_ignore_ascii_case("img-width") {
                Some(&mut attrs.img_width)
            } else if raw_name.eq_ignore_ascii_case("width") {
                Some(&mut attrs.width)
            } else if raw_name.eq_ignore_ascii_case("data-width") {
                Some(&mut attrs.data_width)
            } else if raw_name.eq_ignore_ascii_case("img-height") {
                Some(&mut attrs.img_height)
            } else if raw_name.eq_ignore_ascii_case("height") {
                Some(&mut attrs.height)
            } else if raw_name.eq_ignore_ascii_case("data-height") {
                Some(&mut attrs.data_height)
            } else {
                None
            };
            if let Some(target) = slot {
                // HTML5 keeps the first occurrence when an attribute appears multiple times.
                if target.is_none() {
                    let decoded = match raw_val {
                        Some(v) => decode_html_entities(v),
                        None => Cow::Borrowed(""),
                    };
                    *target = Some(decoded);
                }
            }
        }
    }
}

fn skip_hidden_subtree(source: &str, mut i: usize, hidden_tag: &str) -> usize {
    let bytes = source.as_bytes();
    let len = bytes.len();
    let rawtext = is_rawtext_hidden_tag(hidden_tag);
    let mut depth = 1usize;

    while i < len {
        let Some(rel) = memchr(b'<', &bytes[i..]) else {
            break;
        };
        i += rel;
        if rawtext {
            if i + 2 < len && bytes[i + 1] == b'/' {
                let mut name_end = i + 2;
                while name_end < len
                    && !bytes[name_end].is_ascii_whitespace()
                    && bytes[name_end] != b'>'
                    && bytes[name_end] != b'/'
                {
                    name_end += 1;
                }
                if source[i + 2..name_end].eq_ignore_ascii_case(hidden_tag)
                    && (name_end == len
                        || bytes[name_end].is_ascii_whitespace()
                        || bytes[name_end] == b'>'
                        || bytes[name_end] == b'/')
                {
                    return skip_to_tag_end(bytes, name_end);
                }
            }
            i += 1;
            continue;
        }

        if source[i..].starts_with("<!--") {
            let after = i + 4;
            if let Some(end_rel) = source[after..].find("-->") {
                i = after + end_rel + 3;
            } else {
                return len;
            }
            continue;
        }
        if i + 1 < len && (bytes[i + 1] == b'!' || bytes[i + 1] == b'?') {
            i = skip_to_tag_end(bytes, i + 2);
            continue;
        }
        if i + 2 < len && bytes[i + 1] == b'/' && bytes[i + 2].is_ascii_alphabetic() {
            let mut name_end = i + 2;
            while name_end < len
                && !bytes[name_end].is_ascii_whitespace()
                && bytes[name_end] != b'>'
                && bytes[name_end] != b'/'
            {
                name_end += 1;
            }
            let close_name = &source[i + 2..name_end];
            i = skip_to_tag_end(bytes, name_end);
            if close_name.eq_ignore_ascii_case(hidden_tag) {
                depth -= 1;
                if depth == 0 {
                    return i;
                }
            }
            continue;
        }
        if i + 1 < len && bytes[i + 1].is_ascii_alphabetic() {
            let mut name_end = i + 1;
            while name_end < len
                && !bytes[name_end].is_ascii_whitespace()
                && bytes[name_end] != b'>'
                && bytes[name_end] != b'/'
            {
                name_end += 1;
            }
            let open_name = &source[i + 1..name_end];
            i = skip_to_tag_end(bytes, name_end);
            if open_name.eq_ignore_ascii_case(hidden_tag) {
                depth += 1;
            } else if is_rawtext_hidden_tag(&open_name.to_ascii_lowercase()) {
                i = skip_hidden_subtree(source, i, &open_name.to_ascii_lowercase());
            }
            continue;
        }
        i += 1;
    }

    len
}

/// Parses upstream chapter HTML markup into structured blocks and legacy normalized text.
pub fn parse_chapter_html(source: &str, base_url: Option<&str>) -> ParsedChapter {
    let mut parser = StreamParser::new(source.len(), base_url);
    parser.parse(source);
    parser.finish()
}

fn from_plain_text(text: &str) -> ParsedChapter {
    let paragraphs = split_chapter_paragraphs(text);
    let legacy_text = paragraphs.join("\n");
    let blocks = paragraphs
        .into_iter()
        .map(|p| ParsedChapterBlock {
            is_image: false,
            text: p,
            para_index: None,
            start_ms: None,
            is_image_caption: false,
            blk_spans: Vec::new(),
            url: String::new(),
            alt: String::new(),
            width: None,
            height: None,
        })
        .collect();
    ParsedChapter {
        blocks,
        legacy_text,
        illustrations_checked: false,
        paragraph_ids_checked: false,
        timeline_checked: false,
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
enum CacheDim<'a> {
    Float(f64),
    Str(#[serde(borrow)] Cow<'a, str>),
    Other(serde::de::IgnoredAny),
}

impl CacheDim<'_> {
    fn resolve(&self) -> Option<f64> {
        match self {
            CacheDim::Float(n) => {
                if n.is_finite() && *n > 0.0 && *n <= 100000.0 {
                    Some(*n)
                } else {
                    None
                }
            }
            CacheDim::Str(s) => parse_image_dimension(Some(s)),
            CacheDim::Other(_) => None,
        }
    }
}

#[derive(Deserialize)]
#[serde(untagged)]
enum CacheBlkEntry<'a> {
    Obj {
        e: Option<i64>,
        s: Option<i64>,
        l: Option<i64>,
        p: Option<i64>,
        #[serde(skip)]
        _marker: std::marker::PhantomData<&'a ()>,
    },
    Other(serde::de::IgnoredAny),
}

#[derive(Deserialize)]
#[serde(untagged)]
enum CacheBlkField<'a> {
    List(#[serde(borrow)] Vec<CacheBlkEntry<'a>>),
    Other(serde::de::IgnoredAny),
}

#[derive(Deserialize)]
struct CacheBlock<'a> {
    #[serde(rename = "type", borrow)]
    block_type: Option<Cow<'a, str>>,
    #[serde(borrow)]
    text: Option<Cow<'a, str>>,
    idx: Option<i64>,
    start: Option<i64>,
    caption: Option<bool>,
    #[serde(borrow)]
    blk: Option<CacheBlkField<'a>>,
    #[serde(borrow)]
    url: Option<Cow<'a, str>>,
    #[serde(borrow)]
    alt: Option<Cow<'a, str>>,
    #[serde(borrow)]
    width: Option<CacheDim<'a>>,
    #[serde(borrow)]
    height: Option<CacheDim<'a>>,
}

#[derive(Deserialize)]
struct CacheEnvelope<'a> {
    version: Option<serde_json::Value>,
    blocks: Option<serde_json::Value>,
    #[serde(rename = "legacyText", borrow)]
    legacy_text: Option<Cow<'a, str>>,
    #[serde(rename = "illustrationsChecked")]
    illustrations_checked: Option<bool>,
}

/// Decodes either structured chapter cache (`\u001Efqapp:chapter:2\n...`) or plain cached text.
pub fn parse_chapter_cache_text(cache_text: &str) -> Result<ParsedChapter, String> {
    let Some(json_part) = cache_text.strip_prefix(CACHE_PREFIX) else {
        return Ok(from_plain_text(cache_text));
    };
    // First validate envelope strictly and parse blocks with typed structs
    // (avoiding per-block BTreeMap DOM allocation on normal v2 payloads).
    #[derive(Deserialize)]
    struct TypedEnvelope<'a> {
        version: Option<i64>,
        #[serde(borrow)]
        blocks: Option<Vec<CacheBlock<'a>>>,
        #[serde(rename = "legacyText", borrow)]
        legacy_text: Option<Cow<'a, str>>,
        #[serde(rename = "illustrationsChecked")]
        illustrations_checked: Option<bool>,
        #[serde(rename = "paragraphParserRevision")]
        paragraph_parser_revision: Option<i64>,
        #[serde(rename = "paragraphIdsChecked")]
        paragraph_ids_checked: Option<bool>,
        #[serde(rename = "timelineChecked")]
        timeline_checked: Option<bool>,
    }

    if let Ok(env) = serde_json::from_str::<TypedEnvelope<'_>>(json_part) {
        if env.version != Some(2) {
            return Err("章节缓存格式无效".to_string());
        }
        let Some(raw_blocks) = env.blocks else {
            return Err("章节缓存格式无效".to_string());
        };
        let Some(legacy_text) = env.legacy_text else {
            return Err("章节缓存格式无效".to_string());
        };
        let Some(illustrations_checked) = env.illustrations_checked else {
            return Err("章节缓存格式无效".to_string());
        };

        let mut blocks = Vec::with_capacity(raw_blocks.len());
        for raw in raw_blocks {
            match raw.block_type.as_deref() {
                Some("text") => {
                    let Some(text) = raw.text else {
                        return Err("章节缓存内容无效".to_string());
                    };
                    let para_index = raw.idx.and_then(|n| i32::try_from(n).ok());
                    let start_ms = raw.start.and_then(|n| i32::try_from(n).ok());
                    let is_caption = raw.caption == Some(true);
                    let blk_spans = match raw.blk {
                        Some(CacheBlkField::List(list)) => {
                            let mut spans = Vec::with_capacity(list.len());
                            for entry in list {
                                if let CacheBlkEntry::Obj { e, s, l, p, .. } = entry {
                                    let (Some(e), Some(s), Some(l)) = (e, s, l) else {
                                        continue;
                                    };
                                    let Ok(index) = i32::try_from(e) else {
                                        continue;
                                    };
                                    if s < 0 || l <= 0 {
                                        continue;
                                    }
                                    let (Ok(start), Ok(length)) =
                                        (u32::try_from(s), u32::try_from(l))
                                    else {
                                        continue;
                                    };
                                    spans.push(ParsedBlkSpan {
                                        element_index: index,
                                        start,
                                        length,
                                        start_offset_in_para: p
                                            .and_then(|n| i32::try_from(n).ok()),
                                    });
                                }
                            }
                            spans
                        }
                        None | Some(CacheBlkField::Other(_)) => Vec::new(),
                    };
                    let paragraphs = split_chapter_paragraphs(&text);
                    if paragraphs.len() == 1 {
                        blocks.push(ParsedChapterBlock {
                            is_image: false,
                            text: paragraphs.into_iter().next().unwrap(),
                            para_index,
                            start_ms,
                            is_image_caption: is_caption,
                            blk_spans,
                            url: String::new(),
                            alt: String::new(),
                            width: None,
                            height: None,
                        });
                    } else {
                        for (i, paragraph) in paragraphs.into_iter().enumerate() {
                            blocks.push(ParsedChapterBlock {
                                is_image: false,
                                text: paragraph,
                                para_index: if i == 0 { para_index } else { None },
                                start_ms,
                                is_image_caption: is_caption,
                                blk_spans: if i == 0 {
                                    blk_spans.clone()
                                } else {
                                    Vec::new()
                                },
                                url: String::new(),
                                alt: String::new(),
                                width: None,
                                height: None,
                            });
                        }
                    }
                }
                Some("image") => {
                    let Some(raw_url) = raw.url else {
                        return Err("章节缓存内容无效".to_string());
                    };
                    let Some(url) = validate_chapter_image_url(Some(&raw_url), None) else {
                        return Err("章节插图地址无效".to_string());
                    };
                    let alt = raw.alt.map(|a| a.into_owned()).unwrap_or_default();
                    blocks.push(ParsedChapterBlock {
                        is_image: true,
                        text: String::new(),
                        para_index: None,
                        start_ms: None,
                        is_image_caption: false,
                        blk_spans: Vec::new(),
                        url,
                        alt,
                        width: raw.width.and_then(|d| d.resolve()),
                        height: raw.height.and_then(|d| d.resolve()),
                    });
                }
                _ => return Err("章节缓存内容无效".to_string()),
            }
        }

        let rev_ok = env.paragraph_parser_revision == Some(PARAGRAPH_PARSER_REVISION);
        let paragraph_ids_checked = rev_ok && env.paragraph_ids_checked == Some(true);
        let timeline_checked = rev_ok && env.timeline_checked == Some(true);

        return Ok(ParsedChapter {
            blocks,
            legacy_text: legacy_text.into_owned(),
            illustrations_checked,
            paragraph_ids_checked,
            timeline_checked,
        });
    }

    // Fallback for malformed envelope/block shapes to preserve exact error strings.
    let env = serde_json::from_str::<CacheEnvelope<'_>>(json_part)
        .map_err(|_| "章节缓存格式无效".to_string())?;
    if env.version.and_then(|v| v.as_i64()) != Some(2)
        || env.blocks.and_then(|v| v.as_array().map(|_| ())).is_none()
        || env.legacy_text.is_none()
        || env.illustrations_checked.is_none()
    {
        return Err("章节缓存格式无效".to_string());
    }
    Err("章节缓存内容无效".to_string())
}
