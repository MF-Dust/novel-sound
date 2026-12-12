use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use fqapi_reader::replacement::{apply_replacements, ReplacementOutcome};
use fqapi_reader::{
    prepare_chapter, AiSnapshotDto, BlockDialogueRangesDto, BlockReplacementDto, DialogueRangeDto,
    ParsedChapter, ParsedChapterBlock, ReplacementRuleInput, TextOffsetEditDto, TextOffsetStageDto,
};
use serde::{Deserialize, Serialize};

use crate::protocol::{
    paragraph_index_at, snapshot_paragraphs, utf16_len, AiEditSpan, AiRawEdit, AiValidator,
};

/// Visible display layer mode matching Dart `AiDisplayMode`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AiDisplayMode {
    Original,
    CustomOnly,
    AiOptimized,
}

impl AiDisplayMode {
    pub fn parse(raw: Option<&str>) -> Self {
        match raw {
            Some("original") => Self::Original,
            Some("customOnly") => Self::CustomOnly,
            _ => Self::AiOptimized,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Original => "original",
            Self::CustomOnly => "customOnly",
            Self::AiOptimized => "aiOptimized",
        }
    }
}

/// Boundary bias when mapping offsets across edited segments.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TextBoundaryBias {
    Start,
    End,
}

/// UTF-16 source-to-display offset map matching Dart `TextOffsetMap`.
#[derive(Debug, Clone)]
pub struct TextOffsetMap {
    pub source_length: u32,
    pub display_length: u32,
    pub stages: Vec<TextOffsetStageDto>,
}

impl TextOffsetMap {
    pub fn identity(length: u32) -> Self {
        Self {
            source_length: length,
            display_length: length,
            stages: Vec::new(),
        }
    }

    pub fn from_segments(
        source_length: u32,
        display_length: u32,
        mut edits: Vec<TextOffsetEditDto>,
    ) -> Self {
        edits.sort_by_key(|e| e.start);
        let stages = if edits.is_empty() {
            Vec::new()
        } else {
            vec![TextOffsetStageDto { edits }]
        };
        Self {
            source_length,
            display_length,
            stages,
        }
    }

    pub fn from_raw_stages(
        source_length: u32,
        display_length: u32,
        stages: Vec<TextOffsetStageDto>,
    ) -> Self {
        let non_empty = stages.into_iter().filter(|s| !s.edits.is_empty()).collect();
        Self {
            source_length,
            display_length,
            stages: non_empty,
        }
    }

    pub fn followed_by(&self, next: &Self) -> Self {
        if self.stages.is_empty() {
            return next.clone();
        }
        if next.stages.is_empty() {
            return self.clone();
        }
        let mut stages = Vec::with_capacity(self.stages.len() + next.stages.len());
        stages.extend(self.stages.iter().cloned());
        stages.extend(next.stages.iter().cloned());
        Self {
            source_length: self.source_length,
            display_length: next.display_length,
            stages,
        }
    }

    pub fn to_display(&self, source_offset: u32, bias: TextBoundaryBias) -> u32 {
        let mut value = source_offset.min(self.source_length);
        for stage in &self.stages {
            value = map_stage(stage, value, bias, false);
        }
        value.min(self.display_length)
    }

    pub fn to_source(&self, display_offset: u32, bias: TextBoundaryBias) -> u32 {
        let mut value = display_offset.min(self.display_length);
        for stage in self.stages.iter().rev() {
            value = map_stage(stage, value, bias, true);
        }
        value.min(self.source_length)
    }
}

fn map_stage(
    stage: &TextOffsetStageDto,
    offset: u32,
    bias: TextBoundaryBias,
    reverse: bool,
) -> u32 {
    let mut delta: i64 = 0;
    for edit in &stage.edits {
        let (a, b, c, d) = if reverse {
            (edit.output_start, edit.output_end, edit.start, edit.end)
        } else {
            (edit.start, edit.end, edit.output_start, edit.output_end)
        };
        if offset < a {
            return (offset as i64 + delta).max(0) as u32;
        }
        if offset == a {
            return if a == b && bias == TextBoundaryBias::End {
                d
            } else {
                c
            };
        }
        if offset < b {
            return if bias == TextBoundaryBias::Start {
                c
            } else {
                d
            };
        }
        if offset == b {
            return d;
        }
        delta = d as i64 - b as i64;
    }
    (offset as i64 + delta).max(0) as u32
}

/// Composition switches and temporary preview range matching Dart `AiCompositionConfig`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiCompositionConfig {
    pub ai_request_enabled: bool,
    pub display_mode: AiDisplayMode,
    pub temporary_original: bool,
    pub preview_source_start: Option<u32>,
    pub preview_source_end: Option<u32>,
}

impl Default for AiCompositionConfig {
    fn default() -> Self {
        Self {
            ai_request_enabled: true,
            display_mode: AiDisplayMode::AiOptimized,
            temporary_original: false,
            preview_source_start: None,
            preview_source_end: None,
        }
    }
}

impl AiCompositionConfig {
    pub fn effective_mode(&self) -> AiDisplayMode {
        if self.temporary_original || self.display_mode == AiDisplayMode::Original {
            return AiDisplayMode::Original;
        }
        if !self.ai_request_enabled {
            return AiDisplayMode::CustomOnly;
        }
        self.display_mode
    }

