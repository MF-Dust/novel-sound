use std::fs;
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};

use rand::Rng;
use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::cover::ParsedBookCover;
use crate::epub::parse_epub;
use crate::txt::{decode_txt_bytes, file_title, parse_txt};

pub const MAX_BOOK_FILE_BYTES: usize = 32 * 1024 * 1024;
pub const MAX_IMPORTED_CHAPTERS: usize = 20000;

static RE_BOOK_ID: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^local_[0-9]+_[a-f0-9]+$").expect("valid book id regex"));

static RE_COVER_FILE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^cover\.(?:png|jpg|svg)$").expect("valid cover file regex"));

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ImportedChapterDto {
    pub item_id: String,
    pub title: String,
    pub file_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ImportedBookDto {
    pub id: String,
    pub title: String,
    pub author: String,
    pub format: String,
    pub added_at_ms: i64,
    pub directory: String,
    pub cover_file: Option<String>,
    pub chapters: Vec<ImportedChapterDto>,
}

#[derive(Debug, Clone)]
pub(crate) struct ParsedBookChapter {
    pub title: String,
    pub text: String,
}

#[derive(Debug, Clone)]
pub(crate) struct ParsedImportedBook {
    pub title: String,
    pub author: String,
    pub format: String,
    pub cover: Option<ParsedBookCover>,
    pub chapters: Vec<ParsedBookChapter>,
}

#[derive(Serialize, Deserialize)]
struct BookManifest<'a> {
    id: &'a str,
    title: &'a str,
    author: &'a str,
    format: &'a str,
    #[serde(rename = "addedAt")]
    added_at: i64,
    cover: Option<&'a str>,
    chapters: Vec<ManifestChapter<'a>>,
}

#[derive(Serialize, Deserialize)]
struct ManifestChapter<'a> {
    id: &'a str,
    title: &'a str,
    file: &'a str,
}

#[derive(Deserialize)]
struct StoredBookManifest {
    id: String,
    title: String,
    #[serde(default)]
    author: String,
    #[serde(default)]
    format: String,
    #[serde(rename = "addedAt", default)]
    added_at: serde_json::Value,
    #[serde(default)]
    cover: Option<String>,
    chapters: Vec<serde_json::Value>,
}

pub fn is_local_book_id(id: &str) -> bool {
    RE_BOOK_ID.is_match(id)
}

fn is_safe_chapter_file_name(file: &str) -> bool {
    if !file.starts_with("chapter_")
        || !file.ends_with(".txt")
        || file.contains('/')
        || file.contains('\\')
        || file.contains("..")
    {
        return false;
    }
    let mut components = Path::new(file).components();
    matches!(components.next(), Some(Component::Normal(_))) && components.next().is_none()
}

fn new_book_id() -> String {
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_micros();
    let salt: u32 = rand::thread_rng().gen();
    format!("local_{timestamp}_{salt:x}")
}

fn now_millis() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

fn parse_imported_book_bytes(
    file_name: &str,
    bytes: &[u8],
    decoded_text: Option<&str>,
) -> Result<ParsedImportedBook, String> {
    let extension = file_name
        .rsplit('.')
        .next()
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    let title = file_title(file_name);
    match extension.as_str() {
        "txt" => match decoded_text {
            Some(text) => parse_txt(&title, text),
            None => {
                let text = decode_txt_bytes(bytes);
                parse_txt(&title, &text)
            }
        },
        "epub" => parse_epub(&title, bytes),
        _ => Err("仅支持 TXT 和 EPUB 文件".to_string()),
    }
}

fn write_all_sync(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let mut file = fs::File::create(path).map_err(|e| format!("写入文件失败: {e}"))?;
    file.write_all(bytes)
        .map_err(|e| format!("写入文件失败: {e}"))?;
    file.sync_all().map_err(|e| format!("刷新文件失败: {e}"))
}

