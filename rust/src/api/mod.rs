//! flutter_rust_bridge surface - the public entry point of the Rust core.
//!
//! Architecture decision and consequences:
//! .agents/notes/implemented/architecture/2026-09-23-rust-native-core-migration.md
//! Behaviour contract: docs/migration/rust-migration-contracts.md
//!
//! Flutter calls [request] for every backend call; the loopback HTTP adapter
//! (`server.rs`) serves the same routes to external HTTP clients. Requests
//! carry an id so they can be cancelled: cancelling drops the in-flight dispatch
//! future, which tears down the awaiting reqwest call, any retry backoff and
//! any not-yet-submitted write. A write that the filesystem has already accepted
//! is not rolled back - Tokio file I/O is not cancellable once submitted - so
//! cancellation is a "stop the work", not a transaction.

use std::collections::HashMap;
use std::future::Future;
#[cfg(target_os = "android")]
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use tokio::sync::RwLock;

use fqapi_crypto::sign::Manager;
use fqapi_endpoints::endpoints::{Ctx, Server};
use fqapi_endpoints::filter::FilterManager;
use fqapi_endpoints::CancelToken;
use fqapi_upstream::config::Config;
use fqapi_upstream::device::DevicePool;
use fqapi_upstream::upstream::UpstreamClient;

pub use crate::fanqie_dto::{
    CaptureIdentitiesDto, FanqieCountResultDto, FanqieFolderCreateResultDto, FanqieFolderDto,
    FanqieFoldersResultDto, FanqieHistoryPageDto, FanqieHistoryPreviewDto, FanqieImportPreviewDto,
    FanqiePushResultDto, FanqieRedactResultDto, FanqieSessionUpdateDto, LocalProxyCandidateDto,
};
pub use crate::reader::{
    BlockDialogueRangesDto, BlockReplacementDto, CueEntryInputDto, CueLayoutBlockInputDto,
    CueSpanOutputDto, DialogueRangeDto, ImportedBookDto, ImportedChapterDto, ParsedBlkSpan,
    ParsedChapter, ParsedChapterBlock, PreparedChapterResult, ReplacementRuleInput,
    RuleValidationOutcome, SearchChapterResultDto, SearchMatchDto, SearchParagraphInputDto,
    SubtitleAnchorInput, SubtitleCue, TextOffsetEditDto, TextOffsetStageDto, TextRangeU16Dto,
};
pub use crate::storage_audio_dto::{
    AudioTransferParamsDto, AudioTransferProgressDto, AudioTransferResultDto, BookmarkRecordDto,
    ChapterCacheBatchEntryDto, ChapterCacheBookSummaryDto, ChapterCacheStatsDto, DayMinutesDto,
    HistoryStatsInputDto, LogRecordDto, ReadTimeEntryInputDto, ReadingRankItemDto,
    ReadingStatsSummaryDto, StoreKvEntryDto, StoreTableBatchDto, UnderlineRecordDto,
    VoiceSwitchCueInputDto, VoiceSwitchMatchResultDto, VoiceSwitchPointInputDto, ZipEntryInputDto,
};

#[derive(Debug, Clone)]
pub struct BridgeResponse {
    pub status: u16,
    pub content_type: String,
    pub body: Vec<u8>,
}

struct Core {
    generation: u64,
    server: Arc<Server>,
    port: u16,
    token: String,
    task: Option<tokio::task::JoinHandle<()>>,
}

static CORE: LazyLock<RwLock<Option<Arc<Core>>>> = LazyLock::new(|| RwLock::new(None));
static STORAGE: LazyLock<RwLock<Option<Arc<fqapi_storage::EncryptedStore>>>> =
    LazyLock::new(|| RwLock::new(None));
static STORAGE_LOCK: LazyLock<tokio::sync::Mutex<()>> =
    LazyLock::new(|| tokio::sync::Mutex::new(()));
/// Serializes the whole initialization and shutdown state machine. Concurrent
/// `init` callers therefore share one startup and all observe `"running"`
/// instead of racing for the listening port.
static INIT_LOCK: LazyLock<tokio::sync::Mutex<()>> = LazyLock::new(|| tokio::sync::Mutex::new(()));
static GENERATION: AtomicU64 = AtomicU64::new(0);
/// In-flight calls keyed by request id. Each entry remembers the core
/// generation it belongs to, so cleanup after a restart can only remove its own
/// entry and never a newer core's registration.
static INFLIGHT: LazyLock<Mutex<HashMap<String, (u64, CancelToken)>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
/// Ids cancelled before their `request` registered. Bounded so a caller that
/// cancels junk ids cannot grow memory without limit.
static PRE_CANCELLED: LazyLock<Mutex<Vec<String>>> = LazyLock::new(|| Mutex::new(Vec::new()));
const PRE_CANCELLED_LIMIT: usize = 256;

/// Provisions the key used to encrypt the device-pool file at rest
/// (P1-2). Dart calls this at startup, before `init`, with a 32-byte key
/// from the secure-storage key infrastructure (separate key material from
/// the Hive box key). The pool migrates a legacy plaintext file to
/// encrypted on the next save; without a provisioned key the pool keeps
/// the old plaintext behavior and logs a warning.
pub fn set_device_pool_key(key: Vec<u8>) -> Result<(), String> {
    fqapi_crypto::pool_crypto::provision_pool_key(key)
}

/// Backend core version.
pub fn version() -> String {
    format!("fqapi_core {}", env!("CARGO_PKG_VERSION"))
}

/// Parses upstream chapter HTML markup off the Dart UI thread.
pub async fn parse_chapter_html_native(
    source: String,
    base_url: Option<String>,
) -> Result<ParsedChapter, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_reader::html_parser::parse_chapter_html(&source, base_url.as_deref()).into()
    })
    .await
    .map_err(|e| format!("parse_chapter_html task failed: {e}"))
}

/// Decodes a structured v2 chapter cache or plain chapter text off the Dart UI thread.
pub async fn parse_chapter_cache_native(cache_text: String) -> Result<ParsedChapter, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_reader::html_parser::parse_chapter_cache_text(&cache_text).map(Into::into)
    })
    .await
    .map_err(|e| format!("parse_chapter_cache task failed: {e}"))?
}

/// Decodes cached chapter text and runs replacement and optional dialogue scan.
pub async fn prepare_chapter_native(
    cache_text: String,
    chapter_title: String,
    replacement_enabled: bool,
    replacement_rules: Vec<ReplacementRuleInput>,
    compute_dialogue_ranges: bool,
) -> Result<PreparedChapterResult, String> {
    tokio::task::spawn_blocking(move || {
        let rules: Vec<fqapi_reader::ReplacementRuleInput> =
            replacement_rules.into_iter().map(Into::into).collect();
        fqapi_reader::prepare_chapter(
            &cache_text,
            &chapter_title,
            replacement_enabled,
            &rules,
            compute_dialogue_ranges,
        )
        .map(Into::into)
    })
    .await
    .map_err(|e| format!("prepare_chapter task failed: {e}"))?
}

/// Validates replacement rules (structure, regex compilation, template group bounds).
pub async fn validate_replacement_rules_native(
    rules: Vec<ReplacementRuleInput>,
) -> Result<RuleValidationOutcome, String> {
    tokio::task::spawn_blocking(move || {
        let rules: Vec<fqapi_reader::ReplacementRuleInput> =
            rules.into_iter().map(Into::into).collect();
        fqapi_reader::replacement::validate_replacement_rules(&rules).into()
    })
    .await
    .map_err(|e| format!("validate_replacement_rules task failed: {e}"))
}

/// Synthesizes a linear subtitle track from chapter text, duration and optional time anchors.
pub async fn synthesize_subtitles_native(
    text: String,
    duration_ms: i32,
    anchors: Vec<SubtitleAnchorInput>,
) -> Result<Vec<SubtitleCue>, String> {
    tokio::task::spawn_blocking(move || {
        let inputs: Vec<fqapi_reader::subtitle::SubtitleAnchorInput> =
            anchors.into_iter().map(Into::into).collect();
        fqapi_reader::subtitle::synthesize_subtitles(&text, duration_ms, &inputs)
            .into_iter()
            .map(Into::into)
            .collect()
    })
    .await
    .map_err(|e| format!("synthesize_subtitles task failed: {e}"))
}

