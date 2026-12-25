//! Encrypted `redb` store: table catalogue, open/quarantine policy, generic
//! encrypted CRUD and the atomic one-shot migration helpers.
//!
//! Every value is stored as an AES-256-GCM blob bound to `"{table}\0{key}"`
//! (see [`crate::crypto`]), so the raw file never carries readable payloads and
//! a value copied between slots is rejected as unauthentic.
//!
//! Open policy mirrors `lib/services/encrypted_hive.dart`:
//!
//! * the database always carries an encrypted `meta::_canary`; a key mismatch
//!   shows up as an undecryptable canary;
//! * on Linux (`allow_quarantine == false`) an unreadable database fails closed
//!   and **nothing on disk is renamed or deleted**;
//! * elsewhere (`allow_quarantine == true`) the unreadable file is renamed to
//!   `<path>.unreadable-<micros>` (kept for recovery, never deleted) and a fresh
//!   database is created in its place.

use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock};
use std::time::{SystemTime, UNIX_EPOCH};

use redb::{
    Database, DatabaseError, ReadTransaction, ReadableTable, ReadableTableMetadata, StorageError,
    TableDefinition, TableError, TransactionError, WriteTransaction,
};
use serde::de::DeserializeOwned;

use crate::chapter_cache::ChapterCacheIndex;
use crate::crypto::{key_from_bytes, RecordCipher};
use crate::reader_marks::UnderlineIndex;

/// Key of the encrypted canary row inside [`TableId::Meta`].
pub const CANARY_KEY: &str = "_canary";
/// Plaintext the canary must decrypt to; anything else means "wrong key".
pub const CANARY_PLAINTEXT: &[u8] = b"fqapi-storage-canary-v1";
/// Marker value written by [`EncryptedStore::commit_migration_batch`].
pub const MIGRATION_MARKER: &[u8] = b"v1";

/// Shared table definition helper.
macro_rules! table {
    ($name:literal) => {
        TableDefinition::<&str, &[u8]>::new($name)
    };
}

pub const META: TableDefinition<&str, &[u8]> = table!("meta");
pub const SHELF_RECORDS: TableDefinition<&str, &[u8]> = table!("shelf_records");
pub const SHELF_GROUPS: TableDefinition<&str, &[u8]> = table!("shelf_groups");
pub const HISTORY: TableDefinition<&str, &[u8]> = table!("history");
pub const READ_TIME: TableDefinition<&str, &[u8]> = table!("read_time");
pub const READER_UNDERLINES: TableDefinition<&str, &[u8]> = table!("reader_underlines");
pub const READER_BOOKMARKS: TableDefinition<&str, &[u8]> = table!("reader_bookmarks");
pub const CHAPTER_CACHE_META: TableDefinition<&str, &[u8]> = table!("chapter_cache_meta");
pub const CHAPTER_CACHE_BODY: TableDefinition<&str, &[u8]> = table!("chapter_cache_body");
pub const CHAPTER_CACHE_BOOKS: TableDefinition<&str, &[u8]> = table!("chapter_cache_books");
pub const AUDIO_DOWNLOAD_BOOKS: TableDefinition<&str, &[u8]> = table!("audio_download_books");
pub const AUDIO_DOWNLOAD_CHAPTERS: TableDefinition<&str, &[u8]> = table!("audio_download_chapters");
pub const AUDIO_DOWNLOAD_KEYS: TableDefinition<&str, &[u8]> = table!("audio_download_keys");
pub const DOWNLOAD_RESUME_JOURNAL: TableDefinition<&str, &[u8]> = table!("download_resume_journal");
pub const UI_CACHES: TableDefinition<&str, &[u8]> = table!("ui_caches");

/// Logical name of one encrypted table.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum TableId {
    Meta,
    ShelfRecords,
    ShelfGroups,
    History,
    ReadTime,
    ReaderUnderlines,
    ReaderBookmarks,
    ChapterCacheMeta,
    ChapterCacheBody,
    ChapterCacheBooks,
    AudioDownloadBooks,
    AudioDownloadChapters,
    AudioDownloadKeys,
    DownloadResumeJournal,
    UiCaches,
}

