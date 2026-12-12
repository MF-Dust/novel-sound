//! Recursive JSON credential redaction and 4 MiB capture part chunking.
//!
//! Mirrors `lib/services/fanqie_library_capture_service.dart` and
//! `lib/models/fanqie_library_capture.dart`.

use std::collections::BTreeMap;
use std::sync::OnceLock;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use thiserror::Error;
use url::Url;

/// Maximum serialized size of a single capture manifest or unchunked capture (16 MiB).
pub const MAX_CAPTURE_BYTES: usize = 16 * 1024 * 1024;

/// Headroom reserved in `MAX_CAPTURE_BYTES` for manifest metadata (128 KiB).
pub const SINGLE_SOURCE_HEADROOM: usize = 128 * 1024;

/// Maximum serialized size of one source entry (`16 MiB - 128 KiB`).
pub const MAX_SINGLE_SOURCE_BYTES: usize = MAX_CAPTURE_BYTES - SINGLE_SOURCE_HEADROOM;

/// Target part file threshold when persisting chunked capture parts (4 MiB).
pub const PART_TARGET_BYTES: usize = 4 * 1024 * 1024;

/// Maximum number of source responses recorded in a single capture run.
pub const MAX_CAPTURE_SOURCES: usize = 2000;

/// Maximum JSON nesting depth permitted during recursive redaction.
pub const MAX_JSON_DEPTH: usize = 48;

/// Format identifier for the capture manifest document.
pub const CAPTURE_FORMAT: &str = "fqapp.fanqie-library-capture";

/// Format identifier for a 4 MiB capture part chunk document.
pub const CAPTURE_PART_FORMAT: &str = "fqapp.fanqie-library-part";

const REDACTED_MARKER: &str = "[removed]";

const KNOWN_LIMITS: &[&str] = &[
    "仅采集固定白名单读取接口，不含正文、账号凭证或上游写操作",
    "接口失败、未授权、分页上限均单独记录，不表示账号无数据",
    "书架 server_time=0 单次快照保留 is_all，不把服务端版本当分页游标",
    "progress_list 为单次观察；按采集到的作品 ID 批量补查进度",
    "原始响应在 parts 列出的 JSON 分卷内；sources 是响应索引，不含正文载荷",
    "续取仅补充公开书籍详情，不刷新之前采集的账号快照",
    "接口版本与网页登录兼容性须以每个响应为准；不保证发现所有云端数据",
    "字段原样保留（移除凭证字段），未映射为本机章节和收藏",
];

#[derive(Debug, Error)]
pub enum RedactError {
    #[error("响应嵌套过深（超过 {max_depth} 层）")]
    NestingTooDeep { max_depth: usize },
    #[error("单个响应超过分卷大小上限（{size} > {limit} 字节）")]
    SourceTooLarge { size: usize, limit: usize },
    #[error("达到 {limit} 个响应上限")]
    SourceLimitExceeded { limit: usize },
    #[error("本次采集超过 16 MB 上限")]
    CaptureBudgetExceeded,
    #[error("分卷大小上限无效: {0}")]
    InvalidPartBudget(usize),
    #[error("采集文件格式或大小不受支持")]
    InvalidCaptureFormat,
    #[error("原始分卷格式不受支持")]
    InvalidPartFormat,
    #[error("JSON 序列化失败: {0}")]
    Serialization(#[from] serde_json::Error),
}

/// Result of recursively redacting a JSON value.
#[derive(Debug, Clone, PartialEq)]
pub struct RedactedValue {
    pub value: Value,
    /// Number of stripped credential keys and stripped URL credential parameters/userinfo.
    pub redacted_fields: usize,
    /// Number of string values whose content was scrubbed (cookies, tokens, auth headers, URLs).
    pub redacted_strings: usize,
}

/// One serialized capture part chunk (`fqapp.fanqie-library-part`, version 1).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CapturePart {
    pub index: usize,
    pub name: String,
    pub sources: Vec<Value>,
    pub bytes: Vec<u8>,
}

