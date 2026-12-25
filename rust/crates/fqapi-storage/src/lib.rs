//! `fqapi-storage` — encrypted local storage for fqapp.
//!
//! Replaces the Hive boxes owned by `lib/services/encrypted_hive.dart`,
//! `reader_underline_store.dart`, `reader_bookmark_store.dart` and
//! `chapter_cache_store.dart` with one `redb` database whose rows are all
//! AES-256-GCM blobs bound to `"{table}\0{record_key}"` associated data.
//!
//! Design notes:
//!
//! * **Pure Rust**: `redb` + `aes-gcm` only — no C toolchain, no OpenSSL, so the
//!   Android/iOS cross builds stay reproducible.
//! * **Fail closed**: an unreadable database (key rotated, Keystore wiped) is
//!   never deleted. On Linux [`EncryptedStore::open`] returns `Err` and leaves
//!   every byte on disk untouched; elsewhere the file is renamed to
//!   `<path>.unreadable-<micros>` and kept for recovery.
//! * **Atomic migration**: legacy Hive entries and their `migrated:<store>`
//!   marker are written in a single `redb` write transaction, so a crash halfway
//!   can never mark a partial copy as done.
//! * **Indexed reader marks**: composite keys make "one chapter" / "one book"
//!   queries a prefix range scan instead of a full-table decode.

pub mod cache_sweep;
pub mod chapter_cache;
pub mod crypto;
pub mod db;
pub mod reader_marks;
pub mod stats;

pub use cache_sweep::enforce_image_cache_budget;

