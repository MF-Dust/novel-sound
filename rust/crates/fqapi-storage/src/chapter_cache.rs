//! Encrypted chapter-text cache: body + metadata + per-book catalogue.
//!
//! Parity target is `lib/services/chapter_cache_store.dart`:
//!
//! * body and metadata of one chapter always land in **one** `redb` write
//!   transaction, so a chapter is either fully cached or not cached at all;
//! * `pinned` chapters are exempt from every cap and are never evicted;
//! * chapters of a book that holds at least one pinned chapter are excluded from
//!   the LRU budget (they belong to a "kept" book);
//! * eviction walks `accessed_at_us` ascending, trying *other* books before the
//!   book that was just written (`keep_book`), exactly like the Dart `_trim` /
//!   sweep pair.

use std::collections::HashSet;

use redb::{ReadableTable, WriteTransaction};
use serde::{Deserialize, Serialize};

use crate::crypto::{decrypt_value, encrypt_value};
use crate::db::{EncryptedStore, TableId, CHAPTER_CACHE_BODY, CHAPTER_CACHE_META};

/// Default chapter cap (matches `ChapterCacheStore.maxEntries`).
pub const CHAPTER_CACHE_MAX_ENTRIES: usize = 500;
/// Default byte cap, 80 MiB (matches `ChapterCacheStore.maxBytes`).
pub const CHAPTER_CACHE_MAX_BYTES: u64 = 80 * 1024 * 1024;
/// Accessed-at refresh threshold: reads closer than one hour do not rewrite the
/// metadata row.
pub const CHAPTER_CACHE_ACCESS_REFRESH_US: i64 = 3_600_000_000;

const SEP: char = '\0';

/// Composite key of one cached chapter.
pub fn chapter_cache_key(book_id: &str, chapter_id: &str) -> String {
    format!("{book_id}{SEP}{chapter_id}")
}

/// Metadata row of one cached chapter.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CachedChapterMeta {
    pub book_id: String,
    pub chapter_id: String,
    pub title: String,
    /// UTF-8 byte size of the cached body.
    pub bytes: u64,
    pub accessed_at_us: i64,
    pub pinned: bool,
}

/// Aggregate cache counters.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ChapterCacheStats {
    pub chapter_count: u64,
    pub byte_count: u64,
    pub book_count: u64,
}

fn remove_keys(tx: &WriteTransaction, table: TableId, keys: &[String]) -> Result<u32, String> {
    if keys.is_empty() {
        return Ok(0);
    }
    let mut handle = tx
        .open_table(table.definition())
        .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
    let mut removed = 0u32;
    for key in keys {
        let gone = handle
            .remove(key.as_str())
            .map_err(|e| format!("删除 {} 表记录失败：{e}", table.name()))?;
        if gone.is_some() {
            removed += 1;
        }
    }
    Ok(removed)
}

fn all_keys(tx: &WriteTransaction, table: TableId) -> Result<Vec<String>, String> {
    let mut keys = Vec::new();
    {
        let handle = tx
            .open_table(table.definition())
            .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
        let range = handle
            .iter()
            .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
        for item in range {
            let (key, _value) = item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
            keys.push(key.value().to_string());
        }
    }
    Ok(keys)
}

impl EncryptedStore {
    /// Metadata of one cached chapter, if present.
    pub fn chapter_cache_meta(
        &self,
        book_id: &str,
        chapter_id: &str,
    ) -> Result<Option<CachedChapterMeta>, String> {
        let key = chapter_cache_key(book_id, chapter_id);
        match self.get(TableId::ChapterCacheMeta, &key)? {
            Some(raw) => serde_json::from_slice(&raw)
                .map(Some)
                .map_err(|e| format!("章节缓存元数据无法解析（{key}）：{e}")),
            None => Ok(None),
        }
    }

    /// Caches one chapter with the default caps.
    pub fn chapter_cache_write(
        &self,
        book_id: &str,
        chapter_id: &str,
        title: &str,
        text: &str,
        pinned: bool,
        now_us: i64,
    ) -> Result<(), String> {
        self.chapter_cache_write_with_limits(
            book_id,
            chapter_id,
            title,
            text,
            pinned,
            CHAPTER_CACHE_MAX_ENTRIES,
            CHAPTER_CACHE_MAX_BYTES,
            now_us,
        )
    }