/// Finalized capture manifest plus any flushed 4 MiB part chunks.
#[derive(Debug, Clone, PartialEq)]
pub struct CaptureBundle {
    pub manifest: Value,
    pub parts: Vec<CapturePart>,
    pub total_response_bytes: usize,
    pub redacted_fields: usize,
    pub redacted_strings: usize,
}

fn credential_key_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)cookie|token|^session(?:id)?(?:_ss)?$|^sid_tt$|^sid_guard$|authorization|password|secret|device.?id|install.?id|^iid$|^headers$",
        )
        .expect("valid credential key regex")
    })
}

fn cookie_kv_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)(?:sessionid(?:_ss)?|sid_tt|sid_guard|passport_csrf_token)=[^;\s&]+")
            .expect("valid cookie kv regex")
    })
}

fn auth_header_line_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?im)^([ \t]*(?:authorization|cookie|set-cookie|x-tt-token)[ \t]*:[ \t]*).+$")
            .expect("valid auth header regex")
    })
}

fn bearer_token_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)\bBearer[ \t]+[A-Za-z0-9._~+/=-]{6,}").expect("valid bearer token regex")
    })
}

fn part_name_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"^part-[0-9]+-[a-fA-F0-9-]+\.json$").expect("valid part name regex")
    })
}

/// Returns true if `key` matches the case-insensitive credential/token/cookie/secret allowlist filter.
pub fn is_credential_key(key: &str) -> bool {
    credential_key_regex().is_match(key)
}

/// Validates a capture part filename (`part-<index>-<hex-or-uuid>.json`).
pub fn is_valid_part_name(name: &str) -> bool {
    part_name_regex().is_match(name)
}

/// Scrubs raw session cookies, cookie key/value pairs, auth header strings, Bearer tokens,
/// and credential URL query parameters/userinfo from a single string while preserving surrounding
/// diagnostic context.
///
/// Returns `(cleaned_string, redacted_field_count, was_modified)`.
pub fn redact_string(input: &str, cookie: &str) -> (String, usize, bool) {
    let mut value = input.to_owned();
    let mut redacted_fields = 0usize;

    // Strip URL userinfo and credential query parameters before inline cookie replacement
    // so removed query parameters disappear cleanly instead of turning into `%5Bremoved%5D=`.
    if let Ok(mut parsed) = Url::parse(&value) {
        let scheme = parsed.scheme();
        if scheme == "http" || scheme == "https" {
            let has_userinfo = !parsed.username().is_empty() || parsed.password().is_some();
            let has_cred_query = parsed.query_pairs().any(|(key, _)| is_credential_key(&key));
            if has_userinfo || has_cred_query {
                redacted_fields += 1;
                let _ = parsed.set_username("");
                let _ = parsed.set_password(None);
                let kept_pairs: Vec<(String, String)> = parsed
                    .query_pairs()
                    .filter(|(key, _)| !is_credential_key(key))
                    .map(|(k, v)| (k.into_owned(), v.into_owned()))
                    .collect();
                if kept_pairs.is_empty() {
                    parsed.set_query(None);
                } else {
                    let mut qp = parsed.query_pairs_mut();
                    qp.clear();
                    for (k, v) in &kept_pairs {
                        qp.append_pair(k, v);
                    }
                    drop(qp);
                }
                value = parsed.into();
            }
        }
    }

    if !cookie.is_empty() {
        value = value.replace(cookie, REDACTED_MARKER);
    }

    let after_kv = cookie_kv_regex().replace_all(&value, REDACTED_MARKER);
    if after_kv != value {
        value = after_kv.into_owned();
    }

    let after_header = auth_header_line_regex().replace_all(&value, "${1}[removed]");
    if after_header != value {
        value = after_header.into_owned();
    }

    let after_bearer = bearer_token_regex().replace_all(&value, "Bearer [removed]");
    if after_bearer != value {
        value = after_bearer.into_owned();
    }

    let modified = value != input;
    (value, redacted_fields, modified)
}