impl TableId {
    /// All tables, in schema order.
    pub const ALL: [TableId; 15] = [
        TableId::Meta,
        TableId::ShelfRecords,
        TableId::ShelfGroups,
        TableId::History,
        TableId::ReadTime,
        TableId::ReaderUnderlines,
        TableId::ReaderBookmarks,
        TableId::ChapterCacheMeta,
        TableId::ChapterCacheBody,
        TableId::ChapterCacheBooks,
        TableId::AudioDownloadBooks,
        TableId::AudioDownloadChapters,
        TableId::AudioDownloadKeys,
        TableId::DownloadResumeJournal,
        TableId::UiCaches,
    ];

    /// Stable on-disk table name, also used as the AEAD associated-data prefix.
    pub const fn name(self) -> &'static str {
        match self {
            TableId::Meta => "meta",
            TableId::ShelfRecords => "shelf_records",
            TableId::ShelfGroups => "shelf_groups",
            TableId::History => "history",
            TableId::ReadTime => "read_time",
            TableId::ReaderUnderlines => "reader_underlines",
            TableId::ReaderBookmarks => "reader_bookmarks",
            TableId::ChapterCacheMeta => "chapter_cache_meta",
            TableId::ChapterCacheBody => "chapter_cache_body",
            TableId::ChapterCacheBooks => "chapter_cache_books",
            TableId::AudioDownloadBooks => "audio_download_books",
            TableId::AudioDownloadChapters => "audio_download_chapters",
            TableId::AudioDownloadKeys => "audio_download_keys",
            TableId::DownloadResumeJournal => "download_resume_journal",
            TableId::UiCaches => "ui_caches",
        }
    }

    /// `redb` definition for this table.
    pub fn definition(self) -> TableDefinition<'static, &'static str, &'static [u8]> {
        match self {
            TableId::Meta => META,
            TableId::ShelfRecords => SHELF_RECORDS,
            TableId::ShelfGroups => SHELF_GROUPS,
            TableId::History => HISTORY,
            TableId::ReadTime => READ_TIME,
            TableId::ReaderUnderlines => READER_UNDERLINES,
            TableId::ReaderBookmarks => READER_BOOKMARKS,
            TableId::ChapterCacheMeta => CHAPTER_CACHE_META,
            TableId::ChapterCacheBody => CHAPTER_CACHE_BODY,
            TableId::ChapterCacheBooks => CHAPTER_CACHE_BOOKS,
            TableId::AudioDownloadBooks => AUDIO_DOWNLOAD_BOOKS,
            TableId::AudioDownloadChapters => AUDIO_DOWNLOAD_CHAPTERS,
            TableId::AudioDownloadKeys => AUDIO_DOWNLOAD_KEYS,
            TableId::DownloadResumeJournal => DOWNLOAD_RESUME_JOURNAL,
            TableId::UiCaches => UI_CACHES,
        }
    }

    /// Inverse of [`TableId::name`].
    pub fn from_name(name: &str) -> Option<TableId> {
        TableId::ALL.into_iter().find(|table| table.name() == name)
    }
}

/// One encrypted `redb` database plus the key that opens it.
pub struct EncryptedStore {
    db: Database,
    cipher: RecordCipher,
    path: PathBuf,
    pub(crate) cache_write_gate: Mutex<()>,
    pub(crate) cache_index: RwLock<Option<ChapterCacheIndex>>,
    pub(crate) underline_write_gate: Mutex<()>,
    pub(crate) underline_index: Mutex<Option<UnderlineIndex>>,
}

impl std::fmt::Debug for EncryptedStore {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Never print the key material.
        f.debug_struct("EncryptedStore")
            .field("path", &self.path)
            .field("key", &"[redacted]")
            .finish()
    }
}

#[derive(PartialEq, Eq)]
enum SchemaState {
    Complete,
    MissingTables,
    /// No tables at all: creation was interrupted before the canary was
    /// committed, so the file holds no records.
    Empty,
}

/// Why an existing database file could not be opened.
enum OpenFailure {
    /// Locked by another instance or a transient I/O error; the data may be
    /// intact, so the file must stay in place.
    Unavailable(String),
    /// Corrupt, or encrypted with a different key.
    Unreadable(String),
}