    /// Caches one chapter and trims the unpinned budget, all in one write
    /// transaction.
    ///
    /// Rejects the chapter when its UTF-8 body alone exceeds `max_bytes`.
    /// `pinned` is sticky: caching a chapter that is already pinned keeps it
    /// pinned, and pinned chapters are never evicted.
    #[allow(clippy::too_many_arguments)]
    pub fn chapter_cache_write_with_limits(
        &self,
        book_id: &str,
        chapter_id: &str,
        title: &str,
        text: &str,
        pinned: bool,
        max_entries: usize,
        max_bytes: u64,
        now_us: i64,
    ) -> Result<(), String> {
        if book_id.trim().is_empty() || chapter_id.trim().is_empty() || text.trim().is_empty() {
            return Ok(());
        }
        let text_bytes = text.as_bytes();
        let bytes = text_bytes.len() as u64;
        if bytes > max_bytes {
            return Err(format!(
                "章节正文 {bytes} 字节超过缓存容量上限 {max_bytes} 字节"
            ));
        }
        let storage_key = chapter_cache_key(book_id, chapter_id);

        let tx = self.begin_write()?;
        {
            // 1. body
            {
                let body_blob = encrypt_value(
                    self.key_ref(),
                    TableId::ChapterCacheBody.name(),
                    &storage_key,
                    text_bytes,
                )?;
                let mut bodies = tx
                    .open_table(CHAPTER_CACHE_BODY)
                    .map_err(|e| format!("打开 chapter_cache_body 表失败：{e}"))?;
                bodies
                    .insert(storage_key.as_str(), body_blob.as_slice())
                    .map_err(|e| format!("写入章节缓存正文失败：{e}"))?;
            }
            // 2. metadata (pinned is sticky)
            {
                let mut metas = tx
                    .open_table(CHAPTER_CACHE_META)
                    .map_err(|e| format!("打开 chapter_cache_meta 表失败：{e}"))?;
                let prev_pinned = {
                    let guard = metas
                        .get(storage_key.as_str())
                        .map_err(|e| format!("读取章节缓存元数据失败：{e}"))?;
                    match guard {
                        Some(guard) => decrypt_value(
                            self.key_ref(),
                            TableId::ChapterCacheMeta.name(),
                            &storage_key,
                            guard.value(),
                        )
                        .ok()
                        .and_then(|raw| serde_json::from_slice::<CachedChapterMeta>(&raw).ok())
                        .map(|meta| meta.pinned)
                        .unwrap_or(false),
                        None => false,
                    }
                };
                let meta = CachedChapterMeta {
                    book_id: book_id.to_string(),
                    chapter_id: chapter_id.to_string(),
                    title: title.to_string(),
                    bytes,
                    accessed_at_us: now_us,
                    pinned: pinned || prev_pinned,
                };
                let payload = serde_json::to_vec(&meta)
                    .map_err(|e| format!("序列化章节缓存元数据失败：{e}"))?;
                let blob = encrypt_value(
                    self.key_ref(),
                    TableId::ChapterCacheMeta.name(),
                    &storage_key,
                    &payload,
                )?;
                metas
                    .insert(storage_key.as_str(), blob.as_slice())
                    .map_err(|e| format!("写入章节缓存元数据失败：{e}"))?;
            }

            // 3. eviction: only unpinned chapters of books without pinned
            //    chapters compete for the budget.
            let rows = self.tx_scan_decrypted(&tx, TableId::ChapterCacheMeta)?;
            let parsed: Vec<(String, CachedChapterMeta)> = rows
                .into_iter()
                .filter_map(|(key, raw)| {
                    serde_json::from_slice::<CachedChapterMeta>(&raw)
                        .ok()
                        .map(|meta| (key, meta))
                })
                .collect();
            let pinned_books: HashSet<String> = parsed
                .iter()
                .filter(|(_, meta)| meta.pinned)
                .map(|(_, meta)| meta.book_id.clone())
                .collect();
            let mut budget: Vec<&(String, CachedChapterMeta)> = parsed
                .iter()
                .filter(|(_, meta)| !pinned_books.contains(&meta.book_id))
                .collect();
            budget.sort_by(|a, b| {
                a.1.accessed_at_us
                    .cmp(&b.1.accessed_at_us)
                    .then_with(|| a.0.cmp(&b.0))
            });

            let mut count = budget.len() as u64;
            let mut total_bytes: u64 = budget.iter().map(|(_, meta)| meta.bytes).sum();
            let over_budget = count > max_entries as u64 || total_bytes > max_bytes;
            let mut victims: Vec<String> = Vec::new();
            if over_budget {
                // Pass 1: everything except the book we just wrote.
                // Pass 2: the just-written book too, if still over budget.
                for include_keep_book in [false, true] {
                    for (key, meta) in budget.iter() {
                        if count <= max_entries as u64 && total_bytes <= max_bytes {
                            break;
                        }
                        if key == &storage_key {
                            continue;
                        }
                        if !include_keep_book && meta.book_id == book_id {
                            continue;
                        }
                        victims.push(key.clone());
                        count = count.saturating_sub(1);
                        total_bytes = total_bytes.saturating_sub(meta.bytes);
                    }
                    if count <= max_entries as u64 && total_bytes <= max_bytes {
                        break;
                    }
                }
            }
            if !victims.is_empty() {
                remove_keys(&tx, TableId::ChapterCacheMeta, &victims)?;
                remove_keys(&tx, TableId::ChapterCacheBody, &victims)?;
            }
        }
        self.commit(tx)
    }

