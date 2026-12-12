//! Fanqie capture, bookshelf, reading history, and reading progress parser + normalizer.
//!
//! Mirrors `lib/models/fanqie_library_import.dart`, `lib/models/fanqie_history.dart`,
//! `lib/models/shelf_identity.dart`, and `lib/services/fanqie_library_import_service.dart`.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, OnceLock};

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sha2::{Digest, Sha256};
use thiserror::Error;
use tokio::sync::Semaphore;
use tokio::task::JoinSet;
use url::Url;

use crate::redact::{decode_capture_part, MAX_CAPTURE_BYTES};

/// Maximum number of books allowed in a single import preview.
pub const MAX_IMPORT_RECORDS: usize = 10_000;

/// Maximum cumulative uncompressed part bytes read during a capture import (128 MiB).
pub const MAX_TOTAL_PART_BYTES: usize = 128 * 1024 * 1024;

/// Maximum valid timestamp in milliseconds (`8_640_000_000_000_000`, Dart `DateTime` limit).
pub const MAX_TIMESTAMP_MS: i64 = 8_640_000_000_000_000;

/// Bounded concurrency used when resolving chapters against book directories.
pub const DIRECTORY_CONCURRENCY: usize = 4;

/// Canonical source id for Fanqie items.
pub const FANQIE_SOURCE: &str = "fanqie";

/// Official `ReadingBookType` values collected during capture.
pub const OFFICIAL_BOOK_TYPES: &[u32] = &[0, 1, 2, 3, 4, 5, 6, 35];

const ANCHOR_KEYS: &[&str] = &[
    "order",
    "real_chapter_order",
    "paragraph_id",
    "paragraph_offset",
    "item_progress_rate",
    "progress_rate",
];

#[derive(Debug, Error)]
pub enum ImportError {
    #[error("文件超过 16 MB 上限")]
    PayloadTooLarge,
    #[error("文件不是有效的 UTF-8 JSON")]
    InvalidUtf8Json,
    #[error("{0}")]
    InvalidFormat(String),
    #[error("作品或历史记录超过 {limit} 条上限，未导入")]
    RecordLimitExceeded { limit: usize },
    #[error("历史分页游标无效")]
    CursorInvalid,
    #[error("历史分页未前进，已停止")]
    CursorStalled,
    #[error("历史分页超过 200 页，未导入")]
    TooManyPages,
    #[error("接口返回空历史，未写入本机")]
    EmptyHistory,
    #[error("该响应还有下一页，请先获取完整历史")]
    HasMorePages,
    #[error("请求已取消")]
    Cancelled,
    #[error("采集分卷总量超过 128 MB，未导入")]
    TooManyPartBytes,
}

/// Minimal chapter directory entry needed for [`resolve_fanqie_chapter`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChapterRef {
    pub item_id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub volume_name: String,
    #[serde(default)]
    pub version: String,
    #[serde(default = "default_true")]
    pub has_known_index: bool,
}

fn default_true() -> bool {
    true
}

/// Normalized imported book/audio record produced by [`FanqieLibraryImport`].
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ImportedBookRecord {
    pub id: String,
    #[serde(rename = "bookId")]
    pub book_id: String,
    pub kind: String,
    pub title: String,
    pub cover: String,
    pub author: String,
    pub time: i64,
    #[serde(rename = "fanqieImported")]
    pub fanqie_imported: bool,
    #[serde(rename = "chapterId", skip_serializing_if = "Option::is_none")]
    pub chapter_id: Option<String>,
    #[serde(rename = "officialAnchor", skip_serializing_if = "Option::is_none")]
    pub official_anchor: Option<BTreeMap<String, Value>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub episode: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ep: Option<String>,
}

impl ImportedBookRecord {
    /// Returns the shelf identity key matching Dart's `FanqieLibraryImport.shelfKeyOf`:
    /// `audio:<id>` for audio books, or `<id>` for novels.
    pub fn shelf_key(&self) -> String {
        if self.kind == "audio" {
            format!("audio:{}", self.id)
        } else {
            self.id.clone()
        }
    }
}

/// Resolves a record's `chapter_id` against a flat directory chapter list.
///
/// Mirrors `resolveFanqieChapter` in `lib/models/fanqie_library_import.dart`.
pub fn resolve_fanqie_chapter(record: &mut ImportedBookRecord, chapters: &[ChapterRef]) -> bool {
    let Some(chapter_id) = record.chapter_id.as_deref() else {
        return false;
    };
    let Some(index) = chapters.iter().position(|c| c.item_id == chapter_id) else {
        return false;
    };
    record.episode = Some(index);
    record.progress = Some((index as f64) / (chapters.len() as f64));
    record.ep = Some(format!("第 {} 章", index + 1));
    true
}