/// Imports a local TXT or EPUB book from raw bytes (or pre-decoded TXT) atomically into `root_dir`.
pub fn import_local_book_from_bytes(
    root_dir: &str,
    file_name: &str,
    bytes: &[u8],
    decoded_text: Option<&str>,
    source_byte_length: Option<u64>,
) -> Result<ImportedBookDto, String> {
    if bytes.is_empty() && decoded_text.is_none() {
        return Err("文件内容为空".to_string());
    }
    let byte_length = source_byte_length.unwrap_or(bytes.len() as u64);
    if byte_length > MAX_BOOK_FILE_BYTES as u64 {
        return Err("请选择小于 32 MB 的 TXT 或 EPUB 文件".to_string());
    }

    let parsed = parse_imported_book_bytes(file_name, bytes, decoded_text)?;

    let root = Path::new(root_dir);
    fs::create_dir_all(root).map_err(|e| format!("创建导入目录失败: {e}"))?;

    let id = new_book_id();
    let staging: PathBuf = root.join(format!(".{id}.tmp"));
    let target: PathBuf = root.join(&id);
    if staging.exists() {
        let _ = fs::remove_dir_all(&staging);
    }
    fs::create_dir(&staging).map_err(|e| format!("创建临时目录失败: {e}"))?;

    let persist_result: Result<ImportedBookDto, String> = (|| {
        let mut chapters = Vec::with_capacity(parsed.chapters.len());
        for (index, chapter) in parsed.chapters.iter().enumerate() {
            let file_name = format!("chapter_{index:05}.txt");
            write_all_sync(&staging.join(&file_name), chapter.text.as_bytes())?;
            chapters.push(ImportedChapterDto {
                item_id: format!("{id}:chapter:{index}"),
                title: chapter.title.clone(),
                file_name,
            });
        }

        let cover_file = if let Some(cover) = &parsed.cover {
            let name = format!("cover.{}", cover.extension);
            write_all_sync(&staging.join(&name), &cover.bytes)?;
            Some(name)
        } else {
            None
        };

        let added_at_ms = now_millis();
        let manifest = BookManifest {
            id: &id,
            title: &parsed.title,
            author: &parsed.author,
            format: &parsed.format,
            added_at: added_at_ms,
            cover: cover_file.as_deref(),
            chapters: chapters
                .iter()
                .map(|c| ManifestChapter {
                    id: &c.item_id,
                    title: &c.title,
                    file: &c.file_name,
                })
                .collect(),
        };
        let manifest_json =
            serde_json::to_vec(&manifest).map_err(|e| format!("序列化书籍清单失败: {e}"))?;
        write_all_sync(&staging.join("book.json"), &manifest_json)?;

        fs::rename(&staging, &target).map_err(|e| format!("保存书籍目录失败: {e}"))?;

        Ok(ImportedBookDto {
            id: id.clone(),
            title: parsed.title,
            author: parsed.author,
            format: parsed.format,
            added_at_ms,
            directory: target.to_string_lossy().into_owned(),
            cover_file,
            chapters,
        })
    })();

    if persist_result.is_err() && staging.exists() {
        let _ = fs::remove_dir_all(&staging);
    }
    persist_result
}

/// Checks `source_path` file size before reading bytes and delegates to `import_local_book_from_bytes`.
pub fn import_local_book_from_path(
    root_dir: &str,
    source_path: &str,
    original_name: Option<&str>,
) -> Result<ImportedBookDto, String> {
    let source = Path::new(source_path);
    let metadata = fs::metadata(source).map_err(|e| format!("无法读取所选文件: {e}"))?;
    let len = metadata.len();
    if len == 0 {
        return Err("文件内容为空".to_string());
    }
    if len > MAX_BOOK_FILE_BYTES as u64 {
        return Err("请选择小于 32 MB 的 TXT 或 EPUB 文件".to_string());
    }
    let bytes = fs::read(source).map_err(|e| format!("无法读取所选文件: {e}"))?;
    let file_name = original_name
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or_else(|| {
            source
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default()
        });
    if file_name.is_empty() {
        return Err("无法读取所选文件".to_string());
    }
    import_local_book_from_bytes(root_dir, &file_name, &bytes, None, Some(len))
}