/// Recursively redacts credential keys, cookies, auth headers, and credential URL parameters
/// from a JSON value up to `MAX_JSON_DEPTH` (48) levels.
pub fn redact_json(node: &Value, cookie: &str) -> Result<RedactedValue, RedactError> {
    let mut redacted_fields = 0usize;
    let mut redacted_strings = 0usize;
    let value = clean_node(node, cookie, 0, &mut redacted_fields, &mut redacted_strings)?;
    Ok(RedactedValue {
        value,
        redacted_fields,
        redacted_strings,
    })
}

fn clean_node(
    node: &Value,
    cookie: &str,
    depth: usize,
    redacted_fields: &mut usize,
    redacted_strings: &mut usize,
) -> Result<Value, RedactError> {
    if depth > MAX_JSON_DEPTH {
        return Err(RedactError::NestingTooDeep {
            max_depth: MAX_JSON_DEPTH,
        });
    }
    match node {
        Value::Object(map) => {
            let mut out = Map::new();
            for (key, val) in map {
                if is_credential_key(key) {
                    *redacted_fields += 1;
                    continue;
                }
                let cleaned =
                    clean_node(val, cookie, depth + 1, redacted_fields, redacted_strings)?;
                out.insert(key.clone(), cleaned);
            }
            Ok(Value::Object(out))
        }
        Value::Array(items) => {
            let mut out = Vec::with_capacity(items.len());
            for item in items {
                out.push(clean_node(
                    item,
                    cookie,
                    depth + 1,
                    redacted_fields,
                    redacted_strings,
                )?);
            }
            Ok(Value::Array(out))
        }
        Value::String(s) => {
            let (cleaned, url_fields, modified) = redact_string(s, cookie);
            *redacted_fields += url_fields;
            if modified {
                *redacted_strings += 1;
            }
            Ok(Value::String(cleaned))
        }
        _ => Ok(node.clone()),
    }
}

/// Serializes a list of sources into a single `fqapp.fanqie-library-part` payload.
pub fn encode_capture_part(sources: &[Value]) -> Result<Vec<u8>, RedactError> {
    let doc = json!({
        "format": CAPTURE_PART_FORMAT,
        "version": 1,
        "sources": sources,
    });
    Ok(serde_json::to_vec(&doc)?)
}

/// Splits already-redacted source records into `fqapp.fanqie-library-part` chunks whose
/// cumulative per-source payload budget stays within `max_part_bytes` (default `PART_TARGET_BYTES` = 4 MiB).
pub fn split_capture_parts(
    sources: &[Value],
    max_part_bytes: usize,
) -> Result<Vec<CapturePart>, RedactError> {
    if max_part_bytes == 0 || max_part_bytes > MAX_CAPTURE_BYTES {
        return Err(RedactError::InvalidPartBudget(max_part_bytes));
    }
    let mut chunker = CaptureChunker::with_limits(true, max_part_bytes, MAX_CAPTURE_BYTES)?;
    for source in sources {
        chunker.push_redacted(source.clone())?;
    }
    let bundle = chunker.finish("", "", None, BTreeMap::new())?;
    Ok(bundle.parts)
}

/// Validates and decodes a `fqapp.fanqie-library-capture` (version 1 or 2) manifest from bytes.
pub fn decode_capture_manifest(bytes: &[u8]) -> Result<Value, RedactError> {
    if bytes.len() > MAX_CAPTURE_BYTES {
        return Err(RedactError::InvalidCaptureFormat);
    }
    let raw: Value =
        serde_json::from_slice(bytes).map_err(|_| RedactError::InvalidCaptureFormat)?;
    let Some(obj) = raw.as_object() else {
        return Err(RedactError::InvalidCaptureFormat);
    };
    let valid_format = obj.get("format").and_then(Value::as_str) == Some(CAPTURE_FORMAT);
    let valid_version = matches!(obj.get("version").and_then(Value::as_i64), Some(1 | 2));
    let valid_sources = obj
        .get("sources")
        .and_then(Value::as_array)
        .is_some_and(|sources| sources.iter().all(Value::is_object));
    if !valid_format || !valid_version || !valid_sources {
        return Err(RedactError::InvalidCaptureFormat);
    }
    Ok(raw)
}

