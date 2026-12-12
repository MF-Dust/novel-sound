use std::borrow::Cow;
use std::fs;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::sync::LazyLock;

use fqapi_reader::html_parser::parse_chapter_cache_text;
use fqapi_reader::ParsedChapterBlock;
use regex::Regex;

static RE_UNSAFE_FILE_CHARS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"[\\/:*?"<>|]"#).expect("valid unsafe chars regex"));
static RE_CONTROL_CHARS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[\x00-\x1f\x7f]").expect("valid control chars regex"));
static RE_WHITESPACE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\s+").expect("valid whitespace regex"));
static RE_EDGE_DOTS: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^[.\s]+|[.\s]+$").expect("valid edge dots regex"));

const MAX_EXPORT_STEM_CHARS: usize = 80;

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

fn split_chapter_paragraphs(text: &str) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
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

fn has_export_text(text: &str) -> bool {
    text.chars()
        .any(|c| !c.is_whitespace() && c != '\u{200B}' && c != '\u{FEFF}')
}

fn clean_export_text(text: &str) -> String {
    split_chapter_paragraphs(text)
        .into_iter()
        .filter(|line| has_export_text(line))
        .collect::<Vec<_>>()
        .join("\n")
}

fn strip_all_whitespace(text: &str) -> String {
    text.chars().filter(|c| !c.is_whitespace()).collect()
}

fn without_leading_title_legacy(
    blocks: &[ParsedChapterBlock],
    legacy_text: &str,
    chapter_title: &str,
) -> String {
    let wanted = strip_all_whitespace(chapter_title);
    if wanted.is_empty() {
        return legacy_text.to_string();
    }
    let candidate = blocks
        .iter()
        .position(|block| !block.is_image && !block.is_image_caption);
    let Some(candidate_idx) = candidate else {
        return legacy_text.to_string();
    };
    let candidate_text = strip_all_whitespace(&blocks[candidate_idx].text);
    if candidate_text != wanted {
        return legacy_text.to_string();
    }

    let mut paragraphs = split_chapter_paragraphs(legacy_text);
    let mut offset = 0usize;
    for block in &blocks[..candidate_idx] {
        if !block.is_image {
            offset += split_chapter_paragraphs(&block.text).len();
        }
    }
    if offset >= paragraphs.len() || strip_all_whitespace(&paragraphs[offset]) != candidate_text {
        return legacy_text.to_string();
    }
    paragraphs.remove(offset);
    paragraphs.join("\n")
}

/// Produces the body placed below one chapter's exported `# title` line,
/// matching Dart `exportChapterBody`.
pub fn export_chapter_body(raw_text: &str, chapter_title: &str) -> Option<String> {
    let source = parse_chapter_cache_text(raw_text).ok()?;
    let blocks: Vec<ParsedChapterBlock> = source
        .blocks
        .into_iter()
        .filter(|block| block.is_image || has_export_text(&block.text))
        .collect();
    let cleaned_legacy = clean_export_text(&source.legacy_text);
    let without_title = without_leading_title_legacy(&blocks, &cleaned_legacy, chapter_title);
    let body = clean_export_text(&without_title);
    if body.is_empty() {
        None
    } else {
        Some(body)
    }
}

/// Writes an exported TXT book file with `# title\nbody\n\n` per chapter and returns `(completed, failed)`.
pub fn assemble_txt_export_file(
    chapters: &[(String, String)],
    output_path: &str,
) -> Result<(u32, u32), String> {
    let path = Path::new(output_path);
    if let Some(parent) = path.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent).map_err(|e| format!("创建导出目录失败: {e}"))?;
        }
    }
    let file = fs::File::create(path).map_err(|e| format!("创建导出文件失败: {e}"))?;
    let mut writer = BufWriter::new(file);

    let mut completed: u32 = 0;
    let mut failed: u32 = 0;
    for (title, raw_text) in chapters {
        writeln!(writer, "# {title}").map_err(|e| format!("写入导出文件失败: {e}"))?;
        if let Some(body) = export_chapter_body(raw_text, title) {
            writeln!(writer, "{body}").map_err(|e| format!("写入导出文件失败: {e}"))?;
        } else {
            failed = failed.saturating_add(1);
        }
        writeln!(writer).map_err(|e| format!("写入导出文件失败: {e}"))?;
        completed = completed.saturating_add(1);
    }

    writer
        .flush()
        .map_err(|e| format!("刷新导出文件失败: {e}"))?;
    Ok((completed, failed))
}

/// Sanitizes a book title into `<title>.txt`, matching Dart `exportFileName`.
pub fn export_file_name(title: &str) -> String {
    let no_unsafe = RE_UNSAFE_FILE_CHARS.replace_all(title, "_");
    let no_ctrl = RE_CONTROL_CHARS.replace_all(&no_unsafe, "");
    let collapsed = RE_WHITESPACE.replace_all(&no_ctrl, " ");
    let mut name = RE_EDGE_DOTS.replace_all(collapsed.trim(), "").into_owned();
    if name.is_empty() {
        name = "book".to_string();
    }
    let truncated: String = name.chars().take(MAX_EXPORT_STEM_CHARS).collect();
    let trimmed = truncated.trim_end();
    format!("{trimmed}.txt")
}