/// Splits text into display sentences off the Dart UI thread.
pub async fn split_sentences_native(text: String) -> Result<Vec<String>, String> {
    tokio::task::spawn_blocking(move || fqapi_reader::subtitle::split_sentences(&text))
        .await
        .map_err(|e| format!("split_sentences task failed: {e}"))
}

/// Extracts AndroidX Palette primary hue from raw RGBA bytes off the Dart UI thread.
pub async fn extract_cover_palette_hue_native(
    rgba: Vec<u8>,
    stride: u32,
) -> Result<Option<f64>, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_reader::palette::cover_palette_hue_from_rgba(&rgba, stride as usize)
    })
    .await
    .map_err(|e| format!("extract_cover_palette_hue task failed: {e}"))
}

/// Parses and stores an imported TXT/EPUB book from raw bytes off the Dart UI thread.
pub async fn import_local_book_from_bytes_native(
    root_dir: String,
    file_name: String,
    bytes: Vec<u8>,
    decoded_text: Option<String>,
    source_byte_length: Option<u64>,
) -> Result<ImportedBookDto, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::import_local_book_from_bytes(
            &root_dir,
            &file_name,
            &bytes,
            decoded_text.as_deref(),
            source_byte_length,
        )
        .map(Into::into)
    })
    .await
    .map_err(|e| format!("import_local_book_from_bytes task failed: {e}"))?
}

/// Lists imported local books under `root_dir`, newest first.
pub async fn list_imported_books_native(root_dir: String) -> Result<Vec<ImportedBookDto>, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::list_imported_books(&root_dir)
            .map(|books| books.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("list_imported_books task failed: {e}"))?
}

/// Loads one imported local book manifest.
pub async fn load_imported_book_native(
    root_dir: String,
    book_id: String,
) -> Result<Option<ImportedBookDto>, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::load_imported_book(&root_dir, &book_id).map(|b| b.map(Into::into))
    })
    .await
    .map_err(|e| format!("load_imported_book task failed: {e}"))?
}

/// Reads the UTF-8 chapter body of an imported local book.
pub async fn read_imported_chapter_native(
    root_dir: String,
    book_id: String,
    chapter_id: String,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::read_imported_chapter(&root_dir, &book_id, &chapter_id)
    })
    .await
    .map_err(|e| format!("read_imported_chapter task failed: {e}"))?
}

/// Deletes an imported local book directory.
pub async fn delete_imported_book_native(
    root_dir: String,
    book_id: String,
) -> Result<bool, String> {
    tokio::task::spawn_blocking(move || fqapi_book_io::delete_imported_book(&root_dir, &book_id))
        .await
        .map_err(|e| format!("delete_imported_book task failed: {e}"))?
}

/// Formats and strips leading title / invisible markers for one exported chapter body.
pub async fn export_chapter_body_native(
    raw_text: String,
    chapter_title: String,
) -> Result<Option<String>, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::export_chapter_body(&raw_text, &chapter_title)
    })
    .await
    .map_err(|e| format!("export_chapter_body task failed: {e}"))
}

/// Sanitizes a book title into a cross-platform TXT export filename.
pub fn export_file_name_native(title: String) -> String {
    fqapi_book_io::export_file_name(&title)
}

/// Literal Unicode case-insensitive search across chapter paragraphs in UTF-16 offsets.
pub async fn search_chapter_text_native(
    paragraphs: Vec<SearchParagraphInputDto>,
    query: String,
    limit: u32,
) -> Result<SearchChapterResultDto, String> {
    tokio::task::spawn_blocking(move || {
        let inputs: Vec<fqapi_reader::search::SearchParagraphInput> = paragraphs
            .into_iter()
            .map(|p| fqapi_reader::search::SearchParagraphInput {
                start: p.start,
                text: p.text,
            })
            .collect();
        fqapi_reader::search::search_chapter_text(&inputs, &query, limit as usize).map(|res| {
            SearchChapterResultDto {
                matches: res
                    .matches
                    .into_iter()
                    .map(|m| SearchMatchDto {
                        start: m.start,
                        end: m.end,
                        paragraph: m.paragraph,
                    })
                    .collect(),
                truncated: res.truncated,
            }
        })
    })
    .await
    .map_err(|e| format!("search_chapter_text task failed: {e}"))?
}

/// Sweeps the oldest regular files directly inside `root_dir` until total bytes
/// are within `limit_bytes` (`fqapi-storage::cache_sweep`).
pub async fn enforce_image_cache_budget_native(
    root_dir: String,
    limit_bytes: u64,
) -> Result<u64, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_storage::enforce_image_cache_budget(std::path::Path::new(&root_dir), limit_bytes)
    })
    .await
    .map_err(|e| format!("enforce_image_cache_budget task failed: {e}"))
}

/// Redacts credentials, cookies, bearer tokens, and capability paths from one log string.
#[flutter_rust_bridge::frb(sync)]
pub fn sanitize_log_text_sync(input: String) -> String {
    fqapi_reader::log_redact::sanitize_log_text(&input)
}

/// Parses persisted log text into redacted records, keeping the newest `max_entries`.
pub async fn parse_log_text_native(
    text: String,
    max_entries: Option<u32>,
) -> Result<Vec<LogRecordDto>, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_reader::log_parse::parse_log_text(&text, max_entries.map(|n| n as usize))
            .into_iter()
            .map(Into::into)
            .collect()
    })
    .await
    .map_err(|e| format!("parse_log_text task failed: {e}"))
}

/// Redacts formatted log entries and joins them with newlines for copy, share or export.
pub async fn join_redacted_logs_native(entries: Vec<String>) -> Result<String, String> {
    tokio::task::spawn_blocking(move || fqapi_reader::log_parse::join_redacted(&entries))
        .await
        .map_err(|e| format!("join_redacted_logs task failed: {e}"))
}

/// Fetches, decrypts, and parses a chapter directly in Rust without a Dart JSON/HTML round-trip.
pub async fn fetch_and_parse_chapter_native(
    request_id: String,
    item_id: String,
    base_url: Option<String>,
    timeout_ms: i64,
) -> Result<ParsedChapter, String> {
    let (server, generation) = {
        let guard = CORE.read().await;
        match guard.as_ref() {
            Some(core) => (core.server.clone(), core.generation),
            None => return Err("backend not initialized".to_string()),
        }
    };

    if !request_id.is_empty() && take_pre_cancelled(&request_id) {
        return Err("cancelled".to_string());
    }

    let token = server.lifetime.child_token();
    if !request_id.is_empty() {
        if let Ok(mut m) = INFLIGHT.lock() {
            m.insert(request_id.clone(), (generation, token.clone()));
        }
        if take_pre_cancelled(&request_id) {
            token.cancel();
        }
    }
    let _inflight = InflightRegistration::new(&request_id, generation);

    let deadline = if timeout_ms > 0 {
        Some(Duration::from_millis(timeout_ms as u64))
    } else {
        None
    };

    let outcome = race_dispatch(&token, deadline, async {
        fqapi_endpoints::fetch_and_parse_chapter(&server, &item_id, base_url.as_deref()).await
    })
    .await;

    if !request_id.is_empty() {
        release_inflight(&request_id, generation);
    }

    match outcome {
        RaceOutcome::Cancelled => Err("cancelled".to_string()),
        RaceOutcome::TimedOut => Err("timeout".to_string()),
        RaceOutcome::Done(result) => result.map(Into::into),
    }
}

async fn get_storage() -> Result<Arc<fqapi_storage::EncryptedStore>, String> {
    let guard = STORAGE.read().await;
    guard
        .as_ref()
        .cloned()
        .ok_or_else(|| "encrypted storage not initialized".to_string())
}

fn parse_table_id(name: &str) -> Result<fqapi_storage::TableId, String> {
    fqapi_storage::TableId::from_name(name).ok_or_else(|| format!("unknown storage table: {name}"))
}

