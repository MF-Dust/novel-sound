#[derive(Debug, Clone)]
pub struct StoreKvEntryDto {
    pub key: String,
    pub value: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct StoreTableBatchDto {
    pub table: String,
    pub puts: Vec<StoreKvEntryDto>,
    pub deletes: Vec<String>,
    pub clear_first: bool,
}

#[derive(Debug, Clone)]
pub struct UnderlineRecordDto {
    pub book_id: String,
    pub chapter_id: String,
    pub is_range: bool,
    pub para_index: Option<i64>,
    pub block_index: i64,
    pub start: i64,
    pub end: i64,
    pub text: String,
    pub style: Option<String>,
    pub created_at: i64,
}

impl From<UnderlineRecordDto> for fqapi_storage::UnderlineRecord {
    fn from(v: UnderlineRecordDto) -> Self {
        Self {
            book_id: v.book_id,
            chapter_id: v.chapter_id,
            kind: if v.is_range {
                fqapi_storage::UnderlineKind::Range
            } else {
                fqapi_storage::UnderlineKind::Paragraph
            },
            para_index: v.para_index,
            block_index: v.block_index,
            start: v.start,
            end: v.end,
            text: v.text,
            style: v.style,
            created_at: v.created_at,
        }
    }
}

impl From<fqapi_storage::UnderlineRecord> for UnderlineRecordDto {
    fn from(v: fqapi_storage::UnderlineRecord) -> Self {
        Self {
            book_id: v.book_id,
            chapter_id: v.chapter_id,
            is_range: v.kind == fqapi_storage::UnderlineKind::Range,
            para_index: v.para_index,
            block_index: v.block_index,
            start: v.start,
            end: v.end,
            text: v.text,
            style: v.style,
            created_at: v.created_at,
        }
    }
}

#[derive(Debug, Clone)]
pub struct BookmarkRecordDto {
    pub book_id: String,
    pub chapter_id: String,
    pub title: String,
    pub text: String,
    pub source_offset: i64,
    pub created_at: i64,
}

impl From<BookmarkRecordDto> for fqapi_storage::BookmarkRecord {
    fn from(v: BookmarkRecordDto) -> Self {
        Self {
            book_id: v.book_id,
            chapter_id: v.chapter_id,
            title: v.title,
            text: v.text,
            source_offset: v.source_offset,
            created_at: v.created_at,
        }
    }
}

impl From<fqapi_storage::BookmarkRecord> for BookmarkRecordDto {
    fn from(v: fqapi_storage::BookmarkRecord) -> Self {
        Self {
            book_id: v.book_id,
            chapter_id: v.chapter_id,
            title: v.title,
            text: v.text,
            source_offset: v.source_offset,
            created_at: v.created_at,
        }
    }
}

#[derive(Debug, Clone)]
pub struct VoiceSwitchCueInputDto {
    pub start_ms: i64,
    pub text: String,
}

impl From<VoiceSwitchCueInputDto> for fqapi_audio::VoiceSwitchCueInput {
    fn from(v: VoiceSwitchCueInputDto) -> Self {
        Self {
            start_ms: v.start_ms,
            text: v.text,
        }
    }
}

#[derive(Debug, Clone)]
pub struct VoiceSwitchPointInputDto {
    pub start_ms: i64,
    pub start_para: i64,
    pub start_para_off: i64,
    pub end_para: i64,
    pub end_para_off: i64,
    pub is_title: bool,
    pub novel_item_id: String,
}

impl From<VoiceSwitchPointInputDto> for fqapi_audio::VoiceSwitchPointInput {
    fn from(v: VoiceSwitchPointInputDto) -> Self {
        Self {
            start_ms: v.start_ms,
            start_para: v.start_para,
            start_para_off: v.start_para_off,
            end_para: v.end_para,
            end_para_off: v.end_para_off,
            is_title: v.is_title,
            novel_item_id: v.novel_item_id,
        }
    }
}

#[derive(Debug, Clone)]
pub struct VoiceSwitchMatchResultDto {
    pub position_ms: i64,
    pub mode: String,
}

impl From<fqapi_audio::VoiceSwitchMatchResult> for VoiceSwitchMatchResultDto {
    fn from(v: fqapi_audio::VoiceSwitchMatchResult) -> Self {
        Self {
            position_ms: v.position_ms,
            mode: v.mode,
        }
    }
}

#[derive(Debug, Clone)]
pub struct ChapterCacheBatchEntryDto {
    pub chapter_id: String,
    pub title: String,
    pub text: String,
}

impl From<ChapterCacheBatchEntryDto> for fqapi_storage::ChapterCacheBatchEntry {
    fn from(v: ChapterCacheBatchEntryDto) -> Self {
        Self {
            chapter_id: v.chapter_id,
            title: v.title,
            text: v.text,
        }
    }
}

#[derive(Debug, Clone)]
pub struct ChapterCacheStatsDto {
    pub chapter_count: u64,
    pub byte_count: u64,
    pub book_count: u64,
}

impl From<fqapi_storage::ChapterCacheStats> for ChapterCacheStatsDto {
    fn from(v: fqapi_storage::ChapterCacheStats) -> Self {
        Self {
            chapter_count: v.chapter_count,
            byte_count: v.byte_count,
            book_count: v.book_count,
        }
    }
}

#[derive(Debug, Clone)]
pub struct AudioTransferParamsDto {
    pub item_id: String,
    pub tone_id: String,
    pub url: String,
    pub container_id: String,
    pub key_hex: String,
    pub rendition: String,
    pub height: i64,
    pub quality_height: i64,
    pub offline_dir: String,
    pub stored_identity_json: Option<String>,
    pub connect_timeout_ms: u64,
    pub read_timeout_ms: u64,
    pub promote: bool,
}

#[derive(Debug, Clone)]
pub struct AudioTransferProgressDto {
    pub received: u64,
    pub total: Option<u64>,
    pub result: Option<AudioTransferResultDto>,
}

#[derive(Debug, Clone)]
pub struct AudioTransferResultDto {
    pub final_path: String,
    pub bytes: u64,
    pub strong_etag: Option<String>,
    pub requested_digest: String,
    pub effective_digest: String,
}

#[derive(Debug, Clone)]
pub struct ZipEntryInputDto {
    pub name: String,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct LogRecordDto {
    /// One of `D`, `I`, `W`, `E`.
    pub level: String,
    pub timestamp: String,
    pub tag: String,
    pub message: String,
}

impl From<fqapi_reader::log_parse::LogRecord> for LogRecordDto {
    fn from(v: fqapi_reader::log_parse::LogRecord) -> Self {
        Self {
            level: v.level.to_string(),
            timestamp: v.timestamp,
            tag: v.tag,
            message: v.message,
        }
    }
}

/// One cached book as shown in a list. The full directory stays in storage;
/// `directory_count` is its size, or the cached chapter count without one.
#[derive(Debug, Clone)]
pub struct ChapterCacheBookSummaryDto {
    pub book_id: String,
    pub title: String,
    pub cover: String,
    pub directory_count: u64,
    pub chapter_count: u64,
    pub byte_count: u64,
}

struct CatalogueHeader {
    title: String,
    cover: String,
    directory_count: u64,
}

fn json_text(value: Option<&serde_json::Value>) -> Option<String> {
    match value? {
        serde_json::Value::Null => None,
        serde_json::Value::String(text) => Some(text.clone()),
        other => Some(other.to_string()),
    }
}

/// Mirrors the validity rules of Dart `CachedBook.fromMap`: an unusable
/// catalogue yields `None` and the caller falls back to the cached chapters.
fn catalogue_header(json: &str) -> Option<CatalogueHeader> {
    let root: serde_json::Value = serde_json::from_str(json).ok()?;
    root.get("id")?.as_str()?;
    let directory_count = root
        .get("chapters")?
        .as_array()?
        .iter()
        .filter(|chapter| {
            chapter
                .get("itemId")
                .and_then(|id| id.as_str())
                .is_some_and(|id| !id.is_empty())
        })
        .count() as u64;
    (directory_count > 0).then(|| CatalogueHeader {
        title: json_text(root.get("title")).unwrap_or_else(|| "未知书籍".to_string()),
        cover: json_text(root.get("cover")).unwrap_or_default(),
        directory_count,
    })
}

impl From<fqapi_storage::ChapterCacheBookSummary> for ChapterCacheBookSummaryDto {
    fn from(v: fqapi_storage::ChapterCacheBookSummary) -> Self {
        let header = v
            .catalog_json
            .as_deref()
            .and_then(catalogue_header)
            .unwrap_or_else(|| CatalogueHeader {
                title: v.book_id.clone(),
                cover: String::new(),
                directory_count: v.chapter_count,
            });
        Self {
            book_id: v.book_id,
            title: header.title,
            cover: header.cover,
            directory_count: header.directory_count,
            chapter_count: v.chapter_count,
            byte_count: v.byte_count,
        }
    }
}

#[cfg(test)]
mod chapter_cache_summary_tests {
    use super::*;

