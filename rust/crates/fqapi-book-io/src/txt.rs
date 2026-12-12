use std::sync::LazyLock;

use encoding_rs::{GB18030, UTF_16BE, UTF_16LE};
use regex::Regex;

use crate::store::{ParsedBookChapter, ParsedImportedBook, MAX_IMPORTED_CHAPTERS};

static RE_HEADING: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"^\s*(?:第[0-9０-９零〇一二三四五六七八九十百千万两]+[章节回卷部集篇].*|[0-9]{1,5}[.、 ]+\S.*|卷[0-9０-９零〇一二三四五六七八九十百千万两]+.*|序章|序言|楔子|前言|后记|尾声|番外(?:第.*)?|正文)\s*$",
    )
    .expect("valid heading regex")
});

static RE_AUTHOR_ZH: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"[（(\[【]?\s*作者\s*[:：\s]+\s*([^）)\]】\s]+)[）)\]】]?")
        .expect("valid author regex")
});

static RE_AUTHOR_BY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)[（(\[【]?\s*by\s*[:：\s]+\s*([^）)\]】\s]+)[）)\]】]?")
        .expect("valid by regex")
});

static RE_EDITION_TAG: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"[（(\[【]\s*(?:精校版?|校对版?|全本|全集|完结|完本|精修版?|无错版?|未删节|未删减|手打|更新|排版|精编)[^）)\]】]*[）)\]】]",
    )
    .expect("valid edition tag regex")
});

static RE_WHITESPACE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s+").expect("valid whitespace regex"));

static RE_TITLE_EDGES: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^[_\-—\s,，:：]+|[_\-—\s,，:：]+$").expect("valid title edge regex")
});

static RE_AUTHOR_PREFIX: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:作者|by)[:：\s]*").expect("valid author prefix regex"));

/// Extracts a clean fallback book title from a file name.
pub(crate) fn file_title(file_name: &str) -> String {
    let normalized = file_name.replace('\\', "/");
    let leaf = normalized.rsplit('/').next().unwrap_or("");
    let name = match leaf.rfind('.') {
        Some(dot) if dot > 0 => leaf[..dot].trim(),
        _ => leaf.trim(),
    };
    if name.is_empty() {
        "未命名书籍".to_string()
    } else {
        name.to_string()
    }
}

/// Decodes TXT bytes using BOM detection, strict UTF-8, GB18030, and UTF-16LE/BE fallback.
pub fn decode_txt_bytes(bytes: &[u8]) -> String {
    if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        return match std::str::from_utf8(rest) {
            Ok(s) => s.to_string(),
            Err(_) => {
                let (decoded, _, _) = GB18030.decode(rest);
                decoded.into_owned()
            }
        };
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        let (decoded, _) = UTF_16LE.decode_without_bom_handling(rest);
        return decoded.into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        let (decoded, _) = UTF_16BE.decode_without_bom_handling(rest);
        return decoded.into_owned();
    }

    if let Ok(utf8) = std::str::from_utf8(bytes) {
        if !looks_like_unbommed_utf16_ascii(bytes) {
            return utf8.to_string();
        }
    }

    let (gb, _, had_gb_errors) = GB18030.decode(bytes);
    if !had_gb_errors {
        return gb.into_owned();
    }

    if let Some(utf16) = try_decode_unbommed_utf16(bytes) {
        return utf16;
    }

    gb.into_owned()
}

fn looks_like_unbommed_utf16_ascii(bytes: &[u8]) -> bool {
    if bytes.len() < 4 || !bytes.len().is_multiple_of(2) {
        return false;
    }
    let sample_len = bytes.len().min(256);
    let pairs = sample_len / 2;
    let odd_nulls = bytes[..sample_len]
        .as_chunks::<2>()
        .0
        .iter()
        .filter(|pair| pair[0] != 0 && pair[1] == 0)
        .count();
    let even_nulls = bytes[..sample_len]
        .as_chunks::<2>()
        .0
        .iter()
        .filter(|pair| pair[0] == 0 && pair[1] != 0)
        .count();
    odd_nulls * 2 >= pairs || even_nulls * 2 >= pairs
}