/// Loads one imported book manifest by `book_id`, returning `Ok(None)` when missing or invalid.
pub fn load_imported_book(
    root_dir: &str,
    book_id: &str,
) -> Result<Option<ImportedBookDto>, String> {
    if !is_local_book_id(book_id) {
        return Ok(None);
    }
    let book_dir = Path::new(root_dir).join(book_id);
    let manifest_path = book_dir.join("book.json");
    if !manifest_path.is_file() {
        return Ok(None);
    }
    let Ok(raw_text) = fs::read_to_string(&manifest_path) else {
        return Ok(None);
    };
    let Ok(raw) = serde_json::from_str::<StoredBookManifest>(&raw_text) else {
        return Ok(None);
    };
    if raw.id != book_id {
        return Ok(None);
    }
    let title = raw.title.trim().to_string();
    if title.is_empty() {
        return Ok(None);
    }

    let mut chapters = Vec::new();
    for value in raw.chapters {
        let Some(obj) = value.as_object() else {
            continue;
        };
        let id = obj
            .get("id")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let file = obj
            .get("file")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if id.is_empty() || !is_safe_chapter_file_name(&file) {
            continue;
        }
        let chapter_title = obj
            .get("title")
            .and_then(|v| v.as_str())
            .map(str::to_string)
            .unwrap_or_else(|| format!("第{}章", chapters.len() + 1));
        chapters.push(ImportedChapterDto {
            item_id: id,
            title: chapter_title,
            file_name: file,
        });
    }
    if chapters.is_empty() {
        return Ok(None);
    }

    let added_at_ms = if let Some(n) = raw.added_at.as_i64() {
        n
    } else if let Some(f) = raw.added_at.as_f64() {
        f as i64
    } else {
        0
    };

    let cover_file = raw.cover.filter(|name| RE_COVER_FILE.is_match(name));

    Ok(Some(ImportedBookDto {
        id: book_id.to_string(),
        title,
        author: raw.author,
        format: raw.format,
        added_at_ms,
        directory: book_dir.to_string_lossy().into_owned(),
        cover_file,
        chapters,
    }))
}

/// Lists all valid imported books in `root_dir` sorted by `added_at_ms` descending.
pub fn list_imported_books(root_dir: &str) -> Result<Vec<ImportedBookDto>, String> {
    let root = Path::new(root_dir);
    if !root.exists() {
        return Ok(Vec::new());
    }
    let entries = fs::read_dir(root).map_err(|e| format!("读取导入目录失败: {e}"))?;
    let mut books = Vec::new();
    for entry in entries.flatten() {
        let Ok(ft) = entry.file_type() else {
            continue;
        };
        if !ft.is_dir() {
            continue;
        }
        let id = entry.file_name().to_string_lossy().into_owned();
        if !is_local_book_id(&id) {
            continue;
        }
        if let Some(book) = load_imported_book(root_dir, &id)? {
            books.push(book);
        }
    }
    books.sort_by_key(|a| std::cmp::Reverse(a.added_at_ms));
    Ok(books)
}

/// Reads the UTF-8 chapter text for `chapter_id` inside `book_id`.
pub fn read_imported_chapter(
    root_dir: &str,
    book_id: &str,
    chapter_id: &str,
) -> Result<String, String> {
    if !is_local_book_id(book_id) {
        return Err("找不到本地书籍".to_string());
    }
    let book =
        load_imported_book(root_dir, book_id)?.ok_or_else(|| "找不到本地书籍".to_string())?;
    let chapter = book
        .chapters
        .iter()
        .find(|c| c.item_id == chapter_id)
        .ok_or_else(|| "找不到本地章节".to_string())?;
    if !is_safe_chapter_file_name(&chapter.file_name) {
        return Err("章节文件路径无效".to_string());
    }
    let file_path = Path::new(root_dir).join(book_id).join(&chapter.file_name);
    fs::read_to_string(file_path).map_err(|e| format!("读取本地章节失败: {e}"))
}

/// Deletes an imported book directory after validating `book_id`.
pub fn delete_imported_book(root_dir: &str, book_id: &str) -> Result<bool, String> {
    if !is_local_book_id(book_id) {
        return Ok(false);
    }
    let directory = Path::new(root_dir).join(book_id);
    let Ok(meta) = fs::symlink_metadata(&directory) else {
        return Ok(false);
    };
    if !meta.file_type().is_dir() {
        return Ok(false);
    }
    fs::remove_dir_all(&directory).map_err(|e| format!("删除本地书籍失败: {e}"))?;
    Ok(true)
}
