//! `fqapi-sync` — Fanqie account capture redaction, import parsing, and chunked bookshelf sync.
//!
//! Splits cleanly into three layers:
//! - [`redact`]: recursive JSON credential/cookie/token redaction and 4 MiB capture part chunking.
//! - [`import`]: capture / bookshelf / reading history / progress parsing and chapter resolution.
//! - [`ops`]: 20-item chunked bookshelf push, delete, group write, and folder operations.

pub mod import;
pub mod ops;
pub mod redact;

pub use import::{
    collect_capture_identities, content_key_for, extract_read_timestamp_ms, fanqie_group_id,
    normalize_fanqie_id, normalize_source, parse_content_key, resolve_fanqie_chapter,
    resolve_records_with_loader, storage_key_for, ChapterRef, FanqieHistoryPage,
    FanqieHistoryPreview, FanqieImportPreview, FanqieLibraryImport, HistoryRecord, ImportError,
    ImportedBookRecord, ParsedContentKey, DIRECTORY_CONCURRENCY, FANQIE_SOURCE, MAX_IMPORT_RECORDS,
    MAX_TIMESTAMP_MS, MAX_TOTAL_PART_BYTES, OFFICIAL_BOOK_TYPES,
};
pub use ops::{
    build_folder_item_batches, build_folder_update_request, build_shelf_add_batches,
    build_shelf_delete_batches, build_shelf_group_update_payload, build_shelf_update_batches,
    chunk_book_ids, create_folder, extract_device_id, is_valid_numeric_id, list_folders,
    push_shelf, put_books_in_folder, upstream_code, upstream_message,
    validate_shelf_group_write_response, write_shelf_group, EndpointLibraryExecutor,
    FanqieAccountIdentity, FanqieFolder, FanqieFolderResult, FanqiePushResult, FanqieSyncSummary,
    FolderItemOperate, FolderOperate, LibraryBatchRequest, LibraryExecutor, LibraryResource,
    OpsError, ACCOUNT_LIBRARY_PATH, ENDPOINT_MAX_BOOK_IDS, FOLDER_NAME_MAX_CHARS,
    GROUP_NAME_MAX_CHARS, SHELF_BATCH_SIZE,
};
pub use redact::{
    decode_capture_manifest, decode_capture_part, encode_capture_part, is_credential_key,
    is_valid_part_name, redact_json, redact_string, split_capture_parts, CaptureBundle,
    CaptureChunker, CapturePart, RedactError, RedactedValue, CAPTURE_FORMAT, CAPTURE_PART_FORMAT,
    MAX_CAPTURE_BYTES, MAX_CAPTURE_SOURCES, MAX_JSON_DEPTH, MAX_SINGLE_SOURCE_BYTES,
    PART_TARGET_BYTES, SINGLE_SOURCE_HEADROOM,
};