fn try_decode_unbommed_utf16(bytes: &[u8]) -> Option<String> {
    if bytes.len() < 2 || !bytes.len().is_multiple_of(2) {
        return None;
    }
    let sample_len = bytes.len().min(512);
    let odd_nulls = bytes[..sample_len]
        .as_chunks::<2>()
        .0
        .iter()
        .filter(|pair| pair[1] == 0)
        .count();
    let even_nulls = bytes[..sample_len]
        .as_chunks::<2>()
        .0
        .iter()
        .filter(|pair| pair[0] == 0)
        .count();
    if odd_nulls > even_nulls && odd_nulls > 0 {
        let (decoded, had_errors) = UTF_16LE.decode_without_bom_handling(bytes);
        if !had_errors {
            return Some(decoded.into_owned());
        }
    } else if even_nulls > odd_nulls && even_nulls > 0 {
        let (decoded, had_errors) = UTF_16BE.decode_without_bom_handling(bytes);
        if !had_errors {
            return Some(decoded.into_owned());
        }
    }
    None
}

/// Splits raw title and author into cleaned `(title, author)` matching Dart `splitTitleAndAuthor`.
pub fn split_title_and_author(raw_title: &str, raw_author: &str) -> (String, String) {
    let mut title = raw_title.trim().to_string();
    let mut author = raw_author.trim().to_string();

    if author.is_empty() || author == "未知作者" {
        if let Some(caps) = RE_AUTHOR_ZH.captures(&title) {
            if let Some(whole) = caps.get(0) {
                author = caps
                    .get(1)
                    .map(|m| m.as_str().trim())
                    .unwrap_or("")
                    .to_string();
                let mut next = String::with_capacity(title.len());
                next.push_str(&title[..whole.start()]);
                next.push_str(&title[whole.end()..]);
                title = next.trim().to_string();
            }
        } else if let Some(caps) = RE_AUTHOR_BY.captures(&title) {
            if let Some(whole) = caps.get(0) {
                author = caps
                    .get(1)
                    .map(|m| m.as_str().trim())
                    .unwrap_or("")
                    .to_string();
                let mut next = String::with_capacity(title.len());
                next.push_str(&title[..whole.start()]);
                next.push_str(&title[whole.end()..]);
                title = next.trim().to_string();
            }
        }
    }

    let stripped_editions = RE_EDITION_TAG.replace_all(&title, "");
    let collapsed = RE_WHITESPACE.replace_all(stripped_editions.trim(), " ");
    title = RE_TITLE_EDGES
        .replace_all(collapsed.trim(), "")
        .trim()
        .to_string();
    author = RE_AUTHOR_PREFIX.replace_all(&author, "").trim().to_string();

    if title.is_empty() {
        title = raw_title.trim().to_string();
    }
    (title, author)
}

/// Parses plain-text novel content into chapters and cleaned metadata.
pub(crate) fn parse_txt(file_title: &str, source: &str) -> Result<ParsedImportedBook, String> {
    let normalized = source
        .replace("\r\n", "\n")
        .replace('\r', "\n")
        .replace('\0', "")
        .replace('\x0C', "\n\n");
    let normalized = normalized.trim();
    if normalized.is_empty() {
        return Err("TXT 正文为空".to_string());
    }

    let lines: Vec<&str> = normalized.split('\n').collect();
    let mut headings = Vec::new();
    for (index, raw_line) in lines.iter().enumerate() {
        let line = raw_line.trim();
        if !line.is_empty() && line.encode_utf16().count() <= 100 && RE_HEADING.is_match(line) {
            headings.push(index);
        }
        if headings.len() > MAX_IMPORTED_CHAPTERS {
            return Err("章节数量超过支持上限".to_string());
        }
    }

    let mut chapters = Vec::new();
    if headings.len() > 1 {
        for index in 0..headings.len() {
            let start = headings[index];
            let end = if index + 1 < headings.len() {
                headings[index + 1]
            } else {
                lines.len()
            };
            let content = lines[start..end].join("\n").trim().to_string();
            if content.is_empty() {
                continue;
            }
            let title = lines[start].trim().to_string();
            if content == title {
                continue;
            }
            chapters.push(ParsedBookChapter {
                title,
                text: content,
            });
        }
    } else {
        let chapter_title = if headings.is_empty() {
            "正文"
        } else {
            lines[headings[0]].trim()
        };
        if normalized != chapter_title {
            chapters.push(ParsedBookChapter {
                title: chapter_title.to_string(),
                text: normalized.to_string(),
            });
        }
    }

    if chapters.is_empty() {
        return Err("TXT 中没有可导入的正文".to_string());
    }

    let (cleaned_title, cleaned_author) = split_title_and_author(file_title, "");
    Ok(ParsedImportedBook {
        title: cleaned_title,
        author: cleaned_author,
        format: "txt".to_string(),
        cover: None,
        chapters,
    })
}