/// Initializes the unified encrypted `redb` store. Idempotent once opened.
pub async fn init_encrypted_store_native(
    db_path: String,
    key: Vec<u8>,
    allow_quarantine: bool,
) -> Result<bool, String> {
    let _guard = STORAGE_LOCK.lock().await;
    {
        let existing = STORAGE.read().await;
        if existing.is_some() {
            return Ok(true);
        }
    }
    let store = tokio::task::spawn_blocking(move || {
        fqapi_storage::EncryptedStore::open(std::path::Path::new(&db_path), &key, allow_quarantine)
    })
    .await
    .map_err(|e| format!("init_encrypted_store task failed: {e}"))??;
    let mut guard = STORAGE.write().await;
    *guard = Some(Arc::new(store));
    Ok(true)
}

pub async fn store_is_migrated_native(store_name: String) -> Result<bool, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.is_migrated(&store_name))
        .await
        .map_err(|e| format!("store_is_migrated task failed: {e}"))?
}

pub async fn store_commit_migration_native(
    store_name: String,
    table: String,
    entries: Vec<StoreKvEntryDto>,
) -> Result<u32, String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || {
        let pairs: Vec<(String, Vec<u8>)> = entries.into_iter().map(|e| (e.key, e.value)).collect();
        store.commit_migration_batch(&store_name, table_id, &pairs)
    })
    .await
    .map_err(|e| format!("store_commit_migration task failed: {e}"))?
}

pub async fn store_kv_get_native(table: String, key: String) -> Result<Option<Vec<u8>>, String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || store.get(table_id, &key))
        .await
        .map_err(|e| format!("store_kv_get task failed: {e}"))?
}

pub async fn store_kv_put_native(table: String, key: String, value: Vec<u8>) -> Result<(), String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || store.put(table_id, &key, &value))
        .await
        .map_err(|e| format!("store_kv_put task failed: {e}"))?
}

pub async fn store_kv_delete_native(table: String, key: String) -> Result<bool, String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || store.delete(table_id, &key))
        .await
        .map_err(|e| format!("store_kv_delete task failed: {e}"))?
}

pub async fn store_kv_list_prefix_native(
    table: String,
    prefix: String,
) -> Result<Vec<StoreKvEntryDto>, String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || {
        store.list_prefix(table_id, &prefix).map(|rows| {
            rows.into_iter()
                .map(|(key, value)| StoreKvEntryDto { key, value })
                .collect()
        })
    })
    .await
    .map_err(|e| format!("store_kv_list_prefix task failed: {e}"))?
}

pub async fn store_kv_apply_batch_native(
    table: String,
    puts: Vec<StoreKvEntryDto>,
    deletes: Vec<String>,
) -> Result<(), String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || {
        let pairs: Vec<(String, Vec<u8>)> = puts.into_iter().map(|e| (e.key, e.value)).collect();
        store.apply_batch(table_id, &pairs, &deletes)
    })
    .await
    .map_err(|e| format!("store_kv_apply_batch task failed: {e}"))?
}

pub async fn store_kv_clear_native(table: String) -> Result<(), String> {
    let store = get_storage().await?;
    let table_id = parse_table_id(&table)?;
    tokio::task::spawn_blocking(move || store.clear_table(table_id))
        .await
        .map_err(|e| format!("store_kv_clear task failed: {e}"))?
}

pub async fn store_kv_apply_multi_batch_native(ops: Vec<StoreTableBatchDto>) -> Result<(), String> {
    let store = get_storage().await?;
    let mut parsed = Vec::with_capacity(ops.len());
    for op in ops {
        let table = parse_table_id(&op.table)?;
        parsed.push(fqapi_storage::TableBatchOp {
            table,
            puts: op.puts.into_iter().map(|e| (e.key, e.value)).collect(),
            deletes: op.deletes,
            clear_first: op.clear_first,
        });
    }
    tokio::task::spawn_blocking(move || store.apply_multi_batch(&parsed))
        .await
        .map_err(|e| format!("store_kv_apply_multi_batch task failed: {e}"))?
}

pub async fn underline_load_chapter_native(
    book_id: String,
    chapter_id: String,
) -> Result<Vec<UnderlineRecordDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store
            .underline_load_chapter(&book_id, &chapter_id)
            .map(|items| items.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("underline_load_chapter task failed: {e}"))?
}

pub async fn underline_load_book_native(
    book_id: String,
) -> Result<Vec<UnderlineRecordDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store
            .underline_load_book(&book_id)
            .map(|items| items.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("underline_load_book task failed: {e}"))?
}

pub async fn underline_load_all_native() -> Result<Vec<UnderlineRecordDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store
            .underline_load_all()
            .map(|items| items.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("underline_load_all task failed: {e}"))?
}

pub async fn underline_save_native(record: UnderlineRecordDto) -> Result<(), String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        let rec: fqapi_storage::UnderlineRecord = record.into();
        store.underline_save(&rec)
    })
    .await
    .map_err(|e| format!("underline_save task failed: {e}"))?
}

pub async fn underline_delete_native(storage_key: String) -> Result<bool, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.underline_delete_by_key(&storage_key))
        .await
        .map_err(|e| format!("underline_delete task failed: {e}"))?
}

pub async fn underline_clear_book_native(book_id: String) -> Result<u32, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        let prefix = format!("{book_id}\0");
        store.delete_prefix(fqapi_storage::TableId::ReaderUnderlines, &prefix)
    })
    .await
    .map_err(|e| format!("underline_clear_book task failed: {e}"))?
}

pub async fn bookmark_load_book_native(book_id: String) -> Result<Vec<BookmarkRecordDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store
            .bookmark_load_book(&book_id)
            .map(|items| items.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("bookmark_load_book task failed: {e}"))?
}

pub async fn bookmark_load_all_native() -> Result<Vec<BookmarkRecordDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store
            .bookmark_load_all()
            .map(|items| items.into_iter().map(Into::into).collect())
    })
    .await
    .map_err(|e| format!("bookmark_load_all task failed: {e}"))?
}

pub async fn bookmark_save_native(record: BookmarkRecordDto) -> Result<(), String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        let rec: fqapi_storage::BookmarkRecord = record.into();
        store.bookmark_save(&rec)
    })
    .await
    .map_err(|e| format!("bookmark_save task failed: {e}"))?
}

pub async fn bookmark_delete_native(
    book_id: String,
    chapter_id: String,
    source_offset: i64,
) -> Result<bool, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.bookmark_delete(&book_id, &chapter_id, source_offset))
        .await
        .map_err(|e| format!("bookmark_delete task failed: {e}"))?
}

pub async fn chapter_cache_read_native(
    book_id: String,
    chapter_id: String,
    now_us: i64,
) -> Result<Option<String>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_read(&book_id, &chapter_id, now_us))
        .await
        .map_err(|e| format!("chapter_cache_read task failed: {e}"))?
}

#[allow(clippy::too_many_arguments)]
pub async fn chapter_cache_write_native(
    book_id: String,
    chapter_id: String,
    title: String,
    text: String,
    pinned: bool,
    max_entries: u32,
    max_bytes: u64,
    now_us: i64,
) -> Result<(), String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store.chapter_cache_write_with_limits(
            &book_id,
            &chapter_id,
            &title,
            &text,
            pinned,
            max_entries as usize,
            max_bytes,
            now_us,
        )
    })
    .await
    .map_err(|e| format!("chapter_cache_write task failed: {e}"))?
}

/// Atomically commits fresh pinned chapters for one book in a single `redb`
/// write transaction, returning `false` on missing catalogue or collision.
pub async fn chapter_cache_try_write_batch_native(
    book_id: String,
    entries: Vec<ChapterCacheBatchEntryDto>,
    max_bytes: u64,
    now_us: i64,
) -> Result<bool, String> {
    let store = get_storage().await?;
    let converted: Vec<fqapi_storage::ChapterCacheBatchEntry> =
        entries.into_iter().map(Into::into).collect();
    tokio::task::spawn_blocking(move || {
        store.chapter_cache_try_write_batch(&book_id, &converted, max_bytes, now_us)
    })
    .await
    .map_err(|e| format!("chapter_cache_try_write_batch task failed: {e}"))?
}

