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

use std::collections::{HashMap, HashSet};

use redb::{ReadableTable, WriteTransaction};
use serde::{Deserialize, Serialize};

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

/// One new chapter submitted through [`EncryptedStore::chapter_cache_try_write_batch`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChapterCacheBatchEntry {
    pub chapter_id: String,
    pub title: String,
    pub text: String,
}

/// Summary row for one book present in the chapter cache or saved catalogues.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChapterCacheBookSummary {
    pub book_id: String,
    pub chapter_count: u64,
    pub byte_count: u64,
    pub last_accessed_us: i64,
    pub has_pinned: bool,
    pub catalog_json: Option<String>,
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

#[derive(Debug, Clone)]
pub(crate) struct IndexedChapterMeta {
    pub(crate) book_id: String,
    pub(crate) chapter_id: String,
    pub(crate) bytes: u64,
    pub(crate) accessed_at_us: i64,
    pub(crate) pinned: bool,
}

/// In-memory summary of `chapter_cache_meta` avoiding O(N) decryption and
/// JSON deserialization on cache writes, reads, and stats queries.
#[derive(Debug, Default)]
pub(crate) struct ChapterCacheIndex {
    entries: HashMap<String, IndexedChapterMeta>,
    pinned_count_by_book: HashMap<String, usize>,
    book_chapter_count: HashMap<String, usize>,
    book_total_bytes: HashMap<String, u64>,
    total_bytes: u64,
    unpinned_budget_count: usize,
    unpinned_budget_bytes: u64,
}

impl ChapterCacheIndex {
    fn from_store(store: &EncryptedStore) -> Result<Self, String> {
        let mut idx = Self::default();
        for (key, raw) in store.list_prefix(TableId::ChapterCacheMeta, "")? {
            if let Ok(meta) = serde_json::from_slice::<CachedChapterMeta>(&raw) {
                idx.upsert(
                    key,
                    IndexedChapterMeta {
                        book_id: meta.book_id,
                        chapter_id: meta.chapter_id,
                        bytes: meta.bytes,
                        accessed_at_us: meta.accessed_at_us,
                        pinned: meta.pinned,
                    },
                );
            }
        }
        Ok(idx)
    }

    fn is_book_pinned(&self, book_id: &str) -> bool {
        self.pinned_count_by_book.get(book_id).copied().unwrap_or(0) > 0
    }

    fn remove_entry(&mut self, storage_key: &str) {
        let Some(old) = self.entries.remove(storage_key) else {
            return;
        };
        let was_pinned_book = self.is_book_pinned(&old.book_id);
        self.total_bytes = self.total_bytes.saturating_sub(old.bytes);

        if let Some(cnt) = self.book_chapter_count.get_mut(&old.book_id) {
            *cnt = cnt.saturating_sub(1);
            if *cnt == 0 {
                self.book_chapter_count.remove(&old.book_id);
            }
        }
        if let Some(b) = self.book_total_bytes.get_mut(&old.book_id) {
            *b = b.saturating_sub(old.bytes);
            if *b == 0 {
                self.book_total_bytes.remove(&old.book_id);
            }
        }

        if old.pinned {
            if let Some(pcnt) = self.pinned_count_by_book.get_mut(&old.book_id) {
                *pcnt = pcnt.saturating_sub(1);
                if *pcnt == 0 {
                    self.pinned_count_by_book.remove(&old.book_id);
                    // Remaining chapters of this book now compete for the unpinned budget.
                    let rem_cnt = self
                        .book_chapter_count
                        .get(&old.book_id)
                        .copied()
                        .unwrap_or(0);
                    let rem_bytes = self
                        .book_total_bytes
                        .get(&old.book_id)
                        .copied()
                        .unwrap_or(0);
                    self.unpinned_budget_count += rem_cnt;
                    self.unpinned_budget_bytes += rem_bytes;
                }
            }
        } else if !was_pinned_book {
            self.unpinned_budget_count = self.unpinned_budget_count.saturating_sub(1);
            self.unpinned_budget_bytes = self.unpinned_budget_bytes.saturating_sub(old.bytes);
        }
    }