    /// Reads a cached chapter and refreshes its `accessed_at_us` at most once
    /// per [`CHAPTER_CACHE_ACCESS_REFRESH_US`].
    pub fn chapter_cache_read(
        &self,
        book_id: &str,
        chapter_id: &str,
        now_us: i64,
    ) -> Result<Option<String>, String> {
        let storage_key = chapter_cache_key(book_id, chapter_id);
        let read = self.begin_read()?;

        let body_blob = match read.open_table(CHAPTER_CACHE_BODY) {
            Ok(bodies) => {
                let guard = bodies
                    .get(storage_key.as_str())
                    .map_err(|e| format!("读取章节缓存正文失败：{e}"))?;
                guard.map(|guard| guard.value().to_vec())
            }
            Err(redb::TableError::TableDoesNotExist(_)) => None,
            Err(e) => return Err(format!("打开 chapter_cache_body 表失败：{e}")),
        };
        if body_blob.is_none() {
            return Ok(None);
        }
        let meta_blob = match read.open_table(CHAPTER_CACHE_META) {
            Ok(metas) => {
                let guard = metas
                    .get(storage_key.as_str())
                    .map_err(|e| format!("读取章节缓存元数据失败：{e}"))?;
                guard.map(|guard| guard.value().to_vec())
            }
            Err(redb::TableError::TableDoesNotExist(_)) => None,
            Err(e) => return Err(format!("打开 chapter_cache_meta 表失败：{e}")),
        };
        drop(read);

        let body_blob = body_blob.expect("checked above");
        let raw = decrypt_value(
            self.key_ref(),
            TableId::ChapterCacheBody.name(),
            &storage_key,
            &body_blob,
        )?;
        let text = String::from_utf8(raw)
            .map_err(|e| format!("章节缓存正文不是合法 UTF-8（{storage_key}）：{e}"))?;
        if text.trim().is_empty() {
            return Ok(None);
        }

        if let Some(meta_blob) = meta_blob {
            if let Ok(raw_meta) = decrypt_value(
                self.key_ref(),
                TableId::ChapterCacheMeta.name(),
                &storage_key,
                &meta_blob,
            ) {
                if let Ok(meta) = serde_json::from_slice::<CachedChapterMeta>(&raw_meta) {
                    if !meta.pinned
                        && now_us.saturating_sub(meta.accessed_at_us)
                            >= CHAPTER_CACHE_ACCESS_REFRESH_US
                    {
                        self.chapter_cache_touch(&storage_key, &meta, now_us)?;
                    }
                }
            }
        }
        Ok(Some(text))
    }

    /// Rewrites only `accessed_at_us` of one unpinned metadata row.
    fn chapter_cache_touch(
        &self,
        storage_key: &str,
        meta: &CachedChapterMeta,
        now_us: i64,
    ) -> Result<(), String> {
        let mut updated = meta.clone();
        updated.accessed_at_us = now_us;
        let payload =
            serde_json::to_vec(&updated).map_err(|e| format!("序列化章节缓存元数据失败：{e}"))?;
        let blob = encrypt_value(
            self.key_ref(),
            TableId::ChapterCacheMeta.name(),
            storage_key,
            &payload,
        )?;
        let tx = self.begin_write()?;
        {
            let mut metas = tx
                .open_table(CHAPTER_CACHE_META)
                .map_err(|e| format!("打开 chapter_cache_meta 表失败：{e}"))?;
            if metas
                .get(storage_key)
                .map_err(|e| format!("读取章节缓存元数据失败：{e}"))?
                .is_some()
            {
                metas
                    .insert(storage_key, blob.as_slice())
                    .map_err(|e| format!("更新章节缓存访问时间失败：{e}"))?;
            }
        }
        self.commit(tx)
    }