/// Validates and decodes a `fqapp.fanqie-library-part` (version 1) payload from bytes.
pub fn decode_capture_part(bytes: &[u8]) -> Result<Vec<Value>, RedactError> {
    let raw: Value = serde_json::from_slice(bytes).map_err(|_| RedactError::InvalidPartFormat)?;
    let Some(obj) = raw.as_object() else {
        return Err(RedactError::InvalidPartFormat);
    };
    let valid_format = obj.get("format").and_then(Value::as_str) == Some(CAPTURE_PART_FORMAT);
    let valid_version = obj.get("version").and_then(Value::as_i64) == Some(1);
    let Some(sources) = obj.get("sources").and_then(Value::as_array) else {
        return Err(RedactError::InvalidPartFormat);
    };
    if !valid_format || !valid_version || !sources.iter().all(Value::is_object) {
        return Err(RedactError::InvalidPartFormat);
    }
    Ok(sources.clone())
}

/// Incremental capture accumulator supporting both 4 MiB part-chunking (`persist = true`)
/// and 16 MiB in-memory collection (`persist = false`).
#[derive(Debug, Clone)]
pub struct CaptureChunker {
    persist: bool,
    part_target_bytes: usize,
    max_capture_bytes: usize,
    max_single_source_bytes: usize,
    sources: Vec<Value>,
    pending: Vec<Value>,
    pending_summary_indices: Vec<usize>,
    parts: Vec<CapturePart>,
    used_bytes: usize,
    pending_bytes: usize,
    redacted_fields: usize,
    redacted_strings: usize,
}

impl CaptureChunker {
    /// Creates a chunker using standard `PART_TARGET_BYTES` (4 MiB) and `MAX_CAPTURE_BYTES` (16 MiB).
    pub fn new(persist: bool) -> Self {
        Self {
            persist,
            part_target_bytes: PART_TARGET_BYTES,
            max_capture_bytes: MAX_CAPTURE_BYTES,
            max_single_source_bytes: MAX_SINGLE_SOURCE_BYTES,
            sources: Vec::new(),
            pending: Vec::new(),
            pending_summary_indices: Vec::new(),
            parts: Vec::new(),
            used_bytes: 0,
            pending_bytes: 0,
            redacted_fields: 0,
            redacted_strings: 0,
        }
    }

    /// Creates a chunker with custom byte budgets (useful for testing boundary splits).
    pub fn with_limits(
        persist: bool,
        part_target_bytes: usize,
        max_capture_bytes: usize,
    ) -> Result<Self, RedactError> {
        if part_target_bytes == 0 || max_capture_bytes == 0 || part_target_bytes > max_capture_bytes
        {
            return Err(RedactError::InvalidPartBudget(part_target_bytes));
        }
        let max_single_source_bytes = if max_capture_bytes > SINGLE_SOURCE_HEADROOM {
            max_capture_bytes - SINGLE_SOURCE_HEADROOM
        } else {
            max_capture_bytes
        };
        Ok(Self {
            persist,
            part_target_bytes,
            max_capture_bytes,
            max_single_source_bytes,
            sources: Vec::new(),
            pending: Vec::new(),
            pending_summary_indices: Vec::new(),
            parts: Vec::new(),
            used_bytes: 0,
            pending_bytes: 0,
            redacted_fields: 0,
            redacted_strings: 0,
        })
    }

    pub fn used_bytes(&self) -> usize {
        self.used_bytes
    }

    pub fn pending_bytes(&self) -> usize {
        self.pending_bytes
    }

    pub fn redacted_fields(&self) -> usize {
        self.redacted_fields
    }

    pub fn redacted_strings(&self) -> usize {
        self.redacted_strings
    }

    pub fn source_count(&self) -> usize {
        self.sources.len()
    }

    /// Redacts a raw source object against `cookie` and adds it to the chunker.
    pub fn push_raw(&mut self, raw_source: &Value, cookie: &str) -> Result<(), RedactError> {
        let redacted = redact_json(raw_source, cookie)?;
        self.redacted_fields += redacted.redacted_fields;
        self.redacted_strings += redacted.redacted_strings;
        self.push_redacted(redacted.value)
    }