/// Pure same-chapter voice-switch alignment in Rust (`fqapi-audio::playback`):
/// prefers timepoints, then unique/split/merged subtitles, then duration ratio,
/// else elapsed position.
#[flutter_rust_bridge::frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn match_voice_switch_position_native(
    from_points: Vec<VoiceSwitchPointInputDto>,
    to_points: Vec<VoiceSwitchPointInputDto>,
    from_cues: Vec<VoiceSwitchCueInputDto>,
    to_cues: Vec<VoiceSwitchCueInputDto>,
    old_position_ms: i64,
    old_duration_ms: i64,
    new_duration_ms: i64,
    chapter_id: String,
) -> VoiceSwitchMatchResultDto {
    let fp: Vec<fqapi_audio::VoiceSwitchPointInput> =
        from_points.into_iter().map(Into::into).collect();
    let tp: Vec<fqapi_audio::VoiceSwitchPointInput> =
        to_points.into_iter().map(Into::into).collect();
    let fc: Vec<fqapi_audio::VoiceSwitchCueInput> = from_cues.into_iter().map(Into::into).collect();
    let tc: Vec<fqapi_audio::VoiceSwitchCueInput> = to_cues.into_iter().map(Into::into).collect();
    fqapi_audio::match_voice_switch_position(
        &fp,
        &tp,
        &fc,
        &tc,
        old_position_ms,
        old_duration_ms,
        new_duration_ms,
        &chapter_id,
    )
    .into()
}

pub async fn chapter_cache_ids_native(book_id: String) -> Result<Vec<String>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_ids(&book_id))
        .await
        .map_err(|e| format!("chapter_cache_ids task failed: {e}"))?
}

pub async fn chapter_cache_save_book_native(
    book_id: String,
    catalog_json: String,
) -> Result<(), String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_save_book(&book_id, &catalog_json))
        .await
        .map_err(|e| format!("chapter_cache_save_book task failed: {e}"))?
}

pub async fn chapter_cache_load_book_native(book_id: String) -> Result<Option<String>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_load_book(&book_id))
        .await
        .map_err(|e| format!("chapter_cache_load_book task failed: {e}"))?
}

pub async fn chapter_cache_delete_book_native(book_id: String) -> Result<u32, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_delete_book(&book_id))
        .await
        .map_err(|e| format!("chapter_cache_delete_book task failed: {e}"))?
}

pub async fn chapter_cache_stats_native(
    book_id: Option<String>,
) -> Result<ChapterCacheStatsDto, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || match book_id.as_deref() {
        None => store.chapter_cache_stats().map(Into::into),
        Some(id) => store.chapter_cache_stats_for_book(id).map(Into::into),
    })
    .await
    .map_err(|e| format!("chapter_cache_stats task failed: {e}"))?
}

pub async fn chapter_cache_list_books_native() -> Result<Vec<ChapterCacheBookSummaryDto>, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || {
        store.chapter_cache_list_books().map(|items| {
            items
                .into_iter()
                .filter(|item| item.chapter_count > 0)
                .map(Into::into)
                .collect()
        })
    })
    .await
    .map_err(|e| format!("chapter_cache_list_books task failed: {e}"))?
}

/// Aggregates reading statistics off the Dart UI thread.
pub async fn compute_reading_stats_native(
    read_time: Vec<ReadTimeEntryInputDto>,
    history: Vec<HistoryStatsInputDto>,
    today_year: i32,
    today_month: u32,
    today_day: u32,
    tz_offset_ms: i64,
) -> Result<ReadingStatsSummaryDto, String> {
    tokio::task::spawn_blocking(move || {
        let rt: Vec<fqapi_storage::stats::ReadTimeEntryInput> = read_time
            .into_iter()
            .map(|r| fqapi_storage::stats::ReadTimeEntryInput {
                day_key: r.day_key,
                book_id: r.book_id,
                seconds: r.seconds,
                kind: r.kind,
            })
            .collect();
        let hist: Vec<fqapi_storage::stats::HistoryStatsInput> = history
            .into_iter()
            .map(|h| fqapi_storage::stats::HistoryStatsInput {
                id: h.id,
                kind: h.kind,
                time_ms: h.time_ms,
                index: h.index,
            })
            .collect();
        let s = fqapi_storage::stats::compute_reading_stats(
            &rt,
            &hist,
            today_year,
            today_month,
            today_day,
            tz_offset_ms,
        );
        ReadingStatsSummaryDto {
            day_minutes: s
                .day_minutes
                .into_iter()
                .map(|d| DayMinutesDto {
                    day_key: d.day_key,
                    minutes: d.minutes,
                })
                .collect(),
            rank: s
                .rank
                .into_iter()
                .map(|r| ReadingRankItemDto {
                    id: r.id,
                    kind: r.kind,
                    history_index: r.history_index,
                    minutes: r.minutes,
                })
                .collect(),
            listening_minutes: s.listening_minutes,
            total_minutes: s.total_minutes,
            week_minutes: s.week_minutes,
            streak_days: s.streak_days,
            active_days: s.active_days,
            window_30_minutes: s.window_30_minutes,
            window_30_active_days: s.window_30_active_days,
            heatmap_window_minutes: s.heatmap_window_minutes,
            heatmap_window_active_days: s.heatmap_window_active_days,
            heatmap_max_minutes: s.heatmap_max_minutes,
            rolling_7_averages: s.rolling_7_averages,
        }
    })
    .await
    .map_err(|e| format!("compute_reading_stats task failed: {e}"))
}

pub async fn chapter_cache_clear_native(include_pinned: bool) -> Result<u32, String> {
    let store = get_storage().await?;
    tokio::task::spawn_blocking(move || store.chapter_cache_clear(include_pinned))
        .await
        .map_err(|e| format!("chapter_cache_clear task failed: {e}"))?
}

struct InflightWatch {
    generation: u64,
    _guard: InflightRegistration,
    cancel_rx: tokio::sync::watch::Receiver<bool>,
    watcher: tokio::task::JoinHandle<()>,
}

impl Drop for InflightWatch {
    fn drop(&mut self) {
        self.watcher.abort();
    }
}

fn start_inflight_watch(request_id: &str) -> Option<InflightWatch> {
    if !request_id.is_empty() && take_pre_cancelled(request_id) {
        return None;
    }
    let generation = GENERATION.load(Ordering::SeqCst);
    let token = CancelToken::new();
    if !request_id.is_empty() {
        if let Ok(mut m) = INFLIGHT.lock() {
            m.insert(request_id.to_string(), (generation, token.clone()));
        }
        if take_pre_cancelled(request_id) {
            token.cancel();
        }
    }
    let guard = InflightRegistration::new(request_id, generation);
    let (cancel_tx, cancel_rx) = tokio::sync::watch::channel(token.is_cancelled());
    let watcher_token = token.clone();
    let watcher = tokio::spawn(async move {
        watcher_token.cancelled().await;
        let _ = cancel_tx.send(true);
    });
    Some(InflightWatch {
        generation,
        _guard: guard,
        cancel_rx,
        watcher,
    })
}

/// Streams a resumable audio download in Rust, bridging `cancel(request_id)` and
/// sending throttled progress snapshots over FRB `StreamSink`.
pub async fn audio_transfer_download_native(
    request_id: String,
    params: AudioTransferParamsDto,
    progress_sink: crate::frb_generated::StreamSink<AudioTransferProgressDto>,
) -> Result<(), String> {
    let watch = match start_inflight_watch(&request_id) {
        Some(w) => w,
        None => return Err("cancelled".to_string()),
    };

    let key = fqapi_audio::DownloadKey::audio(&params.item_id, &params.tone_id)
        .map_err(|e| e.to_string())?;
    let parsed_url =
        url::Url::parse(&params.url).map_err(|_| "该章没有可下载的音频地址".to_string())?;
    let source = fqapi_audio::AudioSource::new(parsed_url, params.container_id, params.key_hex)
        .with_stream(params.rendition, params.height, params.quality_height);
    let stored_identity = params
        .stored_identity_json
        .as_deref()
        .and_then(fqapi_audio::DownloadIdentity::from_json);
    let transfer_params = fqapi_audio::AudioTransferParams::new(key, source, params.offline_dir)
        .with_stored_identity(stored_identity)
        .with_timeouts(
            Duration::from_millis(params.connect_timeout_ms.max(1000)),
            Duration::from_millis(params.read_timeout_ms.max(1000)),
        )
        .with_promote(params.promote);

    let done_sink = progress_sink.clone();
    let cancel_rx = watch.cancel_rx.clone();
    let result = fqapi_audio::transfer_audio_file(transfer_params, cancel_rx, move |event| {
        let _ = progress_sink.add(AudioTransferProgressDto {
            received: event.received,
            total: event.total,
            result: None,
        });
    })
    .await;

    let generation = watch.generation;
    drop(watch);
    if !request_id.is_empty() {
        release_inflight(&request_id, generation);
    }

    match result {
        Ok(res) => {
            let dto = AudioTransferResultDto {
                final_path: res.final_path.to_string_lossy().into_owned(),
                bytes: res.bytes,
                strong_etag: res.strong_etag,
                requested_digest: res.requested_digest,
                effective_digest: res.effective_digest,
            };
            let _ = done_sink.add(AudioTransferProgressDto {
                received: dto.bytes,
                total: Some(dto.bytes),
                result: Some(dto),
            });
            Ok(())
        }
        Err(fqapi_audio::TransferError::Cancelled) => Err("cancelled".to_string()),
        Err(fqapi_audio::TransferError::StaleUrl) => Err("stale-url".to_string()),
        Err(fqapi_audio::TransferError::Timeout) => Err("下载超时".to_string()),
        Err(err) => Err(err.to_string()),
    }
}

