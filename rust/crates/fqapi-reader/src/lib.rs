pub mod html_parser;
pub mod palette;
pub mod replacement;
pub mod snapshot_dialogue;
pub mod subtitle;

use std::collections::HashMap;

use self::html_parser::parse_chapter_cache_text;
use self::replacement::{apply_replacements, ReplacementOutcome};
use self::snapshot_dialogue::{build_ai_snapshot, scan_dialogue_ranges};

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

/// Orchestrates cache decode, optional text replacement, optional AI snapshot, and optional dialogue scan.
pub fn prepare_chapter(
    cache_text: &str,
    chapter_title: &str,
    replacement_enabled: bool,
    replacement_rules: &[ReplacementRuleInput],
    compute_ai_snapshot: bool,
    compute_dialogue_ranges: bool,
) -> Result<PreparedChapterResult, String> {
    let chapter = parse_chapter_cache_text(cache_text)?;

    let (replacements, replacement_fallback_to_dart, replacement_error) = match apply_replacements(
        &chapter.blocks,
        chapter_title,
        replacement_enabled,
        replacement_rules,
    ) {
        ReplacementOutcome::Applied(list) => (list, false, None),
        ReplacementOutcome::FallbackToDart => (Vec::new(), true, None),
        ReplacementOutcome::Error(err) => (Vec::new(), false, Some(err)),
    };

    let (ai_snapshot, ai_snapshot_error) = if compute_ai_snapshot {
        match build_ai_snapshot(&chapter.blocks, chapter_title) {
            Ok(snapshot) => (Some(snapshot), None),
            Err(err) => (None, Some(err)),
        }
    } else {
        (None, None)
    };

    let dialogue_ranges = if compute_dialogue_ranges && !replacement_fallback_to_dart {
        let mut replaced_texts: HashMap<usize, &str> = HashMap::with_capacity(replacements.len());
        for item in &replacements {
            replaced_texts.insert(item.block_index as usize, item.text.as_str());
        }
        scan_dialogue_ranges(&chapter.blocks, chapter_title, &replaced_texts)
    } else {
        Vec::new()
    };

    Ok(PreparedChapterResult {
        chapter,
        replacements,
        replacement_fallback_to_dart,
        replacement_error,
        ai_snapshot,
        ai_snapshot_error,
        dialogue_ranges,
    })
}

#[cfg(test)]
mod tests {
    use super::html_parser::{
        leading_title_index, parse_chapter_cache_text, parse_chapter_html, split_chapter_paragraphs,
    };
    use super::replacement::{apply_replacements, validate_replacement_rules, ReplacementOutcome};
    use super::snapshot_dialogue::{
        build_ai_snapshot, reader_dialogue_ranges, scan_dialogue_ranges,
    };
    use super::*;
    use sha2::{Digest, Sha256};

