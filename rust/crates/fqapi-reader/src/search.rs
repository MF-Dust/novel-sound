//! Literal Unicode case-insensitive chapter text search in UTF-16 offsets.

use regex::RegexBuilder;

use crate::replacement::utf16_len;

pub const DEFAULT_SEARCH_LIMIT: usize = 500;
pub const MAX_QUERY_UTF16_LEN: usize = 120;

#[derive(Debug, Clone)]
pub struct SearchParagraphInput {
    pub start: u32,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchMatch {
    pub start: u32,
    pub end: u32,
    pub paragraph: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SearchResult {
    pub matches: Vec<SearchMatch>,
    pub truncated: bool,
}

/// Literal Unicode case-insensitive search across chapter paragraphs.
/// Returns UTF-16 code-unit offsets matching Dart's `String` indexing.
pub fn search_chapter_text(
    paragraphs: &[SearchParagraphInput],
    query: &str,
    limit: usize,
) -> Result<SearchResult, String> {
    let term = query.trim();
    if term.is_empty() || utf16_len(term) > MAX_QUERY_UTF16_LEN {
        return Ok(SearchResult {
            matches: Vec::new(),
            truncated: false,
        });
    }
    let cap = if limit == 0 {
        DEFAULT_SEARCH_LIMIT
    } else {
        limit
    };
    let pattern = RegexBuilder::new(&regex::escape(term))
        .case_insensitive(true)
        .unicode(true)
        .build()
        .map_err(|e| format!("构造查找表达式失败：{e}"))?;

    let mut matches = Vec::new();
    for (paragraph_index, paragraph) in paragraphs.iter().enumerate() {
        let text = paragraph.text.as_str();
        let is_ascii = text.is_ascii();
        let mut cursor_byte = 0usize;
        let mut cursor_utf16 = 0usize;
        for m in pattern.find_iter(text) {
            if matches.len() == cap {
                return Ok(SearchResult {
                    matches,
                    truncated: true,
                });
            }
            let (start_u16, end_u16) = if is_ascii {
                (m.start(), m.end())
            } else {
                cursor_utf16 += utf16_len(&text[cursor_byte..m.start()]);
                let start = cursor_utf16;
                cursor_utf16 += utf16_len(&text[m.start()..m.end()]);
                cursor_byte = m.end();
                (start, cursor_utf16)
            };
            matches.push(SearchMatch {
                start: paragraph.start.saturating_add(start_u16 as u32),
                end: paragraph.start.saturating_add(end_u16 as u32),
                paragraph: paragraph_index as u32,
            });
        }
    }
    Ok(SearchResult {
        matches,
        truncated: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn literal_case_insensitive_unicode_with_utf16_offsets() {
        let paragraphs = vec![
            SearchParagraphInput {
                start: 0,
                text: "😀Hello 世界 HELLO!".into(),
            },
            SearchParagraphInput {
                start: 20,
                text: "a+b (c) A+B".into(),
            },
        ];
        let res = search_chapter_text(&paragraphs, "hello", 10).unwrap();
        assert!(!res.truncated);
        assert_eq!(
            res.matches,
            vec![
                SearchMatch {
                    start: 2,
                    end: 7,
                    paragraph: 0
                },
                SearchMatch {
                    start: 11,
                    end: 16,
                    paragraph: 0
                },
            ]
        );

        let lit = search_chapter_text(&paragraphs, "a+b", 10).unwrap();
        assert_eq!(lit.matches.len(), 2);
        assert_eq!(lit.matches[0].start, 20);
        assert_eq!(lit.matches[1].start, 28);
    }

    #[test]
    fn enforces_truncation_limit_and_query_bounds() {
        let paragraphs = vec![SearchParagraphInput {
            start: 0,
            text: "aa aa aa aa".into(),
        }];
        let res = search_chapter_text(&paragraphs, "aa", 2).unwrap();
        assert!(res.truncated);
        assert_eq!(res.matches.len(), 2);

        let blank = search_chapter_text(&paragraphs, "   ", 10).unwrap();
        assert!(blank.matches.is_empty());

        let too_long = "x".repeat(MAX_QUERY_UTF16_LEN + 1);
        let over = search_chapter_text(&paragraphs, &too_long, 10).unwrap();
        assert!(over.matches.is_empty());
    }
}