/// Scans balanced quoted dialogue passages in UTF-16 display-text coordinates.
#[flutter_rust_bridge::frb(sync)]
pub fn scan_dialogue_ranges_sync(text: String) -> Vec<DialogueRangeDto> {
    fqapi_reader::dialogue::reader_dialogue_ranges(&text)
        .into_iter()
        .map(|(start, end)| DialogueRangeDto { start, end })
        .collect()
}

pub async fn scan_dialogue_ranges_native(
    blocks: Vec<ParsedChapterBlock>,
    chapter_title: String,
) -> Result<Vec<BlockDialogueRangesDto>, String> {
    tokio::task::spawn_blocking(move || {
        let raw_blocks: Vec<fqapi_reader::ParsedChapterBlock> =
            blocks.into_iter().map(Into::into).collect();
        fqapi_reader::dialogue::scan_dialogue_ranges(&raw_blocks, &chapter_title, &HashMap::new())
            .into_iter()
            .map(Into::into)
            .collect()
    })
    .await
    .map_err(|e| format!("scan_dialogue_ranges task failed: {e}"))
}

pub async fn fanqie_redact_json_native(
    raw_json: String,
    cookie: String,
) -> Result<FanqieRedactResultDto, String> {
    tokio::task::spawn_blocking(move || {
        let val: serde_json::Value =
            serde_json::from_str(&raw_json).map_err(|e| format!("解析采集 JSON 失败：{e}"))?;
        let out = fqapi_sync::redact_json(&val, &cookie).map_err(|e| e.to_string())?;
        let redacted_json =
            serde_json::to_string(&out.value).map_err(|e| format!("序列化脱敏结果失败：{e}"))?;
        Ok(FanqieRedactResultDto {
            redacted_json,
            redacted_fields: out.redacted_fields as u32,
        })
    })
    .await
    .map_err(|e| format!("fanqie_redact_json task failed: {e}"))?
}

pub async fn fanqie_prepare_import_native(
    sources_json: Vec<String>,
    parts_bytes: Vec<Vec<u8>>,
) -> Result<FanqieImportPreviewDto, String> {
    tokio::task::spawn_blocking(move || {
        let mut parser = fqapi_sync::FanqieLibraryImport::new();
        for raw in sources_json {
            let val: serde_json::Value =
                serde_json::from_str(&raw).map_err(|e| format!("解析采集分片失败：{e}"))?;
            parser.add_source(&val);
        }
        let mut total_part_bytes = 0usize;
        for part in parts_bytes {
            parser
                .add_part_bytes(&part, &mut total_part_bytes)
                .map_err(|e| e.to_string())?;
        }
        let preview = parser.build_preview().map_err(|e| e.to_string())?;
        let records_json = serde_json::to_string(&preview.records)
            .map_err(|e| format!("序列化书架记录失败：{e}"))?;
        let shelf_book_groups_json = serde_json::to_string(&preview.shelf_book_groups)
            .map_err(|e| format!("序列化书架分组映射失败：{e}"))?;
        Ok(FanqieImportPreviewDto {
            records_json,
            matched: preview.matched as u32,
            unresolved: preview.unresolved as u32,
            skipped: preview.skipped as u32,
            received: preview.received as u32,
            failed: preview.failed as u32,
            shelf_ids: preview.shelf_ids.into_iter().collect(),
            shelf_group_names: preview.shelf_group_names.into_iter().collect(),
            shelf_book_groups_json,
            has_shelf_source: preview.has_shelf_source,
            shelf_source_failed: preview.shelf_source_failed,
        })
    })
    .await
    .map_err(|e| format!("fanqie_prepare_import task failed: {e}"))?
}

pub async fn fanqie_resolve_chapter_native(
    record_json: String,
    chapters_json: String,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || {
        let mut record: fqapi_sync::ImportedBookRecord =
            serde_json::from_str(&record_json).map_err(|e| format!("解析书架条目失败：{e}"))?;
        let chapters: Vec<fqapi_sync::ChapterRef> =
            serde_json::from_str(&chapters_json).map_err(|e| format!("解析章节列表失败：{e}"))?;
        let matched = fqapi_sync::resolve_fanqie_chapter(&mut record, &chapters);
        serde_json::to_string(&serde_json::json!({
            "matched": matched,
            "record": record,
        }))
        .map_err(|e| format!("序列化章节匹配结果失败：{e}"))
    })
    .await
    .map_err(|e| format!("fanqie_resolve_chapter task failed: {e}"))?
}

/// Deterministic SHA-256 group ID matching Dart's `g0-<hash>`.
pub fn fanqie_group_id_native(name: String) -> String {
    fqapi_sync::fanqie_group_id(&name)
}

/// Validates a Fanqie capture shard filename (`part-<n>-<hex>.json`).
pub fn fanqie_is_valid_part_name_native(name: String) -> bool {
    fqapi_sync::is_valid_part_name(&name)
}

/// Parses one Fanqie `read_history` JSON envelope in Rust.
pub async fn fanqie_parse_history_page_native(
    envelope_json: String,
) -> Result<FanqieHistoryPageDto, String> {
    tokio::task::spawn_blocking(move || {
        let val: serde_json::Value = serde_json::from_str(&envelope_json)
            .map_err(|_| "番茄历史响应格式不兼容".to_string())?;
        let page = fqapi_sync::FanqieHistoryPage::parse(&val).map_err(|e| e.to_string())?;
        let records_json =
            serde_json::to_string(&page.records).map_err(|e| format!("序列化历史记录失败：{e}"))?;
        Ok(FanqieHistoryPageDto {
            records_json,
            has_more: page.has_more,
            next_offset: page.next_offset,
            oldest_timestamp: page.oldest_timestamp,
            source_count: page.source_count as u32,
            skipped: page.skipped as u32,
        })
    })
    .await
    .map_err(|e| format!("fanqie_parse_history_page task failed: {e}"))?
}

/// Parses and deduplicates a complete Fanqie `read_history` JSON file in Rust.
pub async fn fanqie_parse_history_preview_native(
    bytes: Vec<u8>,
) -> Result<FanqieHistoryPreviewDto, String> {
    tokio::task::spawn_blocking(move || {
        let preview =
            fqapi_sync::FanqieHistoryPreview::from_bytes(&bytes).map_err(|e| e.to_string())?;
        let records_json = serde_json::to_string(&preview.records)
            .map_err(|e| format!("序列化历史预览失败：{e}"))?;
        Ok(FanqieHistoryPreviewDto {
            records_json,
            source_count: preview.source_count as u32,
            duplicate_count: preview.duplicate_count as u32,
            skipped: preview.skipped as u32,
        })
    })
    .await
    .map_err(|e| format!("fanqie_parse_history_preview task failed: {e}"))?
}

/// Validates and decodes a portable `LibraryBackup` JSON file (<= 16 MiB) in Rust.
pub async fn library_backup_decode_native(bytes: Vec<u8>) -> Result<String, String> {
    tokio::task::spawn_blocking(move || fqapi_sync::decode_and_validate_backup(&bytes))
        .await
        .map_err(|e| format!("library_backup_decode task failed: {e}"))?
}