    fn upsert(&mut self, storage_key: String, entry: IndexedChapterMeta) {
        self.remove_entry(&storage_key);
        let was_pinned_book = self.is_book_pinned(&entry.book_id);
        let book_id = entry.book_id.clone();
        let bytes = entry.bytes;
        let pinned = entry.pinned;
        self.total_bytes += bytes;
        *self.book_chapter_count.entry(book_id.clone()).or_insert(0) += 1;
        *self.book_total_bytes.entry(book_id.clone()).or_insert(0) += bytes;

        if pinned {
            if !was_pinned_book {
                // Subtract all previously unpinned chapters of this book from budget.
                let prev_cnt = self
                    .book_chapter_count
                    .get(&book_id)
                    .copied()
                    .unwrap_or(1)
                    .saturating_sub(1);
                let prev_bytes = self
                    .book_total_bytes
                    .get(&book_id)
                    .copied()
                    .unwrap_or(bytes)
                    .saturating_sub(bytes);
                self.unpinned_budget_count = self.unpinned_budget_count.saturating_sub(prev_cnt);
                self.unpinned_budget_bytes = self.unpinned_budget_bytes.saturating_sub(prev_bytes);
            }
            *self.pinned_count_by_book.entry(book_id).or_insert(0) += 1;
        } else if !was_pinned_book {
            self.unpinned_budget_count += 1;
            self.unpinned_budget_bytes += bytes;
        }
        self.entries.insert(storage_key, entry);
    }

    fn stats(&self) -> ChapterCacheStats {
        ChapterCacheStats {
            chapter_count: self.entries.len() as u64,
            byte_count: self.total_bytes,
            book_count: self.book_chapter_count.len() as u64,
        }
    }
}

impl EncryptedStore {
    fn ensure_cache_index(&self) -> Result<(), String> {
        {
            let guard = self
                .cache_index
                .read()
                .map_err(|_| "章节缓存索引锁损坏".to_string())?;
            if guard.is_some() {
                return Ok(());
            }
        }
        let built = ChapterCacheIndex::from_store(self)?;
        let mut guard = self
            .cache_index
            .write()
            .map_err(|_| "章节缓存索引锁损坏".to_string())?;
        if guard.is_none() {
            *guard = Some(built);
        }
        Ok(())
    }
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
        let body_blob = self.cipher_ref().encrypt(
            TableId::ChapterCacheBody.name(),
            &storage_key,
            text_bytes,
        )?;

        let _gate = self
            .cache_write_gate
            .lock()
            .map_err(|_| "章节缓存写锁损坏".to_string())?;
        self.ensure_cache_index()?;

        let (is_pinned, victims) = {
            let guard = self
                .cache_index
                .read()
                .map_err(|_| "章节缓存索引锁损坏".to_string())?;
            let idx = guard.as_ref().expect("populated above");
            let prev = idx.entries.get(&storage_key);
            let is_pinned = pinned || prev.map(|e| e.pinned).unwrap_or(false);

            let victims = if is_pinned {
                Vec::new()
            } else {
                let target_book_pinned = idx.is_book_pinned(book_id);
                let (mut sim_count, mut sim_bytes) = if target_book_pinned {
                    (idx.unpinned_budget_count, idx.unpinned_budget_bytes)
                } else if let Some(old) = prev {
                    (
                        idx.unpinned_budget_count,
                        idx.unpinned_budget_bytes
                            .saturating_sub(old.bytes)
                            .saturating_add(bytes),
                    )
                } else {
                    (
                        idx.unpinned_budget_count.saturating_add(1),
                        idx.unpinned_budget_bytes.saturating_add(bytes),
                    )
                };

                if sim_count > max_entries || sim_bytes > max_bytes {
                    let mut budget: Vec<(&str, &str, i64, u64)> = idx
                        .entries
                        .iter()
                        .filter(|(_, e)| !idx.is_book_pinned(&e.book_id))
                        .map(|(k, e)| {
                            if k == &storage_key {
                                (k.as_str(), book_id, now_us, bytes)
                            } else {
                                (k.as_str(), e.book_id.as_str(), e.accessed_at_us, e.bytes)
                            }
                        })
                        .collect();
                    if prev.is_none() && !target_book_pinned {
                        budget.push((storage_key.as_str(), book_id, now_us, bytes));
                    }
                    // Visit each entry once, keeping the active book and finally the new chapter.
                    budget.sort_unstable_by_key(|&(k, b, accessed_at_us, _)| {
                        (k == storage_key.as_str(), b == book_id, accessed_at_us, k)
                    });
                    let mut doomed = Vec::new();
                    for (k, _, _, entry_bytes) in budget {
                        if sim_count <= max_entries && sim_bytes <= max_bytes {
                            break;
                        }
                        doomed.push(k.to_string());
                        sim_count -= 1;
                        sim_bytes -= entry_bytes;
                    }
                    doomed
                } else {
                    Vec::new()
                }
            };
            (is_pinned, victims)
        };

