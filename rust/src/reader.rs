#[derive(Debug, Clone)]
pub struct ParsedBlkSpan {
    pub element_index: i32,
    pub start: u32,
    pub length: u32,
    pub start_offset_in_para: Option<i32>,
}

#[derive(Debug, Clone)]
pub struct ParsedChapterBlock {
    pub is_image: bool,
    pub text: String,
    pub para_index: Option<i32>,
    pub start_ms: Option<i32>,
    pub is_image_caption: bool,
    pub blk_spans: Vec<ParsedBlkSpan>,
    pub url: String,
    pub alt: String,
    pub width: Option<f64>,
    pub height: Option<f64>,
}

#[derive(Debug, Clone)]
pub struct ParsedChapter {
    pub blocks: Vec<ParsedChapterBlock>,
    pub legacy_text: String,
    pub illustrations_checked: bool,
    pub paragraph_ids_checked: bool,
    pub timeline_checked: bool,
}

#[derive(Debug, Clone)]
pub struct ReplacementRuleInput {
    pub id: String,
    pub pattern: String,
    pub replacement: String,
    pub is_regex: bool,
    pub enabled: bool,
}

#[derive(Debug, Clone)]
pub struct TextOffsetEditDto {
    pub start: u32,
    pub end: u32,
    pub output_start: u32,
    pub output_end: u32,
}

#[derive(Debug, Clone)]
pub struct TextOffsetStageDto {
    pub edits: Vec<TextOffsetEditDto>,
}

#[derive(Debug, Clone)]
pub struct BlockReplacementDto {
    pub block_index: u32,
    pub text: String,
    pub source_utf16_len: u32,
    pub display_utf16_len: u32,
    pub stages: Vec<TextOffsetStageDto>,
}

#[derive(Debug, Clone)]
pub struct AiSnapshotDto {
    pub paragraph_block_indices: Vec<u32>,
    pub paragraph_starts: Vec<u32>,
    pub request_text: String,
    pub canonical_hash: String,
    pub source_utf16_length: u32,
    pub paragraph_boundary_fingerprint: String,
}

#[derive(Debug, Clone)]
pub struct DialogueRangeDto {
    pub start: u32,
    pub end: u32,
}

/// Dialogue ranges for a single body block, keyed by 0-based `block_index` into `ParsedChapter.blocks`.
#[derive(Debug, Clone)]
pub struct BlockDialogueRangesDto {
    pub block_index: u32,
    pub ranges: Vec<DialogueRangeDto>,
}

#[derive(Debug, Clone)]
pub struct PreparedChapterResult {
    pub chapter: ParsedChapter,
    pub replacements: Vec<BlockReplacementDto>,
    pub replacement_fallback_to_dart: bool,
    pub replacement_error: Option<String>,
    pub ai_snapshot: Option<AiSnapshotDto>,
    pub ai_snapshot_error: Option<String>,
    pub dialogue_ranges: Vec<BlockDialogueRangesDto>,
}

