use std::borrow::Cow;
use std::collections::HashMap;
use std::io::{Cursor, Read};
use std::sync::LazyLock;

use encoding_rs::{UTF_16BE, UTF_16LE};
use regex::Regex;
use zip::ZipArchive;

use crate::cover::{element_inner_text, extract_epub_cover};
use crate::store::{ParsedBookChapter, ParsedImportedBook, MAX_IMPORTED_CHAPTERS};

pub const MAX_EXPANDED_EPUB_BYTES: usize = 64 * 1024 * 1024;
pub const MAX_EPUB_ENTRIES: usize = 4000;

static RE_HTML_SPACE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[\t\u{00A0} ]+").expect("valid html space regex"));

static RE_ALL_WS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s+").expect("valid whitespace regex"));

#[derive(Debug, Clone)]
pub(crate) struct ManifestItem {
    pub href: String,
    pub media_type: String,
    pub properties: Vec<String>,
}

pub(crate) struct EpubArchive<'a> {
    archive: ZipArchive<Cursor<&'a [u8]>>,
    index_by_name: HashMap<String, usize>,
    total_read_bytes: usize,
}

impl<'a> EpubArchive<'a> {
    pub(crate) fn open(bytes: &'a [u8]) -> Result<Self, String> {
        if bytes.len() < 22 {
            return Err("EPUB 文件不是有效的 ZIP".to_string());
        }
        let mut archive =
            ZipArchive::new(Cursor::new(bytes)).map_err(|_| "EPUB ZIP 目录损坏".to_string())?;

        let entry_count = archive.len();
        if entry_count > MAX_EPUB_ENTRIES {
            return Err("EPUB 目录超出支持范围".to_string());
        }

        let mut expanded_bytes: u64 = 0;
        let mut index_by_name = HashMap::with_capacity(entry_count);

        for index in 0..entry_count {
            let entry = archive
                .by_index_raw(index)
                .map_err(|_| "EPUB ZIP 目录条目损坏".to_string())?;
            let compressed = entry.compressed_size();
            let expanded = entry.size();
            if (compressed == 0 && expanded > 0)
                || (compressed > 0 && (expanded as f64 / compressed as f64) > 1000.0)
            {
                return Err("EPUB 压缩比例异常".to_string());
            }
            expanded_bytes = expanded_bytes
                .checked_add(expanded)
                .ok_or_else(|| "EPUB 解压后超过 64 MB".to_string())?;
            if expanded_bytes > MAX_EXPANDED_EPUB_BYTES as u64 {
                return Err("EPUB 解压后超过 64 MB".to_string());
            }
            if !entry.is_dir() {
                let name = entry.name().to_string();
                index_by_name.entry(name).or_insert(index);
            }
        }

        Ok(Self {
            archive,
            index_by_name,
            total_read_bytes: 0,
        })
    }

    pub(crate) fn contains(&self, path: &str) -> bool {
        self.index_by_name.contains_key(path)
    }

    /// Reads an entry with strict cumulative and per-entry byte caps.
    pub(crate) fn read_entry(&mut self, path: &str, cap: usize) -> Result<Option<Vec<u8>>, String> {
        let Some(&index) = self.index_by_name.get(path) else {
            return Ok(None);
        };
        let remaining_global = MAX_EXPANDED_EPUB_BYTES.saturating_sub(self.total_read_bytes);
        let effective_cap = cap.min(remaining_global);

        let entry = self
            .archive
            .by_index(index)
            .map_err(|_| "EPUB ZIP 条目读取失败".to_string())?;

        let mut buf = Vec::new();
        let mut reader = entry.take((effective_cap as u64).saturating_add(1));
        reader
            .read_to_end(&mut buf)
            .map_err(|_| "EPUB ZIP 条目解压失败".to_string())?;

        if buf.len() > remaining_global {
            return Err("EPUB 解压后超过 64 MB".to_string());
        }
        self.total_read_bytes = self.total_read_bytes.saturating_add(buf.len());
        if buf.len() > cap {
            return Err("EPUB 资源超出大小限制".to_string());
        }
        Ok(Some(buf))
    }