        let meta = CachedChapterMeta {
            book_id: book_id.to_string(),
            chapter_id: chapter_id.to_string(),
            title: title.to_string(),
            bytes,
            accessed_at_us: now_us,
            pinned: is_pinned,
        };
        let payload =
            serde_json::to_vec(&meta).map_err(|e| format!("序列化章节缓存元数据失败：{e}"))?;
        let meta_blob =
            self.cipher_ref()
                .encrypt(TableId::ChapterCacheMeta.name(), &storage_key, &payload)?;

        let tx = self.begin_write()?;
        {
            {
                let mut bodies = tx
                    .open_table(CHAPTER_CACHE_BODY)
                    .map_err(|e| format!("打开 chapter_cache_body 表失败：{e}"))?;
                bodies
                    .insert(storage_key.as_str(), body_blob.as_slice())
                    .map_err(|e| format!("写入章节缓存正文失败：{e}"))?;
            }
            {
                let mut metas = tx
                    .open_table(CHAPTER_CACHE_META)
                    .map_err(|e| format!("打开 chapter_cache_meta 表失败：{e}"))?;
                metas
                    .insert(storage_key.as_str(), meta_blob.as_slice())
                    .map_err(|e| format!("写入章节缓存元数据失败：{e}"))?;
            }
            if !victims.is_empty() {
                remove_keys(&tx, TableId::ChapterCacheMeta, &victims)?;
                remove_keys(&tx, TableId::ChapterCacheBody, &victims)?;
            }
        }
        self.commit(tx)?;