/// Resolves chapters across `records` with bounded concurrency (`DIRECTORY_CONCURRENCY` = 4),
/// matching `FanqieLibraryImportService.prepare`.
///
/// Records without `chapter_id` are left untouched (neither matched nor unresolved).
/// Loader errors keep the stable `chapter_id` and count toward `unresolved`.
pub async fn resolve_records_with_loader<F, Fut, E>(
    records: &mut [ImportedBookRecord],
    max_concurrent: usize,
    cancelled: &AtomicBool,
    loader: F,
) -> Result<(usize, usize), ImportError>
where
    F: Fn(String) -> Fut + Send + Sync + 'static,
    Fut: Future<Output = Result<Vec<ChapterRef>, E>> + Send + 'static,
    E: Send + 'static,
{
    if cancelled.load(Ordering::Acquire) {
        return Err(ImportError::Cancelled);
    }
    if records.len() > MAX_IMPORT_RECORDS {
        return Err(ImportError::RecordLimitExceeded {
            limit: MAX_IMPORT_RECORDS,
        });
    }

    let concurrency = max_concurrent.max(1);
    let semaphore = Arc::new(Semaphore::new(concurrency));
    let loader = Arc::new(loader);
    let mut tasks = JoinSet::new();

    for (idx, record) in records.iter().enumerate() {
        if record.chapter_id.is_none() {
            continue;
        }
        let book_id = record.id.clone();
        let sem = Arc::clone(&semaphore);
        let load = Arc::clone(&loader);
        tasks.spawn(async move {
            let _permit = sem.acquire_owned().await.ok()?;
            let chapters = load(book_id).await.ok();
            Some((idx, chapters))
        });
    }

    let mut matched = 0usize;
    let mut unresolved = 0usize;

    while let Some(joined) = tasks.join_next().await {
        if cancelled.load(Ordering::Acquire) {
            tasks.abort_all();
            return Err(ImportError::Cancelled);
        }
        let Ok(Some((idx, maybe_chapters))) = joined else {
            continue;
        };
        match maybe_chapters {
            Some(chapters) if resolve_fanqie_chapter(&mut records[idx], &chapters) => {
                matched += 1;
            }
            Some(_) | None => {
                unresolved += 1;
            }
        }
    }

    Ok((matched, unresolved))
}

#[derive(Debug, Clone)]
struct OfficialPosition {
    time: i64,
    chapter_id: String,
    official_anchor: BTreeMap<String, Value>,
}

#[derive(Debug, Clone)]
struct BookGroupEntry {
    id: Option<String>,
    name: Option<String>,
    modified: i64,
}

/// Output preview corresponding to `FanqieImportPreview` in `fanqie_library_import_service.dart`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FanqieImportPreview {
    pub records: Vec<ImportedBookRecord>,
    pub matched: usize,
    pub unresolved: usize,
    pub skipped: usize,
    pub received: usize,
    pub failed: usize,
    pub shelf_ids: BTreeSet<String>,
    pub shelf_group_names: BTreeSet<String>,
    pub shelf_book_groups: BTreeMap<String, String>,
    pub has_shelf_source: bool,
    pub shelf_source_failed: bool,
}

impl FanqieImportPreview {
    pub fn shelf_records(&self) -> Vec<&ImportedBookRecord> {
        self.records
            .iter()
            .filter(|r| self.shelf_ids.contains(&r.shelf_key()))
            .collect()
    }

    pub fn shelf_count(&self) -> usize {
        self.shelf_records().len()
    }

    pub fn history_records(&self) -> Vec<&ImportedBookRecord> {
        self.records.iter().filter(|r| r.kind != "audio").collect()
    }

    pub fn history_count(&self) -> usize {
        self.history_records().len()
    }

    pub fn preview_records(&self) -> Vec<&ImportedBookRecord> {
        let mut out = self.shelf_records();
        out.extend(
            self.records
                .iter()
                .filter(|r| !self.shelf_ids.contains(&r.shelf_key())),
        );
        out
    }
}

/// Incremental parser and normalizer for Fanqie capture sources (`FanqieLibraryImport`).
#[derive(Debug, Default, Clone)]
pub struct FanqieLibraryImport {
    book_order: Vec<String>,
    books: HashMap<String, ImportedBookRecord>,
    positions: HashMap<String, OfficialPosition>,
    shelf_ids: BTreeSet<String>,
    deleted_shelf_ids: BTreeSet<String>,
    group_names: HashMap<String, String>,
    book_groups: HashMap<String, BookGroupEntry>,
    has_shelf_source: bool,
    shelf_source_failed: bool,
    received: usize,
    failed: usize,
    skipped: usize,
}

impl FanqieLibraryImport {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn received(&self) -> usize {
        self.received
    }

    pub fn failed(&self) -> usize {
        self.failed
    }

    pub fn skipped(&self) -> usize {
        self.skipped
    }

    pub fn shelf_ids(&self) -> &BTreeSet<String> {
        &self.shelf_ids
    }

    pub fn has_shelf_source(&self) -> bool {
        self.has_shelf_source
    }

    pub fn shelf_source_failed(&self) -> bool {
        self.shelf_source_failed
    }

    pub fn shelf_group_names(&self) -> BTreeSet<String> {
        self.group_names.values().cloned().collect()
    }

    pub fn shelf_book_groups(&self) -> BTreeMap<String, String> {
        let mut result = BTreeMap::new();
        for (book_key, entry) in &self.book_groups {
            if !self.shelf_ids.contains(book_key) {
                continue;
            }
            let name = entry
                .id
                .as_deref()
                .and_then(|id| self.group_names.get(id))
                .or(entry.name.as_ref());
            if let Some(name) = name {
                result.insert(book_key.clone(), name.clone());
            }
        }
        result
    }

    /// Parses one `fqapp.fanqie-library-part` byte payload, enforcing `MAX_TOTAL_PART_BYTES` (128 MiB).
    pub fn add_part_bytes(
        &mut self,
        bytes: &[u8],
        total_bytes: &mut usize,
    ) -> Result<(), ImportError> {
        *total_bytes = total_bytes.saturating_add(bytes.len());
        if *total_bytes > MAX_TOTAL_PART_BYTES {
            return Err(ImportError::TooManyPartBytes);
        }
        let sources = decode_capture_part(bytes)
            .map_err(|_| ImportError::InvalidFormat("原始分卷格式不兼容，未导入".into()))?;
        for source in &sources {
            self.add_source(source);
        }
        Ok(())
    }