/// Validates and encodes a portable `LibraryBackup` JSON payload (<= 16 MiB) in Rust.
pub async fn library_backup_encode_native(json_text: String) -> Result<Vec<u8>, String> {
    tokio::task::spawn_blocking(move || fqapi_sync::validate_and_encode_backup(&json_text))
        .await
        .map_err(|e| format!("library_backup_encode task failed: {e}"))?
}

/// Computes the canonical SHA-256 hex digest of an audio download URI synchronously.
#[flutter_rust_bridge::frb(sync)]
pub fn audio_uri_digest_sync(uri: String) -> Result<String, String> {
    let parsed = url::Url::parse(&uri).map_err(|e| format!("无效音频地址：{e}"))?;
    Ok(fqapi_audio::uri_digest(&parsed))
}

/// Returns a valid strong HTTP ETag or `None` synchronously.
#[flutter_rust_bridge::frb(sync)]
pub fn audio_strong_etag_sync(raw: Option<String>) -> Option<String> {
    fqapi_audio::strong_tag(raw.as_deref())
}

async fn get_core_server() -> Result<Arc<Server>, String> {
    let guard = CORE.read().await;
    guard
        .as_ref()
        .map(|core| core.server.clone())
        .ok_or_else(|| "backend not initialized".to_string())
}

/// Pushes shelf additions/deletions in 20-item batches directly in Rust (`fqapi-sync::ops`).
#[allow(clippy::too_many_arguments)]
pub async fn fanqie_push_shelf_native(
    cookie: String,
    device_id: Option<String>,
    x_tt_token: Option<String>,
    add_ids: Vec<String>,
    remove_ids: Vec<String>,
    modify_time_ms: i64,
) -> Result<FanqiePushResultDto, String> {
    let server = get_core_server().await?;
    let executor = fqapi_sync::EndpointLibraryExecutor::new(&server.ctx);
    let mut dev = device_id;
    let mut tok = x_tt_token;
    let res = fqapi_sync::push_shelf_with_session(
        &executor,
        &cookie,
        &mut dev,
        &mut tok,
        &add_ids,
        &remove_ids,
        modify_time_ms,
    )
    .await
    .map_err(|e| e.to_string())?;
    Ok(FanqiePushResultDto {
        added: res.added as u32,
        removed: res.removed as u32,
        failed_add_ids: res.failed_add_ids,
        failed_remove_ids: res.failed_remove_ids,
        device_id: res.device_id,
        x_tt_token: res.x_tt_token,
    })
}

/// Writes an ordinary bookshelf group across 20-item batches directly in Rust (`fqapi-sync::ops`).
pub async fn fanqie_write_shelf_group_native(
    cookie: String,
    device_id: Option<String>,
    x_tt_token: Option<String>,
    book_ids: Vec<String>,
    group_name: String,
    modify_time_ms: i64,
) -> Result<FanqieSessionUpdateDto, String> {
    let server = get_core_server().await?;
    let executor = fqapi_sync::EndpointLibraryExecutor::new(&server.ctx);
    let mut dev = device_id;
    let mut tok = x_tt_token;
    fqapi_sync::write_shelf_group_with_session(
        &executor,
        &cookie,
        &mut dev,
        &mut tok,
        &book_ids,
        &group_name,
        modify_time_ms,
    )
    .await
    .map_err(|e| e.to_string())?;
    Ok(FanqieSessionUpdateDto {
        device_id: dev,
        x_tt_token: tok,
    })
}

/// Lists Fanqie bookshelf folders directly in Rust (`fqapi-sync::ops`).
pub async fn fanqie_list_folders_native(
    cookie: String,
    device_id: Option<String>,
    x_tt_token: Option<String>,
) -> Result<FanqieFoldersResultDto, String> {
    let server = get_core_server().await?;
    let executor = fqapi_sync::EndpointLibraryExecutor::new(&server.ctx);
    let mut dev = device_id;
    let mut tok = x_tt_token;
    let folders = fqapi_sync::list_folders_with_session(&executor, &cookie, &mut dev, &mut tok)
        .await
        .map_err(|e| e.to_string())?;
    Ok(FanqieFoldersResultDto {
        folders: folders
            .into_iter()
            .map(|f| FanqieFolderDto {
                id: f.id,
                name: f.name,
                item_count: f.item_count,
            })
            .collect(),
        device_id: dev,
        x_tt_token: tok,
    })
}

/// Creates a Fanqie bookshelf folder directly in Rust (`fqapi-sync::ops`).
pub async fn fanqie_create_folder_native(
    cookie: String,
    device_id: Option<String>,
    x_tt_token: Option<String>,
    name: String,
    modify_time_ms: i64,
) -> Result<FanqieFolderCreateResultDto, String> {
    let server = get_core_server().await?;
    let executor = fqapi_sync::EndpointLibraryExecutor::new(&server.ctx);
    let mut dev = device_id;
    let mut tok = x_tt_token;
    let res = fqapi_sync::create_folder_with_session(
        &executor,
        &cookie,
        &mut dev,
        &mut tok,
        &name,
        modify_time_ms,
    )
    .await;
    Ok(FanqieFolderCreateResultDto {
        id: res.id,
        error: res.error,
        device_id: dev,
        x_tt_token: tok,
    })
}

/// Adds, moves, or deletes books in a Fanqie folder directly in Rust (`fqapi-sync::ops`).
#[allow(clippy::too_many_arguments)]
pub async fn fanqie_put_books_in_folder_native(
    cookie: String,
    device_id: Option<String>,
    x_tt_token: Option<String>,
    folder_id: String,
    book_ids: Vec<String>,
    operate: String,
    modify_time_ms: i64,
    origin_folder_id: Option<String>,
) -> Result<FanqieCountResultDto, String> {
    let op = match operate.as_str() {
        "add" => fqapi_sync::FolderItemOperate::Add,
        "move" => fqapi_sync::FolderItemOperate::Move,
        "delete" => fqapi_sync::FolderItemOperate::Delete,
        other => return Err(format!("不支持的分组操作：{other}")),
    };
    let server = get_core_server().await?;
    let executor = fqapi_sync::EndpointLibraryExecutor::new(&server.ctx);
    let mut dev = device_id;
    let mut tok = x_tt_token;
    let count = fqapi_sync::put_books_in_folder_with_session(
        &executor,
        &cookie,
        &mut dev,
        &mut tok,
        &folder_id,
        &book_ids,
        op,
        modify_time_ms,
        origin_folder_id.as_deref(),
    )
    .await
    .map_err(|e| e.to_string())?;
    Ok(FanqieCountResultDto {
        count: count as u32,
        device_id: dev,
        x_tt_token: tok,
    })
}

/// Builds a monotonic `CueSpan` table synchronously in Rust (`fqapi-reader::cue_index`).
#[flutter_rust_bridge::frb(sync)]
pub fn build_cue_index_sync(
    blocks: Vec<CueLayoutBlockInputDto>,
    cues: Vec<CueEntryInputDto>,
) -> Vec<CueSpanOutputDto> {
    let b: Vec<fqapi_reader::cue_index::CueLayoutBlockInput> = blocks
        .into_iter()
        .map(|x| fqapi_reader::cue_index::CueLayoutBlockInput {
            start: x.start,
            end: x.end,
            text: x.text,
            is_image: x.is_image,
        })
        .collect();
    let c: Vec<fqapi_reader::cue_index::CueEntryInput> = cues
        .into_iter()
        .map(|x| fqapi_reader::cue_index::CueEntryInput {
            start_ms: x.start_ms,
            end_ms: x.end_ms,
            text: x.text,
        })
        .collect();
    fqapi_reader::cue_index::build_cue_index(&b, &c)
        .into_iter()
        .map(|s| CueSpanOutputDto {
            start: s.start,
            end: s.end,
            cue_index: s.cue_index,
            start_ms: s.start_ms,
            end_ms: s.end_ms,
        })
        .collect()
}

/// Computes the next surrogate-safe UTF-16 utterance slice for system TTS.
#[flutter_rust_bridge::frb(sync)]
pub fn next_sentence_range_sync(
    text: String,
    cursor: i32,
    max_length: i32,
) -> Option<TextRangeU16Dto> {
    fqapi_reader::narration::next_sentence_range(&text, cursor, max_length).map(|r| {
        TextRangeU16Dto {
            start: r.start,
            end: r.end,
        }
    })
}