        if let Ok(mut guard) = self.cache_index.write() {
            if let Some(idx) = guard.as_mut() {
                idx.upsert(
                    storage_key,
                    IndexedChapterMeta {
                        book_id: meta.book_id,
                        chapter_id: meta.chapter_id,
                        bytes: meta.bytes,
                        accessed_at_us: meta.accessed_at_us,
                        pinned: meta.pinned,
                    },
                );
                for victim in &victims {
                    idx.remove_entry(victim);
                }
            }
        }
        Ok(())
    }

    /// Atomically commits fresh pinned chapters for `book_id` in one `redb`
    /// write transaction.
    ///
    /// Returns `Ok(false)` without touching the database when the book has no
    /// saved catalogue, any entry is blank/duplicate/oversized, or any chapter
    /// is already cached — letting the caller re-read and merge per chapter.
    pub fn chapter_cache_try_write_batch(
        &self,
        book_id: &str,
        entries: &[ChapterCacheBatchEntry],
        max_bytes: u64,
        now_us: i64,
    ) -> Result<bool, String> {
        if book_id.trim().is_empty() || entries.is_empty() {
            return Ok(false);
        }

        let _gate = self
            .cache_write_gate
            .lock()
            .map_err(|_| "章节缓存写锁损坏".to_string())?;
        self.ensure_cache_index()?;

        if self.get(TableId::ChapterCacheBooks, book_id)?.is_none() {
            return Ok(false);
        }

        let mut seen_ids = HashSet::with_capacity(entries.len());
        {
            let guard = self
                .cache_index
                .read()
                .map_err(|_| "章节缓存索引锁损坏".to_string())?;
            let idx = guard.as_ref().expect("populated above");
            for entry in entries {
                if entry.chapter_id.trim().is_empty()
                    || entry.text.trim().is_empty()
                    || !seen_ids.insert(entry.chapter_id.as_str())
                {
                    return Ok(false);
                }
                let bytes = entry.text.len() as u64;
                if bytes > max_bytes {
                    return Ok(false);
                }
                let storage_key = chapter_cache_key(book_id, &entry.chapter_id);
                if idx.entries.contains_key(&storage_key) {
                    return Ok(false);
                }
            }
        }

        // Encrypt every body and metadata row before opening the write tx.
        let mut prepared = Vec::with_capacity(entries.len());
        for (i, entry) in entries.iter().enumerate() {
            let storage_key = chapter_cache_key(book_id, &entry.chapter_id);
            let text_bytes = entry.text.as_bytes();
            let bytes = text_bytes.len() as u64;
            let body_blob = self.cipher_ref().encrypt(
                TableId::ChapterCacheBody.name(),
                &storage_key,
                text_bytes,
            )?;
            let meta = CachedChapterMeta {
                book_id: book_id.to_string(),
                chapter_id: entry.chapter_id.clone(),
                title: entry.title.clone(),
                bytes,
                accessed_at_us: now_us.saturating_add(i as i64),
                pinned: true,
            };
            let payload =
                serde_json::to_vec(&meta).map_err(|e| format!("序列化章节缓存元数据失败：{e}"))?;
            let meta_blob = self.cipher_ref().encrypt(
                TableId::ChapterCacheMeta.name(),
                &storage_key,
                &payload,
            )?;
            prepared.push((storage_key, meta, meta_blob, body_blob));
        }

        let tx = self.begin_write()?;
        {
            {
                let mut bodies = tx
                    .open_table(CHAPTER_CACHE_BODY)
                    .map_err(|e| format!("打开 chapter_cache_body 表失败：{e}"))?;
                for (storage_key, _, _, body_blob) in &prepared {
                    bodies
                        .insert(storage_key.as_str(), body_blob.as_slice())
                        .map_err(|e| format!("写入章节缓存正文失败：{e}"))?;
                }
            }
            {
                let mut metas = tx
                    .open_table(CHAPTER_CACHE_META)
                    .map_err(|e| format!("打开 chapter_cache_meta 表失败：{e}"))?;
                for (storage_key, _, meta_blob, _) in &prepared {
                    metas
                        .insert(storage_key.as_str(), meta_blob.as_slice())
                        .map_err(|e| format!("写入章节缓存元数据失败：{e}"))?;
                }
            }
        }
        self.commit(tx)?;

        if let Ok(mut guard) = self.cache_index.write() {
            if let Some(idx) = guard.as_mut() {
                for (storage_key, meta, _, _) in prepared {
                    idx.upsert(
                        storage_key,
                        IndexedChapterMeta {
                            book_id: meta.book_id,
                            chapter_id: meta.chapter_id,
                            bytes: meta.bytes,
                            accessed_at_us: meta.accessed_at_us,
                            pinned: meta.pinned,
                        },
                    );
                }
            }
        }
        Ok(true)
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

        // If the in-memory index already shows this entry is pinned or recently
        // accessed, we skip opening/decrypting/JSON-parsing chapter_cache_meta.
        let known_skip_meta = self
            .cache_index
            .read()
            .ok()
            .and_then(|guard| {
                guard.as_ref().and_then(|idx| {
                    idx.entries.get(&storage_key).map(|entry| {
                        entry.pinned
                            || now_us.saturating_sub(entry.accessed_at_us)
                                < CHAPTER_CACHE_ACCESS_REFRESH_US
                    })
                })
            })
            .unwrap_or(false);

        let read = self.begin_read()?;
        let body_plain = match read.open_table(CHAPTER_CACHE_BODY) {
            Ok(bodies) => {
                let guard = bodies
                    .get(storage_key.as_str())
                    .map_err(|e| format!("读取章节缓存正文失败：{e}"))?;
                let Some(guard) = guard else {
                    return Ok(None);
                };
                self.cipher_ref().decrypt(
                    TableId::ChapterCacheBody.name(),
                    &storage_key,
                    guard.value(),
                )?
            }
            Err(redb::TableError::TableDoesNotExist(_)) => return Ok(None),
            Err(e) => return Err(format!("打开 chapter_cache_body 表失败：{e}")),
        };
        let text = String::from_utf8(body_plain)
            .map_err(|e| format!("章节缓存正文不是合法 UTF-8（{storage_key}）：{e}"))?;
        if text.trim().is_empty() {
            return Ok(None);
        }

        if known_skip_meta {
            return Ok(Some(text));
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

        if let Some(meta_blob) = meta_blob {
            if let Ok(raw_meta) = self.cipher_ref().decrypt(
                TableId::ChapterCacheMeta.name(),
                &storage_key,
                &meta_blob,
            ) {
                if let Ok(meta) = serde_json::from_slice::<CachedChapterMeta>(&raw_meta) {
                    if !meta.pinned
                        && now_us.saturating_sub(meta.accessed_at_us)
                            >= CHAPTER_CACHE_ACCESS_REFRESH_US
                    {
                        if let Err(error) =
                            self.chapter_cache_touch(&storage_key, &meta_blob, &meta, now_us)
                        {
                            eprintln!("刷新章节缓存访问时间失败：{error}");
                        }
                    }
                }
            }
        }
        Ok(Some(text))
    }

    /// Rewrites only `accessed_at_us` of one unpinned metadata row.
    pub(super) fn chapter_cache_touch(
        &self,
        storage_key: &str,
        expected_blob: &[u8],
        meta: &CachedChapterMeta,
        now_us: i64,
    ) -> Result<(), String> {
        let mut updated = meta.clone();
        updated.accessed_at_us = now_us;
        let payload =
            serde_json::to_vec(&updated).map_err(|e| format!("序列化章节缓存元数据失败：{e}"))?;
        let blob =
            self.cipher_ref()
                .encrypt(TableId::ChapterCacheMeta.name(), storage_key, &payload)?;
        let _gate = self
            .cache_write_gate
            .lock()
            .map_err(|_| "章节缓存写锁损坏".to_string())?;
        let tx = self.begin_write()?;
        let mut wrote = false;
        {
            let mut metas = tx
                .open_table(CHAPTER_CACHE_META)
                .map_err(|e| format!("打开 chapter_cache_meta 表失败：{e}"))?;
            // A concurrent download or rewrite must win over this stale read.
            if metas
                .get(storage_key)
                .map_err(|e| format!("读取章节缓存元数据失败：{e}"))?
                .is_some_and(|row| row.value() == expected_blob)
            {
                metas
                    .insert(storage_key, blob.as_slice())
                    .map_err(|e| format!("更新章节缓存访问时间失败：{e}"))?;
                wrote = true;
            }
        }
        self.commit(tx)?;
        if wrote {
            if let Ok(mut guard) = self.cache_index.write() {
                if let Some(idx) = guard.as_mut() {
                    if let Some(entry) = idx.entries.get_mut(storage_key) {
                        entry.accessed_at_us = now_us;
                    }
                }
            }
        }
        Ok(())
    }

    /// Chapter ids cached for `book_id`, in key order.
    pub fn chapter_cache_ids(&self, book_id: &str) -> Result<Vec<String>, String> {
        if let Ok(guard) = self.cache_index.read() {
            if let Some(idx) = guard.as_ref() {
                let mut ids: Vec<String> = idx
                    .entries
                    .values()
                    .filter(|e| e.book_id == book_id)
                    .map(|e| e.chapter_id.clone())
                    .collect();
                ids.sort();
                return Ok(ids);
            }
        }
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
        let _gate = self
            .cache_write_gate
            .lock()
            .map_err(|_| "章节缓存写锁损坏".to_string())?;
        let keys = self.chapter_cache_keys(book_id)?;
        let tx = self.begin_write()?;
        let mut removed = 0u32;
        {
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &keys)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &keys)?;
            remove_keys(&tx, TableId::ChapterCacheBooks, &[book_id.to_string()])?;
        }
        self.commit(tx)?;
        if let Ok(mut guard) = self.cache_index.write() {
            if let Some(idx) = guard.as_mut() {
                for key in &keys {
                    idx.remove_entry(key);
                }
            }
        }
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
        self.ensure_cache_index()?;
        let guard = self
            .cache_index
            .read()
            .map_err(|_| "章节缓存索引锁损坏".to_string())?;
        Ok(guard.as_ref().expect("populated above").stats())
    }

    /// Counters for a single book.
    pub fn chapter_cache_stats_for_book(&self, book_id: &str) -> Result<ChapterCacheStats, String> {
        let prefix = format!("{book_id}{SEP}");
        let entries: Vec<(String, CachedChapterMeta)> =
            self.scan_json(TableId::ChapterCacheMeta, &prefix)?;
        let chapter_count = entries.len() as u64;
        let mut byte_count = 0u64;
        for (_, meta) in entries {
            byte_count = byte_count.saturating_add(meta.bytes);
        }
        Ok(ChapterCacheStats {
            chapter_count,
            byte_count,
            book_count: u64::from(chapter_count > 0),
        })
    }

    /// Lists every cached book (plus saved-catalogue-only books) aggregated in Rust.
    pub fn chapter_cache_list_books(&self) -> Result<Vec<ChapterCacheBookSummary>, String> {
        let metas: Vec<(String, CachedChapterMeta)> =
            self.scan_json(TableId::ChapterCacheMeta, "")?;
        let catalogs = self.list_prefix(TableId::ChapterCacheBooks, "")?;
        let mut by_book: HashMap<String, ChapterCacheBookSummary> = HashMap::new();
        for (_, meta) in metas {
            let entry =
                by_book
                    .entry(meta.book_id.clone())
                    .or_insert_with(|| ChapterCacheBookSummary {
                        book_id: meta.book_id,
                        chapter_count: 0,
                        byte_count: 0,
                        last_accessed_us: 0,
                        has_pinned: false,
                        catalog_json: None,
                    });
            entry.chapter_count += 1;
            entry.byte_count = entry.byte_count.saturating_add(meta.bytes);
            if meta.accessed_at_us > entry.last_accessed_us {
                entry.last_accessed_us = meta.accessed_at_us;
            }
            if meta.pinned {
                entry.has_pinned = true;
            }
        }
        for (book_id, raw) in catalogs {
            let text = String::from_utf8(raw).ok();
            let entry = by_book
                .entry(book_id.clone())
                .or_insert_with(|| ChapterCacheBookSummary {
                    book_id,
                    chapter_count: 0,
                    byte_count: 0,
                    last_accessed_us: 0,
                    has_pinned: false,
                    catalog_json: None,
                });
            entry.catalog_json = text;
        }
        let mut list: Vec<ChapterCacheBookSummary> = by_book.into_values().collect();
        list.sort_by(|a, b| {
            b.last_accessed_us
                .cmp(&a.last_accessed_us)
                .then_with(|| a.book_id.cmp(&b.book_id))
        });
        Ok(list)
    }

    /// Clears the cache. With `include_pinned == false` pinned chapters and the
    /// book catalogues survive; returns how many chapters were dropped.
    pub fn chapter_cache_clear(&self, include_pinned: bool) -> Result<u32, String> {
        let _gate = self
            .cache_write_gate
            .lock()
            .map_err(|_| "章节缓存写锁损坏".to_string())?;
        if include_pinned {
            let tx = self.begin_write()?;
            let mut removed = 0u32;
            let meta_keys = all_keys(&tx, TableId::ChapterCacheMeta)?;
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &meta_keys)?;
            let body_keys = all_keys(&tx, TableId::ChapterCacheBody)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &body_keys)?;
            let book_keys = all_keys(&tx, TableId::ChapterCacheBooks)?;
            remove_keys(&tx, TableId::ChapterCacheBooks, &book_keys)?;
            self.commit(tx)?;
            if let Ok(mut guard) = self.cache_index.write() {
                if let Some(idx) = guard.as_mut() {
                    *idx = ChapterCacheIndex::default();
                }
            }
            return Ok(removed);
        }

        self.ensure_cache_index()?;
        let doomed: Vec<String> = {
            let guard = self
                .cache_index
                .read()
                .map_err(|_| "章节缓存索引锁损坏".to_string())?;
            guard
                .as_ref()
                .expect("populated above")
                .entries
                .iter()
                .filter(|(_, e)| !e.pinned)
                .map(|(k, _)| k.clone())
                .collect()
        };
        let tx = self.begin_write()?;
        let mut removed = 0u32;
        if !doomed.is_empty() {
            removed += remove_keys(&tx, TableId::ChapterCacheMeta, &doomed)?;
            remove_keys(&tx, TableId::ChapterCacheBody, &doomed)?;
        }
        self.commit(tx)?;
        if !doomed.is_empty() {
            if let Ok(mut guard) = self.cache_index.write() {
                if let Some(idx) = guard.as_mut() {
                    for key in &doomed {
                        idx.remove_entry(key);
                    }
                }
            }
        }
        Ok(removed)
    }
}