    /// Ingests one source record from a capture manifest or capture part.
    pub fn add_source(&mut self, source: &Value) {
        let resource = source.get("resource").and_then(Value::as_str);
        if source.get("status").and_then(Value::as_str) != Some("received") {
            self.failed += 1;
            if is_shelf_resource(resource) {
                self.shelf_source_failed = true;
            }
            return;
        }
        self.received += 1;

        let Some(payload) = source.get("payload").and_then(Value::as_object) else {
            if is_shelf_resource(resource) {
                self.shelf_source_failed = true;
            }
            return;
        };
        if !is_zero_code(payload.get("code")) {
            if is_shelf_resource(resource) {
                self.shelf_source_failed = true;
            }
            return;
        }

        let Some(data) = payload.get("data") else {
            return;
        };

        if resource == Some("book_detail") {
            if let Some(map) = data.as_object() {
                self.apply_metadata(map);
            }
            return;
        }

        if resource == Some("history") {
            if let Some(items) = data.get("data_list").and_then(Value::as_array) {
                for raw in items {
                    let Some(map) = raw.as_object() else {
                        continue;
                    };
                    if !is_novel(map) || is_deleted(map) {
                        self.skipped += 1;
                        continue;
                    }
                    let Some(key) = self.include_book(map) else {
                        continue;
                    };
                    let time = extract_read_timestamp_ms_map(map);
                    if let Some(rec) = self.books.get_mut(&key) {
                        if time > rec.time {
                            rec.time = time;
                        }
                    }
                }
            }
        } else if is_shelf_resource(resource) {
            self.has_shelf_source = true;
            if let Some(map) = data.as_object() {
                if resource != Some("folder_detail") {
                    self.read_shelf_groups(resource, map);
                }
            }
            self.visit_shelf(data);
        } else if matches!(resource, Some("progress_list" | "progress_batch")) {
            if let Some(items) = data.as_array() {
                for raw in items {
                    let Some(map) = raw.as_object() else {
                        continue;
                    };
                    if !is_novel(map) {
                        continue;
                    }
                    let included_key = self.include_book(map);
                    let chapter = map.get("item_id").and_then(normalize_fanqie_id);
                    let (Some(key), Some(chapter_id)) = (included_key, chapter) else {
                        continue;
                    };
                    let time = extract_read_timestamp_ms_map(map);
                    if let Some(prev) = self.positions.get(&key) {
                        if time < prev.time {
                            continue;
                        }
                    }
                    let mut anchor = BTreeMap::new();
                    for &anchor_key in ANCHOR_KEYS {
                        if let Some(val) = map.get(anchor_key) {
                            if val.is_number() || val.is_string() {
                                anchor.insert(anchor_key.to_owned(), val.clone());
                            }
                        }
                    }
                    self.positions.insert(
                        key,
                        OfficialPosition {
                            time,
                            chapter_id,
                            official_anchor: anchor,
                        },
                    );
                }
            }
        }
    }

    fn visit_shelf(&mut self, value: &Value) {
        match value {
            Value::Array(items) => {
                for item in items {
                    self.visit_shelf(item);
                }
            }
            Value::Object(map) => {
                if map.get("book_type").is_some_and(|v| !v.is_null()) {
                    let key = shelf_key_from_map(map);
                    if key.is_none() || is_deleted(map) {
                        self.skipped += 1;
                        if let Some(k) = key {
                            self.deleted_shelf_ids.insert(k.clone());
                            self.shelf_ids.remove(&k);
                        }
                        return;
                    }
                    let key = key.unwrap();
                    if let Some(included_key) = self.include_book(map) {
                        if !self.deleted_shelf_ids.contains(&included_key) {
                            self.shelf_ids.insert(included_key.clone());
                        }
                        let time = extract_read_timestamp_ms_map(map);
                        if let Some(rec) = self.books.get_mut(&included_key) {
                            if time > rec.time {
                                rec.time = time;
                            }
                        }
                    }
                    let _ = key;
                    return;
                }

                for (k, child) in map {
                    let lower = k.to_lowercase();
                    if lower.contains("recommend") || lower.contains("delete") {
                        continue;
                    }
                    if child.is_object() || child.is_array() {
                        self.visit_shelf(child);
                    }
                }
            }
            _ => {}
        }
    }

    fn read_shelf_groups(&mut self, resource: Option<&str>, data: &Map<String, Value>) {
        if resource == Some("shelf_info") {
            if let Some(definitions) = data.get("group_data").and_then(Value::as_array) {
                for raw in definitions {
                    let Some(map) = raw.as_object() else {
                        continue;
                    };
                    let id = map.get("group_id").and_then(normalize_fanqie_id);
                    let name = map.get("group_name").and_then(parse_group_name);
                    if let (Some(id), Some(name)) = (id, name) {
                        self.group_names.insert(id, name);
                    }
                }
            }
        }

        let mut lists: Vec<&Vec<Value>> = Vec::new();
        if resource == Some("shelf_info") {
            if let Some(arr) = data.get("book_shelf_info").and_then(Value::as_array) {
                lists.push(arr);
            }
        } else if resource == Some("shelf_list") {
            if let Some(arr) = data.get("book_shelf_info_all").and_then(Value::as_array) {
                lists.push(arr);
            }
            if let Some(arr) = data
                .get("book_shelf_info_update")
                .and_then(Value::as_object)
                .and_then(|u| u.get("book_shelf_info"))
                .and_then(Value::as_array)
            {
                lists.push(arr);
            }
        }

        for entries in lists {
            for raw in entries {
                let Some(map) = raw.as_object() else {
                    continue;
                };
                if is_deleted(map) {
                    continue;
                }
                let Some(book) = shelf_key_from_map(map) else {
                    continue;
                };
                if !(map.contains_key("group_id") || map.contains_key("group_name")) {
                    continue;
                }
                let modified = map.get("modify_time").and_then(parse_integer).unwrap_or(0);
                if let Some(prev) = self.book_groups.get(&book) {
                    if modified < prev.modified {
                        continue;
                    }
                }
                self.book_groups.insert(
                    book,
                    BookGroupEntry {
                        id: map.get("group_id").and_then(normalize_fanqie_id),
                        name: map.get("group_name").and_then(parse_group_name),
                        modified,
                    },
                );
            }
        }
    }