/// Computes the sentence UTF-16 range around `offset` within `[lower, upper)`.
#[flutter_rust_bridge::frb(sync)]
pub fn sentence_range_at_sync(
    text: String,
    offset: i32,
    lower: i32,
    upper: i32,
) -> Option<TextRangeU16Dto> {
    fqapi_reader::narration::sentence_range_at(&text, offset, lower, upper).map(|r| {
        TextRangeU16Dto {
            start: r.start,
            end: r.end,
        }
    })
}

/// Recursively collects book IDs (grouped by `book_type`) and folder IDs from a capture payload.
pub async fn fanqie_collect_capture_identities_native(
    payload_json: String,
    default_book_type: u32,
) -> Result<CaptureIdentitiesDto, String> {
    tokio::task::spawn_blocking(move || {
        let val: serde_json::Value =
            serde_json::from_str(&payload_json).map_err(|e| format!("解析采集载荷失败：{e}"))?;
        let mut books = std::collections::BTreeMap::new();
        let mut folders = std::collections::BTreeSet::new();
        fqapi_sync::collect_capture_identities(&val, default_book_type, &mut books, &mut folders);
        let books_by_type_json =
            serde_json::to_string(&books).map_err(|e| format!("序列化作品 ID 失败：{e}"))?;
        Ok(CaptureIdentitiesDto {
            books_by_type_json,
            folders: folders.into_iter().collect(),
        })
    })
    .await
    .map_err(|e| format!("fanqie_collect_capture_identities task failed: {e}"))?
}

/// Encodes already-redacted capture sources into a `fqapp.fanqie-library-part` JSON blob.
pub async fn fanqie_encode_capture_part_native(
    sources_json: Vec<String>,
) -> Result<Vec<u8>, String> {
    tokio::task::spawn_blocking(move || {
        let mut sources = Vec::with_capacity(sources_json.len());
        for raw in sources_json {
            let val: serde_json::Value =
                serde_json::from_str(&raw).map_err(|e| format!("解析分片来源失败：{e}"))?;
            sources.push(val);
        }
        fqapi_sync::encode_capture_part(&sources).map_err(|e| e.to_string())
    })
    .await
    .map_err(|e| format!("fanqie_encode_capture_part task failed: {e}"))?
}

/// Probes loopback HTTP/SOCKS5 local proxies in Rust.
pub async fn discover_local_proxies_native(
    explicit_endpoints: Option<Vec<String>>,
    max_concurrent: u32,
    timeout_ms: u64,
) -> Vec<LocalProxyCandidateDto> {
    fqapi_upstream::proxy_discovery::discover_local_proxies(
        explicit_endpoints,
        max_concurrent as usize,
        timeout_ms,
    )
    .await
    .into_iter()
    .map(|c| LocalProxyCandidateDto {
        url: c.url,
        label: c.label,
    })
    .collect()
}

pub async fn extract_font_to_file_native(
    bytes: Vec<u8>,
    dest_path: String,
    preferred_file_name: Option<String>,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || {
        fqapi_book_io::extract_font_to_file(&bytes, &dest_path, preferred_file_name.as_deref())
    })
    .await
    .map_err(|e| format!("extract_font_to_file task failed: {e}"))?
}

pub async fn create_zip_bytes_native(entries: Vec<ZipEntryInputDto>) -> Result<Vec<u8>, String> {
    tokio::task::spawn_blocking(move || {
        let inputs: Vec<fqapi_book_io::ZipEntryInput> = entries
            .into_iter()
            .map(|e| fqapi_book_io::ZipEntryInput {
                name: e.name,
                bytes: e.bytes,
            })
            .collect();
        fqapi_book_io::create_zip_bytes(&inputs)
    })
    .await
    .map_err(|e| format!("create_zip_bytes task failed: {e}"))?
}

pub fn audio_match_narrator_chapter_native(
    text_title: String,
    candidate_titles: Vec<String>,
) -> Option<u32> {
    fqapi_audio::match_narrator_chapter_index(&text_title, &candidate_titles).map(|idx| idx as u32)
}

/// Resolves the runtime root (contains web/, filters/).
#[cfg(target_os = "android")]
fn resolve_runtime_dir(config_path: &str, explicit: &str) -> PathBuf {
    if !explicit.is_empty() {
        return std::fs::canonicalize(explicit).unwrap_or_else(|_| PathBuf::from(explicit));
    }
    let abs = std::fs::canonicalize(config_path).unwrap_or_else(|_| PathBuf::from(config_path));
    let parent = abs.parent().map(|p| p.to_path_buf()).unwrap_or_default();
    if parent
        .file_name()
        .map(|n| n.eq_ignore_ascii_case("config"))
        .unwrap_or(false)
    {
        return parent.parent().map(|p| p.to_path_buf()).unwrap_or(parent);
    }
    parent
}

/// Idempotent initialization. A second call while running returns `"running"`.
pub async fn init(
    config_path: String,
    pool_path: String,
    filter_path: String,
    runtime_dir: String,
    port: u16,
    _mock_upstream_origin: String,
) -> Result<String, String> {
    // The shipping core has no console, and an Android app cannot read its own
    // logcat (READ_LOGS is a system permission), so logs go to a rotating file
    // beside the runtime files *and* to logcat. Desktop/test builds never
    // install a logger, where the `log` macros compile to no-ops.
    #[cfg(target_os = "android")]
    {
        crate::core_log::install(&resolve_runtime_dir(&config_path, &runtime_dir));
        log::info!("core init: port={port} config={config_path}");
    }
    #[cfg(not(target_os = "android"))]
    let _ = &runtime_dir;
    init_core(config_path, pool_path, filter_path, port).await
}

pub(crate) async fn init_core(
    config_path: String,
    pool_path: String,
    filter_path: String,
    port: u16,
) -> Result<String, String> {
    let _guard = INIT_LOCK.lock().await;
    {
        let guard = CORE.read().await;
        if guard.is_some() {
            return Ok("running".to_string());
        }
    }

    let cfg = Arc::new(Config::load(&config_path)?);
    fqapi_upstream::network::apply(&cfg.network_proxy)?;
    // Device registration reads the upstream identity (app version, UA) from the
    // same config file. That file ships inside the APK, so an edit still means a
    // rebuild and an app restart - but no code change, and no re-review of the
    // signing logic. An absent section keeps the previously hard-coded values.
    // Publishing on every init (not just the first) is what lets a stop/start
    // pair in the same process pick up the reloaded config.
    //
    // A malformed identity never reaches this point: `Config::load` rejects an
    // upstream section that is not an object, that names an unknown field, or
    // that names only one of the two spellings of the version.
    fqapi_upstream::device::register::set_upstream_identity(cfg.upstream.clone());

    let pool = DevicePool::for_runtime(&pool_path).await?;
    let signer = Manager::new();
    let up = Arc::new(UpstreamClient::new(pool.clone(), signer)?);
    let filters = Arc::new(FilterManager::load_with_base(&filter_path)?);

    let ctx = Arc::new(Ctx {
        up,
        pool,
        cfg: cfg.clone(),
        filters,
    });
    let server = Arc::new(Server::new(ctx));

    let (actual_port, token, task) = match crate::server::serve(server.clone(), port).await {
        Ok(handle) => (handle.port, handle.token, Some(handle.task)),
        Err(e) => return Err(e),
    };

    // The generation is read after the resource is fully built, so a stale
    // shutdown (which takes the same lock and bumps the counter) can never
    // retire this core.
    let generation = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
    let mut guard = CORE.write().await;
    *guard = Some(Arc::new(Core {
        generation,
        server,
        port: actual_port,
        token,
        task,
    }));
    Ok("running".to_string())
}

