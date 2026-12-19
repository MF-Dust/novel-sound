use std::collections::{HashMap, VecDeque};
use std::fs;
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use rand::Rng;
use regex::Regex;
use serde::{Deserialize, Deserializer, Serialize};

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

fn deserialize_opt_string<'de, D>(deserializer: D) -> Result<Option<String>, D::Error>
where
    D: Deserializer<'de>,
{
    let val = serde_json::Value::deserialize(deserializer)?;
    Ok(match val {
        serde_json::Value::String(s) => Some(s),
        _ => None,
    })
}

#[derive(Deserialize)]
struct StoredChapterValue {
    #[serde(default, deserialize_with = "deserialize_opt_string")]
    id: Option<String>,
    #[serde(default, deserialize_with = "deserialize_opt_string")]
    title: Option<String>,
    #[serde(default, deserialize_with = "deserialize_opt_string")]
    file: Option<String>,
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
    chapters: Vec<StoredChapterValue>,
}

struct CachedImportedBook {
    len: u64,
    modified: Option<SystemTime>,
    dto: ImportedBookDto,
    chapter_files: HashMap<String, String>,
}

const BOOK_MANIFEST_CACHE_CAPACITY: usize = 32;

type ManifestCache = VecDeque<((String, String), Arc<CachedImportedBook>)>;
static BOOK_MANIFEST_CACHE: LazyLock<Mutex<ManifestCache>> =
    LazyLock::new(|| Mutex::new(VecDeque::with_capacity(BOOK_MANIFEST_CACHE_CAPACITY)));

fn cache_key(root_dir: &str, book_id: &str) -> (String, String) {
    (root_dir.to_string(), book_id.to_string())
}

fn cache_lookup(
    root_dir: &str,
    book_id: &str,
    len: u64,
    modified: Option<SystemTime>,
) -> Option<Arc<CachedImportedBook>> {
    let mut guard = BOOK_MANIFEST_CACHE.lock().ok()?;
    let pos = guard
        .iter()
        .position(|((r, b), _)| r == root_dir && b == book_id)?;
    let entry = guard[pos].1.clone();
    if entry.len != len || entry.modified != modified {
        guard.remove(pos);
        return None;
    }
    if pos + 1 != guard.len() {
        if let Some(moved) = guard.remove(pos) {
            guard.push_back(moved);
        }
    }
    Some(entry)
}

fn cache_store(root_dir: &str, book_id: &str, entry: Arc<CachedImportedBook>) {
    let Ok(mut guard) = BOOK_MANIFEST_CACHE.lock() else {
        return;
    };
    if let Some(pos) = guard
        .iter()
        .position(|((r, b), _)| r == root_dir && b == book_id)
    {
        guard.remove(pos);
    }
    while guard.len() >= BOOK_MANIFEST_CACHE_CAPACITY {
        guard.pop_front();
    }
    guard.push_back((cache_key(root_dir, book_id), entry));
}

fn cache_invalidate(root_dir: &str, book_id: &str) {
    if let Ok(mut guard) = BOOK_MANIFEST_CACHE.lock() {
        if let Some(pos) = guard
            .iter()
            .position(|((r, b), _)| r == root_dir && b == book_id)
        {
            guard.remove(pos);
        }
    }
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
            chapters.push(ImportedChapterDto {
                item_id: format!("{id}:chapter:{index}"),
                title: chapter.title.clone(),
                file_name: format!("chapter_{index:05}.txt"),
            });
        }

        // Skip per-chapter fsync (thousands of syscalls on large novels); atomicity
        // is preserved by staging all files first, syncing book.json, then renaming.
        if parsed.chapters.len() >= 64 {
            let workers = std::thread::available_parallelism()
                .map(|n| n.get())
                .unwrap_or(4)
                .clamp(1, 4);
            let chunk_size = parsed.chapters.len().div_ceil(workers);
            std::thread::scope(|s| -> Result<(), String> {
                let mut handles = Vec::with_capacity(workers);
                for (chap_chunk, dst_chunk) in parsed
                    .chapters
                    .chunks(chunk_size)
                    .zip(chapters.chunks(chunk_size))
                {
                    let staging_ref = &staging;
                    handles.push(s.spawn(move || -> Result<(), String> {
                        for (src, dst) in chap_chunk.iter().zip(dst_chunk.iter()) {
                            fs::write(staging_ref.join(&dst.file_name), src.text.as_bytes())
                                .map_err(|e| format!("写入文件失败: {e}"))?;
                        }
                        Ok(())
                    }));
                }
                for h in handles {
                    h.join().map_err(|_| "写入章节线程异常".to_string())??;
                }
                Ok(())
            })?;
        } else {
            for (src, dst) in parsed.chapters.iter().zip(chapters.iter()) {
                fs::write(staging.join(&dst.file_name), src.text.as_bytes())
                    .map_err(|e| format!("写入文件失败: {e}"))?;
            }
        }

        let cover_file = if let Some(cover) = &parsed.cover {
            let name = format!("cover.{}", cover.extension);
            fs::write(staging.join(&name), &cover.bytes)
                .map_err(|e| format!("写入文件失败: {e}"))?;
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

        let dto = ImportedBookDto {
            id: id.clone(),
            title: parsed.title,
            author: parsed.author,
            format: parsed.format,
            added_at_ms,
            directory: target.to_string_lossy().into_owned(),
            cover_file,
            chapters,
        };
        if let Ok(meta) = fs::metadata(target.join("book.json")) {
            let mut chapter_files = HashMap::with_capacity(dto.chapters.len());
            for ch in &dto.chapters {
                chapter_files.insert(ch.item_id.clone(), ch.file_name.clone());
            }
            cache_store(
                root_dir,
                &id,
                Arc::new(CachedImportedBook {
                    len: meta.len(),
                    modified: meta.modified().ok(),
                    dto: dto.clone(),
                    chapter_files,
                }),
            );
        }
        Ok(dto)
    })();

    if persist_result.is_err() && staging.exists() {
        let _ = fs::remove_dir_all(&staging);
    }
    persist_result
}