    fn include_book(&mut self, raw: &Map<String, Value>) -> Option<String> {
        let key = shelf_key_from_map(raw)?;
        let (kind, id) = if let Some(stripped) = key.strip_prefix("audio:") {
            ("audio", stripped)
        } else {
            ("book", key.as_str())
        };
        if !self.books.contains_key(&key) {
            self.book_order.push(key.clone());
            self.books.insert(
                key.clone(),
                ImportedBookRecord {
                    id: id.to_owned(),
                    book_id: id.to_owned(),
                    kind: kind.to_owned(),
                    title: String::new(),
                    cover: String::new(),
                    author: String::new(),
                    time: 0,
                    fanqie_imported: true,
                    chapter_id: None,
                    official_anchor: None,
                    episode: None,
                    progress: None,
                    ep: None,
                },
            );
        }
        if let Some(record) = self.books.get_mut(&key) {
            fill_book_record(record, raw, false);
        }
        Some(key)
    }

    fn apply_metadata(&mut self, raw: &Map<String, Value>) {
        let Some(id) = raw.get("book_id").and_then(normalize_fanqie_id) else {
            return;
        };
        if let Some(record) = self.books.get_mut(&id) {
            fill_book_record(record, raw, false);
        }
        let audio_key = format!("audio:{id}");
        if let Some(audio) = self.books.get_mut(&audio_key) {
            fill_book_record(audio, raw, true);
        }
    }

    /// Returns normalized imported records in insertion order, merging reading positions
    /// and excluding non-shelved audio records (matching Dart `FanqieLibraryImport.records`).
    pub fn records(&self) -> Vec<ImportedBookRecord> {
        let mut out = Vec::new();
        for key in &self.book_order {
            let Some(base) = self.books.get(key) else {
                continue;
            };
            if base.kind == "audio" && !self.shelf_ids.contains(key) {
                continue;
            }
            let mut rec = base.clone();
            if let Some(pos) = self.positions.get(key) {
                rec.chapter_id = Some(pos.chapter_id.clone());
                rec.official_anchor = Some(pos.official_anchor.clone());
                if pos.time > rec.time {
                    rec.time = pos.time;
                }
            }
            out.push(rec);
        }
        out
    }

    /// Returns only records present on the shelf.
    pub fn shelf_records(&self) -> Vec<ImportedBookRecord> {
        self.records()
            .into_iter()
            .filter(|r| self.shelf_ids.contains(&r.shelf_key()))
            .collect()
    }

    /// Builds an unresolved [`FanqieImportPreview`] snapshot from the ingested sources.
    pub fn build_preview(&self) -> Result<FanqieImportPreview, ImportError> {
        let records = self.records();
        if records.len() > MAX_IMPORT_RECORDS {
            return Err(ImportError::RecordLimitExceeded {
                limit: MAX_IMPORT_RECORDS,
            });
        }
        Ok(FanqieImportPreview {
            records,
            matched: 0,
            unresolved: 0,
            skipped: self.skipped,
            received: self.received,
            failed: self.failed,
            shelf_ids: self.shelf_ids.clone(),
            shelf_group_names: self.shelf_group_names(),
            shelf_book_groups: self.shelf_book_groups(),
            has_shelf_source: self.has_shelf_source,
            shelf_source_failed: self.shelf_source_failed,
        })
    }
}

/// One normalized reading-history entry parsed by [`FanqieHistoryPage`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryRecord {
    pub id: String,
    #[serde(rename = "bookId")]
    pub book_id: String,
    pub kind: String,
    pub title: String,
    pub cover: String,
    pub time: i64,
}

/// Parsed page from `/reading/bookapi/read_history/list/v1/` matching `FanqieHistoryPage`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqieHistoryPage {
    pub records: Vec<HistoryRecord>,
    pub has_more: bool,
    pub next_offset: i64,
    pub oldest_timestamp: i64,
    pub source_count: usize,
    pub skipped: usize,
}

impl FanqieHistoryPage {
    pub fn parse(envelope: &Value) -> Result<Self, ImportError> {
        let Some(root) = envelope.as_object() else {
            return Err(ImportError::InvalidFormat("番茄历史响应格式不兼容".into()));
        };
        if !is_zero_code(root.get("code")) {
            return Err(ImportError::InvalidFormat(
                "番茄未返回成功结果，请重新登录后重试".into(),
            ));
        }
        let Some(data) = root.get("data").and_then(Value::as_object) else {
            return Err(ImportError::InvalidFormat("番茄历史响应格式不兼容".into()));
        };
        let Some(items) = data.get("data_list").and_then(Value::as_array) else {
            return Err(ImportError::InvalidFormat("番茄历史响应格式不兼容".into()));
        };
        let Some(has_more) = data.get("has_more").and_then(Value::as_bool) else {
            return Err(ImportError::InvalidFormat("番茄历史响应格式不兼容".into()));
        };
        if items.len() > MAX_IMPORT_RECORDS {
            return Err(ImportError::RecordLimitExceeded {
                limit: MAX_IMPORT_RECORDS,
            });
        }
        let Some(next_offset) = data.get("next_offset").and_then(parse_integer) else {
            return Err(ImportError::CursorInvalid);
        };
        if next_offset < 0 {
            return Err(ImportError::CursorInvalid);
        }

        let mut records = Vec::new();
        let mut oldest = 0i64;
        let mut skipped = 0usize;

        for raw in items {
            let Some(map) = raw.as_object() else {
                skipped += 1;
                continue;
            };
            let time = map.get("read_timestamp_ms").and_then(parse_integer);
            if let Some(t) = time {
                if t > 0 && (oldest == 0 || t < oldest) {
                    oldest = t;
                }
            }
            if is_deleted(map) {
                continue;
            }
            if map.get("book_type").and_then(parse_integer) != Some(0) {
                continue;
            }
            let id = map
                .get("book_id_str")
                .and_then(parse_history_id)
                .or_else(|| map.get("book_id").and_then(parse_history_id));
            let (Some(id), Some(time)) = (id, time) else {
                skipped += 1;
                continue;
            };
            if !(0..=MAX_TIMESTAMP_MS).contains(&time) {
                skipped += 1;
                continue;
            }
            records.push(HistoryRecord {
                id: id.clone(),
                book_id: id,
                kind: "book".into(),
                title: clean_history_text(map.get("book_name")),
                cover: clean_history_text(map.get("thumb_url")),
                time,
            });
        }

        Ok(Self {
            records,
            has_more,
            next_offset,
            oldest_timestamp: oldest,
            source_count: items.len(),
            skipped,
        })
    }
}