impl OpenFailure {
    fn from_open(error: DatabaseError) -> Self {
        let unavailable = match &error {
            DatabaseError::DatabaseAlreadyOpen => true,
            DatabaseError::Storage(error) => Self::is_transient(error),
            _ => false,
        };
        let reason = format!("打开数据库失败：{error}");
        if unavailable {
            Self::Unavailable(reason)
        } else {
            Self::Unreadable(reason)
        }
    }

    fn from_storage(context: &str, error: StorageError) -> Self {
        let reason = format!("{context}：{error}");
        if Self::is_transient(&error) {
            Self::Unavailable(reason)
        } else {
            Self::Unreadable(reason)
        }
    }

    fn is_transient(error: &StorageError) -> bool {
        // redb reports a malformed file as `InvalidData` / `UnexpectedEof`.
        match error {
            StorageError::Io(io) => {
                !matches!(io.kind(), ErrorKind::InvalidData | ErrorKind::UnexpectedEof)
            }
            StorageError::PreviousIo | StorageError::LockPoisoned(_) => true,
            _ => false,
        }
    }
}

/// Metadata key recording that `store_name` was migrated to this store.
pub fn migration_marker_key(store_name: &str) -> String {
    format!("migrated:{store_name}")
}

fn now_micros() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|elapsed| elapsed.as_micros())
        .unwrap_or(0)
}

/// `<path>.unreadable-<micros>`, appended to the file name (not the directory).
fn quarantine_path(path: &Path, stamp: u128) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(format!(".unreadable-{stamp}"));
    PathBuf::from(name)
}

/// One table's mutations inside [`EncryptedStore::apply_multi_batch`].
#[derive(Debug, Clone)]
pub struct TableBatchOp {
    pub table: TableId,
    pub puts: Vec<(String, Vec<u8>)>,
    pub deletes: Vec<String>,
    pub clear_first: bool,
}