/// Stops the loopback adapter and drops the core.
///
/// Waits for an in-flight initialization first, so a shutdown issued during
/// `init` tears down the core that `init` just created rather than leaving it
/// running. Safe to call repeatedly.
pub async fn shutdown() -> Result<(), String> {
    let _guard = INIT_LOCK.lock().await;
    GENERATION.fetch_add(1, Ordering::SeqCst);
    let core = { CORE.write().await.take() };
    if let Some(core) = core {
        core.server.lifetime.cancel();
        if let Some(task) = &core.task {
            task.abort();
        }
        // Ownership hand-off. Awaiting this is what makes the guarantee hold: a
        // commit that already started finishes its rename first, and every later
        // one is refused, so shutdown cannot return while an old write is still
        // able to land.
        core.server.ctx.pool.retire().await;
    }
    // Cancel every in-flight call so a late result cannot be published.
    let tokens: Vec<CancelToken> = match INFLIGHT.lock() {
        Ok(mut m) => m.drain().map(|(_, (_, t))| t).collect(),
        Err(_) => Vec::new(),
    };
    for token in tokens {
        token.cancel();
    }
    Ok(())
}

/// `"running"` or `"starting"`.
///
/// The three-value `failed: <message>` shape this used to advertise (inherited
/// from the Kotlin/JNI bridge) was never reachable: a failed start travels back
/// through `init_android`'s `Result`, so `status()` only ever observes a live
/// core or none at all.
pub async fn status() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(_) => "running".to_string(),
        None => "starting".to_string(),
    }
}

/// Base URL of the loopback adapter, for resource URLs (`absoluteUrl`).
pub async fn base_url() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(core) if core.port != 0 => format!("http://127.0.0.1:{}", core.port),
        _ => String::new(),
    }
}
/// Per-launch capability of the loopback adapter.
///
/// Every request the adapter accepts must carry it: as a `/_session/<cap>`
/// path prefix, an `Authorization: Bearer` header, or the session cookie the
/// entry URL sets. `base_url()` deliberately stays capability-free - the same
/// value is the FFI path root, and FFI calls never cross the socket. URLs
/// handed to HTTP clients instead (`/src/...`) must carry the prefix.
pub async fn session_capability() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(core) => core.token.clone(),
        None => String::new(),
    }
}

/// The single entry point for every backend call from Flutter.
///
/// `timeout_ms <= 0` means "no deadline". Cancellation and timeout cover both
/// dispatch and response materialization (including asynchronous file reads).
pub async fn request(
    request_id: String,
    method: String,
    path: String,
    query: String,
    body: Vec<u8>,
    timeout_ms: i64,
) -> Result<BridgeResponse, String> {
    let (server, generation) = {
        let guard = CORE.read().await;
        match guard.as_ref() {
            Some(core) => (core.server.clone(), core.generation),
            None => return Err("backend not initialized".to_string()),
        }
    };

    // A cancel that arrived before this call registered is honoured here.
    if !request_id.is_empty() && take_pre_cancelled(&request_id) {
        return Ok(cancelled_response());
    }

    let token = server.lifetime.child_token();
    if !request_id.is_empty() {
        if let Ok(mut m) = INFLIGHT.lock() {
            m.insert(request_id.clone(), (generation, token.clone()));
        }
        // Re-check: a cancel racing the insert must not be lost.
        if take_pre_cancelled(&request_id) {
            token.cancel();
        }
    }
    // Dart side is released by Drop, so an unwinding panic cannot strand it.
    let _inflight = InflightRegistration::new(&request_id, generation);

    let req = fqapi_endpoints::dispatch::Request {
        method: if method.is_empty() {
            "GET".to_string()
        } else {
            method
        },
        path,
        query,
        body,
    };

    let deadline = if timeout_ms > 0 {
        Some(Duration::from_millis(timeout_ms as u64))
    } else {
        None
    };
    let outcome = race_dispatch(&token, deadline, async {
        let response = fqapi_endpoints::dispatch::dispatch(&server, &req).await;
        Ok::<BridgeResponse, String>(BridgeResponse {
            status: response.status,
            content_type: response.content_type,
            body: response.body,
        })
    })
    .await;

    if !request_id.is_empty() {
        release_inflight(&request_id, generation);
    }

    match outcome {
        RaceOutcome::Cancelled => Ok(cancelled_response()),
        RaceOutcome::TimedOut => Ok(timeout_response()),
        RaceOutcome::Done(response) => response,
    }
}

/// Cancels an in-flight `request`. Returns true when a call was registered.
///
/// An unknown id is remembered as pre-cancelled so a cancel that beats the
/// request's own registration still takes effect.
pub fn cancel(request_id: String) -> bool {
    if request_id.is_empty() {
        return false;
    }
    // Cancelling is generation-agnostic: a caller that holds an id wants that
    // call stopped regardless of which core owns it now.
    let existing = match INFLIGHT.lock() {
        Ok(mut m) => m.remove(&request_id),
        Err(_) => None,
    };
    match existing {
        Some((_, token)) => {
            token.cancel();
            true
        }
        None => {
            if let Ok(mut pre) = PRE_CANCELLED.lock() {
                if !pre.contains(&request_id) {
                    if pre.len() >= PRE_CANCELLED_LIMIT {
                        pre.remove(0);
                    }
                    pre.push(request_id);
                }
            }
            false
        }
    }
}

/// Removes the in-flight entry only when it still belongs to `generation`.
///
/// After a shutdown/re-init cycle an old request's cleanup must not touch the
/// registration made by the new core.
/// Removes its `INFLIGHT` entry when dropped, however the call leaves.
///
/// Releasing was an explicit call after the dispatch returned, so a panic
/// inside a handler (which flutter_rust_bridge catches and turns into an error)
/// left the registration behind forever - and `cancel()` would then report a
/// dead entry as live.
struct InflightRegistration {
    request_id: String,
    generation: u64,
}

impl InflightRegistration {
    fn new(request_id: &str, generation: u64) -> Self {
        Self {
            request_id: request_id.to_string(),
            generation,
        }
    }
}

impl Drop for InflightRegistration {
    fn drop(&mut self) {
        if !self.request_id.is_empty() {
            release_inflight(&self.request_id, self.generation);
        }
    }
}

fn release_inflight(request_id: &str, generation: u64) {
    if let Ok(mut m) = INFLIGHT.lock() {
        let mine = m
            .get(request_id)
            .map(|(owner, _)| *owner == generation)
            .unwrap_or(false);
        if mine {
            m.remove(request_id);
        }
    }
}

fn take_pre_cancelled(request_id: &str) -> bool {
    match PRE_CANCELLED.lock() {
        Ok(mut pre) => match pre.iter().position(|id| id == request_id) {
            Some(idx) => {
                pre.remove(idx);
                true
            }
            None => false,
        },
        Err(_) => false,
    }
}

fn cancelled_response() -> BridgeResponse {
    BridgeResponse {
        status: 499,
        content_type: "application/json; charset=utf-8".to_string(),
        body: br#"{"success":false,"error":"cancelled"}"#.to_vec(),
    }
}

fn timeout_response() -> BridgeResponse {
    BridgeResponse {
        status: 504,
        content_type: "application/json; charset=utf-8".to_string(),
        body: br#"{"success":false,"error":"timeout"}"#.to_vec(),
    }
}

/// Result of racing one dispatch against its cancellation token and deadline.
#[derive(Debug)]
pub(crate) enum RaceOutcome<T> {
    Done(T),
    Cancelled,
    TimedOut,
}

/// Races a dispatch future against cancellation and the total deadline.
///
/// Dropping the work future is what makes cancellation real: the awaiting
/// reqwest request, the retry backoff and any not-yet-submitted write are all
/// abandoned with it.
pub(crate) async fn race_dispatch<F>(
    token: &CancelToken,
    deadline: Option<Duration>,
    work: F,
) -> RaceOutcome<F::Output>
where
    F: Future,
{
    tokio::pin!(work);
    let outcome = match deadline {
        Some(limit) => tokio::select! {
            biased;
            _ = token.cancelled() => RaceOutcome::Cancelled,
            r = fqapi_upstream::upstream::budget::within(limit, &mut work) => match r {
                Ok(resp) => RaceOutcome::Done(resp),
                Err(_) => RaceOutcome::TimedOut,
            },
        },
        None => tokio::select! {
            biased;
            _ = token.cancelled() => RaceOutcome::Cancelled,
            resp = &mut work => RaceOutcome::Done(resp),
        },
    };
    // A synchronous result may finish after shutdown without yielding again.
    if token.is_cancelled() {
        RaceOutcome::Cancelled
    } else {
        outcome
    }
}