/// Deduplicated history preview corresponding to `FanqieHistoryPreview`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqieHistoryPreview {
    pub records: Vec<HistoryRecord>,
    pub source_count: usize,
    pub duplicate_count: usize,
    pub skipped: usize,
}

impl FanqieHistoryPreview {
    pub fn from_records(records: Vec<HistoryRecord>, source_count: usize, skipped: usize) -> Self {
        let total = records.len();
        let mut order: Vec<String> = Vec::new();
        let mut unique: HashMap<String, HistoryRecord> = HashMap::new();
        for record in records {
            if let Some(prev) = unique.get_mut(&record.id) {
                if record.time > prev.time {
                    *prev = record;
                }
            } else {
                order.push(record.id.clone());
                unique.insert(record.id.clone(), record);
            }
        }
        let deduped: Vec<HistoryRecord> = order
            .into_iter()
            .filter_map(|id| unique.remove(&id))
            .collect();
        let duplicate_count = total - deduped.len();
        Self {
            records: deduped,
            source_count,
            duplicate_count,
            skipped,
        }
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, ImportError> {
        if bytes.len() > MAX_CAPTURE_BYTES {
            return Err(ImportError::PayloadTooLarge);
        }
        let text = std::str::from_utf8(bytes).map_err(|_| ImportError::InvalidUtf8Json)?;
        let text = text.strip_prefix('\u{FEFF}').unwrap_or(text);
        let raw: Value = serde_json::from_str(text).map_err(|_| ImportError::InvalidUtf8Json)?;
        if !raw.is_object() {
            return Err(ImportError::InvalidFormat(
                "请选择官方 read_history 接口 JSON 响应".into(),
            ));
        }
        let page = FanqieHistoryPage::parse(&raw)?;
        if page.has_more {
            return Err(ImportError::HasMorePages);
        }
        Ok(Self::from_records(
            page.records,
            page.source_count,
            page.skipped,
        ))
    }
}

/// Deterministic `g0-<sha256>` id used when importing Fanqie shelf groups into `ShelfGroupStore`.
pub fn fanqie_group_id(name: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"fanqie:");
    hasher.update(name.as_bytes());
    format!("g0-{}", hex::encode(hasher.finalize()))
}

/// Parsed `[source/]kind:<contentId>` shelf identity.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedContentKey {
    pub source: String,
    pub kind: String,
    pub content_id: String,
}

fn source_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[a-z][a-z0-9_-]{0,31}$").expect("valid source regex"))
}

fn content_id_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9_-]{1,128}$").expect("valid content id regex"))
}

/// Normalizes a source string; empty or malformed sources degrade to `"fanqie"`.
pub fn normalize_source(source: &str) -> &str {
    if source_regex().is_match(source) {
        source
    } else {
        FANQIE_SOURCE
    }
}

/// Formats `[source/]kind:<contentId>`, omitting the `"fanqie/"` prefix for backwards compatibility.
pub fn content_key_for(kind: &str, content_id: &str, source: &str) -> String {
    let normalized = normalize_source(source);
    if normalized == FANQIE_SOURCE {
        format!("{kind}:{content_id}")
    } else {
        format!("{normalized}/{kind}:{content_id}")
    }
}

/// Formats `shelf_v1:` + [`content_key_for`].
pub fn storage_key_for(kind: &str, content_id: &str, source: &str) -> String {
    format!("shelf_v1:{}", content_key_for(kind, content_id, source))
}

/// Parses `[source/]kind:<contentId>`. Returns `None` for malformed keys.
pub fn parse_content_key(key: &str) -> Option<ParsedContentKey> {
    let (source, rest) = match key.split_once('/') {
        Some((prefix, tail)) => {
            if !source_regex().is_match(prefix) {
                return None;
            }
            (prefix, tail)
        }
        None => (FANQIE_SOURCE, key),
    };
    let (kind, content_id) = rest.split_once(':')?;
    if !matches!(kind, "book" | "audio" | "manga" | "video" | "manju") {
        return None;
    }
    if !content_id_regex().is_match(content_id) {
        return None;
    }
    Some(ParsedContentKey {
        source: source.to_owned(),
        kind: kind.to_owned(),
        content_id: content_id.to_owned(),
    })
}

/// Extracts a valid Fanqie numeric ID (`1..=20` digits, non-zero).
pub fn normalize_fanqie_id(value: &Value) -> Option<String> {
    let text = match value {
        Value::String(s) => s.clone(),
        Value::Number(n) => {
            if let Some(i) = n.as_u64() {
                i.to_string()
            } else {
                let i = n.as_i64()?;
                i.to_string()
            }
        }
        _ => return None,
    };
    if (1..=20).contains(&text.len())
        && text.bytes().all(|b| b.is_ascii_digit())
        && text.bytes().any(|b| b != b'0')
    {
        Some(text)
    } else {
        None
    }
}

