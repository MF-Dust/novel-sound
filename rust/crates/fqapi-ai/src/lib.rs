pub mod backup;
pub mod client;
pub mod compose;
pub mod prompt;
pub mod protocol;

pub use backup::{
    base64_gunzip_bounded, decode_ai_backup_json, decode_ai_backup_payload,
    decode_ai_backup_payload_with_limit, encode_ai_backup_json, encode_ai_backup_payload,
    gzip_compress_base64, AiBackupError, AiBackupPayload, AiBackupPromptState,
    DEFAULT_MAX_DECOMPRESSED_BYTES,
};
pub use client::{
    ai_capability_key, AiChatCompletionsClient, AiCompletionRequest, AiModelCapability,
    AiNetworkError, AiProviderProfile, AiProviderResponse, AiReasoningEffort, AiStreamEvent,
    AiStreamProgress, AiUsage, AiUsageStatus, SseAccumulator, SseChunkOutcome,
};
pub use compose::{
    compose_chapter_with_ai, prepare_chapter_with_ai, scan_blocks_dialogue_ranges, AiApply,
    AiApplyResult, AiApprovedEdit, AiBlockedEdit, AiCompositionConfig, AiCompositionResult,
    AiDisplayMode, AiFeedbackProtection, AiFormalOverlay, AiProtectionPolicy, AiProtectionStatus,
    PreparedAiChapterResult, TextBoundaryBias, TextOffsetMap,
};
pub use prompt::{
    ai_build_chat_messages, ai_build_probe_system_prompt, ai_build_repair_message,
    ai_build_system_prompt, ai_edits_schema, ai_json_schema_projection, ai_resolve_prompt,
    ai_schema_projection_hash, chunk_paragraphs, AiChatMessage, AiEditContract, AiOutputMode,
    AiPromptChunk, AiResolvedPrompt, K_AI_BEHAVIOR_PROMPT_SECTION_TITLE,
    K_AI_DEFAULT_BEHAVIOR_PROMPT, K_AI_JSON_OBJECT_PROTOCOL, K_AI_PROMPT_PRIORITY_SECTION,
    K_AI_RESTORE_CENSORED_WORDS_PROMPT,
};
pub use protocol::{AiEditSpan, AiRawEdit, AiValidationIssue, AiValidationResult, AiValidator};
