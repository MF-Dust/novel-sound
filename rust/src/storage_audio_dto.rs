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
pub struct ChapterCacheBookSummaryDto {
    pub book_id: String,
    pub chapter_count: u64,
    pub byte_count: u64,
    pub last_accessed_us: i64,
    pub has_pinned: bool,
    pub catalog_json: Option<String>,
}

impl From<fqapi_storage::ChapterCacheBookSummary> for ChapterCacheBookSummaryDto {
    fn from(v: fqapi_storage::ChapterCacheBookSummary) -> Self {
        Self {
            book_id: v.book_id,
            chapter_count: v.chapter_count,
            byte_count: v.byte_count,
            last_accessed_us: v.last_accessed_us,
            has_pinned: v.has_pinned,
            catalog_json: v.catalog_json,
        }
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