    fn summary(catalog_json: Option<&str>) -> ChapterCacheBookSummaryDto {
        fqapi_storage::ChapterCacheBookSummary {
            book_id: "b1".into(),
            chapter_count: 2,
            byte_count: 10,
            last_accessed_us: 1,
            has_pinned: false,
            catalog_json: catalog_json.map(Into::into),
        }
        .into()
    }

    #[test]
    fn reads_the_header_and_counts_valid_chapters() {
        let got = summary(Some(
            r#"{"id":"b1","title":"T","cover":"c","chapters":[{"itemId":"1"},{"itemId":""},{"x":1},{"itemId":"2"},{"itemId":"3"}]}"#,
        ));
        assert_eq!((got.title.as_str(), got.cover.as_str()), ("T", "c"));
        assert_eq!((got.directory_count, got.chapter_count), (3, 2));
    }

    #[test]
    fn unusable_catalogues_fall_back_to_cached_chapters() {
        for json in [
            None,
            Some("{broken"),
            Some(r#"{"id":"b1","chapters":[]}"#),
            Some(r#"{"id":1,"chapters":[{"itemId":"1"}]}"#),
        ] {
            let got = summary(json);
            assert_eq!((got.title.as_str(), got.directory_count), ("b1", 2));
        }
        let untitled = summary(Some(r#"{"id":"b1","chapters":[{"itemId":"1"}]}"#));
        assert_eq!(untitled.title, "未知书籍");
    }
}

#[derive(Debug, Clone)]
pub struct ReadTimeEntryInputDto {
    pub day_key: String,
    pub book_id: String,
    pub seconds: f64,
    pub kind: Option<String>,
}

#[derive(Debug, Clone)]
pub struct HistoryStatsInputDto {
    pub id: String,
    pub kind: String,
    pub time_ms: i64,
    pub index: u32,
}

#[derive(Debug, Clone)]
pub struct ReadingRankItemDto {
    pub id: String,
    pub kind: Option<String>,
    pub history_index: Option<u32>,
    pub minutes: f64,
}

#[derive(Debug, Clone)]
pub struct DayMinutesDto {
    pub day_key: String,
    pub minutes: f64,
}

#[derive(Debug, Clone)]
pub struct ReadingStatsSummaryDto {
    pub day_minutes: Vec<DayMinutesDto>,
    pub rank: Vec<ReadingRankItemDto>,
    pub listening_minutes: f64,
    pub total_minutes: f64,
    pub week_minutes: f64,
    pub streak_days: u32,
    pub active_days: u32,
    pub window_30_minutes: f64,
    pub window_30_active_days: u32,
    pub heatmap_window_minutes: f64,
    pub heatmap_window_active_days: u32,
    pub heatmap_max_minutes: f64,
    pub rolling_7_averages: Vec<f64>,
}