    /// Reads a cover resource best-effort: oversized or unreadable entries return `None`.
    pub(crate) fn read_capped_bytes(&mut self, path: &str, cap: usize) -> Option<Vec<u8>> {
        self.read_entry(path, cap).ok().flatten()
    }
}

/// Parses an EPUB byte payload into metadata, best-effort cover, and spine chapters.
pub(crate) fn parse_epub(file_title: &str, bytes: &[u8]) -> Result<ParsedImportedBook, String> {
    let mut archive = EpubArchive::open(bytes)?;

    let container_bytes = archive
        .read_entry("META-INF/container.xml", MAX_EXPANDED_EPUB_BYTES)?
        .ok_or_else(|| "EPUB 缺少 META-INF/container.xml".to_string())?;
    let container_xml = decode_xml_bytes(&container_bytes);
    let container_doc = roxmltree::Document::parse(&container_xml)
        .map_err(|_| "EPUB container.xml 解析失败".to_string())?;

    let rootfile = container_doc
        .descendants()
        .find(|n| n.is_element() && n.tag_name().name() == "rootfile");
    let opf_path = rootfile
        .and_then(|n| n.attribute("full-path"))
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "EPUB 目录文件无效".to_string())?;

    let normalized_opf_path = resolve_archive_href("", opf_path);
    if normalized_opf_path.is_empty() {
        return Err("EPUB 目录路径无效".to_string());
    }

    let opf_bytes = archive
        .read_entry(&normalized_opf_path, MAX_EXPANDED_EPUB_BYTES)?
        .ok_or_else(|| "EPUB 目录文件不存在".to_string())?;
    let opf_xml = decode_xml_bytes(&opf_bytes);
    let opf_doc =
        roxmltree::Document::parse(&opf_xml).map_err(|_| "EPUB OPF 目录解析失败".to_string())?;

    let opf_elements: Vec<_> = opf_doc
        .root_element()
        .descendants()
        .filter(|n| n.is_element())
        .collect();

    let title = opf_elements
        .iter()
        .filter(|n| n.tag_name().name() == "title")
        .map(|n| element_inner_text(*n).trim().to_string())
        .find(|s| !s.is_empty())
        .unwrap_or_else(|| file_title.to_string());

    let author = opf_elements
        .iter()
        .filter(|n| n.tag_name().name() == "creator")
        .map(|n| element_inner_text(*n).trim().to_string())
        .find(|s| !s.is_empty())
        .unwrap_or_default();

    let mut manifest_order = Vec::new();
    let mut manifest = HashMap::new();
    for element in opf_elements
        .iter()
        .filter(|n| n.tag_name().name() == "item")
    {
        let Some(id) = element.attribute("id") else {
            continue;
        };
        let Some(href) = element.attribute("href") else {
            continue;
        };
        if id.is_empty() || href.is_empty() {
            continue;
        }
        let media_type = element.attribute("media-type").unwrap_or("").to_string();
        let properties = element
            .attribute("properties")
            .map(|p| {
                p.split_whitespace()
                    .map(|t| t.to_ascii_lowercase())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        if !manifest.contains_key(id) {
            manifest_order.push(id.to_string());
        }
        manifest.insert(
            id.to_string(),
            ManifestItem {
                href: href.to_string(),
                media_type,
                properties,
            },
        );
    }

    let base_directory = match normalized_opf_path.rfind('/') {
        Some(pos) => &normalized_opf_path[..pos],
        None => "",
    };

    let cover = extract_epub_cover(
        &opf_elements,
        &manifest_order,
        &manifest,
        base_directory,
        &mut archive,
    );

    let mut chapters = Vec::new();
    for item_ref in opf_elements
        .iter()
        .filter(|n| n.tag_name().name() == "itemref")
    {
        let Some(idref) = item_ref.attribute("idref") else {
            continue;
        };
        let Some(item) = manifest.get(idref) else {
            continue;
        };
        if !(item.media_type.contains("xhtml") || item.media_type.contains("html")) {
            continue;
        }
        let path = resolve_archive_href(base_directory, &item.href);
        if path.is_empty() {
            continue;
        }
        let Some(content_bytes) = archive.read_entry(&path, MAX_EXPANDED_EPUB_BYTES)? else {
            continue;
        };
        let source = decode_xml_bytes(&content_bytes);
        let Some((chapter_title, text)) = extract_xhtml_chapter(&source) else {
            continue;
        };
        if chapters.len() >= MAX_IMPORTED_CHAPTERS {
            return Err("章节数量超过支持上限".to_string());
        }
        chapters.push(ParsedBookChapter {
            title: if chapter_title.is_empty() {
                format!("第{}章", chapters.len() + 1)
            } else {
                chapter_title
            },
            text,
        });
    }

    if chapters.is_empty() {
        return Err("EPUB 中没有可阅读的章节".to_string());
    }

    Ok(ParsedImportedBook {
        title,
        author,
        format: "epub".to_string(),
        cover,
        chapters,
    })
}

/// Resolves an archive-relative href against `base_directory`, stripping fragments/queries
/// and clamping `..` traversal within the archive root.
pub(crate) fn resolve_archive_href(base_directory: &str, href: &str) -> String {
    let without_suffix = href
        .split('#')
        .next()
        .unwrap_or("")
        .split('?')
        .next()
        .unwrap_or("");
    if without_suffix.is_empty() || has_uri_scheme(without_suffix) {
        return String::new();
    }
    let Some(decoded) = percent_decode_utf8(without_suffix) else {
        return String::new();
    };
    let decoded = decoded.replace('\\', "/");

    let mut parts = Vec::new();
    if !decoded.starts_with('/') {
        for part in base_directory.split('/') {
            if !part.is_empty() {
                parts.push(part);
            }
        }
    }
    for part in decoded.split('/') {
        if part.is_empty() || part == "." {
            continue;
        }
        if part == ".." {
            parts.pop();
        } else {
            parts.push(part);
        }
    }
    parts.join("/")
}

fn has_uri_scheme(raw: &str) -> bool {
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

fn percent_decode_utf8(input: &str) -> Option<String> {
    if !input.contains('%') {
        return Some(input.to_string());
    }
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return None;
            }
            let hi = hex_val(bytes[i + 1])?;
            let lo = hex_val(bytes[i + 2])?;
            out.push((hi << 4) | lo);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

fn hex_val(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Decodes XML/XHTML/TXT bytes handling UTF-16 LE/BE BOM and UTF-8 BOM.
pub(crate) fn decode_xml_bytes(bytes: &[u8]) -> String {
    if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        let (decoded, _) = UTF_16LE.decode_without_bom_handling(rest);
        return decoded.into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        let (decoded, _) = UTF_16BE.decode_without_bom_handling(rest);
        return decoded.into_owned();
    }
    let rest = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    String::from_utf8_lossy(rest).into_owned()
}

fn is_hidden_xhtml_tag(tag: &str) -> bool {
    matches!(
        tag,
        "head" | "script" | "style" | "title" | "noscript" | "nav"
    )
}

fn is_rawtext_tag(tag: &str) -> bool {
    matches!(tag, "script" | "style" | "title")
}

fn is_heading_tag(tag: &str) -> bool {
    matches!(tag, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
}

fn is_block_tag(tag: &str) -> bool {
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
            | "section"
            | "table"
            | "tr"
            | "ul"
    )
}

fn is_void_tag(tag: &str) -> bool {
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

/// Extracts `(chapter_title, normalized_text)` from an EPUB XHTML/HTML spine document,
/// returning `None` for empty or title-only stub/nav pages.
fn extract_xhtml_chapter(source: &str) -> Option<(String, String)> {
    let slice = slice_body_if_present(source);
    let bytes = slice.as_bytes();
    let len = bytes.len();
    let mut i = 0usize;
    let mut text_start = 0usize;

    let mut raw_text = String::with_capacity(slice.len() / 2);
    let mut heading_stack: Vec<String> = Vec::new();
    let mut captured_first_heading = false;
    let mut active_first_heading = false;
    let mut first_heading_buf = String::new();
    let mut open_blocks: Vec<String> = Vec::new();

    let flush_text = |chunk: &str,
                      raw_text: &mut String,
                      active_first_heading: bool,
                      first_heading_buf: &mut String| {
        if chunk.is_empty() {
            return;
        }
        let decoded = decode_xhtml_entities(chunk);
        raw_text.push_str(&decoded);
        if active_first_heading {
            first_heading_buf.push_str(&decoded);
        }
    };

    while i < len {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        if i + 1 >= len {
            break;
        }
        let next = bytes[i + 1];

        // Comment <!-- ... -->
        if slice[i..].starts_with("<!--") {
            flush_text(
                &slice[text_start..i],
                &mut raw_text,
                active_first_heading,
                &mut first_heading_buf,
            );
            let after = i + 4;
            i = if let Some(end_rel) = slice[after..].find("-->") {
                after + end_rel + 3
            } else {
                len
            };
            text_start = i;
            continue;
        }

        // CDATA <![CDATA[ ... ]]>
        if slice[i..].starts_with("<![CDATA[") {
            flush_text(
                &slice[text_start..i],
                &mut raw_text,
                active_first_heading,
                &mut first_heading_buf,
            );
            let after = i + 9;
            if let Some(end_rel) = slice[after..].find("]]>") {
                let cdata = &slice[after..after + end_rel];
                raw_text.push_str(cdata);
                if active_first_heading {
                    first_heading_buf.push_str(cdata);
                }
                i = after + end_rel + 3;
            } else {
                i = len;
            }
            text_start = i;
            continue;
        }

        // Declaration <!...> or processing instruction <?...>
        if next == b'!' || next == b'?' {
            flush_text(
                &slice[text_start..i],
                &mut raw_text,
                active_first_heading,
                &mut first_heading_buf,
            );
            i = skip_tag_end(bytes, i + 2);
            text_start = i;
            continue;
        }

        // Close tag </tag>
        if next == b'/' {
            if i + 2 < len && bytes[i + 2].is_ascii_alphabetic() {
                flush_text(
                    &slice[text_start..i],
                    &mut raw_text,
                    active_first_heading,
                    &mut first_heading_buf,
                );
                let mut name_end = i + 2;
                while name_end < len
                    && !bytes[name_end].is_ascii_whitespace()
                    && bytes[name_end] != b'>'
                    && bytes[name_end] != b'/'
                {
                    name_end += 1;
                }
                let tag = slice[i + 2..name_end].to_ascii_lowercase();
                i = skip_tag_end(bytes, name_end);
                text_start = i;

                if is_heading_tag(&tag) {
                    if let Some(pos) = heading_stack.iter().rposition(|t| t == &tag) {
                        heading_stack.truncate(pos);
                        if pos == 0 && active_first_heading {
                            active_first_heading = false;
                        }
                    }
                }
                if is_block_tag(&tag) {
                    if let Some(pos) = open_blocks.iter().rposition(|t| t == &tag) {
                        open_blocks.truncate(pos);
                    }
                    raw_text.push('\n');
                }
                continue;
            }
            i += 1;
            continue;
        }

        // Open tag <tag ...>
        if next.is_ascii_alphabetic() {
            flush_text(
                &slice[text_start..i],
                &mut raw_text,
                active_first_heading,
                &mut first_heading_buf,
            );
            let mut name_end = i + 1;
            while name_end < len
                && !bytes[name_end].is_ascii_whitespace()
                && bytes[name_end] != b'>'
                && bytes[name_end] != b'/'
            {
                name_end += 1;
            }
            let tag = slice[i + 1..name_end].to_ascii_lowercase();
            let (after_tag, self_closing) = scan_tag_end(bytes, name_end);
            i = after_tag;

            if is_hidden_xhtml_tag(&tag) {
                if !self_closing {
                    i = skip_hidden_xhtml(slice, i, &tag);
                }
                text_start = i;
                continue;
            }

            if tag == "br" {
                raw_text.push('\n');
                if active_first_heading {
                    first_heading_buf.push('\n');
                }
                text_start = i;
                continue;
            }

            let is_void = self_closing || is_void_tag(&tag);
            if is_block_tag(&tag) {
                raw_text.push('\n');
                if !is_void {
                    open_blocks.push(tag.clone());
                }
            }
            if is_heading_tag(&tag) && !is_void {
                if !captured_first_heading && heading_stack.is_empty() {
                    captured_first_heading = true;
                    active_first_heading = true;
                }
                heading_stack.push(tag);
            }

            text_start = i;
            continue;
        }

        i += 1;
    }

    if text_start < len {
        flush_text(
            &slice[text_start..len],
            &mut raw_text,
            active_first_heading,
            &mut first_heading_buf,
        );
    }

    let chapter_title = first_heading_buf.trim().to_string();
    let text = normalize_html_text(&raw_text);
    if text.is_empty() {
        return None;
    }
    if !chapter_title.is_empty()
        && RE_ALL_WS.replace_all(&text, "") == RE_ALL_WS.replace_all(&chapter_title, "")
    {
        return None;
    }
    Some((chapter_title, text))
}

fn slice_body_if_present(source: &str) -> &str {
    let bytes = source.as_bytes();
    let len = bytes.len();
    let mut i = 0usize;
    let mut body_start = None;

    while i < len {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        if source[i..].starts_with("<!--") {
            if let Some(end_rel) = source[i + 4..].find("-->") {
                i = i + 4 + end_rel + 3;
            } else {
                break;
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
            let tag = &source[i + 1..name_end];
            let (after_tag, self_closing) = scan_tag_end(bytes, name_end);
            if tag.eq_ignore_ascii_case("body") {
                if self_closing {
                    return "";
                }
                body_start = Some(after_tag);
                break;
            }
            if is_rawtext_tag(&tag.to_ascii_lowercase()) && !self_closing {
                i = skip_hidden_xhtml(source, after_tag, &tag.to_ascii_lowercase());
                continue;
            }
            i = after_tag;
            continue;
        }
        i += 1;
    }

    let Some(start) = body_start else {
        return source;
    };

    // Find closing </body>.
    let mut j = start;
    while j < len {
        if bytes[j] != b'<' {
            j += 1;
            continue;
        }
        if source[j..].starts_with("<!--") {
            if let Some(end_rel) = source[j + 4..].find("-->") {
                j = j + 4 + end_rel + 3;
            } else {
                break;
            }
            continue;
        }
        if j + 2 < len && bytes[j + 1] == b'/' && bytes[j + 2].is_ascii_alphabetic() {
            let mut name_end = j + 2;
            while name_end < len
                && !bytes[name_end].is_ascii_whitespace()
                && bytes[name_end] != b'>'
                && bytes[name_end] != b'/'
            {
                name_end += 1;
            }
            if source[j + 2..name_end].eq_ignore_ascii_case("body") {
                return &source[start..j];
            }
            j = skip_tag_end(bytes, name_end);
            continue;
        }
        if j + 1 < len && bytes[j + 1].is_ascii_alphabetic() {
            let mut name_end = j + 1;
            while name_end < len
                && !bytes[name_end].is_ascii_whitespace()
                && bytes[name_end] != b'>'
                && bytes[name_end] != b'/'
            {
                name_end += 1;
            }
            let tag_lower = source[j + 1..name_end].to_ascii_lowercase();
            let (after_tag, self_closing) = scan_tag_end(bytes, name_end);
            if is_rawtext_tag(&tag_lower) && !self_closing {
                j = skip_hidden_xhtml(source, after_tag, &tag_lower);
                continue;
            }
            j = after_tag;
            continue;
        }
        j += 1;
    }

    &source[start..]
}

fn skip_tag_end(bytes: &[u8], i: usize) -> usize {
    scan_tag_end(bytes, i).0
}

fn scan_tag_end(bytes: &[u8], mut i: usize) -> (usize, bool) {
    let mut quote: Option<u8> = None;
    let mut last_non_ws = None;
    while i < bytes.len() {
        let b = bytes[i];
        if let Some(q) = quote {
            if b == q {
                quote = None;
            }
        } else if b == b'"' || b == b'\'' {
            quote = Some(b);
            last_non_ws = Some(b);
        } else if b == b'>' {
            return (i + 1, last_non_ws == Some(b'/'));
        } else if !b.is_ascii_whitespace() {
            last_non_ws = Some(b);
        }
        i += 1;
    }
    (bytes.len(), false)
}

fn skip_hidden_xhtml(source: &str, mut i: usize, hidden_tag: &str) -> usize {
    let bytes = source.as_bytes();
    let len = bytes.len();
    let rawtext = is_rawtext_tag(hidden_tag);
    let mut depth = 1usize;

    while i < len {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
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
                    return skip_tag_end(bytes, name_end);
                }
            }
            i += 1;
            continue;
        }

        if source[i..].starts_with("<!--") {
            let after = i + 4;
            i = if let Some(end_rel) = source[after..].find("-->") {
                after + end_rel + 3
            } else {
                len
            };
            continue;
        }
        if i + 1 < len && (bytes[i + 1] == b'!' || bytes[i + 1] == b'?') {
            i = skip_tag_end(bytes, i + 2);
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
            i = skip_tag_end(bytes, name_end);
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
            let (after_tag, self_closing) = scan_tag_end(bytes, name_end);
            i = after_tag;
            if !self_closing {
                if open_name.eq_ignore_ascii_case(hidden_tag) {
                    depth += 1;
                } else {
                    let lower = open_name.to_ascii_lowercase();
                    if is_rawtext_tag(&lower) {
                        i = skip_hidden_xhtml(source, i, &lower);
                    }
                }
            }
            continue;
        }
        i += 1;
    }

    len
}

fn normalize_html_text(value: &str) -> String {
    value
        .replace('\r', "")
        .split('\n')
        .map(|line| RE_HTML_SPACE.replace_all(line, " ").trim().to_string())
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

fn decode_xhtml_entities(input: &str) -> Cow<'_, str> {
    if !input.contains('&') {
        return Cow::Borrowed(input);
    }
    let mut out = String::with_capacity(input.len());
    let bytes = input.as_bytes();
    let mut i = 0;
    let mut last = 0;
    while i < bytes.len() {
        if bytes[i] != b'&' {
            i += 1;
            continue;
        }
        if let Some(semi_rel) = input[i + 1..].find(';') {
            if semi_rel > 0 && semi_rel <= 12 {
                let entity = &input[i + 1..i + 1 + semi_rel];
                if let Some(decoded) = decode_single_entity(entity) {
                    out.push_str(&input[last..i]);
                    out.push(decoded);
                    i = i + 1 + semi_rel + 1;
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

fn decode_single_entity(entity: &str) -> Option<char> {
    match entity {
        "amp" => Some('&'),
        "lt" => Some('<'),
        "gt" => Some('>'),
        "quot" => Some('"'),
        "apos" => Some('\''),
        "nbsp" => Some('\u{00A0}'),
        "mdash" => Some('—'),
        "ndash" => Some('–'),
        "hellip" => Some('…'),
        "ldquo" => Some('“'),
        "rdquo" => Some('”'),
        "lsquo" => Some('‘'),
        "rsquo" => Some('’'),
        "middot" => Some('·'),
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