/// Checks `source_path` file size before reading bytes and delegates to `import_local_book_from_bytes`.
#[cfg(test)]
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

fn load_cached_book(
    root_dir: &str,
    book_id: &str,
) -> Result<Option<Arc<CachedImportedBook>>, String> {
    if !is_local_book_id(book_id) {
        return Ok(None);
    }
    let book_dir = Path::new(root_dir).join(book_id);
    let manifest_path = book_dir.join("book.json");
    let Ok(meta) = fs::metadata(&manifest_path) else {
        cache_invalidate(root_dir, book_id);
        return Ok(None);
    };
    if !meta.is_file() {
        return Ok(None);
    }
    let len = meta.len();
    let modified = meta.modified().ok();
    if let Some(hit) = cache_lookup(root_dir, book_id, len, modified) {
        return Ok(Some(hit));
    }

    let Ok(raw_bytes) = fs::read(&manifest_path) else {
        return Ok(None);
    };
    let Ok(raw) = serde_json::from_slice::<StoredBookManifest>(&raw_bytes) else {
        return Ok(None);
    };
    if raw.id != book_id {
        return Ok(None);
    }
    let title = raw.title.trim().to_string();
    if title.is_empty() {
        return Ok(None);
    }

    let mut chapters = Vec::with_capacity(raw.chapters.len());
    let mut chapter_files = HashMap::with_capacity(raw.chapters.len());
    for entry in raw.chapters {
        let Some(id) = entry.id.filter(|s| !s.is_empty()) else {
            continue;
        };
        let Some(file) = entry.file.filter(|f| is_safe_chapter_file_name(f)) else {
            continue;
        };
        let chapter_title = entry
            .title
            .unwrap_or_else(|| format!("第{}章", chapters.len() + 1));
        chapter_files.insert(id.clone(), file.clone());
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

    let cached = Arc::new(CachedImportedBook {
        len,
        modified,
        dto: ImportedBookDto {
            id: book_id.to_string(),
            title,
            author: raw.author,
            format: raw.format,
            added_at_ms,
            directory: book_dir.to_string_lossy().into_owned(),
            cover_file,
            chapters,
        },
        chapter_files,
    });
    cache_store(root_dir, book_id, cached.clone());
    Ok(Some(cached))
}

/// Loads one imported book manifest by `book_id`, returning `Ok(None)` when missing or invalid.
pub fn load_imported_book(
    root_dir: &str,
    book_id: &str,
) -> Result<Option<ImportedBookDto>, String> {
    Ok(load_cached_book(root_dir, book_id)?.map(|c| c.dto.clone()))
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
    let book = load_cached_book(root_dir, book_id)?.ok_or_else(|| "找不到本地书籍".to_string())?;
    let file_name = book
        .chapter_files
        .get(chapter_id)
        .ok_or_else(|| "找不到本地章节".to_string())?;
    if !is_safe_chapter_file_name(file_name) {
        return Err("章节文件路径无效".to_string());
    }
    let file_path = Path::new(root_dir).join(book_id).join(file_name);
    fs::read_to_string(file_path).map_err(|e| format!("读取本地章节失败: {e}"))
}

/// Deletes an imported book directory after validating `book_id`.
pub fn delete_imported_book(root_dir: &str, book_id: &str) -> Result<bool, String> {
    if !is_local_book_id(book_id) {
        return Ok(false);
    }
    cache_invalidate(root_dir, book_id);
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
