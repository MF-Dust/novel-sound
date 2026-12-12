//! Indexed reader marks (划线 / 书签) stored in the encrypted store.
//!
//! Keys are composite and lexicographic so one chapter or one book is a single
//! prefix scan instead of a full-table decode (the legacy Hive boxes decoded
//! every value per query):
//!
//! * underline, paragraph: `"{book_id}\0{chapter_id}\0p\0{para_key}"`
//! * underline, range:     `"{book_id}\0{chapter_id}\0r\0{start:010}\0{end:010}"`
//! * bookmark:             `"{book_id}\0{chapter_id}\0{source_offset:010}"`

use redb::{ReadableTable, ReadableTableMetadata};
use serde::{Deserialize, Serialize};

use crate::crypto::encrypt_value;
use crate::db::{EncryptedStore, TableId, READER_BOOKMARKS, READER_UNDERLINES};

/// Default cap of saved underlines, matching `ReaderUnderlineStore.maxEntries`.
pub const UNDERLINE_MAX_ENTRIES: usize = 2000;
/// Default cap of saved bookmarks, matching `ReaderBookmarkStore.maxEntries`.
pub const BOOKMARK_MAX_ENTRIES: usize = 2000;

/// Byte separating the composite key segments.
const SEP: char = '\0';

/// Which kind of underline a record describes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum UnderlineKind {
    /// Whole paragraph marked (`p` keys, from `ReaderUnderline`).
    #[serde(rename = "p")]
    Paragraph,
    /// Character range marked (`r` keys, from `ReaderRangeUnderline`).
    #[serde(rename = "r")]
    Range,
}

impl UnderlineKind {
    /// Key tag used in the composite storage key.
    pub const fn tag(self) -> &'static str {
        match self {
            UnderlineKind::Paragraph => "p",
            UnderlineKind::Range => "r",
        }
    }

    const fn rank(self) -> u8 {
        match self {
            UnderlineKind::Paragraph => 0,
            UnderlineKind::Range => 1,
        }
    }
}

/// Key of a paragraph underline.
pub fn paragraph_underline_key(book_id: &str, chapter_id: &str, para_key: &str) -> String {
    format!("{book_id}{SEP}{chapter_id}{SEP}p{SEP}{para_key}")
}

/// Key of a ranged underline.
pub fn range_underline_key(book_id: &str, chapter_id: &str, start: i64, end: i64) -> String {
    format!("{book_id}{SEP}{chapter_id}{SEP}r{SEP}{start:010}{SEP}{end:010}")
}

/// One saved underline (`ReaderUnderline` or `ReaderRangeUnderline`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UnderlineRecord {
    pub book_id: String,
    pub chapter_id: String,
    pub kind: UnderlineKind,
    /// Upstream paragraph id, when the source carried one.
    pub para_index: Option<i64>,
    /// Ordinal of the paragraph inside the chapter.
    pub block_index: i64,
    /// Display offset where the range starts (0 for whole-paragraph marks).
    pub start: i64,
    /// Display offset where the range ends (0 for whole-paragraph marks).
    pub end: i64,
    pub text: String,
    pub created_at: i64,
}

impl UnderlineRecord {
    /// Paragraph identity: upstream id wins over the ordinal, because titles and
    /// pictures can shift the ordinal between parses (mirrors Dart).
    pub fn paragraph_underline_id(&self) -> i64 {
        match self.para_index {
            Some(index) => index,
            None => -(self.block_index + 1),
        }
    }

    /// `para_key` segment of the composite key.
    pub fn para_key(&self) -> String {
        self.paragraph_underline_id().to_string()
    }

    /// Composite storage key for this record.
    pub fn storage_key(&self) -> String {
        match self.kind {
            UnderlineKind::Paragraph => {
                paragraph_underline_key(&self.book_id, &self.chapter_id, &self.para_key())
            }
            UnderlineKind::Range => {
                range_underline_key(&self.book_id, &self.chapter_id, self.start, self.end)
            }
        }
    }