    /// Chapter ids cached for `book_id`, in key order.
    pub fn chapter_cache_ids(&self, book_id: &str) -> Result<Vec<String>, String> {
        let prefix = format!("{book_id}{SEP}");
        let rows = self.scan_json::<CachedChapterMeta>(TableId::ChapterCacheMeta, &prefix)?;
        let mut ids: Vec<String> = rows.into_iter().map(|(_, meta)| meta.chapter_id).collect();
        ids.sort();
        Ok(ids)
    }

    /// Stores the catalogue JSON of one book.
    pub fn chapter_cache_save_book(&self, book_id: &str, catalog_json: &str) -> Result<(), String> {
        if book_id.trim().is_empty() {
            return Err("章节目录缺少 bookId".to_string());
        }
        self.put(TableId::ChapterCacheBooks, book_id, catalog_json.as_bytes())
    }

    /// Loads the catalogue JSON of one book.
    pub fn chapter_cache_load_book(&self, book_id: &str) -> Result<Option<String>, String> {
        match self.get(TableId::ChapterCacheBooks, book_id)? {
            Some(raw) => String::from_utf8(raw)
                .map(Some)
                .map_err(|e| format!("章节目录不是合法 UTF-8（{book_id}）：{e}")),
            None => Ok(None),
        }
    }

    /// Drops every cached chapter and the catalogue of one book; returns how
    /// many chapters were removed.
    pub fn chapter_cache_delete_book(&self, book_id: &str) -> Result<u32, String> {
        let keys = self.chapter_cache_keys(book_id)?;
        let tx = self.begin_write()?;
        let mut removed = 0u32;
        {
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &keys)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &keys)?;
            remove_keys(&tx, TableId::ChapterCacheBooks, &[book_id.to_string()])?;
        }
        self.commit(tx)?;
        Ok(removed)
    }

    fn chapter_cache_keys(&self, book_id: &str) -> Result<Vec<String>, String> {
        let prefix = format!("{book_id}{SEP}");
        Ok(self
            .list_prefix(TableId::ChapterCacheMeta, &prefix)?
            .into_iter()
            .map(|(key, _)| key)
            .collect())
    }

    /// Counters over the whole cache (pinned chapters included).
    pub fn chapter_cache_stats(&self) -> Result<ChapterCacheStats, String> {
        let mut stats = ChapterCacheStats::default();
        let mut books: HashSet<String> = HashSet::new();
        for (_, raw) in self.list_prefix(TableId::ChapterCacheMeta, "")? {
            let meta: CachedChapterMeta =
                serde_json::from_slice(&raw).map_err(|e| format!("章节缓存元数据无法解析：{e}"))?;
            stats.chapter_count += 1;
            stats.byte_count += meta.bytes;
            books.insert(meta.book_id);
        }
        stats.book_count = books.len() as u64;
        Ok(stats)
    }

    /// Clears the cache. With `include_pinned == false` pinned chapters and the
    /// book catalogues survive; returns how many chapters were dropped.
    pub fn chapter_cache_clear(&self, include_pinned: bool) -> Result<u32, String> {
        let tx = self.begin_write()?;
        let mut removed = 0u32;
        if include_pinned {
            let meta_keys = all_keys(&tx, TableId::ChapterCacheMeta)?;
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &meta_keys)?;
            let body_keys = all_keys(&tx, TableId::ChapterCacheBody)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &body_keys)?;
            let book_keys = all_keys(&tx, TableId::ChapterCacheBooks)?;
            remove_keys(&tx, TableId::ChapterCacheBooks, &book_keys)?;
        } else {
            let rows = self.tx_scan_decrypted(&tx, TableId::ChapterCacheMeta)?;
            let mut doomed: Vec<String> = Vec::new();
            for (key, raw) in rows {
                if let Ok(meta) = serde_json::from_slice::<CachedChapterMeta>(&raw) {
                    if !meta.pinned {
                        doomed.push(key);
                    }
                }
            }
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &doomed)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &doomed)?;
        }
        self.commit(tx)?;
        Ok(removed)
    }
}