#[derive(Debug, Clone)]
pub struct RuleValidationOutcome {
    pub ok: bool,
    pub fallback_to_dart: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct SubtitleAnchorInput {
    pub start_para: i32,
    pub start_para_off: i32,
    pub start_time_ms: i32,
    pub is_title: bool,
}

#[derive(Debug, Clone)]
pub struct SubtitleCue {
    pub start_ms: i32,
    pub text: String,
}

#[derive(Debug, Clone)]
pub struct ImportedChapterDto {
    pub item_id: String,
    pub title: String,
    pub file_name: String,
}

#[derive(Debug, Clone)]
pub struct ImportedBookDto {
    pub id: String,
    pub title: String,
    pub author: String,
    pub format: String,
    pub added_at_ms: i64,
    pub directory: String,
    pub cover_file: Option<String>,
    pub chapters: Vec<ImportedChapterDto>,
}

#[derive(Debug, Clone)]
pub struct TxtExportChapterInput {
    pub title: String,
    pub raw_text: String,
}

#[derive(Debug, Clone)]
pub struct TxtExportSummary {
    pub completed: u32,
    pub failed: u32,
}

impl From<fqapi_reader::ParsedBlkSpan> for ParsedBlkSpan {
    fn from(v: fqapi_reader::ParsedBlkSpan) -> Self {
        Self {
            element_index: v.element_index,
            start: v.start,
            length: v.length,
            start_offset_in_para: v.start_offset_in_para,
        }
    }
}

impl From<fqapi_reader::ParsedChapterBlock> for ParsedChapterBlock {
    fn from(v: fqapi_reader::ParsedChapterBlock) -> Self {
        Self {
            is_image: v.is_image,
            text: v.text,
            para_index: v.para_index,
            start_ms: v.start_ms,
            is_image_caption: v.is_image_caption,
            blk_spans: v.blk_spans.into_iter().map(Into::into).collect(),
            url: v.url,
            alt: v.alt,
            width: v.width,
            height: v.height,
        }
    }
}

impl From<fqapi_reader::ParsedChapter> for ParsedChapter {
    fn from(v: fqapi_reader::ParsedChapter) -> Self {
        Self {
            blocks: v.blocks.into_iter().map(Into::into).collect(),
            legacy_text: v.legacy_text,
            illustrations_checked: v.illustrations_checked,
            paragraph_ids_checked: v.paragraph_ids_checked,
            timeline_checked: v.timeline_checked,
        }
    }
}

impl From<ReplacementRuleInput> for fqapi_reader::ReplacementRuleInput {
    fn from(v: ReplacementRuleInput) -> Self {
        Self {
            id: v.id,
            pattern: v.pattern,
            replacement: v.replacement,
            is_regex: v.is_regex,
            enabled: v.enabled,
        }
    }
}

impl From<fqapi_reader::TextOffsetEditDto> for TextOffsetEditDto {
    fn from(v: fqapi_reader::TextOffsetEditDto) -> Self {
        Self {
            start: v.start,
            end: v.end,
            output_start: v.output_start,
            output_end: v.output_end,
        }
    }
}

impl From<fqapi_reader::TextOffsetStageDto> for TextOffsetStageDto {
    fn from(v: fqapi_reader::TextOffsetStageDto) -> Self {
        Self {
            edits: v.edits.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<fqapi_reader::BlockReplacementDto> for BlockReplacementDto {
    fn from(v: fqapi_reader::BlockReplacementDto) -> Self {
        Self {
            block_index: v.block_index,
            text: v.text,
            source_utf16_len: v.source_utf16_len,
            display_utf16_len: v.display_utf16_len,
            stages: v.stages.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<fqapi_reader::AiSnapshotDto> for AiSnapshotDto {
    fn from(v: fqapi_reader::AiSnapshotDto) -> Self {
        Self {
            paragraph_block_indices: v.paragraph_block_indices,
            paragraph_starts: v.paragraph_starts,
            request_text: v.request_text,
            canonical_hash: v.canonical_hash,
            source_utf16_length: v.source_utf16_length,
            paragraph_boundary_fingerprint: v.paragraph_boundary_fingerprint,
        }
    }
}

impl From<fqapi_reader::DialogueRangeDto> for DialogueRangeDto {
    fn from(v: fqapi_reader::DialogueRangeDto) -> Self {
        Self {
            start: v.start,
            end: v.end,
        }
    }
}

impl From<fqapi_reader::BlockDialogueRangesDto> for BlockDialogueRangesDto {
    fn from(v: fqapi_reader::BlockDialogueRangesDto) -> Self {
        Self {
            block_index: v.block_index,
            ranges: v.ranges.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<fqapi_reader::PreparedChapterResult> for PreparedChapterResult {
    fn from(v: fqapi_reader::PreparedChapterResult) -> Self {
        Self {
            chapter: v.chapter.into(),
            replacements: v.replacements.into_iter().map(Into::into).collect(),
            replacement_fallback_to_dart: v.replacement_fallback_to_dart,
            replacement_error: v.replacement_error,
            ai_snapshot: v.ai_snapshot.map(Into::into),
            ai_snapshot_error: v.ai_snapshot_error,
            dialogue_ranges: v.dialogue_ranges.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<fqapi_reader::RuleValidationOutcome> for RuleValidationOutcome {
    fn from(v: fqapi_reader::RuleValidationOutcome) -> Self {
        Self {
            ok: v.ok,
            fallback_to_dart: v.fallback_to_dart,
            error: v.error,
        }
    }
}

impl From<SubtitleAnchorInput> for fqapi_reader::subtitle::SubtitleAnchorInput {
    fn from(v: SubtitleAnchorInput) -> Self {
        Self {
            start_para: v.start_para,
            start_para_off: v.start_para_off,
            start_time_ms: v.start_time_ms,
            is_title: v.is_title,
        }
    }
}

impl From<fqapi_reader::subtitle::SubtitleCue> for SubtitleCue {
    fn from(v: fqapi_reader::subtitle::SubtitleCue) -> Self {
        Self {
            start_ms: v.start_ms,
            text: v.text,
        }
    }
}

impl From<fqapi_book_io::ImportedChapterDto> for ImportedChapterDto {
    fn from(v: fqapi_book_io::ImportedChapterDto) -> Self {
        Self {
            item_id: v.item_id,
            title: v.title,
            file_name: v.file_name,
        }
    }
}

impl From<fqapi_book_io::ImportedBookDto> for ImportedBookDto {
    fn from(v: fqapi_book_io::ImportedBookDto) -> Self {
        Self {
            id: v.id,
            title: v.title,
            author: v.author,
            format: v.format,
            added_at_ms: v.added_at_ms,
            directory: v.directory,
            cover_file: v.cover_file,
            chapters: v.chapters.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<ParsedBlkSpan> for fqapi_reader::ParsedBlkSpan {
    fn from(v: ParsedBlkSpan) -> Self {
        Self {
            element_index: v.element_index,
            start: v.start,
            length: v.length,
            start_offset_in_para: v.start_offset_in_para,
        }
    }
}

impl From<ParsedChapterBlock> for fqapi_reader::ParsedChapterBlock {
    fn from(v: ParsedChapterBlock) -> Self {
        Self {
            is_image: v.is_image,
            text: v.text,
            para_index: v.para_index,
            start_ms: v.start_ms,
            is_image_caption: v.is_image_caption,
            blk_spans: v.blk_spans.into_iter().map(Into::into).collect(),
            url: v.url,
            alt: v.alt,
            width: v.width,
            height: v.height,
        }
    }
}