    /// Adds an already-redacted source object to the chunker, flushing a 4 MiB part if needed.
    pub fn push_redacted(&mut self, source: Value) -> Result<(), RedactError> {
        if self.sources.len() >= MAX_CAPTURE_SOURCES {
            return Err(RedactError::SourceLimitExceeded {
                limit: MAX_CAPTURE_SOURCES,
            });
        }
        let size = serde_json::to_vec(&source)?.len();
        if size > self.max_single_source_bytes {
            return Err(RedactError::SourceTooLarge {
                size,
                limit: self.max_single_source_bytes,
            });
        }
        if !self.persist {
            if self.used_bytes + size > self.max_capture_bytes {
                return Err(RedactError::CaptureBudgetExceeded);
            }
            self.used_bytes += size;
            self.sources.push(source);
            return Ok(());
        }

        if !self.pending.is_empty() && self.pending_bytes + size > self.part_target_bytes {
            self.flush_part()?;
        }
        self.used_bytes += size;
        self.pending_bytes += size;
        self.pending.push(source.clone());

        let mut summary = source;
        if let Some(obj) = summary.as_object_mut() {
            obj.remove("payload");
        }
        let summary_idx = self.sources.len();
        self.sources.push(summary);
        self.pending_summary_indices.push(summary_idx);

        if self.pending_bytes >= self.part_target_bytes {
            self.flush_part()?;
        }
        Ok(())
    }

    /// Flushes any pending sources into a `CapturePart` and stamps `"part"` on their summaries.
    pub fn flush_part(&mut self) -> Result<Option<&CapturePart>, RedactError> {
        if self.pending.is_empty() {
            return Ok(None);
        }
        let index = self.parts.len();
        let name = format!("part-{index:04}-{:08x}.json", self.pending_bytes);
        let sources = std::mem::take(&mut self.pending);
        let bytes = encode_capture_part(&sources)?;
        for idx in self.pending_summary_indices.drain(..) {
            if let Some(obj) = self.sources.get_mut(idx).and_then(Value::as_object_mut) {
                obj.insert("part".to_owned(), Value::String(name.clone()));
            }
        }
        self.pending_bytes = 0;
        self.parts.push(CapturePart {
            index,
            name,
            sources,
            bytes,
        });
        Ok(self.parts.last())
    }