    /// Rejects records that could not be represented (mirrors the Dart
    /// `fromMap` guards so corrupt rows are never written).
    pub fn validate(&self) -> Result<(), String> {
        if self.book_id.trim().is_empty() {
            return Err("划线记录缺少 bookId".to_string());
        }
        if self.chapter_id.trim().is_empty() {
            return Err("划线记录缺少 chapterId".to_string());
        }
        if self.text.trim().is_empty() {
            return Err("划线记录缺少 text".to_string());
        }
        if self.block_index < 0 {
            return Err("划线记录的 blockIndex 不能为负数".to_string());
        }
        if self.kind == UnderlineKind::Range && self.end <= self.start {
            return Err("划线范围无效（end 必须大于 start）".to_string());
        }
        if self.kind == UnderlineKind::Paragraph && (self.start < 0 || self.end < 0) {
            return Err("划线偏移不能为负数".to_string());
        }
        if self.created_at < 0 {
            return Err("划线记录的 createdAt 不能为负数".to_string());
        }
        Ok(())
    }
}

/// Key of a bookmark (same content as `ReaderBookmark.key` in Dart).
pub fn bookmark_key(book_id: &str, chapter_id: &str, source_offset: i64) -> String {
    format!("{book_id}{SEP}{chapter_id}{SEP}{source_offset:010}")
}

/// One saved reading location (`ReaderBookmark`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct BookmarkRecord {
    pub book_id: String,
    pub chapter_id: String,
    pub title: String,
    pub text: String,
    /// Offset into the untransformed source chapter.
    pub source_offset: i64,
    pub created_at: i64,
}

impl BookmarkRecord {
    /// Composite storage key for this record.
    pub fn storage_key(&self) -> String {
        bookmark_key(&self.book_id, &self.chapter_id, self.source_offset)
    }

    /// Rejects positions the Dart store would refuse.
    pub fn validate(&self) -> Result<(), String> {
        if self.book_id.trim().is_empty() {
            return Err("书签记录缺少 bookId".to_string());
        }
        if self.chapter_id.trim().is_empty() {
            return Err("书签记录缺少 chapterId".to_string());
        }
        if self.source_offset < 0 {
            return Err("书签位置无效".to_string());
        }
        if self.created_at < 0 {
            return Err("书签记录的 createdAt 不能为负数".to_string());
        }
        Ok(())
    }
}

/// Paragraph marks first (by ordinal), then ranges (by start) — the order the
/// reader paints them in.
fn sort_positional(rows: &mut [(String, UnderlineRecord)]) {
    rows.sort_by(|a, b| {
        let (key_a, rec_a) = (&a.0, &a.1);
        let (key_b, rec_b) = (&b.0, &b.1);
        rec_a
            .kind
            .rank()
            .cmp(&rec_b.kind.rank())
            .then_with(|| match rec_a.kind {
                UnderlineKind::Paragraph => {
                    rec_a.block_index.cmp(&rec_b.block_index).then_with(|| {
                        rec_a
                            .paragraph_underline_id()
                            .cmp(&rec_b.paragraph_underline_id())
                    })
                }
                UnderlineKind::Range => rec_a
                    .start
                    .cmp(&rec_b.start)
                    .then_with(|| rec_a.end.cmp(&rec_b.end)),
            })
            .then_with(|| rec_a.created_at.cmp(&rec_b.created_at))
            .then_with(|| key_a.cmp(key_b))
    });
}

/// Newest first, ties broken by key ascending (mirrors Dart `loadAll`).
fn sort_newest_first<T>(rows: &mut [(String, T)], created_at: impl Fn(&T) -> i64) {
    rows.sort_by(|a, b| {
        created_at(&b.1)
            .cmp(&created_at(&a.1))
            .then_with(|| a.0.cmp(&b.0))
    });
}

impl EncryptedStore {
    // -- underlines -----------------------------------------------------