/// Extracts a reading timestamp in milliseconds from `read_timestamp_ms` or `read_timestamp` (seconds).
pub fn extract_read_timestamp_ms(raw: &Value) -> i64 {
    match raw.as_object() {
        Some(map) => extract_read_timestamp_ms_map(map),
        None => 0,
    }
}

/// Recursively collects book IDs by `book_type` and folder IDs from a capture payload,
/// matching `_Collection._identities` in `fanqie_library_capture_service.dart`.
pub fn collect_capture_identities(
    node: &Value,
    default_book_type: u32,
    books: &mut BTreeMap<u32, BTreeSet<String>>,
    folders: &mut BTreeSet<String>,
) {
    collect_identities_inner(node, default_book_type, 0, books, folders);
}

fn collect_identities_inner(
    node: &Value,
    book_type: u32,
    depth: usize,
    books: &mut BTreeMap<u32, BTreeSet<String>>,
    folders: &mut BTreeSet<String>,
) {
    if depth > 32 {
        return;
    }
    match node {
        Value::Array(items) => {
            for child in items {
                collect_identities_inner(child, book_type, depth + 1, books, folders);
            }
        }
        Value::Object(map) => {
            let current_type = map
                .get("book_type")
                .and_then(parse_integer)
                .and_then(|v| u32::try_from(v).ok())
                .unwrap_or(book_type);
            let book_id = map
                .get("book_id_str")
                .and_then(normalize_capture_id)
                .or_else(|| map.get("book_id").and_then(normalize_capture_id));
            if let Some(id) = book_id {
                if OFFICIAL_BOOK_TYPES.contains(&current_type) {
                    books.entry(current_type).or_default().insert(id);
                }
            }
            if let Some(folder) = map.get("folder_id").and_then(normalize_capture_id) {
                if folder != "0" {
                    folders.insert(folder);
                }
            }
            for child in map.values() {
                collect_identities_inner(child, current_type, depth + 1, books, folders);
            }
        }
        _ => {}
    }
}

fn normalize_capture_id(value: &Value) -> Option<String> {
    let text = match value {
        Value::String(s) => s.clone(),
        Value::Number(n) => n.as_i64().map(|v| v.to_string())?,
        _ => return None,
    };
    if (1..=19).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_digit()) {
        if let Ok(num) = text.parse::<i64>() {
            if num > 0 {
                return Some(text);
            }
        }
    }
    None
}

fn parse_history_id(value: &Value) -> Option<String> {
    let text = match value {
        Value::String(s) => s.clone(),
        Value::Number(n) => {
            if let Some(i) = n.as_u64() {
                i.to_string()
            } else {
                let i = n.as_i64()?;
                if i < 0 {
                    return None;
                }
                i.to_string()
            }
        }
        _ => return None,
    };
    if (1..=24).contains(&text.len()) && text.bytes().all(|b| b.is_ascii_digit()) {
        Some(text)
    } else {
        None
    }
}

fn is_shelf_resource(resource: Option<&str>) -> bool {
    matches!(
        resource,
        Some("shelf_list" | "shelf_info" | "folder_detail")
    )
}

fn is_deleted(raw: &Map<String, Value>) -> bool {
    match raw.get("is_delete") {
        Some(Value::Bool(true)) => true,
        Some(Value::Number(n)) => n.as_i64() == Some(1),
        _ => false,
    }
}

fn is_zero_code(value: Option<&Value>) -> bool {
    match value {
        Some(Value::Number(n)) => n.as_i64() == Some(0),
        Some(Value::String(s)) => s == "0",
        _ => false,
    }
}

fn is_novel(raw: &Map<String, Value>) -> bool {
    match raw.get("book_type") {
        Some(Value::Number(n)) => n.as_i64() == Some(0),
        Some(Value::String(s)) => s == "0",
        _ => false,
    }
}

fn shelf_key_from_map(raw: &Map<String, Value>) -> Option<String> {
    let id = raw
        .get("book_id_str")
        .and_then(normalize_fanqie_id)
        .or_else(|| raw.get("book_id").and_then(normalize_fanqie_id))?;
    let book_type = match raw.get("book_type") {
        Some(Value::Number(n)) => n.as_i64().map(|v| v.to_string()),
        Some(Value::String(s)) => Some(s.clone()),
        _ => None,
    };
    match book_type.as_deref() {
        Some("0") => Some(id),
        Some("1") => Some(format!("audio:{id}")),
        _ => None,
    }
}

fn parse_group_name(value: &Value) -> Option<String> {
    let raw = value.as_str()?;
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.encode_utf16().count() > 30 {
        return None;
    }
    Some(trimmed.to_owned())
}

fn parse_integer(value: &Value) -> Option<i64> {
    match value {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => s.parse::<i64>().ok(),
        _ => None,
    }
}

fn extract_read_timestamp_ms_map(raw: &Map<String, Value>) -> i64 {
    let ms = raw
        .get("read_timestamp_ms")
        .and_then(parse_integer)
        .unwrap_or(0);
    let seconds = raw
        .get("read_timestamp")
        .and_then(parse_integer)
        .unwrap_or(0);
    let time = if ms > 0 {
        ms
    } else {
        seconds.saturating_mul(1000)
    };
    if (0..=MAX_TIMESTAMP_MS).contains(&time) {
        time
    } else {
        0
    }
}

fn is_valid_cover_url(value: &str) -> bool {
    let Ok(uri) = Url::parse(value) else {
        return false;
    };
    matches!(uri.scheme(), "http" | "https")
        && uri.host_str().is_some_and(|h| !h.is_empty())
        && uri.username().is_empty()
        && uri.password().is_none()
}

