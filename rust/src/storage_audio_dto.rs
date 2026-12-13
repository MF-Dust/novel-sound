#[derive(Debug, Clone)]
pub struct StoreKvEntryDto {
    pub key: String,
    pub value: Vec<u8>,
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
pub struct ExtractedFontDto {
    pub file_name: String,
    pub bytes: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct AudioTimePointInputDto {
    pub start_time_ms: i64,
    pub start_para: i64,
    pub is_title: bool,
}