    /// Flushes remaining pending data and produces the `fqapp.fanqie-library-capture` v2 manifest.
    pub fn finish(
        mut self,
        created_at_iso: &str,
        finished_at_iso: &str,
        resumed_from: Option<&str>,
        book_counts_by_type: BTreeMap<String, usize>,
    ) -> Result<CaptureBundle, RedactError> {
        self.flush_part()?;
        let part_names: Vec<String> = self.parts.iter().map(|p| p.name.clone()).collect();
        let mut manifest = Map::new();
        manifest.insert("format".into(), json!(CAPTURE_FORMAT));
        manifest.insert("version".into(), json!(2));
        manifest.insert("createdAt".into(), json!(created_at_iso));
        manifest.insert("finishedAt".into(), json!(finished_at_iso));
        manifest.insert("stopReason".into(), json!(""));
        if let Some(resumed) = resumed_from {
            manifest.insert("resumedFrom".into(), json!(resumed));
        }
        manifest.insert("parts".into(), json!(part_names));
        manifest.insert("totalResponseBytes".into(), json!(self.used_bytes));
        manifest.insert(
            "credentialFieldsRemoved".into(),
            json!(self.redacted_fields),
        );
        manifest.insert("knownLimits".into(), json!(KNOWN_LIMITS));
        manifest.insert("bookCountsByType".into(), json!(book_counts_by_type));
        manifest.insert("sources".into(), Value::Array(self.sources));

        Ok(CaptureBundle {
            manifest: Value::Object(manifest),
            parts: self.parts,
            total_response_bytes: self.used_bytes,
            redacted_fields: self.redacted_fields,
            redacted_strings: self.redacted_strings,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_credential_keys_case_insensitively_and_preserves_structure() {
        let cookie = "sessionid=secret-abc; sid_tt=secret-xyz";
        let input = json!({
            "code": 0,
            "Cookie": "foo=bar",
            "AuthToken": "tok-1",
            "SessionId_SS": "abc",
            "SID_TT": "def",
            "sid_guard": "ghi",
            "Authorization": "Bearer topsecret",
            "password": "pw",
            "client_secret": "sec",
            "device_id": "123456",
            "deviceId": "123456",
            "install_id": "789",
            "iid": "789",
            "Headers": {"X-Foo": "bar"},
            "data": {
                "book_id": "7123456",
                "book_name": "正常小说",
                "nested": [
                    {"token": "drop-me", "chapter": 1},
                    "plain string"
                ]
            }
        });

        let cleaned = redact_json(&input, cookie).expect("redact");
        // All 13 top-level credential keys + 1 nested `token` key = 14 stripped keys.
        assert_eq!(cleaned.redacted_fields, 14);
        assert_eq!(cleaned.value["code"], json!(0));
        assert_eq!(cleaned.value["data"]["book_id"], json!("7123456"));
        assert_eq!(cleaned.value["data"]["book_name"], json!("正常小说"));
        assert_eq!(
            cleaned.value["data"]["nested"],
            json!([{"chapter": 1}, "plain string"])
        );

        let obj = cleaned.value.as_object().unwrap();
        for forbidden in [
            "Cookie",
            "AuthToken",
            "SessionId_SS",
            "SID_TT",
            "sid_guard",
            "Authorization",
            "password",
            "client_secret",
            "device_id",
            "deviceId",
            "install_id",
            "iid",
            "Headers",
        ] {
            assert!(
                !obj.contains_key(forbidden),
                "key {forbidden} must be removed"
            );
        }
    }

    #[test]
    fn redacts_cookie_auth_headers_and_url_query_params_in_strings() {
        let cookie = "sessionid=my-raw-cookie; other=1";
        let input = json!({
            "msg1": "raw cookie leaked: sessionid=my-raw-cookie; other=1 inside error",
            "msg2": "SID_TT=abc123&passport_csrf_token=csrf999&book_id=42",
            "msg3": "Authorization: Bearer super_secret_token_123\nCookie: foo=bar",
            "url": "https://user:pass@api.example.com/shelf?book_id=42&sessionid=xyz&token=secret&device_id=99",
            "url_only_creds": "http://api.example.com/path?token=only_secret"
        });

        let cleaned = redact_json(&input, cookie).expect("redact strings");
        assert_eq!(
            cleaned.value["msg1"],
            json!("raw cookie leaked: [removed] inside error")
        );
        assert_eq!(
            cleaned.value["msg2"],
            json!("[removed]&[removed]&book_id=42")
        );
        assert_eq!(
            cleaned.value["msg3"],
            json!("Authorization: [removed]\nCookie: [removed]")
        );
        assert_eq!(
            cleaned.value["url"],
            json!("https://api.example.com/shelf?book_id=42")
        );
        assert_eq!(
            cleaned.value["url_only_creds"],
            json!("http://api.example.com/path")
        );
        assert_eq!(cleaned.redacted_fields, 2);
        assert_eq!(cleaned.redacted_strings, 5);
    }

    #[test]
    fn rejects_excessive_nesting_depth() {
        let mut val = json!("leaf");
        for _ in 0..=MAX_JSON_DEPTH {
            val = json!([val]);
        }
        let err = redact_json(&val, "").expect_err("depth > 48 must fail");
        assert!(matches!(err, RedactError::NestingTooDeep { max_depth: 48 }));
    }

    #[test]
    fn chunker_splits_at_4_mib_boundary_and_stamps_part_names() {
        let part_limit = 4 * 1024 * 1024;
        let mut chunker = CaptureChunker::new(true);

        // Two ~2.2 MiB sources: first fits, second pushes pending over 4 MiB so it flushes first,
        // and third stays in second part.
        let big_payload = "x".repeat(2_200_000);
        let s1 = json!({"resource": "shelf_list", "status": "received", "payload": {"blob": big_payload}});
        let s2 =
            json!({"resource": "history", "status": "received", "payload": {"blob": big_payload}});
        let s3 = json!({"resource": "tabs", "status": "received", "payload": {"ok": true}});

        chunker.push_raw(&s1, "").unwrap();
        assert_eq!(chunker.parts.len(), 0);
        assert!(chunker.pending_bytes() < part_limit);

        chunker.push_raw(&s2, "").unwrap();
        // s1 + s2 > 4 MiB => s1 flushed to part 0 before s2 was added; s2 stays pending (~2.2 MiB).
        assert_eq!(chunker.parts.len(), 1);
        assert_eq!(chunker.parts[0].sources.len(), 1);
        assert!(is_valid_part_name(&chunker.parts[0].name));

        chunker.push_raw(&s3, "").unwrap();
        let bundle = chunker
            .finish(
                "2026-01-01T00:00:00Z",
                "2026-01-01T00:00:01Z",
                None,
                BTreeMap::new(),
            )
            .unwrap();

        assert_eq!(bundle.parts.len(), 2);
        assert_eq!(bundle.parts[0].sources.len(), 1);
        assert_eq!(bundle.parts[1].sources.len(), 2);

        let decoded_p0 = decode_capture_part(&bundle.parts[0].bytes).unwrap();
        assert_eq!(decoded_p0.len(), 1);
        let decoded_p1 = decode_capture_part(&bundle.parts[1].bytes).unwrap();
        assert_eq!(decoded_p1.len(), 2);

        let sources = bundle.manifest["sources"].as_array().unwrap();
        assert_eq!(sources.len(), 3);
        // Summaries must strip payload and carry part reference.
        for (idx, summary) in sources.iter().enumerate() {
            assert!(
                summary.get("payload").is_none(),
                "summary {idx} must omit payload"
            );
            assert!(
                summary.get("part").is_some(),
                "summary {idx} must reference part"
            );
        }
        assert_eq!(sources[0]["part"], json!(bundle.parts[0].name));
        assert_eq!(sources[1]["part"], json!(bundle.parts[1].name));
        assert_eq!(sources[2]["part"], json!(bundle.parts[1].name));
    }

    #[test]
    fn chunker_flushes_immediately_when_exact_part_threshold_reached() {
        let mut chunker = CaptureChunker::with_limits(true, 200, 1024).unwrap();
        let s = json!({"resource": "a", "payload": "b".repeat(171)});
        let size = serde_json::to_vec(&s).unwrap().len();
        assert_eq!(size, 200);
        chunker.push_redacted(s).unwrap();
        assert_eq!(chunker.parts.len(), 1);
        assert_eq!(chunker.pending_bytes(), 0);
    }

    #[test]
    fn in_memory_mode_enforces_budget_and_rejects_oversized_single_source() {
        let mut mem_chunker = CaptureChunker::with_limits(false, 100, 250).unwrap();
        let ok = json!({"resource": "shelf_list", "payload": "a".repeat(80)});
        mem_chunker.push_redacted(ok.clone()).unwrap();
        mem_chunker.push_redacted(ok.clone()).unwrap();
        let err = mem_chunker.push_redacted(ok).unwrap_err();
        assert!(matches!(err, RedactError::CaptureBudgetExceeded));

        let mut std_chunker = CaptureChunker::new(true);
        let too_big = json!({"payload": "z".repeat(MAX_SINGLE_SOURCE_BYTES + 1)});
        let err = std_chunker.push_redacted(too_big).unwrap_err();
        assert!(matches!(err, RedactError::SourceTooLarge { .. }));
    }

    #[test]
    fn decode_capture_manifest_validates_format_and_size() {
        let valid = json!({
            "format": CAPTURE_FORMAT,
            "version": 2,
            "sources": [{"resource": "shelf_list", "status": "received"}]
        });
        let bytes = serde_json::to_vec(&valid).unwrap();
        assert!(decode_capture_manifest(&bytes).is_ok());

        let bad_ver = json!({
            "format": CAPTURE_FORMAT,
            "version": 99,
            "sources": []
        });
        assert!(matches!(
            decode_capture_manifest(&serde_json::to_vec(&bad_ver).unwrap()),
            Err(RedactError::InvalidCaptureFormat)
        ));
    }
}