    #[test]
    fn html_parser_handles_paragraphs_blk_timeline_and_entities() {
        let html = r#"
            <html><head><title>Ignored Title</title><script>var a = "<p>nope</p>";</script></head>
            <body>
            <p idx="10"><span start_time="1250"><blk e_idx="0" e_start_position="0">“你好&amp;世界”</blk></span><blk e_idx="1">😀测试</blk></p>
            <p idx="11">第一行<br>第二行&nbsp;&lt;tag&gt;&#x4E2D;&#25991;</p>
            </body></html>
        "#;
        let parsed = parse_chapter_html(html, None);
        assert!(parsed.illustrations_checked);
        assert!(parsed.paragraph_ids_checked);
        assert!(parsed.timeline_checked);
        assert_eq!(parsed.blocks.len(), 3);

        assert!(!parsed.blocks[0].is_image);
        assert_eq!(parsed.blocks[0].text, "“你好&世界”😀测试");
        assert_eq!(parsed.blocks[0].para_index, Some(10));
        assert_eq!(parsed.blocks[0].start_ms, Some(1250));
        assert_eq!(parsed.blocks[0].blk_spans.len(), 2);
        assert_eq!(parsed.blocks[0].blk_spans[0].element_index, 0);
        assert_eq!(parsed.blocks[0].blk_spans[0].start, 0);
        assert_eq!(parsed.blocks[0].blk_spans[0].length, 7);
        assert_eq!(parsed.blocks[0].blk_spans[0].start_offset_in_para, Some(0));
        // 😀 is 2 UTF-16 code units, 测试 is 2 -> length 4, start 7
        assert_eq!(parsed.blocks[0].blk_spans[1].element_index, 1);
        assert_eq!(parsed.blocks[0].blk_spans[1].start, 7);
        assert_eq!(parsed.blocks[0].blk_spans[1].length, 4);

        assert_eq!(parsed.blocks[1].text, "第一行");
        assert_eq!(parsed.blocks[1].para_index, Some(11));
        assert_eq!(parsed.blocks[2].text, "第二行 <tag>中文");
        assert_eq!(parsed.blocks[2].para_index, None);
        assert_eq!(
            parsed.legacy_text,
            "“你好&世界”😀测试\n第一行\n第二行 <tag>中文"
        );
    }