    /// All underlines of one chapter, in reading order.
    pub fn underline_load_chapter(
        &self,
        book_id: &str,
        chapter_id: &str,
    ) -> Result<Vec<UnderlineRecord>, String> {
        let prefix = format!("{book_id}{SEP}{chapter_id}{SEP}");
        let mut rows = self.scan_json::<UnderlineRecord>(TableId::ReaderUnderlines, &prefix)?;
        sort_positional(&mut rows);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// All underlines of one book (every chapter), in reading order.
    pub fn underline_load_book(&self, book_id: &str) -> Result<Vec<UnderlineRecord>, String> {
        let prefix = format!("{book_id}{SEP}");
        let mut rows = self.scan_json::<UnderlineRecord>(TableId::ReaderUnderlines, &prefix)?;
        sort_positional(&mut rows);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// Every saved underline, newest first.
    pub fn underline_load_all(&self) -> Result<Vec<UnderlineRecord>, String> {
        let mut rows = self.scan_json::<UnderlineRecord>(TableId::ReaderUnderlines, "")?;
        sort_newest_first(&mut rows, |record: &UnderlineRecord| record.created_at);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// Inserts/updates one underline with the default 2,000 entry cap.
    pub fn underline_save(&self, record: &UnderlineRecord) -> Result<(), String> {
        self.underline_save_with_limit(record, UNDERLINE_MAX_ENTRIES)
    }

    /// Inserts/updates one underline and evicts the oldest entries (by
    /// `created_at`) until at most `max_entries` remain — all in one atomic
    /// write transaction.
    pub fn underline_save_with_limit(
        &self,
        record: &UnderlineRecord,
        max_entries: usize,
    ) -> Result<(), String> {
        record.validate()?;
        let storage_key = record.storage_key();
        let payload = serde_json::to_vec(record).map_err(|e| format!("序列化划线记录失败：{e}"))?;
        let blob = encrypt_value(
            self.key_ref(),
            TableId::ReaderUnderlines.name(),
            &storage_key,
            &payload,
        )?;

        let tx = self.begin_write()?;
        {
            {
                let mut handle = tx
                    .open_table(READER_UNDERLINES)
                    .map_err(|e| format!("打开 reader_underlines 表失败：{e}"))?;
                handle
                    .insert(storage_key.as_str(), blob.as_slice())
                    .map_err(|e| format!("写入划线记录失败：{e}"))?;
            }

            let total = tx
                .open_table(READER_UNDERLINES)
                .map_err(|e| format!("打开 reader_underlines 表失败：{e}"))?
                .len()
                .map_err(|e| format!("统计划线数量失败：{e}"))? as usize;
            if total > max_entries {
                let rows = self.tx_scan_decrypted(&tx, TableId::ReaderUnderlines)?;
                let mut entries: Vec<(String, i64)> = rows
                    .into_iter()
                    .map(|(key, raw)| {
                        let created_at = serde_json::from_slice::<UnderlineRecord>(&raw)
                            .map(|record| record.created_at)
                            .unwrap_or(0);
                        (key, created_at)
                    })
                    .collect();
                entries.sort_by(|a, b| a.1.cmp(&b.1).then_with(|| a.0.cmp(&b.0)));
                let excess = total - max_entries;
                let doomed: Vec<String> = entries
                    .into_iter()
                    .take(excess)
                    .map(|(key, _)| key)
                    .collect();
                let mut handle = tx
                    .open_table(READER_UNDERLINES)
                    .map_err(|e| format!("打开 reader_underlines 表失败：{e}"))?;
                for key in doomed {
                    handle
                        .remove(key.as_str())
                        .map_err(|e| format!("删除最旧划线失败：{e}"))?;
                }
            }
        }
        self.commit(tx)
    }

    /// Deletes one underline by its composite storage key.
    pub fn underline_delete_by_key(&self, storage_key: &str) -> Result<bool, String> {
        self.delete(TableId::ReaderUnderlines, storage_key)
    }

    /// Deletes every underline of one chapter, returning the removed count.
    pub fn underline_delete_chapter(&self, book_id: &str, chapter_id: &str) -> Result<u32, String> {
        let prefix = format!("{book_id}{SEP}{chapter_id}{SEP}");
        self.delete_prefix(TableId::ReaderUnderlines, &prefix)
    }

    /// Drops every saved underline.
    pub fn underline_clear(&self) -> Result<(), String> {
        self.clear_table(TableId::ReaderUnderlines)
    }

    // -- bookmarks ------------------------------------------------------

    /// All bookmarks of one chapter, newest first.
    pub fn bookmark_load_chapter(
        &self,
        book_id: &str,
        chapter_id: &str,
    ) -> Result<Vec<BookmarkRecord>, String> {
        let prefix = format!("{book_id}{SEP}{chapter_id}{SEP}");
        let mut rows = self.scan_json::<BookmarkRecord>(TableId::ReaderBookmarks, &prefix)?;
        sort_newest_first(&mut rows, |record: &BookmarkRecord| record.created_at);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// All bookmarks of one book, newest first.
    pub fn bookmark_load_book(&self, book_id: &str) -> Result<Vec<BookmarkRecord>, String> {
        let prefix = format!("{book_id}{SEP}");
        let mut rows = self.scan_json::<BookmarkRecord>(TableId::ReaderBookmarks, &prefix)?;
        sort_newest_first(&mut rows, |record: &BookmarkRecord| record.created_at);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// Every saved bookmark, `created_at` descending with key-ascending ties.
    pub fn bookmark_load_all(&self) -> Result<Vec<BookmarkRecord>, String> {
        let mut rows = self.scan_json::<BookmarkRecord>(TableId::ReaderBookmarks, "")?;
        sort_newest_first(&mut rows, |record: &BookmarkRecord| record.created_at);
        Ok(rows.into_iter().map(|(_, record)| record).collect())
    }

    /// Inserts/updates one bookmark with the hard 2,000 entry cap.
    pub fn bookmark_save(&self, record: &BookmarkRecord) -> Result<(), String> {
        self.bookmark_save_with_limit(record, BOOKMARK_MAX_ENTRIES)
    }

    /// Inserts/updates one bookmark.
    ///
    /// Overwriting the same composite key (book + chapter + offset) is always
    /// allowed; inserting a *new* key while `max_entries` rows already exist is
    /// rejected, exactly like `ReaderBookmarkStore.add`.
    pub fn bookmark_save_with_limit(
        &self,
        record: &BookmarkRecord,
        max_entries: usize,
    ) -> Result<(), String> {
        record.validate()?;
        let storage_key = record.storage_key();
        let payload = serde_json::to_vec(record).map_err(|e| format!("序列化书签记录失败：{e}"))?;
        let blob = encrypt_value(
            self.key_ref(),
            TableId::ReaderBookmarks.name(),
            &storage_key,
            &payload,
        )?;

        let tx = self.begin_write()?;
        {
            let mut handle = tx
                .open_table(READER_BOOKMARKS)
                .map_err(|e| format!("打开 reader_bookmarks 表失败：{e}"))?;
            let existing = handle
                .get(storage_key.as_str())
                .map_err(|e| format!("读取书签失败：{e}"))?
                .is_some();
            if !existing {
                let count = handle.len().map_err(|e| format!("统计书签数量失败：{e}"))?;
                if count >= max_entries as u64 {
                    return Err(format!(
                        "书签已达 {max_entries} 条上限，请先删除不需要的书签"
                    ));
                }
            }
            handle
                .insert(storage_key.as_str(), blob.as_slice())
                .map_err(|e| format!("写入书签失败：{e}"))?;
        }
        self.commit(tx)
    }

    /// Deletes one bookmark, returning whether it existed.
    pub fn bookmark_delete(
        &self,
        book_id: &str,
        chapter_id: &str,
        source_offset: i64,
    ) -> Result<bool, String> {
        self.delete(
            TableId::ReaderBookmarks,
            &bookmark_key(book_id, chapter_id, source_offset),
        )
    }

    /// Drops every saved bookmark.
    pub fn bookmark_clear(&self) -> Result<(), String> {
        self.clear_table(TableId::ReaderBookmarks)
    }
}
