//! Parsing of persisted log text (`[level] ISO-stamp tag: message`).
//!
//! `app.log` and `rust.log` share this shape. Lines that do not start an entry
//! continue the previous one, so multi-line stack traces stay in one record.

use std::collections::VecDeque;

use crate::log_redact::sanitize_log_text;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LogRecord {
    /// One of `D`, `I`, `W`, `E`.
    pub level: char,
    /// Timestamp exactly as written; the caller owns the time-zone rule.
    pub timestamp: String,
    pub tag: String,
    pub message: String,
}

struct EntryHead<'a> {
    level: char,
    timestamp: &'a str,
    tag: &'a str,
    message: &'a str,
}

fn parse_head(line: &str) -> Option<EntryHead<'_>> {
    let rest = line.strip_prefix('[')?;
    let level = rest.chars().next().filter(|c| "DIWE".contains(*c))?;
    let rest = rest[1..].strip_prefix("] ")?;
    let (timestamp, rest) = rest.split_once(' ')?;
    if timestamp.is_empty() || timestamp.contains(char::is_whitespace) {
        return None;
    }
    let (tag, rest) = rest.split_once(':')?;
    Some(EntryHead {
        level,
        timestamp,
        tag,
        message: rest.strip_prefix(' ')?,
    })
}

/// Splits on `\r\n`, `\n` and lone `\r`.
fn lines(text: &str) -> impl Iterator<Item = &str> {
    text.split('\n')
        .flat_map(|line| line.strip_suffix('\r').unwrap_or(line).split('\r'))
}

/// Parses `text` into redacted records, keeping only the newest `max_entries`.
///
/// Redaction runs after the cut, so discarded records cost no regex work.
pub fn parse_log_text(text: &str, max_entries: Option<usize>) -> Vec<LogRecord> {
    let limit = max_entries.unwrap_or(usize::MAX);
    if limit == 0 {
        return Vec::new();
    }
    let mut records: VecDeque<LogRecord> = VecDeque::new();
    for line in lines(text.trim_end_matches(['\r', '\n'])) {
        if let Some(head) = parse_head(line) {
            if records.len() == limit {
                records.pop_front();
            }
            records.push_back(LogRecord {
                level: head.level,
                timestamp: head.timestamp.to_string(),
                tag: head.tag.to_string(),
                message: head.message.to_string(),
            });
        } else if let Some(last) = records.back_mut() {
            if !last.message.is_empty() {
                last.message.push('\n');
            }
            last.message.push_str(line);
        }
    }
    records
        .into_iter()
        .map(|mut record| {
            record.tag = sanitize_log_text(&record.tag);
            record.message = sanitize_log_text(&record.message);
            record
        })
        .collect()
}

/// Redacts every formatted entry and joins them for clipboard, share or export.
pub fn join_redacted(entries: &[String]) -> String {
    let mut out = String::with_capacity(entries.iter().map(|e| e.len() + 1).sum());
    for (index, entry) in entries.iter().enumerate() {
        if index > 0 {
            out.push('\n');
        }
        out.push_str(&sanitize_log_text(entry));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_entries_and_continuations() {
        let text = "orphan\r\n[I] 2026-01-02T03:04:05 net: GET /a: ok\r\n\
                    [E] 2026-01-02T03:04:06Z core: boom\n  at x\n\n  at y\n\n";
        let got = parse_log_text(text, None);
        assert_eq!(got.len(), 2);
        assert_eq!((got[0].level, got[0].tag.as_str()), ('I', "net"));
        assert_eq!(got[0].message, "GET /a: ok");
        assert_eq!(got[1].timestamp, "2026-01-02T03:04:06Z");
        assert_eq!(got[1].message, "boom\n  at x\n\n  at y");
    }

    #[test]
    fn malformed_heads_continue_the_previous_entry() {
        let text = "[I] t a: one\n[X] t a: two\n[I] t a:three\n[é\n[I] t";
        let got = parse_log_text(text, None);
        assert_eq!(got.len(), 1);
        assert_eq!(
            got[0].message,
            "one\n[X] t a: two\n[I] t a:three\n[é\n[I] t"
        );
    }

    #[test]
    fn keeps_only_the_newest_entries() {
        let text = "[D] t a: 1\n[D] t a: 2\n[D] t a: 3\nmore";
        let got = parse_log_text(text, Some(2));
        let messages: Vec<_> = got.iter().map(|r| r.message.as_str()).collect();
        assert_eq!(messages, ["2", "3\nmore"]);
        assert!(parse_log_text(text, Some(0)).is_empty());
        assert!(parse_log_text("", None).is_empty());
    }

    #[test]
    fn redacts_parsed_and_joined_text() {
        let got = parse_log_text("[I] t net: https://e.com?token=s3cr3t&b=1", None);
        assert!(!got[0].message.contains("s3cr3t"));
        let joined = join_redacted(&["a".into(), "Authorization: Bearer abc".into()]);
        assert_eq!(joined, "a\nAuthorization: Bearer <redacted>");
    }
}