    #[test]
    fn html_parser_hidden_nesting_and_content_markers() {
        let html = r#"
            <template><p>outer</p><template><p>inner</p></template><p>still hidden</p></template>
            <p idx="1">{!-- PGC_VOICE:{"duration":"696"} --}正文开始</p>
            <p idx="2">后文{!-- PGC_VOICE:{"duration":"696.</p>
            <p idx="3">&lt;!-- inline comment --&gt;保留文本</p>
        "#;
        let parsed = parse_chapter_html(html, None);
        assert_eq!(parsed.blocks.len(), 3);
        assert_eq!(parsed.blocks[0].text, "正文开始");
        assert_eq!(parsed.blocks[1].text, "后文");
        assert_eq!(parsed.blocks[2].text, "保留文本");
        assert_eq!(parsed.legacy_text, "正文开始\n后文\n保留文本");
    }

    #[test]
    fn html_parser_images_urls_dimensions_and_alt_fallback() {
        let html = r#"
            <img data-src="https://cdn.example.com/a.jpg?sig=a%2Bb&amp;x-expires=999999" src="https://fallback.invalid/x.jpg" img-width="800" data-height="600" alt="pic1">
            <img src="/src/img/1.png" width="120" height="200000" alt="local">
            <img src="javascript:alert(1)" alt="插图说明">
        "#;
        let parsed = parse_chapter_html(html, Some("http://127.0.0.1:18921/_session/cap123/"));
        assert_eq!(parsed.blocks.len(), 3);

        assert!(parsed.blocks[0].is_image);
        assert_eq!(
            parsed.blocks[0].url,
            "https://cdn.example.com/a.jpg?sig=a%2Bb&x-expires=999999"
        );
        assert_eq!(parsed.blocks[0].width, Some(800.0));
        assert_eq!(parsed.blocks[0].height, Some(600.0));

        assert!(parsed.blocks[1].is_image);
        assert_eq!(
            parsed.blocks[1].url,
            "http://127.0.0.1:18921/_session/cap123/src/img/1.png"
        );
        assert_eq!(parsed.blocks[1].width, Some(120.0));
        assert_eq!(parsed.blocks[1].height, None);

        assert!(!parsed.blocks[2].is_image);
        assert!(parsed.blocks[2].is_image_caption);
        assert_eq!(parsed.blocks[2].text, "插图说明");
        assert_eq!(parsed.legacy_text, "插图说明");
    }

    #[test]
    fn html_parser_leading_br_keeps_para_index_and_split_inherits_start_ms() {
        let html_nl = "<p idx=\"7\"><br><span start_time=\"4200\">第一段\n第二段</span></p>";
        let parsed_nl = parse_chapter_html(html_nl, None);
        assert_eq!(parsed_nl.blocks.len(), 2);
        assert_eq!(parsed_nl.blocks[0].para_index, Some(7));
        assert_eq!(parsed_nl.blocks[0].start_ms, Some(4200));
        assert_eq!(parsed_nl.blocks[1].para_index, None);
        assert_eq!(parsed_nl.blocks[1].start_ms, Some(4200));

        // A `<br>` flush clears `activeStartMs` once a paragraph is emitted (matching Dart).
        let html_br = r#"<p idx="7"><br><span start_time="4200">第一段</span><br>第二段</p>"#;
        let parsed_br = parse_chapter_html(html_br, None);
        assert_eq!(parsed_br.blocks.len(), 2);
        assert_eq!(parsed_br.blocks[0].para_index, Some(7));
        assert_eq!(parsed_br.blocks[0].start_ms, Some(4200));
        assert_eq!(parsed_br.blocks[1].para_index, None);
        assert_eq!(parsed_br.blocks[1].start_ms, None);
    }

    #[test]
    fn split_paragraphs_normalizes_unicode_breaks_and_edges() {
        let raw =
            " \u{200B}\u{FEFF}第一段\u{00A0}内容\r\n\u{0085}\u{2028}  \n\u{FEFF}第二段\u{2029} ";
        assert_eq!(
            split_chapter_paragraphs(raw),
            vec!["第一段 内容".to_string(), "第二段".to_string()]
        );
    }

    #[test]
    fn cache_decode_handles_v2_and_plain_text() {
        let cache = "\u{001E}fqapp:chapter:2\n{\"version\":2,\"illustrationsChecked\":true,\"paragraphIdsChecked\":true,\"timelineChecked\":true,\"paragraphParserRevision\":2,\"legacyText\":\"第一行\\n第二行\",\"blocks\":[{\"type\":\"text\",\"text\":\"第一行\\n第二行\",\"idx\":3,\"start\":500,\"blk\":[{\"e\":0,\"s\":0,\"l\":3,\"p\":0}]},{\"type\":\"image\",\"url\":\"https://cdn.example.com/1.png\",\"alt\":\"图\",\"width\":640,\"height\":480}]}";
        let decoded = parse_chapter_cache_text(cache).unwrap();
        assert!(decoded.illustrations_checked);
        assert!(decoded.paragraph_ids_checked);
        assert!(decoded.timeline_checked);
        assert_eq!(decoded.blocks.len(), 3);
        assert_eq!(decoded.blocks[0].para_index, Some(3));
        assert_eq!(decoded.blocks[0].start_ms, Some(500));
        assert_eq!(decoded.blocks[0].blk_spans.len(), 1);
        assert_eq!(decoded.blocks[1].para_index, None);
        assert_eq!(decoded.blocks[1].start_ms, Some(500));
        assert!(decoded.blocks[1].blk_spans.is_empty());
        assert!(decoded.blocks[2].is_image);
        assert_eq!(decoded.blocks[2].width, Some(640.0));

        let plain = parse_chapter_cache_text("标题\r\n正文").unwrap();
        assert!(!plain.illustrations_checked);
        assert!(!plain.paragraph_ids_checked);
        assert!(!plain.timeline_checked);
        assert_eq!(plain.blocks.len(), 2);
        assert_eq!(plain.legacy_text, "标题\n正文");
    }

    #[test]
    fn leading_title_skips_images_and_captions() {
        let html = r#"<img src="javascript:bad" alt="封面"><p>第 1 章 测试</p><p>正文</p>"#;
        let parsed = parse_chapter_html(html, None);
        assert_eq!(leading_title_index(&parsed.blocks, "第1章测试"), Some(1));
        assert_eq!(leading_title_index(&parsed.blocks, "正文"), None);
    }

    #[test]
    fn replacement_validation_and_fancy_regex() {
        let lookahead = ReplacementRuleInput {
            id: "1".to_string(),
            pattern: r"foo(?=bar)".to_string(),
            replacement: "baz".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[lookahead]);
        assert!(outcome.ok);
        assert!(!outcome.fallback_to_dart);
        assert!(outcome.error.is_none());

        let lookbehind = ReplacementRuleInput {
            id: "1b".to_string(),
            pattern: r"(?<=foo)bar".to_string(),
            replacement: "$0!".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[lookbehind]);
        assert!(outcome.ok);
        assert!(!outcome.fallback_to_dart);

        let backref = ReplacementRuleInput {
            id: "2".to_string(),
            pattern: r"(a)\1".to_string(),
            replacement: "${1}".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[backref]);
        assert!(outcome.ok);
        assert!(!outcome.fallback_to_dart);

        let bad_lookaround = ReplacementRuleInput {
            id: "2b".to_string(),
            pattern: r"foo(?=bar".to_string(),
            replacement: "baz".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[bad_lookaround]);
        assert!(!outcome.ok);
        assert!(!outcome.fallback_to_dart);
        assert!(outcome.error.is_some());

        let bad_syntax = ReplacementRuleInput {
            id: "3".to_string(),
            pattern: r"[unclosed".to_string(),
            replacement: "x".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[bad_syntax]);
        assert!(!outcome.ok);
        assert!(!outcome.fallback_to_dart);
        assert!(outcome.error.is_some());

        let bad_group = ReplacementRuleInput {
            id: "4".to_string(),
            pattern: r"(a)".to_string(),
            replacement: "$2".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[bad_group]);
        assert_eq!(
            outcome.error.as_deref(),
            Some("替换模板引用了不存在的捕获组")
        );

        let bad_named = ReplacementRuleInput {
            id: "5".to_string(),
            pattern: r"(?<word>a)".to_string(),
            replacement: "${missing}".to_string(),
            is_regex: true,
            enabled: true,
        };
        let outcome = validate_replacement_rules(&[bad_named]);
        assert!(!outcome.ok);
        assert!(!outcome.fallback_to_dart);
        assert_eq!(
            outcome.error.as_deref(),
            Some("替换模板引用了不存在的捕获组")
        );
    }

    #[test]
    fn replacement_fancy_regex_lookarounds_backrefs_and_cjk_emoji_utf16() {
        let blocks = vec![ParsedChapterBlock {
            is_image: false,
            text: "😀foobar foo😀说说「你好好」".to_string(),
            para_index: Some(0),
            start_ms: None,
            is_image_caption: false,
            blk_spans: Vec::new(),
            url: String::new(),
            alt: String::new(),
            width: None,
            height: None,
        }];
        let rules = vec![
            // Lookahead
            ReplacementRuleInput {
                id: "la".to_string(),
                pattern: r"foo(?=bar)".to_string(),
                replacement: "${0}-LA".to_string(),
                is_regex: true,
                enabled: true,
            },
            // Lookbehind
            ReplacementRuleInput {
                id: "lb".to_string(),
                pattern: r"(?<=-LA)bar".to_string(),
                replacement: "BAR".to_string(),
                is_regex: true,
                enabled: true,
            },
            // Backreference with CJK (numbered and named)
            ReplacementRuleInput {
                id: "br".to_string(),
                pattern: r"(说)\1".to_string(),
                replacement: "$1".to_string(),
                is_regex: true,
                enabled: true,
            },
            ReplacementRuleInput {
                id: "br_named".to_string(),
                pattern: r"(?<ch>好)\k<ch>".to_string(),
                replacement: "${ch}".to_string(),
                is_regex: true,
                enabled: true,
            },
            // Negative lookahead + named group
            ReplacementRuleInput {
                id: "nla".to_string(),
                pattern: r"(?<tag>foo)(?!-LA)".to_string(),
                replacement: "[${tag}]".to_string(),
                is_regex: true,
                enabled: true,
            },
        ];
        let outcome = apply_replacements(&blocks, "", true, &rules);
        let changes = match outcome {
            ReplacementOutcome::Applied(changes) => changes,
            ReplacementOutcome::Error(err) => panic!("expected applied, got error: {err}"),
            ReplacementOutcome::FallbackToDart => panic!("expected applied, got FallbackToDart"),
        };
        assert_eq!(changes.len(), 1);
        assert_eq!(changes[0].text, "😀foo-LABAR [foo]😀说「你好」");
        // 😀(2) + "foobar "(7) + "foo"(3) + 😀(2) + "说说「你好好」"(7) = 21
        assert_eq!(changes[0].source_utf16_len, 21);
        // Stage 1 ("foo(?=bar)" -> "foo-LA") matches at UTF-16 [2, 5) -> [2, 8)
        assert_eq!(changes[0].stages[0].edits[0].start, 2);
        assert_eq!(changes[0].stages[0].edits[0].end, 5);
        assert_eq!(changes[0].stages[0].edits[0].output_start, 2);
        assert_eq!(changes[0].stages[0].edits[0].output_end, 8);
        // Stage 3 ("(?<ch>说)\1" -> "说") matches "说说" after 😀foo-LABAR foo😀
        // Stage 2 text: "😀foo-LABAR foo😀说说「你好」"
        // UTF-16 before 说说: 😀(2) + "foo-LABAR "(10) + "foo"(3) + 😀(2) = 17
        assert_eq!(changes[0].stages[2].edits[0].start, 17);
        assert_eq!(changes[0].stages[2].edits[0].end, 19);
        assert_eq!(changes[0].stages[2].edits[0].output_start, 17);
        assert_eq!(changes[0].stages[2].edits[0].output_end, 18);

        // Zero-length lookahead safety with emoji: must terminate cleanly
        let zero_blocks = vec![ParsedChapterBlock {
            is_image: false,
            text: "😀a".to_string(),
            para_index: Some(0),
            start_ms: None,
            is_image_caption: false,
            blk_spans: Vec::new(),
            url: String::new(),
            alt: String::new(),
            width: None,
            height: None,
        }];
        let zero_rule = vec![ReplacementRuleInput {
            id: "zl".to_string(),
            pattern: r"(?=.)".to_string(),
            replacement: "|".to_string(),
            is_regex: true,
            enabled: true,
        }];
        let ReplacementOutcome::Applied(zl_changes) =
            apply_replacements(&zero_blocks, "", true, &zero_rule)
        else {
            panic!("expected applied");
        };
        assert_eq!(zl_changes[0].text, "|😀|a");
        assert_eq!(zl_changes[0].stages[0].edits[0].start, 0);
        assert_eq!(zl_changes[0].stages[0].edits[0].end, 0);
        assert_eq!(zl_changes[0].stages[0].edits[1].start, 2);
        assert_eq!(zl_changes[0].stages[0].edits[1].end, 2);
    }

    #[test]
    fn replacement_applies_utf16_offsets_and_skips_title_and_captions() {
        let html = r#"<p>第一章</p><img src="javascript:bad" alt="图注A"><p>😀A说：“你好A”</p>"#;
        let parsed = parse_chapter_html(html, None);
        let rules = vec![
            ReplacementRuleInput {
                id: "r1".to_string(),
                pattern: "A".to_string(),
                replacement: "甲乙".to_string(),
                is_regex: false,
                enabled: true,
            },
            ReplacementRuleInput {
                id: "r2".to_string(),
                pattern: r"“([^”]*)”".to_string(),
                replacement: "「$1」".to_string(),
                is_regex: true,
                enabled: true,
            },
        ];
        let outcome = apply_replacements(&parsed.blocks, "第一章", true, &rules);
        let ReplacementOutcome::Applied(changes) = outcome else {
            panic!("expected applied");
        };
        assert_eq!(changes.len(), 1);
        assert_eq!(changes[0].block_index, 2);
        assert_eq!(changes[0].text, "😀甲乙说：「你好甲乙」");
        // 😀(2) + A(1) + 说：(2) + “(1) + 你好(2) + A(1) + ”(1) = 10
        assert_eq!(changes[0].source_utf16_len, 10);
        // 😀(2) + 甲乙(2) + 说：(2) + 「(1) + 你好(2) + 甲乙(2) + 」(1) = 12
        assert_eq!(changes[0].display_utf16_len, 12);
        assert_eq!(changes[0].stages.len(), 2);
        // Stage 1: A at [2,3)->[2,4) and A at [8,9)->[9,11)
        assert_eq!(changes[0].stages[0].edits.len(), 2);
        assert_eq!(changes[0].stages[0].edits[0].start, 2);
        assert_eq!(changes[0].stages[0].edits[0].end, 3);
        assert_eq!(changes[0].stages[0].edits[0].output_start, 2);
        assert_eq!(changes[0].stages[0].edits[0].output_end, 4);
        assert_eq!(changes[0].stages[0].edits[1].start, 8);
        assert_eq!(changes[0].stages[0].edits[1].end, 9);
        assert_eq!(changes[0].stages[0].edits[1].output_start, 9);
        assert_eq!(changes[0].stages[0].edits[1].output_end, 11);
    }

    #[test]
    fn ai_snapshot_matches_canonical_hash_specification() {
        let html =
            r#"<p>第一章</p><p>第一段😀</p><img src="https://cdn.example.com/a.jpg"><p>第二段</p>"#;
        let parsed = parse_chapter_html(html, None);
        let snap = build_ai_snapshot(&parsed.blocks, "第一章").unwrap();
        assert_eq!(snap.paragraph_block_indices, vec![1, 3]);
        // 第一段(3) + 😀(2) = 5 -> +1('\n') = 6
        assert_eq!(snap.paragraph_starts, vec![0, 6]);
        assert_eq!(snap.request_text, "第一段😀\n第二段");
        assert_eq!(snap.source_utf16_length, 9);

        let mut expected = Sha256::new();
        expected.update(b"fqapp-ai-paragraphs-v1\x00");
        expected.update(2u32.to_be_bytes());
        expected.update(("第一段😀".len() as u64).to_be_bytes());
        expected.update("第一段😀".as_bytes());
        expected.update(("第二段".len() as u64).to_be_bytes());
        expected.update("第二段".as_bytes());
        assert_eq!(snap.canonical_hash, hex::encode(expected.finalize()));
    }

    #[test]
    fn dialogue_ranges_handle_cross_block_and_emoji_utf16() {
        let ranges = reader_dialogue_ranges(r#"他说：“😀你好”和\"假\"以及“未闭合"#);
        // 他说：(3) + “😀你好”(1+2+2+1=6 -> [3,9))
        assert_eq!(ranges, vec![(3, 9)]);

        let html = r#"<p>标题</p><p>甲说：“第一行</p><img src="https://cdn.example.com/a.jpg"><p>第二行”完</p>"#;
        let parsed = parse_chapter_html(html, None);
        let out = scan_dialogue_ranges(&parsed.blocks, "标题", &HashMap::new());
        assert_eq!(out.len(), 2);
        assert_eq!(out[0].block_index, 1);
        assert_eq!(out[0].ranges[0].start, 3);
        assert_eq!(out[0].ranges[0].end, 7);
        assert_eq!(out[1].block_index, 3);
        assert_eq!(out[1].ranges[0].start, 0);
        assert_eq!(out[1].ranges[0].end, 4);
    }

    #[test]
    fn prepare_chapter_end_to_end() {
        let parsed = parse_chapter_html(
            r#"<p idx="0">第一章</p><p idx="1">张三说：“你好”</p>"#,
            None,
        );
        let cache = format!(
            "\u{001E}fqapp:chapter:2\n{}",
            serde_json::json!({
                "version": 2,
                "illustrationsChecked": parsed.illustrations_checked,
                "paragraphIdsChecked": parsed.paragraph_ids_checked,
                "timelineChecked": parsed.timeline_checked,
                "paragraphParserRevision": 2,
                "legacyText": parsed.legacy_text,
                "blocks": [
                    {"type": "text", "text": "第一章", "idx": 0},
                    {"type": "text", "text": "张三说：“你好”", "idx": 1}
                ]
            })
        );
        let rules = vec![ReplacementRuleInput {
            id: "r1".to_string(),
            pattern: "张三".to_string(),
            replacement: "李四".to_string(),
            is_regex: false,
            enabled: true,
        }];
        let res = prepare_chapter(&cache, "第一章", true, &rules, true, true).unwrap();
        assert!(!res.replacement_fallback_to_dart);
        assert!(res.replacement_error.is_none());
        assert_eq!(res.replacements.len(), 1);
        assert_eq!(res.replacements[0].text, "李四说：“你好”");
        // AI snapshot stays on canonical source text
        assert_eq!(
            res.ai_snapshot.as_ref().unwrap().request_text,
            "张三说：“你好”"
        );
        // Dialogue ranges are on displayed (replaced) text: "李四说：" is 4 chars, "“你好”" is [4, 8)
        assert_eq!(res.dialogue_ranges.len(), 1);
        assert_eq!(res.dialogue_ranges[0].block_index, 1);
        assert_eq!(res.dialogue_ranges[0].ranges[0].start, 4);
        assert_eq!(res.dialogue_ranges[0].ranges[0].end, 8);
    }

    #[test]
    fn html_parser_implicit_p_close_table_cells_and_edge_entities() {
        let html = r#"<style>p { color: red; }</style><noscript><p>hidden</p></noscript><table><tr><td>A</td><th>B</th></tr></table><p idx="1">One<p idx="2">Two&#0;&#x110000;</p>"#;
        let parsed = parse_chapter_html(html, None);
        assert_eq!(parsed.blocks.len(), 3);
        assert_eq!(parsed.blocks[0].text, "A B");
        assert_eq!(parsed.blocks[1].text, "One");
        assert_eq!(parsed.blocks[1].para_index, Some(1));
        assert_eq!(parsed.blocks[2].text, "Two\u{FFFD}\u{FFFD}");
        assert_eq!(parsed.blocks[2].para_index, Some(2));
    }

    #[test]
    fn ai_snapshot_rejects_newline_and_placeholder_and_prepare_handles_fallback() {
        let bad_blocks = vec![ParsedChapterBlock {
            is_image: false,
            text: "含\u{FFFC}占位符".to_string(),
            para_index: None,
            start_ms: None,
            is_image_caption: false,
            blk_spans: Vec::new(),
            url: String::new(),
            alt: String::new(),
            width: None,
            height: None,
        }];
        assert_eq!(
            build_ai_snapshot(&bad_blocks, "").unwrap_err(),
            "章节正文包含图片占位符，已跳过 AI 校对"
        );

        let fancy_rules = vec![ReplacementRuleInput {
            id: "la".to_string(),
            pattern: r"张三(?=说)".to_string(),
            replacement: "李四".to_string(),
            is_regex: true,
            enabled: true,
        }];
        let res = prepare_chapter("张三说：“你好”", "", true, &fancy_rules, false, true).unwrap();
        assert!(!res.replacement_fallback_to_dart);
        assert!(res.replacement_error.is_none());
        assert_eq!(res.replacements.len(), 1);
        assert_eq!(res.replacements[0].text, "李四说：“你好”");
        assert!(res.ai_snapshot.is_none());
        assert_eq!(res.dialogue_ranges.len(), 1);
        assert_eq!(res.dialogue_ranges[0].ranges[0].start, 4);
        assert_eq!(res.dialogue_ranges[0].ranges[0].end, 8);
    }
}