pub use chapter_cache::{
    chapter_cache_key, CachedChapterMeta, ChapterCacheBatchEntry, ChapterCacheBookSummary,
    ChapterCacheStats, CHAPTER_CACHE_ACCESS_REFRESH_US, CHAPTER_CACHE_MAX_BYTES,
    CHAPTER_CACHE_MAX_ENTRIES,
};
pub use crypto::{
    decrypt_value, encrypt_value, key_from_bytes, StorageKey, BLOB_VERSION, HEADER_LEN, KEY_LEN,
    MIN_BLOB_LEN, NONCE_LEN, TAG_LEN,
};
pub use db::{
    migration_marker_key, EncryptedStore, TableBatchOp, TableId, AUDIO_DOWNLOAD_BOOKS,
    AUDIO_DOWNLOAD_CHAPTERS, AUDIO_DOWNLOAD_KEYS, CANARY_KEY, CANARY_PLAINTEXT, CHAPTER_CACHE_BODY,
    CHAPTER_CACHE_BOOKS, CHAPTER_CACHE_META, DOWNLOAD_RESUME_JOURNAL, HISTORY, META,
    MIGRATION_MARKER, READER_BOOKMARKS, READER_UNDERLINES, READ_TIME, SHELF_GROUPS, SHELF_RECORDS,
    UI_CACHES,
};
pub use reader_marks::{
    bookmark_key, paragraph_underline_key, range_underline_key, BookmarkRecord, UnderlineKind,
    UnderlineRecord, BOOKMARK_MAX_ENTRIES, UNDERLINE_MAX_ENTRIES,
};

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};
    use std::time::{SystemTime, UNIX_EPOCH};

    use super::*;

    const TEST_KEY: [u8; KEY_LEN] = [0x5a; KEY_LEN];

    /// Self-cleaning scratch directory (no `tempfile` dependency needed).
    struct TempDir {
        path: PathBuf,
    }

    impl TempDir {
        fn new(tag: &str) -> Self {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|elapsed| elapsed.as_nanos())
                .unwrap_or(0);
            let mut path = std::env::temp_dir();
            path.push(format!(
                "fqapi-storage-{tag}-{}-{nanos}",
                std::process::id()
            ));
            std::fs::create_dir_all(&path).expect("create temp dir");
            Self { path }
        }

        fn db(&self) -> PathBuf {
            self.path.join("fqapi.redb")
        }

        /// Quarantined siblings of the database (`*.unreadable-*`).
        fn unreadable(&self) -> Vec<PathBuf> {
            let mut found = Vec::new();
            if let Ok(entries) = std::fs::read_dir(&self.path) {
                for entry in entries.flatten() {
                    if entry.file_name().to_string_lossy().contains(".unreadable-") {
                        found.push(entry.path());
                    }
                }
            }
            found
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.path);
        }
    }

    fn open_store(path: &Path, key: &[u8; KEY_LEN], allow_quarantine: bool) -> EncryptedStore {
        EncryptedStore::open(path, key, allow_quarantine).expect("open encrypted store")
    }

    // -- 1. crypto ------------------------------------------------------

    #[test]
    fn aes_gcm_rejects_cross_table_key_and_tamper() {
        let key = [0x11u8; KEY_LEN];
        let record_key = concat!("book\0ch\0p\0", "7");
        let other_record_key = concat!("book\0ch\0p\0", "8");
        let blob = encrypt_value(&key, "reader_underlines", record_key, "段落".as_bytes())
            .expect("encrypt");
        assert_eq!(blob[0], BLOB_VERSION);
        assert_eq!(blob.len(), HEADER_LEN + "段落".len() + TAG_LEN);
        assert_eq!(
            decrypt_value(&key, "reader_underlines", record_key, &blob).expect("decrypt"),
            "段落".as_bytes()
        );

        // AAD binds the blob to its table and record key.
        assert!(decrypt_value(&key, "reader_bookmarks", record_key, &blob).is_err());
        assert!(decrypt_value(&key, "reader_underlines", other_record_key, &blob).is_err());
        // Wrong key.
        let mut other_key = key;
        other_key[0] ^= 0xff;
        assert!(decrypt_value(&other_key, "reader_underlines", record_key, &blob).is_err());
        // Ciphertext / nonce / header tamper.
        let mut flipped = blob.clone();
        let last = flipped.len() - 1;
        flipped[last] ^= 0x01;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &flipped).is_err());
        let mut moved_nonce = blob.clone();
        moved_nonce[1] ^= 0x80;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &moved_nonce).is_err());
        let mut bad_version = blob.clone();
        bad_version[0] = 0x02;
        assert!(decrypt_value(&key, "reader_underlines", record_key, &bad_version).is_err());
        assert!(decrypt_value(
            &key,
            "reader_underlines",
            record_key,
            &blob[..MIN_BLOB_LEN - 1]
        )
        .is_err());

        // Fresh nonce per write, so equal plaintexts never produce equal blobs.
        let again = encrypt_value(&key, "reader_underlines", record_key, "段落".as_bytes())
            .expect("encrypt");
        assert_ne!(blob, again);
        assert_ne!(blob[1..HEADER_LEN], again[1..HEADER_LEN]);
    }

    // -- 2. open policy -------------------------------------------------

    #[test]
    fn wrong_key_fails_closed_then_quarantines_when_allowed() {
        let dir = TempDir::new("quarantine");
        let path = dir.db();
        let good_key = [0x01u8; KEY_LEN];
        let bad_key = [0x02u8; KEY_LEN];

        {
            let store = open_store(&path, &good_key, false);
            store
                .put(TableId::Meta, "note", b"secret")
                .expect("write note");
        }
        assert!(path.exists());
        assert!(
            std::fs::metadata(&path).map(|meta| meta.len()).unwrap_or(0) > 0,
            "database file must hold the encrypted canary"
        );

        // Linux policy: fail closed, nothing renamed or deleted.
        let err = EncryptedStore::open(&path, &bad_key, false).expect_err("must fail closed");
        assert!(err.contains("失败关闭"), "unexpected error: {err}");
        assert!(path.exists(), "fail-closed must keep the file");
        assert!(dir.unreadable().is_empty(), "no quarantine on Linux");
        assert!(EncryptedStore::open(&path, &bad_key, false).is_err());
        assert!(dir.unreadable().is_empty());

        // Short keys are rejected before touching disk.
        assert!(EncryptedStore::open(&path, &[0u8; 31], true).is_err());
        assert!(path.exists());
        assert!(dir.unreadable().is_empty());

        // Non-Linux policy: rename to `<db>.unreadable-<micros>`, never delete.
        {
            let store = EncryptedStore::open(&path, &bad_key, true).expect("fresh db");
            assert!(store.get(TableId::Meta, "note").expect("get").is_none());
            store
                .put(TableId::Meta, "note", b"fresh")
                .expect("write note");
        }
        let quarantined = dir.unreadable();
        assert_eq!(quarantined.len(), 1, "unreadable file must be preserved");
        assert!(quarantined[0].exists());

        // The new database answers to the new key only.
        assert!(EncryptedStore::open(&path, &good_key, false).is_err());
        let reopened = open_store(&path, &bad_key, false);
        assert_eq!(
            reopened.get(TableId::Meta, "note").expect("get").unwrap(),
            b"fresh".to_vec()
        );
    }

    #[test]
    fn locked_database_is_never_quarantined() {
        let dir = TempDir::new("locked");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, true);
        store.put(TableId::Meta, "note", b"live").expect("write");

        assert!(EncryptedStore::open(&path, &TEST_KEY, true).is_err());
        assert!(path.exists());
        assert!(dir.unreadable().is_empty());

        drop(store);
        let reopened = open_store(&path, &TEST_KEY, true);
        assert_eq!(
            reopened.get(TableId::Meta, "note").expect("get").unwrap(),
            b"live".to_vec()
        );
    }

    #[test]
    fn corrupt_file_is_still_quarantined() {
        let dir = TempDir::new("corrupt");
        let path = dir.db();
        std::fs::write(&path, vec![0x7fu8; 8192]).expect("write garbage");

        assert!(EncryptedStore::open(&path, &TEST_KEY, false).is_err());
        assert!(dir.unreadable().is_empty());
        open_store(&path, &TEST_KEY, true);
        assert_eq!(dir.unreadable().len(), 1);
    }

    #[test]
    fn interrupted_creation_is_completed_on_next_open() {
        let dir = TempDir::new("interrupted");
        let path = dir.db();
        drop(redb::Database::create(&path).expect("create bare db"));

        drop(open_store(&path, &TEST_KEY, false));
        open_store(&path, &TEST_KEY, false);
        assert!(dir.unreadable().is_empty());
    }

    #[test]
    fn deleting_a_book_tolerates_an_undecryptable_meta_row() {
        let dir = TempDir::new("bad-meta");
        let path = dir.db();
        let key = chapter_cache_key("b1", "c1");
        drop(open_store(&path, &TEST_KEY, false));
        {
            let db = redb::Database::create(&path).expect("raw db");
            let tx = db.begin_write().expect("tx");
            tx.open_table(CHAPTER_CACHE_META)
                .expect("table")
                .insert(key.as_str(), [0u8; 4].as_slice())
                .expect("insert");
            tx.commit().expect("commit");
        }

        let store = open_store(&path, &TEST_KEY, false);
        assert_eq!(store.chapter_cache_delete_book("b1").expect("delete"), 1);
        assert!(store
            .get(TableId::ChapterCacheMeta, &key)
            .expect("get")
            .is_none());
    }

    // -- 3. migration ---------------------------------------------------

    #[test]
    fn migration_batch_is_atomic_and_idempotent() {
        let dir = TempDir::new("migration");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, false);

        assert!(!store.is_migrated("shelf_records_v1").expect("flag"));
        let entries = vec![
            ("book:1".to_string(), br#"{"id":"1"}"#.to_vec()),
            ("book:2".to_string(), br#"{"id":"2"}"#.to_vec()),
            ("book:3".to_string(), br#"{"id":"3"}"#.to_vec()),
        ];
        assert_eq!(
            store
                .commit_migration_batch("shelf_records_v1", TableId::ShelfRecords, &entries)
                .expect("migrate"),
            3
        );
        assert!(store.is_migrated("shelf_records_v1").expect("flag"));
        assert_eq!(
            store
                .get(TableId::ShelfRecords, "book:2")
                .expect("get")
                .unwrap(),
            br#"{"id":"2"}"#.to_vec()
        );
        assert_eq!(
            store
                .list_prefix(TableId::ShelfRecords, "book:")
                .expect("scan")
                .len(),
            3
        );
        assert_eq!(
            store
                .delete_prefix(TableId::ShelfRecords, "book:2")
                .expect("delete prefix"),
            1
        );
        store
            .apply_batch(
                TableId::ShelfRecords,
                &[("book:4".to_string(), br#"{"id":"4"}"#.to_vec())],
                &["book:1".to_string()],
            )
            .expect("apply batch");
        assert!(store
            .get(TableId::ShelfRecords, "book:1")
            .expect("get")
            .is_none());
        assert_eq!(
            store
                .get(TableId::ShelfRecords, "book:4")
                .expect("get")
                .unwrap(),
            br#"{"id":"4"}"#.to_vec()
        );
        assert_eq!(store.table_len(TableId::ShelfRecords).expect("len"), 2);
        store
            .apply_multi_batch(&[
                TableBatchOp {
                    table: TableId::History,
                    puts: vec![("h1".to_string(), br#"{"id":"h1"}"#.to_vec())],
                    deletes: Vec::new(),
                    clear_first: false,
                },
                TableBatchOp {
                    table: TableId::ReadTime,
                    puts: vec![("h1".to_string(), br#"{"2026-1-1":60}"#.to_vec())],
                    deletes: Vec::new(),
                    clear_first: false,
                },
            ])
            .expect("apply multi batch");
        assert!(store.get(TableId::History, "h1").expect("h1").is_some());
        assert!(store.get(TableId::ReadTime, "h1").expect("rt1").is_some());
        store
            .apply_multi_batch(&[
                TableBatchOp {
                    table: TableId::History,
                    puts: Vec::new(),
                    deletes: Vec::new(),
                    clear_first: true,
                },
                TableBatchOp {
                    table: TableId::ReadTime,
                    puts: Vec::new(),
                    deletes: Vec::new(),
                    clear_first: true,
                },
            ])
            .expect("clear multi batch");
        assert_eq!(store.table_len(TableId::History).expect("hlen"), 0);
        assert_eq!(store.table_len(TableId::ReadTime).expect("rlen"), 0);
        store
            .clear_table(TableId::ShelfRecords)
            .expect("clear table");
        assert_eq!(store.table_len(TableId::ShelfRecords).expect("len"), 0);

        // Re-running the same batch (crashed copy without a marker) is idempotent.
        store
            .commit_migration_batch("shelf_records_v1", TableId::ShelfRecords, &entries)
            .expect("re-migrate");
        assert_eq!(
            store
                .list_prefix(TableId::ShelfRecords, "book:")
                .expect("scan")
                .len(),
            3
        );

        // A rejected batch writes nothing and leaves no marker behind.
        let before = store.table_len(TableId::ShelfRecords).expect("len");
        assert!(store
            .commit_migration_batch("bad", TableId::Meta, &entries)
            .is_err());
        assert!(!store.is_migrated("bad").expect("flag"));
        assert_eq!(store.table_len(TableId::ShelfRecords).expect("len"), before);

        // Marker survives a reopen with the same key.
        drop(store);
        let reopened = open_store(&path, &TEST_KEY, false);
        assert!(reopened.is_migrated("shelf_records_v1").expect("flag"));
    }

    // -- 4. underlines --------------------------------------------------

    #[test]
    fn underline_prefix_queries_and_two_thousand_entry_eviction() {
        let dir = TempDir::new("underlines");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, false);

        let para = UnderlineRecord {
            book_id: "book-1".to_string(),
            chapter_id: "ch-1".to_string(),
            kind: UnderlineKind::Paragraph,
            para_index: Some(7),
            block_index: 3,
            start: 0,
            end: 0,
            style: None,
            text: "第一段落".to_string(),
            created_at: 100,
        };
        store.underline_save(&para).expect("save paragraph");

        // Same paragraph key overwrites in place instead of duplicating.
        let mut updated = para.clone();
        updated.text = "改过的段落".to_string();
        updated.created_at = 150;
        store.underline_save(&updated).expect("update paragraph");
        let chapter = store
            .underline_load_chapter("book-1", "ch-1")
            .expect("load chapter");
        assert_eq!(chapter.len(), 1);
        assert_eq!(chapter[0].text, "改过的段落");

        let range = UnderlineRecord {
            kind: UnderlineKind::Range,
            para_index: None,
            start: 12,
            end: 40,
            style: Some("green".to_string()),
            text: "范围划线".to_string(),
            created_at: 200,
            ..para.clone()
        };
        store.underline_save(&range).expect("save range");
        store
            .underline_save(&UnderlineRecord {
                chapter_id: "ch-2".to_string(),
                text: "第二章".to_string(),
                created_at: 300,
                ..para.clone()
            })
            .expect("save other chapter");
        store
            .underline_save(&UnderlineRecord {
                book_id: "book-2".to_string(),
                chapter_id: "ch-1".to_string(),
                text: "另一本书".to_string(),
                created_at: 400,
                ..para.clone()
            })
            .expect("save other book");

        assert_eq!(
            store
                .underline_load_chapter("book-1", "ch-1")
                .expect("load chapter")
                .len(),
            2
        );
        assert_eq!(
            store
                .underline_load_book("book-1")
                .expect("load book")
                .len(),
            3
        );
        let all = store.underline_load_all().expect("load all");
        assert_eq!(all.len(), 4);
        assert_eq!(all[0].created_at, 400, "load_all is newest first");

        // Reading order: paragraph marks before ranges.
        let chapter = store
            .underline_load_chapter("book-1", "ch-1")
            .expect("load chapter");
        assert_eq!(chapter[0].kind, UnderlineKind::Paragraph);
        assert_eq!(chapter[1].kind, UnderlineKind::Range);
        assert_eq!(chapter[1].storage_key(), range.storage_key());

        // Delete by storage key / by chapter prefix.
        assert!(store
            .underline_delete_by_key(&range.storage_key())
            .expect("delete key"));
        assert!(!store
            .underline_delete_by_key(&range.storage_key())
            .expect("delete key again"));
        assert_eq!(
            store
                .underline_delete_chapter("book-1", "ch-2")
                .expect("delete chapter"),
            1
        );
        assert_eq!(
            store
                .underline_load_book("book-1")
                .expect("load book")
                .len(),
            1
        );

        // Default cap is the Dart 2,000; seeding 2,000 rows then one save must
        // evict exactly the oldest row.
        store.underline_clear().expect("clear");
        assert!(store.underline_load_all().expect("load all").is_empty());
        assert_eq!(UNDERLINE_MAX_ENTRIES, 2000);

        let seeded: Vec<(String, Vec<u8>)> = (0..2000)
            .map(|index| {
                let record = UnderlineRecord {
                    book_id: "book-cap".to_string(),
                    chapter_id: "ch-cap".to_string(),
                    kind: UnderlineKind::Paragraph,
                    para_index: Some(index),
                    block_index: index,
                    start: 0,
                    end: 0,
                    style: None,
                    text: format!("划线 {index}"),
                    created_at: index,
                };
                (
                    record.storage_key(),
                    serde_json::to_vec(&record).expect("serialize"),
                )
            })
            .collect();
        assert_eq!(
            store
                .commit_migration_batch("reader_underlines_v1", TableId::ReaderUnderlines, &seeded)
                .expect("seed"),
            2000
        );
        assert_eq!(store.underline_load_all().expect("load all").len(), 2000);

        let newest = UnderlineRecord {
            book_id: "book-cap".to_string(),
            chapter_id: "ch-cap".to_string(),
            kind: UnderlineKind::Paragraph,
            para_index: Some(9_999),
            block_index: 9_999,
            start: 0,
            end: 0,
            style: None,
            text: "最新划线".to_string(),
            created_at: 10_000,
        };
        store.underline_save(&newest).expect("save at cap");

        let all = store.underline_load_all().expect("load all");
        assert_eq!(all.len(), UNDERLINE_MAX_ENTRIES);
        assert!(
            !all.iter().any(|record| record.created_at == 0),
            "oldest row must be evicted"
        );
        assert!(all.iter().any(|record| record.para_index == Some(9_999)));
        assert_eq!(all[0].created_at, 10_000);
    }

    // -- 5. bookmarks ---------------------------------------------------

    #[test]
    fn bookmark_prefix_queries_and_hard_cap() {
        let dir = TempDir::new("bookmarks");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, false);

        let first = BookmarkRecord {
            book_id: "book-1".to_string(),
            chapter_id: "ch-1".to_string(),
            title: "第一章".to_string(),
            text: "开头".to_string(),
            source_offset: 12,
            created_at: 100,
        };
        store.bookmark_save(&first).expect("save bookmark");

        let moved = BookmarkRecord {
            source_offset: 88,
            created_at: 200,
            ..first.clone()
        };
        store.bookmark_save(&moved).expect("save second bookmark");
        store
            .bookmark_save(&BookmarkRecord {
                chapter_id: "ch-2".to_string(),
                source_offset: 5,
                created_at: 150,
                ..first.clone()
            })
            .expect("save other chapter");
        store
            .bookmark_save(&BookmarkRecord {
                book_id: "book-2".to_string(),
                source_offset: 1,
                created_at: 300,
                ..first.clone()
            })
            .expect("save other book");

        assert_eq!(
            store
                .bookmark_load_chapter("book-1", "ch-1")
                .expect("load chapter")
                .len(),
            2
        );
        assert_eq!(
            store.bookmark_load_book("book-1").expect("load book").len(),
            3
        );
        let all = store.bookmark_load_all().expect("load all");
        assert_eq!(all.len(), 4);
        let created: Vec<i64> = all.iter().map(|record| record.created_at).collect();
        assert_eq!(created, vec![300, 200, 150, 100], "newest first");

        assert!(store
            .bookmark_delete("book-1", "ch-1", 88)
            .expect("delete bookmark"));
        assert!(!store
            .bookmark_delete("book-1", "ch-1", 88)
            .expect("delete bookmark again"));

        // Hard 2,000 cap: overwrite allowed, new insert rejected.
        store.bookmark_clear().expect("clear");
        assert_eq!(BOOKMARK_MAX_ENTRIES, 2000);
        let seeded: Vec<(String, Vec<u8>)> = (0..2000)
            .map(|index| {
                let record = BookmarkRecord {
                    book_id: "book-cap".to_string(),
                    chapter_id: "ch-cap".to_string(),
                    title: format!("章节 {index}"),
                    text: format!("位置 {index}"),
                    source_offset: index,
                    created_at: index,
                };
                (
                    record.storage_key(),
                    serde_json::to_vec(&record).expect("serialize"),
                )
            })
            .collect();
        assert_eq!(
            store
                .commit_migration_batch("reader_bookmarks_v1", TableId::ReaderBookmarks, &seeded)
                .expect("seed"),
            2000
        );

        let overflow = BookmarkRecord {
            book_id: "book-cap".to_string(),
            chapter_id: "ch-cap".to_string(),
            title: "溢出的书签".to_string(),
            text: "新位置".to_string(),
            source_offset: 5_000,
            created_at: 9_000,
        };
        let err = store.bookmark_save(&overflow).expect_err("cap must reject");
        assert_eq!(err, "书签已达 2000 条上限，请先删除不需要的书签");

        let overwrite = BookmarkRecord {
            source_offset: 1_999,
            created_at: 12_000,
            title: "覆盖的书签".to_string(),
            ..overflow.clone()
        };
        store.bookmark_save(&overwrite).expect("overwrite at cap");
        let all = store.bookmark_load_all().expect("load all");
        assert_eq!(all.len(), BOOKMARK_MAX_ENTRIES);
        assert_eq!(all[0].created_at, 12_000);
        assert_eq!(all[0].title, "覆盖的书签");
    }

    // -- 6. chapter cache ----------------------------------------------

    #[test]
    fn chapter_cache_hit_survives_failed_access_refresh() {
        let dir = TempDir::new("chapter-cache-touch-error");
        let store = open_store(&dir.db(), &TEST_KEY, false);
        store
            .chapter_cache_write("book", "ch", "第一章", "正文", false, 1)
            .unwrap();
        std::thread::scope(|scope| {
            let writer = scope.spawn(|| {
                let _guard = store.cache_write_gate.lock().unwrap();
                panic!("simulate failed writer");
            });
            assert!(writer.join().is_err());
        });
        assert_eq!(
            store
                .chapter_cache_read("book", "ch", 1 + CHAPTER_CACHE_ACCESS_REFRESH_US)
                .unwrap()
                .as_deref(),
            Some("正文")
        );
    }

    #[test]
    fn chapter_cache_write_read_and_access_refresh() {
        let dir = TempDir::new("chapter-cache-read");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, false);

        store
            .chapter_cache_write("book-1", "ch-1", "第一章", "正文一", false, 1_000)
            .expect("write chapter");
        assert_eq!(
            store
                .chapter_cache_read("book-1", "ch-1", 1_000)
                .expect("read"),
            Some("正文一".to_string())
        );
        assert_eq!(
            store.chapter_cache_ids("book-1").expect("ids"),
            vec!["ch-1".to_string()]
        );
        assert!(store
            .chapter_cache_read("book-1", "missing", 1_000)
            .expect("read missing")
            .is_none());

        let meta = store
            .chapter_cache_meta("book-1", "ch-1")
            .expect("meta")
            .expect("present");
        assert_eq!(meta.bytes, "正文一".len() as u64);
        assert!(!meta.pinned);
        assert_eq!(meta.accessed_at_us, 1_000);

        // Reads inside the one-hour window do not rewrite the metadata row.
        store
            .chapter_cache_read("book-1", "ch-1", 1_000 + 59 * 60 * 1_000_000)
            .expect("read soon");
        assert_eq!(
            store
                .chapter_cache_meta("book-1", "ch-1")
                .expect("meta")
                .expect("present")
                .accessed_at_us,
            1_000
        );

        // Past the window the access stamp is refreshed.
        let later = 1_000 + 2 * CHAPTER_CACHE_ACCESS_REFRESH_US;
        store
            .chapter_cache_read("book-1", "ch-1", later)
            .expect("read later");
        assert_eq!(
            store
                .chapter_cache_meta("book-1", "ch-1")
                .expect("meta")
                .expect("present")
                .accessed_at_us,
            later
        );

        // Pinning is sticky and the body survives.
        store
            .chapter_cache_write("book-1", "ch-1", "第一章", "正文一（重写）", true, 2_000)
            .expect("rewrite pinned");
        assert!(
            store
                .chapter_cache_meta("book-1", "ch-1")
                .expect("meta")
                .expect("present")
                .pinned
        );
        store
            .chapter_cache_write("book-1", "ch-1", "第一章", "正文一（更）", false, 2_100)
            .expect("rewrite unpinned flag");
        assert!(
            store
                .chapter_cache_meta("book-1", "ch-1")
                .expect("meta")
                .expect("present")
                .pinned,
            "pinned must be sticky"
        );
        assert_eq!(
            store
                .chapter_cache_read("book-1", "ch-1", 2_200)
                .expect("read"),
            Some("正文一（更）".to_string())
        );
    }

    #[test]
    fn chapter_cache_evicts_oldest_unpinned_by_count_and_bytes() {
        // Count cap.
        let count_dir = TempDir::new("chapter-cache-count");
        let count_store = open_store(&count_dir.db(), &TEST_KEY, false);
        count_store
            .chapter_cache_write_with_limits("book", "c1", "t1", "aaa", false, 2, 1_000, 10)
            .expect("c1");
        count_store
            .chapter_cache_write_with_limits("book", "c2", "t2", "bbb", false, 2, 1_000, 20)
            .expect("c2");
        count_store
            .chapter_cache_write_with_limits("book", "c3", "t3", "ccc", false, 2, 1_000, 30)
            .expect("c3");
        assert_eq!(
            count_store.chapter_cache_ids("book").expect("ids"),
            vec!["c2".to_string(), "c3".to_string()]
        );
        assert!(count_store
            .chapter_cache_meta("book", "c1")
            .expect("meta")
            .is_none());
        assert_eq!(
            count_store
                .chapter_cache_read("book", "c1", 40)
                .expect("read"),
            None,
            "evicted body must be gone too"
        );
        let stats = count_store.chapter_cache_stats().expect("stats");
        assert_eq!(stats.chapter_count, 2);
        assert_eq!(stats.book_count, 1);
        assert_eq!(stats.byte_count, 6);

        // Byte cap.
        let byte_dir = TempDir::new("chapter-cache-bytes");
        let byte_store = open_store(&byte_dir.db(), &TEST_KEY, false);
        byte_store
            .chapter_cache_write_with_limits("book", "c1", "t", "aaaa", false, 100, 10, 10)
            .expect("c1");
        byte_store
            .chapter_cache_write_with_limits("book", "c2", "t", "bbbb", false, 100, 10, 20)
            .expect("c2");
        assert_eq!(
            byte_store.chapter_cache_stats().expect("stats").byte_count,
            8
        );
        byte_store
            .chapter_cache_write_with_limits("book", "c3", "t", "cccc", false, 100, 10, 30)
            .expect("c3");
        let stats = byte_store.chapter_cache_stats().expect("stats");
        assert_eq!(stats.byte_count, 8);
        assert_eq!(stats.chapter_count, 2);
        assert!(byte_store
            .chapter_cache_meta("book", "c1")
            .expect("meta")
            .is_none());
        // A single body larger than the whole budget is rejected.
        assert!(byte_store
            .chapter_cache_write_with_limits("book", "c4", "t", "0123456789ab", false, 100, 10, 40)
            .is_err());
        assert_eq!(
            byte_store
                .chapter_cache_stats()
                .expect("stats")
                .chapter_count,
            2
        );
    }

    #[test]
    fn chapter_cache_evicts_each_victim_once_and_prefers_active_book() {
        let dir = TempDir::new("chapter-cross-book");
        let store = open_store(&dir.db(), &TEST_KEY, false);
        let write = |book, chapter, body, now| {
            store
                .chapter_cache_write_with_limits(book, chapter, "", body, false, 3, 10, now)
                .unwrap();
        };
        write("active", "a", "aaa", 1);
        write("other", "b", "bbb", 2);
        write("active", "c", "ccc", 3);
        write("active", "d", "d", 4);
        assert!(store.chapter_cache_ids("other").unwrap().is_empty());
        assert_eq!(store.chapter_cache_ids("active").unwrap(), ["a", "c", "d"]);

        // The oldest victim is from another book. Counting it twice would leave 11 bytes.
        write("old", "e", "ee", 0);
        write("active", "f", "fffffff", 5);
        assert_eq!(store.chapter_cache_stats().unwrap().byte_count, 8);
        assert_eq!(store.chapter_cache_ids("active").unwrap(), ["d", "f"]);
        assert!(store.chapter_cache_ids("old").unwrap().is_empty());
        store
            .chapter_cache_write_with_limits("active", "g", "", "g", false, 0, 10, 6)
            .unwrap();
        assert_eq!(store.chapter_cache_stats().unwrap().chapter_count, 0);
    }

    #[test]
    fn chapter_cache_stale_touch_cannot_undo_download() {
        let dir = TempDir::new("chapter-touch");
        let store = open_store(&dir.db(), &TEST_KEY, false);
        store
            .chapter_cache_write("b", "c", "old", "x", false, 1)
            .unwrap();
        let key = chapter_cache_key("b", "c");
        let old = store.chapter_cache_meta("b", "c").unwrap().unwrap();
        let blob = store
            .begin_read()
            .unwrap()
            .open_table(CHAPTER_CACHE_META)
            .unwrap()
            .get(key.as_str())
            .unwrap()
            .unwrap()
            .value()
            .to_vec();
        store
            .chapter_cache_write("b", "c", "new", "updated", true, 2)
            .unwrap();
        store
            .chapter_cache_touch(&key, &blob, &old, CHAPTER_CACHE_ACCESS_REFRESH_US + 1)
            .unwrap();
        let latest = store.chapter_cache_meta("b", "c").unwrap().unwrap();
        assert!(latest.pinned);
        assert_eq!(latest.title, "new");
        assert_eq!(latest.bytes, 7);
    }

    #[test]
    fn chapter_cache_pinned_exemption_stats_and_clear() {
        let dir = TempDir::new("chapter-cache-pinned");
        let path = dir.db();
        let store = open_store(&path, &TEST_KEY, false);

        store
            .chapter_cache_write_with_limits("keep", "k1", "钉住", "pinned", true, 100, 1_000, 10)
            .expect("pinned chapter");
        store
            .chapter_cache_write_with_limits("keep", "k2", "未钉住", "plain", false, 100, 1_000, 20)
            .expect("unpinned chapter of a pinned book");
        assert_eq!(store.chapter_cache_stats().expect("stats").byte_count, 11);

        // Tight budget on another book: the pinned book never competes.
        for index in 0..4 {
            store
                .chapter_cache_write_with_limits(
                    "other",
                    &format!("o{index}"),
                    "t",
                    "body",
                    false,
                    2,
                    1_000,
                    30 + index,
                )
                .expect("unpinned chapter");
        }
        assert_eq!(
            store.chapter_cache_ids("other").expect("ids"),
            vec!["o2".to_string(), "o3".to_string()],
            "unpinned LRU keeps only the newest entries"
        );
        assert!(
            store
                .chapter_cache_meta("keep", "k1")
                .expect("meta")
                .expect("pinned chapter")
                .pinned
        );
        assert!(
            store
                .chapter_cache_meta("keep", "k2")
                .expect("meta")
                .is_some(),
            "chapters of a pinned book are exempt"
        );

        let stats = store.chapter_cache_stats().expect("stats");
        assert_eq!(stats.chapter_count, 4);
        assert_eq!(stats.book_count, 2);

        // Catalogue JSON round-trips through the encrypted store.
        assert!(store
            .chapter_cache_load_book("keep")
            .expect("load catalogue")
            .is_none());
        let catalog = r#"[{"id":"k1","title":"钉住"},{"id":"k2","title":"未钉住"}]"#;
        store
            .chapter_cache_save_book("keep", catalog)
            .expect("save catalogue");
        assert_eq!(
            store
                .chapter_cache_load_book("keep")
                .expect("load catalogue")
                .as_deref(),
            Some(catalog)
        );

        // `clear(false)` keeps pinned chapters; `clear(true)` wipes everything.
        assert_eq!(store.chapter_cache_clear(false).expect("clear unpinned"), 3);
        assert!(store
            .chapter_cache_meta("keep", "k1")
            .expect("meta")
            .is_some());
        assert_eq!(store.chapter_cache_stats().expect("stats").chapter_count, 1);
        assert_eq!(store.chapter_cache_clear(true).expect("clear all"), 1);
        assert_eq!(store.chapter_cache_stats().expect("stats").chapter_count, 0);
        assert!(store
            .chapter_cache_load_book("keep")
            .expect("load catalogue")
            .is_none());

        // Per-book delete drops chapters and catalogue without touching others.
        store
            .chapter_cache_write("book-a", "a1", "t", "正文", false, 50)
            .expect("a1");
        store
            .chapter_cache_write("book-b", "b1", "t", "正文", false, 60)
            .expect("b1");
        store
            .chapter_cache_save_book("book-a", r#"[{"id":"a1"}]"#)
            .expect("catalogue");
        assert_eq!(
            store.chapter_cache_delete_book("book-a").expect("delete"),
            1
        );
        assert!(store.chapter_cache_ids("book-a").expect("ids").is_empty());
        assert!(store
            .chapter_cache_load_book("book-a")
            .expect("load catalogue")
            .is_none());
        assert_eq!(
            store.chapter_cache_ids("book-b").expect("ids"),
            vec!["b1".to_string()]
        );
    }

    #[test]
    fn chapter_cache_try_write_batch_is_atomic_and_rejects_collisions() {
        let dir = TempDir::new("chapter-cache-batch");
        let store = open_store(&dir.db(), &TEST_KEY, false);
        let entry = |id: &str, text: &str| ChapterCacheBatchEntry {
            chapter_id: id.to_string(),
            title: format!("第{id}章"),
            text: text.to_string(),
        };

        // Missing catalogue refuses the whole batch without writing bodies.
        assert!(!store
            .chapter_cache_try_write_batch("b1", &[entry("c1", "正文1")], 1024, 100)
            .expect("no catalogue"));
        assert!(store.chapter_cache_ids("b1").expect("ids").is_empty());

        store
            .chapter_cache_save_book("b1", r#"{"id":"b1"}"#)
            .expect("save book");
        store
            .chapter_cache_write("b1", "c3", "第3章", "已有正文", false, 50)
            .expect("seed c3");

        // Collision leaves the batch untouched and preserves c3.
        assert!(!store
            .chapter_cache_try_write_batch(
                "b1",
                &[entry("c1", "正文1"), entry("c3", "新正文")],
                1024,
                100
            )
            .expect("collision"));
        assert_eq!(
            store.chapter_cache_read("b1", "c1", 100).expect("read c1"),
            None
        );
        assert_eq!(
            store.chapter_cache_read("b1", "c3", 100).expect("read c3"),
            Some("已有正文".to_string())
        );

        // Fresh batch commits atomically, pins the book, and clears unpinned budget.
        assert!(store
            .chapter_cache_try_write_batch(
                "b1",
                &[entry("c1", "正文1"), entry("c2", "正文2")],
                1024,
                200
            )
            .expect("commit"));
        assert_eq!(
            store.chapter_cache_ids("b1").expect("ids"),
            vec!["c1".to_string(), "c2".to_string(), "c3".to_string()]
        );
        assert_eq!(
            store.chapter_cache_read("b1", "c1", 200).expect("read c1"),
            Some("正文1".to_string())
        );
        assert_eq!(
            store.chapter_cache_read("b1", "c2", 200).expect("read c2"),
            Some("正文2".to_string())
        );
        assert_eq!(store.chapter_cache_clear(false).expect("clear unpinned"), 1);
        assert_eq!(
            store.chapter_cache_ids("b1").expect("ids"),
            vec!["c1".to_string(), "c2".to_string()]
        );
        assert_eq!(store.chapter_cache_stats().expect("stats").chapter_count, 2);
    }
}