impl EncryptedStore {
    /// Opens (or creates) the encrypted database at `db_path`.
    ///
    /// * `key` must be exactly 32 bytes.
    /// * `allow_quarantine` selects the recovery policy for an unreadable file:
    ///   `false` fails closed and leaves the file untouched (Linux),
    ///   `true` renames it to `<path>.unreadable-<micros>` and creates a fresh
    ///   database (other platforms). The unreadable file is never deleted.
    ///
    /// A locked file or a transient I/O error always fails without renaming.
    pub fn open(db_path: &Path, key: &[u8], allow_quarantine: bool) -> Result<Self, String> {
        let key = key_from_bytes(key)?;
        let cipher = RecordCipher::new(&key)?;

        if db_path.exists() {
            match Self::open_verified(db_path, &cipher) {
                Ok((db, schema)) => {
                    let store = Self {
                        db,
                        cipher,
                        path: db_path.to_path_buf(),
                        cache_write_gate: Mutex::new(()),
                        cache_index: RwLock::new(None),
                        underline_write_gate: Mutex::new(()),
                        underline_index: Mutex::new(None),
                    };
                    if schema != SchemaState::Complete {
                        store.ensure_schema(schema == SchemaState::Empty)?;
                    }
                    return Ok(store);
                }
                Err(OpenFailure::Unavailable(reason)) => {
                    return Err(format!(
                        "加密存储暂时无法打开（未改动磁盘文件 {}）：{reason}",
                        db_path.display()
                    ));
                }
                Err(OpenFailure::Unreadable(reason)) => {
                    if !allow_quarantine {
                        return Err(format!(
                            "加密存储无法打开（失败关闭，未改动磁盘文件 {}）：{reason}",
                            db_path.display()
                        ));
                    }
                    let target = quarantine_path(db_path, now_micros());
                    std::fs::rename(db_path, &target).map_err(|e| {
                        format!(
                            "隔离不可读数据库失败（{} → {}）：{e}",
                            db_path.display(),
                            target.display()
                        )
                    })?;
                }
            }
        }

        if let Some(parent) = db_path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("创建存储目录失败（{}）：{e}", parent.display()))?;
            }
        }
        let db = Database::create(db_path)
            .map_err(|e| format!("创建存储数据库失败（{}）：{e}", db_path.display()))?;
        let store = Self {
            db,
            cipher,
            path: db_path.to_path_buf(),
            cache_write_gate: Mutex::new(()),
            cache_index: RwLock::new(None),
            underline_write_gate: Mutex::new(()),
            underline_index: Mutex::new(None),
        };
        store.ensure_schema(true)?;
        Ok(store)
    }

    /// Opens an existing file and verifies the canary, keeping the handle local
    /// so a failed attempt can be quarantined afterwards. Also reports missing
    /// schema so warm boots avoid a write tx/fsync.
    fn open_verified(
        db_path: &Path,
        cipher: &RecordCipher,
    ) -> Result<(Database, SchemaState), OpenFailure> {
        let unreadable = |reason: &str| OpenFailure::Unreadable(reason.to_string());
        let db = Database::create(db_path).map_err(OpenFailure::from_open)?;
        let schema;
        {
            let read = db.begin_read().map_err(|e| match e {
                TransactionError::Storage(e) => OpenFailure::from_storage("开启读事务失败", e),
                e => OpenFailure::Unavailable(format!("开启读事务失败：{e}")),
            })?;
            let is_empty = read
                .list_tables()
                .map_err(|e| OpenFailure::from_storage("读取表目录失败", e))?
                .next()
                .is_none();
            if is_empty {
                drop(read);
                return Ok((db, SchemaState::Empty));
            }
            let table = match read.open_table(META) {
                Ok(table) => table,
                Err(TableError::TableDoesNotExist(_)) => {
                    return Err(unreadable("canary 记录缺失（meta 表不存在）"));
                }
                Err(TableError::Storage(e)) => {
                    return Err(OpenFailure::from_storage("打开 meta 表失败", e));
                }
                Err(e) => return Err(unreadable(&format!("打开 meta 表失败：{e}"))),
            };
            let guard = table
                .get(CANARY_KEY)
                .map_err(|e| OpenFailure::from_storage("读取 canary 失败", e))?;
            let Some(guard) = guard else {
                return Err(unreadable("canary 记录缺失"));
            };
            let plain = cipher
                .decrypt(TableId::Meta.name(), CANARY_KEY, guard.value())
                .map_err(|e| unreadable(&format!("canary 无法解密（密钥不匹配）：{e}")))?;
            drop(guard);
            drop(table);
            if plain != CANARY_PLAINTEXT {
                return Err(unreadable("canary 校验失败"));
            }
            schema = if TableId::ALL
                .iter()
                .all(|t| read.open_table(t.definition()).is_ok())
            {
                SchemaState::Complete
            } else {
                SchemaState::MissingTables
            };
        }
        Ok((db, schema))
    }

    /// Creates every table (and, for a fresh file, the encrypted canary) in one
    /// write transaction.
    fn ensure_schema(&self, write_canary: bool) -> Result<(), String> {
        let tx = self.begin_write()?;
        {
            for table in TableId::ALL {
                let _ = tx
                    .open_table(table.definition())
                    .map_err(|e| format!("创建 {} 表失败：{e}", table.name()))?;
            }
            if write_canary {
                let mut meta = tx
                    .open_table(META)
                    .map_err(|e| format!("创建 meta 表失败：{e}"))?;
                let blob =
                    self.cipher
                        .encrypt(TableId::Meta.name(), CANARY_KEY, CANARY_PLAINTEXT)?;
                meta.insert(CANARY_KEY, blob.as_slice())
                    .map_err(|e| format!("写入 canary 失败：{e}"))?;
            }
        }
        self.commit(tx)
    }

    /// Path of the backing file.
    pub fn path(&self) -> &Path {
        &self.path
    }

    // -- encrypted CRUD -------------------------------------------------

    /// Reads and decrypts one record.
    pub fn get(&self, table: TableId, key: &str) -> Result<Option<Vec<u8>>, String> {
        let read = self.begin_read()?;
        match read.open_table(table.definition()) {
            Ok(handle) => {
                let guard = handle
                    .get(key)
                    .map_err(|e| format!("读取 {} 表失败：{e}", table.name()))?;
                let Some(guard) = guard else { return Ok(None) };
                let plain = self.cipher.decrypt(table.name(), key, guard.value())?;
                Ok(Some(plain))
            }
            Err(TableError::TableDoesNotExist(_)) => Ok(None),
            Err(e) => Err(format!("打开 {} 表失败：{e}", table.name())),
        }
    }

    /// Encrypts and writes one record.
    pub fn put(&self, table: TableId, key: &str, value: &[u8]) -> Result<(), String> {
        let blob = self.cipher.encrypt(table.name(), key, value)?;
        let tx = self.begin_write()?;
        {
            let mut handle = tx
                .open_table(table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
            handle
                .insert(key, blob.as_slice())
                .map_err(|e| format!("写入 {} 表失败：{e}", table.name()))?;
        }
        self.commit(tx)?;
        self.invalidate_index_for(table);
        Ok(())
    }

    /// Deletes one record, returning whether it existed.
    pub fn delete(&self, table: TableId, key: &str) -> Result<bool, String> {
        let tx = self.begin_write()?;
        let existed = {
            let mut handle = tx
                .open_table(table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
            let removed = handle
                .remove(key)
                .map_err(|e| format!("删除 {} 表记录失败：{e}", table.name()))?;
            removed.is_some()
        };
        self.commit(tx)?;
        if existed {
            self.invalidate_index_for(table);
        }
        Ok(existed)
    }

    /// Atomically applies puts and deletes inside a single `redb` write transaction.
    pub fn apply_batch(
        &self,
        table: TableId,
        puts: &[(String, Vec<u8>)],
        deletes: &[String],
    ) -> Result<(), String> {
        if puts.is_empty() && deletes.is_empty() {
            return Ok(());
        }
        let mut encrypted = Vec::with_capacity(puts.len());
        for (key, value) in puts {
            let blob = self.cipher.encrypt(table.name(), key, value)?;
            encrypted.push((key.as_str(), blob));
        }
        let tx = self.begin_write()?;
        {
            let mut handle = tx
                .open_table(table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
            for key in deletes {
                handle
                    .remove(key.as_str())
                    .map_err(|e| format!("删除 {} 表记录失败：{e}", table.name()))?;
            }
            for (key, blob) in &encrypted {
                handle
                    .insert(*key, blob.as_slice())
                    .map_err(|e| format!("写入 {} 表失败：{e}", table.name()))?;
            }
        }
        self.commit(tx)?;
        self.invalidate_index_for(table);
        Ok(())
    }

    /// Keys in `table` starting with `prefix`, without decrypting the values.
    pub(crate) fn list_keys(&self, table: TableId, prefix: &str) -> Result<Vec<String>, String> {
        let read = self.begin_read()?;
        let handle = match read.open_table(table.definition()) {
            Ok(handle) => handle,
            Err(TableError::TableDoesNotExist(_)) => return Ok(Vec::new()),
            Err(e) => return Err(format!("打开 {} 表失败：{e}", table.name())),
        };
        let range = handle
            .range(prefix..)
            .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
        let mut keys = Vec::new();
        for item in range {
            let (key, _value) = item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
            if !key.value().starts_with(prefix) {
                break;
            }
            keys.push(key.value().to_string());
        }
        Ok(keys)
    }

    /// Range scan of all keys starting with `prefix`, values decrypted.
    pub fn list_prefix(
        &self,
        table: TableId,
        prefix: &str,
    ) -> Result<Vec<(String, Vec<u8>)>, String> {
        let read = self.begin_read()?;
        let mut out: Vec<(String, Vec<u8>)> = Vec::new();
        match read.open_table(table.definition()) {
            Ok(handle) => {
                let range = handle
                    .range(prefix..)
                    .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                for item in range {
                    let (key, value) =
                        item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                    let key_str = key.value();
                    if !key_str.starts_with(prefix) {
                        break;
                    }
                    let plain = self.cipher.decrypt(table.name(), key_str, value.value())?;
                    out.push((key_str.to_string(), plain));
                }
            }
            Err(TableError::TableDoesNotExist(_)) => return Ok(Vec::new()),
            Err(e) => return Err(format!("打开 {} 表失败：{e}", table.name())),
        }
        Ok(out)
    }

    /// Deletes every record matching `prefix` in one transaction.
    pub fn delete_prefix(&self, table: TableId, prefix: &str) -> Result<u32, String> {
        let mut removed = 0u32;
        let tx = self.begin_write()?;
        {
            let mut handle = tx
                .open_table(table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
            let mut doomed: Vec<String> = Vec::new();
            {
                let range = handle
                    .range(prefix..)
                    .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                for item in range {
                    let (key, _value) =
                        item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                    let key = key.value();
                    if !key.starts_with(prefix) {
                        break;
                    }
                    doomed.push(key.to_string());
                }
            }
            for key in doomed {
                let removed_row = handle
                    .remove(key.as_str())
                    .map_err(|e| format!("删除 {} 表记录失败：{e}", table.name()))?;
                if removed_row.is_some() {
                    removed += 1;
                }
            }
        }
        self.commit(tx)?;
        if removed > 0 {
            self.invalidate_index_for(table);
        }
        Ok(removed)
    }

    /// Drops every record of `table`.
    pub fn clear_table(&self, table: TableId) -> Result<(), String> {
        let tx = self.begin_write()?;
        {
            let mut handle = tx
                .open_table(table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
            let mut doomed: Vec<String> = Vec::new();
            {
                let range = handle
                    .iter()
                    .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                for item in range {
                    let (key, _value) =
                        item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                    doomed.push(key.value().to_string());
                }
            }
            for key in doomed {
                handle
                    .remove(key.as_str())
                    .map_err(|e| format!("删除 {} 表记录失败：{e}", table.name()))?;
            }
        }
        self.commit(tx)?;
        self.invalidate_index_for(table);
        Ok(())
    }

    /// Atomically applies puts, deletes, and optional clears across one or more
    /// tables inside a single `redb` write transaction.
    pub fn apply_multi_batch(&self, ops: &[TableBatchOp]) -> Result<(), String> {
        if ops.is_empty()
            || ops
                .iter()
                .all(|op| !op.clear_first && op.puts.is_empty() && op.deletes.is_empty())
        {
            return Ok(());
        }
        let mut encrypted_ops = Vec::with_capacity(ops.len());
        for op in ops {
            let mut puts = Vec::with_capacity(op.puts.len());
            for (key, value) in &op.puts {
                let blob = self.cipher.encrypt(op.table.name(), key, value)?;
                puts.push((key.as_str(), blob));
            }
            encrypted_ops.push((op, puts));
        }
        let tx = self.begin_write()?;
        for (op, puts) in &encrypted_ops {
            let mut handle = tx
                .open_table(op.table.definition())
                .map_err(|e| format!("打开 {} 表失败：{e}", op.table.name()))?;
            if op.clear_first {
                let mut doomed: Vec<String> = Vec::new();
                {
                    let range = handle
                        .iter()
                        .map_err(|e| format!("扫描 {} 表失败：{e}", op.table.name()))?;
                    for item in range {
                        let (key, _value) =
                            item.map_err(|e| format!("扫描 {} 表失败：{e}", op.table.name()))?;
                        doomed.push(key.value().to_string());
                    }
                }
                for key in doomed {
                    handle
                        .remove(key.as_str())
                        .map_err(|e| format!("删除 {} 表记录失败：{e}", op.table.name()))?;
                }
            } else {
                for key in &op.deletes {
                    handle
                        .remove(key.as_str())
                        .map_err(|e| format!("删除 {} 表记录失败：{e}", op.table.name()))?;
                }
            }
            for (key, blob) in puts {
                handle
                    .insert(*key, blob.as_slice())
                    .map_err(|e| format!("写入 {} 表失败：{e}", op.table.name()))?;
            }
        }
        self.commit(tx)?;
        for op in ops {
            self.invalidate_index_for(op.table);
        }
        Ok(())
    }

    /// Number of rows in `table`.
    pub fn table_len(&self, table: TableId) -> Result<u64, String> {
        let read = self.begin_read()?;
        match read.open_table(table.definition()) {
            Ok(handle) => handle
                .len()
                .map_err(|e| format!("统计 {} 表失败：{e}", table.name())),
            Err(TableError::TableDoesNotExist(_)) => Ok(0),
            Err(e) => Err(format!("打开 {} 表失败：{e}", table.name())),
        }
    }

    // -- one-shot migration --------------------------------------------

    /// Whether `store_name` was already migrated into this database.
    pub fn is_migrated(&self, store_name: &str) -> Result<bool, String> {
        let marker = migration_marker_key(store_name);
        match self.get(TableId::Meta, &marker)? {
            Some(value) => Ok(value == MIGRATION_MARKER),
            None => Ok(false),
        }
    }

    /// Writes every migrated entry plus the `migrated:<store>` marker inside a
    /// single atomic `redb` write transaction.
    ///
    /// Either the whole legacy store lands and is marked migrated, or nothing
    /// does — a crash mid-copy leaves no marker, so the next boot re-copies.
    pub fn commit_migration_batch(
        &self,
        store_name: &str,
        table: TableId,
        entries: &[(String, Vec<u8>)],
    ) -> Result<u32, String> {
        if table == TableId::Meta {
            return Err("迁移目标不能是 meta 表".to_string());
        }
        let marker_key = migration_marker_key(store_name);
        let tx = self.begin_write()?;
        {
            {
                let mut handle = tx
                    .open_table(table.definition())
                    .map_err(|e| format!("打开 {} 表失败：{e}", table.name()))?;
                for (key, value) in entries {
                    let blob = self.cipher.encrypt(table.name(), key, value)?;
                    handle
                        .insert(key.as_str(), blob.as_slice())
                        .map_err(|e| format!("写入 {} 表失败：{e}", table.name()))?;
                }
            }
            let mut meta = tx
                .open_table(META)
                .map_err(|e| format!("打开 meta 表失败：{e}"))?;
            let blob = self
                .cipher
                .encrypt(TableId::Meta.name(), &marker_key, MIGRATION_MARKER)?;
            meta.insert(marker_key.as_str(), blob.as_slice())
                .map_err(|e| format!("写入迁移标记失败：{e}"))?;
        }
        self.commit(tx)?;
        self.invalidate_index_for(table);
        Ok(entries.len() as u32)
    }

    // -- crate-internal plumbing ---------------------------------------

    #[inline]
    pub(crate) fn cipher_ref(&self) -> &RecordCipher {
        &self.cipher
    }

    pub(crate) fn invalidate_index_for(&self, table: TableId) {
        match table {
            TableId::ChapterCacheMeta | TableId::ChapterCacheBody => {
                if let Ok(mut guard) = self.cache_index.write() {
                    *guard = None;
                }
            }
            TableId::ReaderUnderlines => {
                if let Ok(mut guard) = self.underline_index.lock() {
                    *guard = None;
                }
            }
            _ => {}
        }
    }

    pub(crate) fn begin_write(&self) -> Result<WriteTransaction, String> {
        self.db
            .begin_write()
            .map_err(|e| format!("开启写事务失败：{e}"))
    }

    pub(crate) fn begin_read(&self) -> Result<ReadTransaction, String> {
        self.db
            .begin_read()
            .map_err(|e| format!("开启读事务失败：{e}"))
    }

    pub(crate) fn commit(&self, tx: WriteTransaction) -> Result<(), String> {
        tx.commit().map_err(|e| format!("提交写事务失败：{e}"))
    }

    /// Prefix scan decoded directly into typed records using one reusable
    /// plaintext scratch buffer (eliminating per-row `Vec<u8>` allocations).
    pub(crate) fn scan_json<T: DeserializeOwned>(
        &self,
        table: TableId,
        prefix: &str,
    ) -> Result<Vec<(String, T)>, String> {
        let read = self.begin_read()?;
        let mut out: Vec<(String, T)> = Vec::new();
        let mut scratch = Vec::with_capacity(512);
        match read.open_table(table.definition()) {
            Ok(handle) => {
                let range = handle
                    .range(prefix..)
                    .map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                for item in range {
                    let (key, value) =
                        item.map_err(|e| format!("扫描 {} 表失败：{e}", table.name()))?;
                    let key_str = key.value();
                    if !key_str.starts_with(prefix) {
                        break;
                    }
                    self.cipher
                        .decrypt_into(table.name(), key_str, value.value(), &mut scratch)?;
                    let decoded: T = serde_json::from_slice(&scratch)
                        .map_err(|e| format!("{} 记录无法解析（{key_str}）：{e}", table.name()))?;
                    out.push((key_str.to_string(), decoded));
                }
            }
            Err(TableError::TableDoesNotExist(_)) => return Ok(Vec::new()),
            Err(e) => return Err(format!("打开 {} 表失败：{e}", table.name())),
        }
        Ok(out)
    }
}
