use crate::reader::PreparedChapterResult;

#[derive(Debug, Clone)]
pub struct AiCompletionRequestDto {
    pub provider_id: String,
    pub base_url: String,
    pub output_mode: String,
    pub temperature: f64,
    pub reasoning_effort: String,
    pub api_key: String,
    pub model: String,
    pub messages_json: String,
    pub timeout_ms: u64,
    pub stream_idle_timeout_ms: u64,
    pub stream: bool,
    pub attempt: u32,
    pub json_response: bool,
    pub allow_localhost: bool,
    pub extra_headers_json: String,
}

#[derive(Debug, Clone)]
pub struct AiStreamChunkDto {
    pub kind: String,
    pub content_delta: Option<String>,
    pub reasoning_delta: Option<String>,
    pub reasoning_chars: u64,
    pub content_chars: u64,
    pub estimated_tokens: u64,
    pub attempt: u32,
    pub exact: bool,
    pub response_json: Option<String>,
}

#[derive(Debug, Clone)]
pub struct AiValidationResultDto {
    pub ok: bool,
    pub edits_json: String,
    pub errors_json: String,
}

#[derive(Debug, Clone)]
pub struct AiPreparedChapterDto {
    pub prepared: PreparedChapterResult,
    pub display_revision: u64,
    pub has_ai_layer: bool,
    pub raw_count: u32,
    pub skipped_by_protection: u32,
    pub approved_count: u32,
    pub display_spans_json: String,
    pub blocked_edits_json: String,
    pub error: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FanqieRedactResultDto {
    pub redacted_json: String,
    pub redacted_fields: u32,
}

#[derive(Debug, Clone)]
pub struct FanqieImportPreviewDto {
    pub records_json: String,
    pub matched: u32,
    pub unresolved: u32,
    pub skipped: u32,
    pub received: u32,
    pub failed: u32,
    pub shelf_ids: Vec<String>,
    pub shelf_group_names: Vec<String>,
    pub shelf_book_groups_json: String,
    pub has_shelf_source: bool,
    pub shelf_source_failed: bool,
}