    pub fn previews(&self, start: u32, end: u32) -> bool {
        matches!(
            (self.preview_source_start, self.preview_source_end),
            (Some(ps), Some(pe)) if start < pe && ps < end
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum AiProtectionPolicy {
    #[serde(rename = "keep_original")]
    KeepOriginal,
    #[serde(rename = "keepApprovedEdit")]
    KeepApprovedEdit,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AiProtectionStatus {
    Active,
    Revoked,
    Superseded,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiApprovedEdit {
    pub original: String,
    pub replacement: String,
    pub source_start: u32,
    pub source_end: u32,
    pub paragraph_index: u32,
    pub category: Option<String>,
    pub reason: Option<String>,
    pub source_run_id: Option<String>,
    pub source_edit_index: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiFeedbackProtection {
    pub protection_id: String,
    pub source_feedback_id: String,
    pub source_feedback_revision: i64,
    pub canonical_version: u32,
    pub canonical_hash: String,
    pub source_start: u32,
    pub source_end: u32,
    pub source_text: String,
    pub paragraph_index: u32,
    pub policy: AiProtectionPolicy,
    pub status: AiProtectionStatus,
    pub updated_at_ms: i64,
    pub approved_edit: Option<AiApprovedEdit>,
}

impl AiFeedbackProtection {
    pub fn is_active(&self) -> bool {
        self.status == AiProtectionStatus::Active
    }

    pub fn is_keep_original(&self) -> bool {
        self.policy == AiProtectionPolicy::KeepOriginal
    }

    pub fn is_keep_approved(&self) -> bool {
        self.policy == AiProtectionPolicy::KeepApprovedEdit
    }

    pub fn intersects(&self, start: u32, end: u32) -> bool {
        self.source_start < end && start < self.source_end
    }
}

/// Formal AI proofreading overlay for a chapter.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiFormalOverlay {
    pub canonical_version: u32,
    pub canonical_hash: String,
    pub paragraph_boundary_fingerprint: String,
    pub edits: Vec<AiRawEdit>,
    pub active_run_id: Option<String>,
    pub updated_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AiBlockedEdit {
    pub span: AiEditSpan,
    pub protection_ids: Vec<String>,
    pub keep_original: bool,
}

#[derive(Debug, Clone)]
pub struct AiApplyResult {
    pub chapter: ParsedChapter,
    pub spans: Vec<AiEditSpan>,
    pub paragraph_maps: BTreeMap<usize, TextOffsetMap>,
    pub final_text: String,
    pub paragraph_display_starts: Vec<u32>,
}

/// Pure display-only AI edit applier matching Dart `AiApply`.
pub struct AiApply;

impl AiApply {
    pub fn apply(
        snapshot: &AiSnapshotDto,
        source: &ParsedChapter,
        spans: &[AiEditSpan],
        approved_keys: &HashSet<(u32, u32, String)>,
    ) -> Result<AiApplyResult, String> {
        let paragraphs = snapshot_paragraphs(snapshot);
        let mut by_paragraph: BTreeMap<usize, Vec<&AiEditSpan>> = BTreeMap::new();
        for span in spans {
            by_paragraph
                .entry(span.paragraph_index)
                .or_default()
                .push(span);
        }

        let mut final_paragraphs = Vec::with_capacity(paragraphs.len());
        let mut paragraph_display_starts = Vec::with_capacity(paragraphs.len());
        let mut maps = BTreeMap::new();
        let mut updated_blocks = source.blocks.clone();
        let mut display_offset: u32 = 0;

        for (paragraph_idx, &original) in paragraphs.iter().enumerate() {
            let block_index = snapshot.paragraph_block_indices[paragraph_idx] as usize;
            paragraph_display_starts.push(display_offset);
            let Some(mut edits) = by_paragraph.remove(&paragraph_idx) else {
                final_paragraphs.push(original.to_string());
                display_offset += utf16_len(original) + 1;
                continue;
            };
            edits.sort_by_key(|e| e.source_start);

            let para_start_u16 = snapshot.paragraph_starts[paragraph_idx];
            let orig_u16_len = utf16_len(original);
            let u16_to_byte = build_utf16_to_byte_table(original);
            let mut display_text = String::with_capacity(original.len());
            let mut segments = Vec::with_capacity(edits.len());
            let mut source_cursor_u16: u32 = 0;
            let mut output_cursor_u16: u32 = 0;

            for edit in edits {
                let local_start = edit
                    .source_start
                    .checked_sub(para_start_u16)
                    .ok_or_else(|| "AI 编辑区间在合成时越界".to_string())?;
                let local_end = edit
                    .source_end
                    .checked_sub(para_start_u16)
                    .ok_or_else(|| "AI 编辑区间在合成时越界".to_string())?;
                if local_start < source_cursor_u16 || local_end > orig_u16_len {
                    return Err("AI 编辑区间在合成时越界".to_string());
                }
                let start_byte = u16_to_byte
                    .get(source_cursor_u16 as usize)
                    .copied()
                    .ok_or_else(|| "AI 编辑区间 UTF-16 偏移无效".to_string())?;
                let end_byte = u16_to_byte
                    .get(local_start as usize)
                    .copied()
                    .ok_or_else(|| "AI 编辑区间 UTF-16 偏移无效".to_string())?;
                display_text.push_str(&original[start_byte..end_byte]);
                output_cursor_u16 += local_start - source_cursor_u16;
                let output_start = output_cursor_u16;
                display_text.push_str(&edit.replacement);
                output_cursor_u16 += utf16_len(&edit.replacement);
                segments.push(TextOffsetEditDto {
                    start: local_start,
                    end: local_end,
                    output_start,
                    output_end: output_cursor_u16,
                });
                source_cursor_u16 = local_end;
            }

            let tail_byte = u16_to_byte
                .get(source_cursor_u16 as usize)
                .copied()
                .ok_or_else(|| "AI 编辑区间 UTF-16 偏移无效".to_string())?;
            display_text.push_str(&original[tail_byte..]);
            let display_u16_len = utf16_len(&display_text);
            final_paragraphs.push(display_text.clone());

            maps.insert(
                block_index,
                TextOffsetMap::from_segments(orig_u16_len, display_u16_len, segments),
            );
            if let Some(block) = updated_blocks.get_mut(block_index) {
                if !block.is_image {
                    block.text = display_text;
                    block.blk_spans.clear();
                }
            }
            display_offset += display_u16_len + 1;
        }

        let mut final_spans = Vec::with_capacity(spans.len());
        for span in spans {
            let p_start = paragraph_display_starts[span.paragraph_index];
            let map = maps.get(&(span.block_index as usize));
            let local_start = span.source_start - snapshot.paragraph_starts[span.paragraph_index];
            let local_end = span.source_end - snapshot.paragraph_starts[span.paragraph_index];
            let display_start = p_start
                + map
                    .map(|m| m.to_display(local_start, TextBoundaryBias::Start))
                    .unwrap_or(local_start);
            let display_end = p_start
                + map
                    .map(|m| m.to_display(local_end, TextBoundaryBias::End))
                    .unwrap_or(local_end);
            let approved = approved_keys.contains(&(
                span.source_start,
                span.source_end,
                span.replacement.clone(),
            ));
            let mut updated = span.clone();
            updated.display_start = display_start;
            updated.display_end = display_end;
            updated.approved = approved;
            final_spans.push(updated);
        }
        final_spans.sort_by_key(|s| s.source_start);

        Ok(AiApplyResult {
            chapter: ParsedChapter {
                blocks: updated_blocks,
                legacy_text: source.legacy_text.clone(),
                illustrations_checked: source.illustrations_checked,
                paragraph_ids_checked: source.paragraph_ids_checked,
                timeline_checked: source.timeline_checked,
            },
            spans: final_spans,
            paragraph_maps: maps,
            final_text: final_paragraphs.join("\n"),
            paragraph_display_starts,
        })
    }
}

/// Output of composing AI overlay + custom replacement rules on a chapter.
#[derive(Debug, Clone)]
pub struct AiCompositionResult {
    pub chapter: ParsedChapter,
    pub replacements: Vec<BlockReplacementDto>,
    pub replacement_fallback_to_dart: bool,
    pub replacement_error: Option<String>,
    pub display_revision: u64,
    pub applied: Option<AiApplyResult>,
    pub raw_count: usize,
    pub skipped_by_protection: usize,
    pub approved_count: usize,
    pub display_spans: Vec<AiEditSpan>,
    pub blocked_edits: Vec<AiBlockedEdit>,
    pub error: Option<String>,
}

/// Unified single-pass result of decoding cache, computing snapshot, applying AI + custom
/// replacements, and running post-AI dialogue range scanning using `fqapi-reader` types.
#[derive(Debug, Clone)]
pub struct PreparedAiChapterResult {
    pub chapter: ParsedChapter,
    pub replacements: Vec<BlockReplacementDto>,
    pub replacement_fallback_to_dart: bool,
    pub replacement_error: Option<String>,
    pub ai_snapshot: Option<AiSnapshotDto>,
    pub ai_snapshot_error: Option<String>,
    pub dialogue_ranges: Vec<BlockDialogueRangesDto>,
    pub display_revision: u64,
    pub has_ai_layer: bool,
    pub raw_count: usize,
    pub skipped_by_protection: usize,
    pub approved_count: usize,
    pub display_spans: Vec<AiEditSpan>,
    pub blocked_edits: Vec<AiBlockedEdit>,
    pub error: Option<String>,
}

/// Unified one-pass pipeline matching `prepare_chapter` + `AiDisplayComposition.compose`.
#[allow(clippy::too_many_arguments)]
pub fn prepare_chapter_with_ai(
    cache_text: &str,
    chapter_title: &str,
    config: &AiCompositionConfig,
    formal: Option<&AiFormalOverlay>,
    protections: &[AiFeedbackProtection],
    replacement_enabled: bool,
    replacement_rules: &[ReplacementRuleInput],
    compute_ai_snapshot: bool,
    compute_dialogue_ranges: bool,
    custom_snapshot_revision: u64,
) -> Result<PreparedAiChapterResult, String> {
    let mode = config.effective_mode();
    let need_snapshot = compute_ai_snapshot || mode == AiDisplayMode::AiOptimized;

    if mode == AiDisplayMode::Original {
        let base = prepare_chapter(
            cache_text,
            chapter_title,
            false,
            &[],
            need_snapshot,
            compute_dialogue_ranges,
        )?;
        let display_revision = compute_display_revision(
            mode,
            formal,
            None,
            custom_snapshot_revision,
            config.temporary_original,
        );
        return Ok(PreparedAiChapterResult {
            chapter: base.chapter,
            replacements: Vec::new(),
            replacement_fallback_to_dart: false,
            replacement_error: None,
            ai_snapshot: if compute_ai_snapshot {
                base.ai_snapshot
            } else {
                None
            },
            ai_snapshot_error: if compute_ai_snapshot {
                base.ai_snapshot_error
            } else {
                None
            },
            dialogue_ranges: base.dialogue_ranges,
            display_revision,
            has_ai_layer: false,
            raw_count: 0,
            skipped_by_protection: 0,
            approved_count: 0,
            display_spans: Vec::new(),
            blocked_edits: Vec::new(),
            error: None,
        });
    }

    if mode == AiDisplayMode::CustomOnly || formal.is_none() {
        let base = prepare_chapter(
            cache_text,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            compute_ai_snapshot,
            compute_dialogue_ranges,
        )?;
        let mut chapter = base.chapter;
        apply_replacement_dtos_to_blocks(&mut chapter.blocks, &base.replacements);
        let display_revision = compute_display_revision(
            mode,
            formal,
            None,
            custom_snapshot_revision,
            config.temporary_original,
        );
        let err = base.replacement_error.clone();
        return Ok(PreparedAiChapterResult {
            chapter,
            replacements: base.replacements,
            replacement_fallback_to_dart: base.replacement_fallback_to_dart,
            replacement_error: base.replacement_error,
            ai_snapshot: base.ai_snapshot,
            ai_snapshot_error: base.ai_snapshot_error,
            dialogue_ranges: base.dialogue_ranges,
            display_revision,
            has_ai_layer: false,
            raw_count: 0,
            skipped_by_protection: 0,
            approved_count: 0,
            display_spans: Vec::new(),
            blocked_edits: Vec::new(),
            error: err,
        });
    }

    let base = prepare_chapter(cache_text, chapter_title, false, &[], true, false)?;
    let Some(snapshot) = base.ai_snapshot else {
        let fallback = prepare_chapter(
            cache_text,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            false,
            compute_dialogue_ranges,
        )?;
        let mut chapter = fallback.chapter;
        apply_replacement_dtos_to_blocks(&mut chapter.blocks, &fallback.replacements);
        let display_revision = compute_display_revision(
            mode,
            formal,
            None,
            custom_snapshot_revision,
            config.temporary_original,
        );
        let err = fallback
            .replacement_error
            .clone()
            .or(base.ai_snapshot_error.clone());
        return Ok(PreparedAiChapterResult {
            chapter,
            replacements: fallback.replacements,
            replacement_fallback_to_dart: fallback.replacement_fallback_to_dart,
            replacement_error: fallback.replacement_error,
            ai_snapshot: None,
            ai_snapshot_error: base.ai_snapshot_error,
            dialogue_ranges: fallback.dialogue_ranges,
            display_revision,
            has_ai_layer: false,
            raw_count: 0,
            skipped_by_protection: 0,
            approved_count: 0,
            display_spans: Vec::new(),
            blocked_edits: Vec::new(),
            error: err,
        });
    };

    let composed = compose_chapter_with_ai(
        &base.chapter,
        &snapshot,
        chapter_title,
        config,
        formal,
        protections,
        replacement_enabled,
        replacement_rules,
        custom_snapshot_revision,
        &AiValidator::default(),
    );

    let dialogue_ranges = if compute_dialogue_ranges && !composed.replacement_fallback_to_dart {
        scan_blocks_dialogue_ranges(&composed.chapter.blocks, chapter_title)
    } else {
        Vec::new()
    };

    Ok(PreparedAiChapterResult {
        chapter: composed.chapter,
        replacements: composed.replacements,
        replacement_fallback_to_dart: composed.replacement_fallback_to_dart,
        replacement_error: composed.replacement_error,
        ai_snapshot: if compute_ai_snapshot {
            Some(snapshot)
        } else {
            None
        },
        ai_snapshot_error: if compute_ai_snapshot {
            base.ai_snapshot_error
        } else {
            None
        },
        dialogue_ranges,
        display_revision: composed.display_revision,
        has_ai_layer: composed.applied.is_some(),
        raw_count: composed.raw_count,
        skipped_by_protection: composed.skipped_by_protection,
        approved_count: composed.approved_count,
        display_spans: composed.display_spans,
        blocked_edits: composed.blocked_edits,
        error: composed.error,
    })
}

/// Composes original chapter + formal AI overlay + protections + custom replacement rules.
#[allow(clippy::too_many_arguments)]
pub fn compose_chapter_with_ai(
    source: &ParsedChapter,
    snapshot: &AiSnapshotDto,
    chapter_title: &str,
    config: &AiCompositionConfig,
    formal: Option<&AiFormalOverlay>,
    protections: &[AiFeedbackProtection],
    replacement_enabled: bool,
    replacement_rules: &[ReplacementRuleInput],
    custom_snapshot_revision: u64,
    validator: &AiValidator,
) -> AiCompositionResult {
    let mode = config.effective_mode();
    if mode == AiDisplayMode::Original {
        return AiCompositionResult {
            chapter: source.clone(),
            replacements: Vec::new(),
            replacement_fallback_to_dart: false,
            replacement_error: None,
            display_revision: compute_display_revision(
                mode,
                formal,
                None,
                custom_snapshot_revision,
                config.temporary_original,
            ),
            applied: None,
            raw_count: 0,
            skipped_by_protection: 0,
            approved_count: 0,
            display_spans: Vec::new(),
            blocked_edits: Vec::new(),
            error: None,
        };
    }

    if mode == AiDisplayMode::CustomOnly {
        return custom_only_result(
            source,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            mode,
            formal,
            None,
            custom_snapshot_revision,
            config.temporary_original,
            0,
            0,
            None,
        );
    }

    let Some(formal_entry) = formal else {
        return custom_only_result(
            source,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            mode,
            None,
            None,
            custom_snapshot_revision,
            config.temporary_original,
            0,
            0,
            None,
        );
    };

    if formal_entry.canonical_version != 1
        || formal_entry.paragraph_boundary_fingerprint != snapshot.paragraph_boundary_fingerprint
        || (!formal_entry.canonical_hash.is_empty()
            && formal_entry.canonical_hash != snapshot.canonical_hash)
    {
        return custom_only_result(
            source,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            mode,
            None,
            None,
            custom_snapshot_revision,
            config.temporary_original,
            0,
            0,
            None,
        );
    }

    let raw_validation = validator.validate_edits(&formal_entry.edits, snapshot);
    if !raw_validation.valid {
        return custom_only_result(
            source,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            mode,
            Some(formal_entry),
            None,
            custom_snapshot_revision,
            config.temporary_original,
            0,
            0,
            Some("正式校对结果未通过复核，已显示原文".to_string()),
        );
    }

    let active_protections: Vec<&AiFeedbackProtection> = protections
        .iter()
        .filter(|p| {
            p.is_active()
                && p.canonical_version == 1
                && (p.canonical_hash.is_empty() || p.canonical_hash == snapshot.canonical_hash)
        })
        .collect();

    let mut kept: Vec<AiRawEdit> = Vec::new();
    let mut blocked_edits: Vec<AiBlockedEdit> = Vec::new();
    let mut skipped: usize = 0;

    for raw in &formal_entry.edits {
        let Some(span) = span_for_raw(raw, &raw_validation.spans) else {
            continue;
        };
        let blockers: Vec<&AiFeedbackProtection> = active_protections
            .iter()
            .copied()
            .filter(|p| {
                p.intersects(span.source_start, span.source_end)
                    && !config.previews(span.source_start, span.source_end)
            })
            .collect();
        if !blockers.is_empty() {
            skipped += 1;
            blocked_edits.push(AiBlockedEdit {
                span: span.clone(),
                protection_ids: blockers.iter().map(|b| b.protection_id.clone()).collect(),
                keep_original: blockers.iter().any(|b| b.is_keep_original()),
            });
        } else {
            kept.push(raw.clone());
        }
    }

    let paragraphs = snapshot_paragraphs(snapshot);
    let mut approved_raw: Vec<AiRawEdit> = Vec::new();
    let mut approved_keys: HashSet<(u32, u32, String)> = HashSet::new();

    for &protection in &active_protections {
        if !protection.is_keep_approved() {
            continue;
        }
        let Some(approved) = &protection.approved_edit else {
            continue;
        };
        if config.previews(protection.source_start, protection.source_end) {
            continue;
        }
        if approved.original.is_empty() {
            continue;
        }
        let start = approved.source_start;
        let end = approved.source_end;
        if end <= start || end > snapshot.source_utf16_length {
            continue;
        }
        let Some(para) = paragraph_index_at(snapshot, &paragraphs, start, false) else {
            continue;
        };
        if para != approved.paragraph_index as usize {
            continue;
        }
        let para_end = snapshot.paragraph_starts[para] + utf16_len(paragraphs[para]);
        if end > para_end {
            continue;
        }
        let local_start = start - snapshot.paragraph_starts[para];
        let local_end = end - snapshot.paragraph_starts[para];
        if utf16_slice(paragraphs[para], local_start, local_end) != Some(approved.original.as_str())
        {
            continue;
        }
        let blocked = active_protections.iter().any(|other| {
            other.is_keep_original() && other.intersects(start, end) && !config.previews(start, end)
        });
        if blocked {
            continue;
        }
        approved_raw.push(AiRawEdit {
            original: approved.original.clone(),
            replacement: approved.replacement.clone(),
            category: approved
                .category
                .clone()
                .unwrap_or_else(|| "认可改法".to_string()),
            reason: approved
                .reason
                .clone()
                .unwrap_or_else(|| "此前已认可的修改".to_string()),
        });
        approved_keys.insert((start, end, approved.replacement.clone()));
    }

    let mut combined = Vec::with_capacity(kept.len() + approved_raw.len());
    combined.extend(kept);
    combined.extend(approved_raw.iter().cloned());

    let validation = if combined.is_empty() {
        crate::protocol::AiValidationResult::success(Vec::new(), Vec::new())
    } else {
        validator.validate_edits(&combined, snapshot)
    };

    if !validation.valid {
        return custom_only_result(
            source,
            chapter_title,
            replacement_enabled,
            replacement_rules,
            mode,
            Some(formal_entry),
            Some(protections),
            custom_snapshot_revision,
            config.temporary_original,
            formal_entry.edits.len(),
            skipped,
            Some("保护过滤后的编辑无法安全合成，已显示原文".to_string()),
        );
    }

    let applied = match AiApply::apply(snapshot, source, &validation.spans, &approved_keys) {
        Ok(a) => a,
        Err(_) => {
            return custom_only_result(
                source,
                chapter_title,
                replacement_enabled,
                replacement_rules,
                mode,
                Some(formal_entry),
                Some(protections),
                custom_snapshot_revision,
                config.temporary_original,
                formal_entry.edits.len(),
                skipped,
                Some("保护过滤后的编辑无法安全合成，已显示原文".to_string()),
            );
        }
    };

    let (custom_dtos, replacement_fallback_to_dart, replacement_error) = match apply_replacements(
        &applied.chapter.blocks,
        chapter_title,
        replacement_enabled,
        replacement_rules,
    ) {
        ReplacementOutcome::Applied(list) => (list, false, None),
        ReplacementOutcome::FallbackToDart => (Vec::new(), true, None),
        ReplacementOutcome::Error(err) => (Vec::new(), false, Some(err)),
    };

    let mut final_chapter = applied.chapter.clone();
    apply_replacement_dtos_to_blocks(&mut final_chapter.blocks, &custom_dtos);

    let custom_maps: HashMap<usize, (&BlockReplacementDto, TextOffsetMap)> = custom_dtos
        .iter()
        .map(|dto| {
            let map = TextOffsetMap::from_raw_stages(
                dto.source_utf16_len,
                dto.display_utf16_len,
                dto.stages.clone(),
            );
            (dto.block_index as usize, (dto, map))
        })
        .collect();

    let display_spans = map_spans_to_final_display(snapshot, &applied, &custom_maps);

    let mut all_block_indices = BTreeSet::new();
    all_block_indices.extend(applied.paragraph_maps.keys().copied());
    all_block_indices.extend(custom_maps.keys().copied());

    let mut combined_replacements = Vec::with_capacity(all_block_indices.len());
    for block_idx in all_block_indices {
        let ai_map = applied.paragraph_maps.get(&block_idx);
        let custom_entry = custom_maps.get(&block_idx);
        let merged_map = match (ai_map, custom_entry) {
            (Some(a), Some((_, c))) => a.followed_by(c),
            (Some(a), None) => a.clone(),
            (None, Some((_, c))) => c.clone(),
            (None, None) => continue,
        };
        let final_text = final_chapter
            .blocks
            .get(block_idx)
            .map(|b| b.text.clone())
            .unwrap_or_default();
        combined_replacements.push(BlockReplacementDto {
            block_index: block_idx as u32,
            text: final_text,
            source_utf16_len: merged_map.source_length,
            display_utf16_len: merged_map.display_length,
            stages: merged_map.stages,
        });
    }

    let err = replacement_error.clone();
    AiCompositionResult {
        chapter: final_chapter,
        replacements: combined_replacements,
        replacement_fallback_to_dart,
        replacement_error,
        display_revision: compute_display_revision(
            mode,
            Some(formal_entry),
            Some(protections),
            custom_snapshot_revision,
            config.temporary_original,
        ),
        applied: Some(applied),
        raw_count: formal_entry.edits.len(),
        skipped_by_protection: skipped,
        approved_count: approved_raw.len(),
        display_spans,
        blocked_edits,
        error: err,
    }
}

#[allow(clippy::too_many_arguments)]
fn custom_only_result(
    source: &ParsedChapter,
    chapter_title: &str,
    replacement_enabled: bool,
    replacement_rules: &[ReplacementRuleInput],
    mode: AiDisplayMode,
    formal: Option<&AiFormalOverlay>,
    protections: Option<&[AiFeedbackProtection]>,
    custom_snapshot_revision: u64,
    temporary_original: bool,
    raw_count: usize,
    skipped_by_protection: usize,
    override_error: Option<String>,
) -> AiCompositionResult {
    let (replacements, replacement_fallback_to_dart, replacement_error) = match apply_replacements(
        &source.blocks,
        chapter_title,
        replacement_enabled,
        replacement_rules,
    ) {
        ReplacementOutcome::Applied(list) => (list, false, None),
        ReplacementOutcome::FallbackToDart => (Vec::new(), true, None),
        ReplacementOutcome::Error(err) => (Vec::new(), false, Some(err)),
    };
    let mut chapter = source.clone();
    apply_replacement_dtos_to_blocks(&mut chapter.blocks, &replacements);
    let error = override_error.or_else(|| replacement_error.clone());
    AiCompositionResult {
        chapter,
        replacements,
        replacement_fallback_to_dart,
        replacement_error,
        display_revision: compute_display_revision(
            mode,
            formal,
            protections,
            custom_snapshot_revision,
            temporary_original,
        ),
        applied: None,
        raw_count,
        skipped_by_protection,
        approved_count: 0,
        display_spans: Vec::new(),
        blocked_edits: Vec::new(),
        error,
    }
}

fn apply_replacement_dtos_to_blocks(
    blocks: &mut [ParsedChapterBlock],
    replacements: &[BlockReplacementDto],
) {
    for dto in replacements {
        if let Some(block) = blocks.get_mut(dto.block_index as usize) {
            if !block.is_image {
                block.text = dto.text.clone();
                block.blk_spans.clear();
            }
        }
    }
}

fn map_spans_to_final_display(
    snapshot: &AiSnapshotDto,
    applied: &AiApplyResult,
    custom_maps: &HashMap<usize, (&BlockReplacementDto, TextOffsetMap)>,
) -> Vec<AiEditSpan> {
    let mut result = Vec::with_capacity(applied.spans.len());
    for span in &applied.spans {
        let mut delta_before: i64 = 0;
        for &block_idx in snapshot
            .paragraph_block_indices
            .iter()
            .take(span.paragraph_index)
        {
            let block_index = block_idx as usize;
            if let Some((_, map)) = custom_maps.get(&block_index) {
                delta_before += map.display_length as i64 - map.source_length as i64;
            }
        }
        let base = (applied.paragraph_display_starts[span.paragraph_index] as i64 + delta_before)
            .max(0) as u32;
        let local_start =
            span.display_start - applied.paragraph_display_starts[span.paragraph_index];
        let local_end = span.display_end - applied.paragraph_display_starts[span.paragraph_index];
        let custom_map = custom_maps
            .get(&(span.block_index as usize))
            .map(|(_, m)| m);
        let display_start = base
            + custom_map
                .map(|m| m.to_display(local_start, TextBoundaryBias::Start))
                .unwrap_or(local_start);
        let display_end = base
            + custom_map
                .map(|m| m.to_display(local_end, TextBoundaryBias::End))
                .unwrap_or(local_end);
        let mut updated = span.clone();
        updated.display_start = display_start;
        updated.display_end = display_end;
        result.push(updated);
    }
    result
}

fn span_for_raw<'a>(raw: &AiRawEdit, spans: &'a [AiEditSpan]) -> Option<&'a AiEditSpan> {
    spans
        .iter()
        .find(|s| s.original == raw.original && s.replacement == raw.replacement)
}

fn compute_display_revision(
    mode: AiDisplayMode,
    formal: Option<&AiFormalOverlay>,
    protections: Option<&[AiFeedbackProtection]>,
    custom_revision: u64,
    temporary_original: bool,
) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    let mut feed = |bytes: &[u8]| {
        for &b in bytes {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        h ^= 0xff;
        h = h.wrapping_mul(0x100000001b3);
    };
    feed(mode.as_str().as_bytes());
    if let Some(f) = formal {
        if let Some(run_id) = &f.active_run_id {
            feed(run_id.as_bytes());
        }
        feed(&f.updated_at_ms.to_le_bytes());
    }
    if let Some(list) = protections {
        for p in list {
            feed(p.protection_id.as_bytes());
            feed(&p.updated_at_ms.to_le_bytes());
        }
    }
    feed(&custom_revision.to_le_bytes());
    feed(&[u8::from(temporary_original)]);
    h
}

/// Scans dialogue ranges across displayed body blocks (post-AI / post-replacement)
/// matching `fqapi-reader`'s `scan_dialogue_ranges` algorithm and DTO types.
pub fn scan_blocks_dialogue_ranges(
    blocks: &[ParsedChapterBlock],
    chapter_title: &str,
) -> Vec<BlockDialogueRangesDto> {
    let title_idx = leading_title_index(blocks, chapter_title);

    struct BodySpan {
        block_index: usize,
        is_image: bool,
        start: u32,
        end: u32,
    }

    let mut body_spans = Vec::with_capacity(blocks.len());
    let mut total_bytes = 0usize;
    let mut offset: u32 = 0;

    for (idx, block) in blocks.iter().enumerate() {
        if Some(idx) == title_idx {
            continue;
        }
        let text = if block.is_image {
            "\u{FFFC}"
        } else {
            block.text.as_str()
        };
        if !body_spans.is_empty() {
            total_bytes += 1;
        }
        total_bytes += text.len();
        let start = offset;
        let end = start + utf16_len(text);
        body_spans.push(BodySpan {
            block_index: idx,
            is_image: block.is_image,
            start,
            end,
        });
        offset = end + 1;
    }

    if body_spans.is_empty() {
        return Vec::new();
    }

    let mut joined = String::with_capacity(total_bytes);
    for (pos, span) in body_spans.iter().enumerate() {
        if pos > 0 {
            joined.push('\n');
        }
        let block = &blocks[span.block_index];
        if block.is_image {
            joined.push('\u{FFFC}');
        } else {
            joined.push_str(&block.text);
        }
    }

    let ranges = reader_dialogue_ranges(&joined);
    if ranges.is_empty() {
        return Vec::new();
    }

    let mut out = Vec::new();
    let mut first = 0usize;
    for span in &body_spans {
        if span.is_image || span.start == span.end {
            continue;
        }
        while first < ranges.len() && ranges[first].1 <= span.start {
            first += 1;
        }
        let mut local = Vec::new();
        for &(r_start, r_end) in &ranges[first..] {
            if r_start >= span.end {
                break;
            }
            local.push(DialogueRangeDto {
                start: r_start.max(span.start) - span.start,
                end: r_end.min(span.end) - span.start,
            });
        }
        if !local.is_empty() {
            out.push(BlockDialogueRangesDto {
                block_index: span.block_index as u32,
                ranges: local,
            });
        }
    }
    out
}

#[inline]
fn closing_quote_for(unit: u16) -> Option<u16> {
    match unit {
        0x201C => Some(0x201D),
        0x2018 => Some(0x2019),
        0x300C => Some(0x300D),
        0x300E => Some(0x300F),
        0x0022 => Some(0x0022),
        _ => None,
    }
}

fn reader_dialogue_ranges(text: &str) -> Vec<(u32, u32)> {
    struct OpenQuote {
        start: u32,
        close: u16,
    }

    let mut open: Vec<OpenQuote> = Vec::new();
    let mut pairs: Vec<(u32, u32)> = Vec::new();
    let mut escaped = false;

    for (index, unit) in text.encode_utf16().enumerate() {
        if unit == 0x005C {
            escaped = !escaped;
            continue;
        }
        let escaped_quote = escaped && unit == 0x0022;
        escaped = false;
        if escaped_quote {
            continue;
        }
        if open.last().map(|o| o.close) == Some(unit) {
            let start = open.pop().expect("non-empty").start;
            pairs.push((start, index as u32 + 1));
        } else if let Some(close) = closing_quote_for(unit) {
            open.push(OpenQuote {
                start: index as u32,
                close,
            });
        }
    }

    if pairs.is_empty() {
        return Vec::new();
    }
    pairs.sort_by_key(|p| p.0);

    let mut ranges: Vec<(u32, u32)> = Vec::with_capacity(pairs.len());
    for pair in pairs {
        match ranges.last_mut() {
            None => ranges.push(pair),
            Some(last) if pair.0 > last.1 => ranges.push(pair),
            Some(last) if pair.1 > last.1 => last.1 = pair.1,
            Some(_) => {}
        }
    }
    ranges
}

fn leading_title_index(blocks: &[ParsedChapterBlock], title: &str) -> Option<usize> {
    let wanted: String = title.chars().filter(|c| !c.is_whitespace()).collect();
    if wanted.is_empty() {
        return None;
    }
    for (i, block) in blocks.iter().enumerate() {
        if block.is_image || block.is_image_caption {
            continue;
        }
        let block_key: String = block.text.chars().filter(|c| !c.is_whitespace()).collect();
        return if block_key == wanted { Some(i) } else { None };
    }
    None
}

fn build_utf16_to_byte_table(s: &str) -> Vec<usize> {
    let mut table = Vec::with_capacity(s.len() + 1);
    for (byte_idx, ch) in s.char_indices() {
        table.push(byte_idx);
        if ch.len_utf16() == 2 {
            // Second surrogate slot cannot be a char boundary; keep sentinel.
            table.push(usize::MAX);
        }
    }
    table.push(s.len());
    table
}

fn utf16_slice(s: &str, start_u16: u32, end_u16: u32) -> Option<&str> {
    let table = build_utf16_to_byte_table(s);
    let b_start = *table.get(start_u16 as usize)?;
    let b_end = *table.get(end_u16 as usize)?;
    if b_start == usize::MAX || b_end == usize::MAX || b_start > b_end {
        return None;
    }
    Some(&s[b_start..b_end])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_cache(paragraphs: &[&str]) -> String {
        let blocks: Vec<serde_json::Value> = paragraphs
            .iter()
            .enumerate()
            .map(|(i, p)| serde_json::json!({"type": "text", "text": p, "idx": i}))
            .collect();
        format!(
            "\u{001E}fqapp:chapter:2\n{}",
            serde_json::json!({
                "version": 2,
                "illustrationsChecked": true,
                "paragraphIdsChecked": true,
                "timelineChecked": true,
                "paragraphParserRevision": 2,
                "legacyText": paragraphs.join("\n"),
                "blocks": blocks,
            })
        )
    }

    #[test]
    fn prepare_chapter_with_ai_applies_ai_then_custom_and_scans_dialogue() {
        let cache = make_cache(&["第一章", "张三说：“你错了😀”", "李四答道。"]);
        let snap = prepare_chapter(&cache, "第一章", false, &[], true, false)
            .unwrap()
            .ai_snapshot
            .unwrap();

        let formal = AiFormalOverlay {
            canonical_version: 1,
            canonical_hash: snap.canonical_hash.clone(),
            paragraph_boundary_fingerprint: snap.paragraph_boundary_fingerprint.clone(),
            edits: vec![AiRawEdit {
                original: "你错了".to_string(),
                replacement: "你说错了".to_string(),
                category: "漏字".to_string(),
                reason: "补全动词".to_string(),
            }],
            active_run_id: Some("run_1".to_string()),
            updated_at_ms: 100,
        };
        let rules = vec![ReplacementRuleInput {
            id: "r1".to_string(),
            pattern: "张三".to_string(),
            replacement: "王五六".to_string(),
            is_regex: false,
            enabled: true,
        }];

        let res = prepare_chapter_with_ai(
            &cache,
            "第一章",
            &AiCompositionConfig::default(),
            Some(&formal),
            &[],
            true,
            &rules,
            true,
            true,
            1,
        )
        .unwrap();

        assert!(res.has_ai_layer);
        assert!(res.error.is_none());
        assert_eq!(res.chapter.blocks[1].text, "王五六说：“你说错了😀”");
        // "王五六说："(5) + "“"(1) = 6; "你说错了" is [6, 10)
        assert_eq!(res.display_spans.len(), 1);
        assert_eq!(res.display_spans[0].display_start, 6);
        assert_eq!(res.display_spans[0].display_end, 10);
        // Post-AI dialogue range: "王五六说："(5) + "“你说错了😀”"(1+4+2+1=8) -> [5, 13)
        assert_eq!(res.dialogue_ranges.len(), 1);
        assert_eq!(res.dialogue_ranges[0].block_index, 1);
        assert_eq!(res.dialogue_ranges[0].ranges[0].start, 5);
        assert_eq!(res.dialogue_ranges[0].ranges[0].end, 13);

        // Original mode disables both AI and custom layers
        let orig = prepare_chapter_with_ai(
            &cache,
            "第一章",
            &AiCompositionConfig {
                ai_request_enabled: true,
                display_mode: AiDisplayMode::Original,
                temporary_original: false,
                preview_source_start: None,
                preview_source_end: None,
            },
            Some(&formal),
            &[],
            true,
            &rules,
            false,
            true,
            1,
        )
        .unwrap();
        assert!(!orig.has_ai_layer);
        assert_eq!(orig.chapter.blocks[1].text, "张三说：“你错了😀”");
        assert_eq!(orig.dialogue_ranges[0].ranges[0].start, 4);
        assert_eq!(orig.dialogue_ranges[0].ranges[0].end, 11);

        // ai_request_enabled=false keeps custom replacements active
        let custom_only = prepare_chapter_with_ai(
            &cache,
            "第一章",
            &AiCompositionConfig {
                ai_request_enabled: false,
                display_mode: AiDisplayMode::AiOptimized,
                temporary_original: false,
                preview_source_start: None,
                preview_source_end: None,
            },
            Some(&formal),
            &[],
            true,
            &rules,
            false,
            true,
            1,
        )
        .unwrap();
        assert!(!custom_only.has_ai_layer);
        assert_eq!(custom_only.chapter.blocks[1].text, "王五六说：“你错了😀”");
        assert_eq!(custom_only.dialogue_ranges[0].ranges[0].start, 5);
        assert_eq!(custom_only.dialogue_ranges[0].ranges[0].end, 12);
    }

    #[test]
    fn protection_blocks_ai_edit_and_replays_approved_edit() {
        let cache = make_cache(&["甲说错字，乙也错。"]);
        let snap = prepare_chapter(&cache, "", false, &[], true, false)
            .unwrap()
            .ai_snapshot
            .unwrap();

        let formal = AiFormalOverlay {
            canonical_version: 1,
            canonical_hash: snap.canonical_hash.clone(),
            paragraph_boundary_fingerprint: snap.paragraph_boundary_fingerprint.clone(),
            edits: vec![
                AiRawEdit {
                    original: "错字".to_string(),
                    replacement: "正字".to_string(),
                    category: "错别字".to_string(),
                    reason: "r1".to_string(),
                },
                AiRawEdit {
                    original: "乙也错".to_string(),
                    replacement: "乙也对".to_string(),
                    category: "错别字".to_string(),
                    reason: "r2".to_string(),
                },
            ],
            active_run_id: Some("run_2".to_string()),
            updated_at_ms: 200,
        };

        let protections = vec![
            AiFeedbackProtection {
                protection_id: "p1".to_string(),
                source_feedback_id: "f1".to_string(),
                source_feedback_revision: 1,
                canonical_version: 1,
                canonical_hash: snap.canonical_hash.clone(),
                source_start: 2,
                source_end: 4,
                source_text: "错字".to_string(),
                paragraph_index: 0,
                policy: AiProtectionPolicy::KeepOriginal,
                status: AiProtectionStatus::Active,
                updated_at_ms: 10,
                approved_edit: None,
            },
            AiFeedbackProtection {
                protection_id: "p2".to_string(),
                source_feedback_id: "f2".to_string(),
                source_feedback_revision: 1,
                canonical_version: 1,
                canonical_hash: snap.canonical_hash.clone(),
                source_start: 5,
                source_end: 8,
                source_text: "乙也错".to_string(),
                paragraph_index: 0,
                policy: AiProtectionPolicy::KeepApprovedEdit,
                status: AiProtectionStatus::Active,
                updated_at_ms: 20,
                approved_edit: Some(AiApprovedEdit {
                    original: "乙也错".to_string(),
                    replacement: "乙没对".to_string(),
                    source_start: 5,
                    source_end: 8,
                    paragraph_index: 0,
                    category: Some("认可".to_string()),
                    reason: Some("人工认可".to_string()),
                    source_run_id: None,
                    source_edit_index: None,
                }),
            },
        ];

        let res = prepare_chapter_with_ai(
            &cache,
            "",
            &AiCompositionConfig::default(),
            Some(&formal),
            &protections,
            false,
            &[],
            false,
            false,
            0,
        )
        .unwrap();

        assert_eq!(res.skipped_by_protection, 2);
        assert_eq!(res.approved_count, 1);
        assert_eq!(res.chapter.blocks[0].text, "甲说错字，乙没对。");
        assert_eq!(res.display_spans.len(), 1);
        assert!(res.display_spans[0].approved);
    }

    #[test]
    fn text_offset_map_composition_roundtrips_correctly() {
        // Stage 1: "ab" [1, 2) -> "123" [1, 4) (len 3 -> 5)
        let ai_map = TextOffsetMap::from_segments(
            3,
            5,
            vec![TextOffsetEditDto {
                start: 1,
                end: 2,
                output_start: 1,
                output_end: 4,
            }],
        );
        // Stage 2: delete [0, 1) -> [0, 0) (len 5 -> 4)
        let custom_map = TextOffsetMap::from_segments(
            5,
            4,
            vec![TextOffsetEditDto {
                start: 0,
                end: 1,
                output_start: 0,
                output_end: 0,
            }],
        );
        let merged = ai_map.followed_by(&custom_map);
        assert_eq!(merged.to_display(1, TextBoundaryBias::Start), 0);
        assert_eq!(merged.to_display(2, TextBoundaryBias::End), 3);
        assert_eq!(merged.to_display(3, TextBoundaryBias::Start), 4);
        assert_eq!(merged.to_source(3, TextBoundaryBias::End), 2);
    }
}