fn fill_book_record(record: &mut ImportedBookRecord, raw: &Map<String, Value>, fill_only: bool) {
    if let Some(v) = raw.get("book_name").and_then(Value::as_str) {
        if (!fill_only || record.title.is_empty())
            && !v.is_empty()
            && v.encode_utf16().count() <= 8192
        {
            record.title = v.to_owned();
        }
    }
    if let Some(v) = raw.get("thumb_url").and_then(Value::as_str) {
        if (!fill_only || record.cover.is_empty())
            && !v.is_empty()
            && v.encode_utf16().count() <= 8192
            && is_valid_cover_url(v)
        {
            record.cover = v.to_owned();
        }
    }
    if let Some(v) = raw.get("author").and_then(Value::as_str) {
        if (!fill_only || record.author.is_empty())
            && !v.is_empty()
            && v.encode_utf16().count() <= 8192
        {
            record.author = v.to_owned();
        }
    }
}

fn clean_history_text(value: Option<&Value>) -> String {
    let Some(s) = value.and_then(Value::as_str) else {
        return String::new();
    };
    if s.encode_utf16().count() > 8192 {
        return String::new();
    }
    s.to_owned()
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicUsize;

    use serde_json::json;

    use super::*;

    #[test]
    fn resolves_fanqie_chapter_and_computes_progress() {
        let chapters = vec![
            ChapterRef {
                item_id: "100".into(),
                title: "序章".into(),
                volume_name: "正文".into(),
                version: "1".into(),
                has_known_index: true,
            },
            ChapterRef {
                item_id: "200".into(),
                title: "第一章".into(),
                volume_name: "正文".into(),
                version: "1".into(),
                has_known_index: true,
            },
            ChapterRef {
                item_id: "300".into(),
                title: "第二章".into(),
                volume_name: "正文".into(),
                version: "1".into(),
                has_known_index: true,
            },
            ChapterRef {
                item_id: "400".into(),
                title: "第三章".into(),
                volume_name: "正文".into(),
                version: "1".into(),
                has_known_index: true,
            },
        ];

        let mut rec = ImportedBookRecord {
            id: "1".into(),
            book_id: "1".into(),
            kind: "book".into(),
            title: "书名".into(),
            cover: String::new(),
            author: String::new(),
            time: 1000,
            fanqie_imported: true,
            chapter_id: Some("300".into()),
            official_anchor: None,
            episode: None,
            progress: None,
            ep: None,
        };

        assert!(resolve_fanqie_chapter(&mut rec, &chapters));
        assert_eq!(rec.episode, Some(2));
        assert_eq!(rec.progress, Some(0.5));
        assert_eq!(rec.ep.as_deref(), Some("第 3 章"));

        rec.chapter_id = Some("999".into());
        assert!(!resolve_fanqie_chapter(&mut rec, &chapters));

        rec.chapter_id = None;
        assert!(!resolve_fanqie_chapter(&mut rec, &chapters));
    }

    #[test]
    fn parses_shelf_history_progress_groups_and_metadata() {
        let mut importer = FanqieLibraryImport::new();

        // Failed folder_detail should not prevent shelf_info, but marks shelf_source_failed.
        importer.add_source(&json!({
            "resource": "folder_detail",
            "status": "failed"
        }));
        assert!(importer.shelf_source_failed());

        // shelf_info with group definitions, novel, audio, deleted item, and nested recommendation.
        importer.add_source(&json!({
            "resource": "shelf_info",
            "status": "received",
            "payload": {
                "code": 0,
                "data": {
                    "group_data": [
                        {"group_id": "10", "group_name": "正在追"}
                    ],
                    "book_shelf_info": [
                        {
                            "book_id_str": "1001",
                            "book_type": 0,
                            "book_name": "剑来",
                            "thumb_url": "https://img.example.com/1001.jpg",
                            "author": "烽火",
                            "read_timestamp": 1700,
                            "group_id": "10",
                            "modify_time": 100,
                            "related_recommends": [
                                {"book_id": "9999", "book_type": 0, "book_name": "不应导入的推荐"}
                            ]
                        },
                        {
                            "book_id": 2002,
                            "book_type": 1,
                            "book_name": "有声小说",
                            "read_timestamp_ms": 5000
                        },
                        {
                            "book_id": "3003",
                            "book_type": 0,
                            "is_delete": 1
                        }
                    ],
                    "recommend_books": [
                        {"book_id": "8888", "book_type": 0, "book_name": "推荐区"}
                    ]
                }
            }
        }));

        // History adds another novel and a non-novel (skipped) and an un-shelved audio (must not appear in history).
        importer.add_source(&json!({
            "resource": "history",
            "status": "received",
            "payload": {
                "code": 0,
                "data": {
                    "data_list": [
                        {"book_id": "4004", "book_type": 0, "book_name": "历史书", "read_timestamp_ms": 9000},
                        {"book_id": "5005", "book_type": 1, "book_name": "未收藏听书"}
                    ]
                }
            }
        }));

        // Progress batch enriches novel 1001 with newer timestamp and anchor.
        importer.add_source(&json!({
            "resource": "progress_batch",
            "status": "received",
            "payload": {
                "code": 0,
                "data": [
                    {
                        "book_id": "1001",
                        "book_type": 0,
                        "item_id": "777",
                        "read_timestamp_ms": 2_000_000,
                        "order": 12,
                        "paragraph_offset": 34,
                        "ignored_map": {"nested": 1}
                    }
                ]
            }
        }));

        // book_detail fills missing author on audio 2002 (fillOnly) and updates cover if valid.
        importer.add_source(&json!({
            "resource": "book_detail",
            "status": "received",
            "payload": {
                "code": 0,
                "data": {
                    "book_id": "2002",
                    "book_name": "覆盖不了的标题",
                    "author": "配音演员",
                    "thumb_url": "javascript:alert(1)"
                }
            }
        }));

        let preview = importer.build_preview().unwrap();
        assert!(preview.has_shelf_source);
        assert!(preview.shelf_source_failed);
        assert_eq!(
            preview.shelf_group_names,
            BTreeSet::from(["正在追".to_string()])
        );
        assert_eq!(
            preview.shelf_book_groups,
            BTreeMap::from([("1001".to_string(), "正在追".to_string())])
        );
        assert_eq!(
            preview.shelf_ids,
            BTreeSet::from(["1001".to_string(), "audio:2002".to_string()])
        );
        assert_eq!(preview.records.len(), 3);
        assert_eq!(preview.shelf_count(), 2);
        assert_eq!(preview.history_count(), 2);

        let book1001 = preview.records.iter().find(|r| r.id == "1001").unwrap();
        assert_eq!(book1001.time, 2_000_000);
        assert_eq!(book1001.chapter_id.as_deref(), Some("777"));
        let anchor = book1001.official_anchor.as_ref().unwrap();
        assert_eq!(anchor.get("order"), Some(&json!(12)));
        assert_eq!(anchor.get("paragraph_offset"), Some(&json!(34)));
        assert!(!anchor.contains_key("ignored_map"));

        let audio2002 = preview.records.iter().find(|r| r.id == "2002").unwrap();
        assert_eq!(audio2002.kind, "audio");
        assert_eq!(audio2002.title, "有声小说"); // fillOnly preserved existing title
        assert_eq!(audio2002.author, "配音演员");
        assert_eq!(audio2002.cover, ""); // invalid javascript: URL rejected
    }

    #[test]
    fn parses_history_page_and_deduplicates_preview() {
        let envelope = json!({
            "code": 0,
            "data": {
                "has_more": false,
                "next_offset": 20,
                "data_list": [
                    "not-an-object",
                    {"book_id": "101", "book_type": 0, "book_name": "旧时间", "read_timestamp_ms": 1000},
                    {"book_id": "101", "book_type": 0, "book_name": "新时间", "read_timestamp_ms": 5000},
                    {"book_id": "102", "book_type": 0, "is_delete": true, "read_timestamp_ms": 2000},
                    {"book_id": "103", "book_type": 1, "read_timestamp_ms": 2000},
                    {"book_id": "bad!", "book_type": 0, "read_timestamp_ms": 2000}
                ]
            }
        });
        let bytes = format!("\u{FEFF}{}", serde_json::to_string(&envelope).unwrap()).into_bytes();
        let preview = FanqieHistoryPreview::from_bytes(&bytes).unwrap();
        assert_eq!(preview.source_count, 6);
        assert_eq!(preview.skipped, 2);
        assert_eq!(preview.duplicate_count, 1);
        assert_eq!(preview.records.len(), 1);
        assert_eq!(preview.records[0].title, "新时间");
        assert_eq!(preview.records[0].time, 5000);
    }

    #[test]
    fn group_id_and_shelf_identity_match_dart() {
        assert_eq!(
            fanqie_group_id("玄幻"),
            format!(
                "g0-{}",
                hex::encode(Sha256::digest(b"fanqie:\xe7\x8e\x84\xe5\xb9\xbb"))
            )
        );
        assert_eq!(content_key_for("book", "123", "fanqie"), "book:123");
        assert_eq!(content_key_for("book", "123", "shuqi"), "shuqi/book:123");
        assert_eq!(storage_key_for("book", "123", ""), "shelf_v1:book:123");
        let parsed = parse_content_key("shuqi/book:123").unwrap();
        assert_eq!(parsed.source, "shuqi");
        assert_eq!(parsed.kind, "book");
        assert_eq!(parsed.content_id, "123");
    }

    #[tokio::test]
    async fn bounded_async_chapter_resolution_caps_concurrency_and_counts_results() {
        let mut records = (0..6)
            .map(|i| ImportedBookRecord {
                id: format!("{}", 100 + i),
                book_id: format!("{}", 100 + i),
                kind: "book".into(),
                title: String::new(),
                cover: String::new(),
                author: String::new(),
                time: 0,
                fanqie_imported: true,
                chapter_id: if i == 5 { None } else { Some("c2".into()) },
                official_anchor: None,
                episode: None,
                progress: None,
                ep: None,
            })
            .collect::<Vec<_>>();

        let active = Arc::new(AtomicUsize::new(0));
        let peak = Arc::new(AtomicUsize::new(0));
        let cancel = AtomicBool::new(false);

        let active_c = Arc::clone(&active);
        let peak_c = Arc::clone(&peak);
        let (matched, unresolved) =
            resolve_records_with_loader(&mut records, DIRECTORY_CONCURRENCY, &cancel, move |id| {
                let active = Arc::clone(&active_c);
                let peak = Arc::clone(&peak_c);
                async move {
                    let cur = active.fetch_add(1, Ordering::SeqCst) + 1;
                    peak.fetch_max(cur, Ordering::SeqCst);
                    tokio::task::yield_now().await;
                    active.fetch_sub(1, Ordering::SeqCst);
                    if id == "103" {
                        return Err("network error");
                    }
                    if id == "104" {
                        return Ok(vec![]); // chapter missing => unresolved
                    }
                    Ok(vec![
                        ChapterRef {
                            item_id: "c1".into(),
                            title: "1".into(),
                            volume_name: String::new(),
                            version: String::new(),
                            has_known_index: true,
                        },
                        ChapterRef {
                            item_id: "c2".into(),
                            title: "2".into(),
                            volume_name: String::new(),
                            version: String::new(),
                            has_known_index: true,
                        },
                    ])
                }
            })
            .await
            .unwrap();

        assert!(peak.load(Ordering::SeqCst) <= DIRECTORY_CONCURRENCY);
        assert_eq!(matched, 3);
        assert_eq!(unresolved, 2);
        assert_eq!(records[0].episode, Some(1));
        assert_eq!(records[0].ep.as_deref(), Some("第 2 章"));
        assert_eq!(records[5].episode, None);
    }
}
