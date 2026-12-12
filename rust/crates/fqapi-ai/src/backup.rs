use std::collections::BTreeMap;
use std::fmt;
use std::io::{Read, Write};

use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use flate2::Compression;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

/// Maximum decompressed backup payload size (64 MiB) to guard against gzip bombs.
pub const DEFAULT_MAX_DECOMPRESSED_BYTES: usize = 64 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AiBackupError {
    Base64Decode(String),
    GzipCompress(String),
    GzipDecompress(String),
    DecompressedTooLarge { limit: usize },
    InvalidUtf8(String),
    InvalidJson(String),
    UnsupportedFormat(String),
}

impl fmt::Display for AiBackupError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Base64Decode(e) => write!(f, "AI 备份 Base64 解码失败：{e}"),
            Self::GzipCompress(e) => write!(f, "AI 备份 GZip 压缩失败：{e}"),
            Self::GzipDecompress(e) => write!(f, "AI 备份 GZip 解压失败：{e}"),
            Self::DecompressedTooLarge { limit } => {
                write!(f, "AI 备份解压体积超过安全上限（{limit} 字节）")
            }
            Self::InvalidUtf8(e) => write!(f, "AI 备份 UTF-8 解码失败：{e}"),
            Self::InvalidJson(e) => write!(f, "AI 备份 JSON 解析失败：{e}"),
            Self::UnsupportedFormat(msg) => write!(f, "{msg}"),
        }
    }
}

impl std::error::Error for AiBackupError {}

/// Prompt state inside `AiBackupPayload.promptState`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AiBackupPromptState {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub global: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub books: BTreeMap<String, String>,
}

/// Portable v1 AI backup payload matching Dart `AiBackupPayload`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiBackupPayload {
    pub format: String,
    pub version: u32,
    pub created_at: i64,
    pub feedback: Vec<Value>,
    pub prompts: Vec<Value>,
    pub candidates: Vec<Value>,
    #[serde(default)]
    pub trials: Vec<Value>,
    #[serde(default)]
    pub trial_results: Vec<Value>,
    #[serde(default)]
    pub usage: Vec<Value>,
    #[serde(default)]
    pub pending: Vec<Value>,
    #[serde(default)]
    pub prompt_state: AiBackupPromptState,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub rates: Vec<Value>,
}

impl AiBackupPayload {
    pub const FORMAT: &'static str = "fqapp.ai-backup";
    pub const VERSION: u32 = 1;

    /// Parses and validates a JSON value matching Dart `AiBackupPayload.fromJson`.
    pub fn from_value(raw: &Value) -> Result<Self, AiBackupError> {
        let Some(map) = raw.as_object() else {
            return Err(AiBackupError::UnsupportedFormat(
                "AI 备份分段结构无效".to_string(),
            ));
        };
        let format_ok = map.get("format").and_then(Value::as_str) == Some(Self::FORMAT);
        let version_ok = map.get("version").and_then(Value::as_u64) == Some(Self::VERSION as u64);
        if !format_ok || !version_ok {
            return Err(AiBackupError::UnsupportedFormat(
                "不是受支持的 AI 备份分段".to_string(),
            ));
        }

        for req in ["feedback", "prompts", "candidates"] {
            if !map.get(req).is_some_and(Value::is_array) {
                return Err(AiBackupError::UnsupportedFormat(format!(
                    "AI 备份缺少必需分段：{req}"
                )));
            }
        }

        let feedback = read_object_array(map, "feedback")?;
        let prompts = read_object_array(map, "prompts")?;
        let candidates = read_object_array(map, "candidates")?;
        let trials = read_object_array(map, "trials")?;
        let mut trial_results = read_object_array(map, "trialResults")?;
        // Portable backups strip raw model edits from trial results, matching Dart.
        for item in &mut trial_results {
            if let Some(obj) = item.as_object_mut() {
                obj.remove("rawValidatedEdits");
            }
        }
        let usage = read_object_array(map, "usage")?;
        let pending = read_object_array(map, "pending")?;
        let rates = read_object_array(map, "rates")?;

        let mut prompt_state = AiBackupPromptState::default();
        if let Some(ps) = map.get("promptState").and_then(Value::as_object) {
            if let Some(g) = ps.get("global").and_then(Value::as_str) {
                prompt_state.global = Some(g.to_string());
            }
            if let Some(books) = ps.get("books").and_then(Value::as_object) {
                for (k, v) in books {
                    if let Some(s) = v.as_str() {
                        prompt_state.books.insert(k.clone(), s.to_string());
                    }
                }
            }
        }

        let created_at = map
            .get("createdAt")
            .and_then(Value::as_i64)
            .unwrap_or_default();

        Ok(Self {
            format: Self::FORMAT.to_string(),
            version: Self::VERSION,
            created_at,
            feedback,
            prompts,
            candidates,
            trials,
            trial_results,
            usage,
            pending,
            prompt_state,
            rates,
        })
    }

    pub fn to_value(&self) -> Value {
        let mut root = Map::new();
        root.insert(
            "format".to_string(),
            Value::String(Self::FORMAT.to_string()),
        );
        root.insert("version".to_string(), Value::from(Self::VERSION));
        root.insert("createdAt".to_string(), Value::from(self.created_at));
        root.insert("feedback".to_string(), Value::Array(self.feedback.clone()));
        root.insert("prompts".to_string(), Value::Array(self.prompts.clone()));
        root.insert(
            "candidates".to_string(),
            Value::Array(self.candidates.clone()),
        );
        root.insert("trials".to_string(), Value::Array(self.trials.clone()));
        let stripped_results: Vec<Value> = self
            .trial_results
            .iter()
            .map(|entry| {
                let mut cloned = entry.clone();
                if let Some(obj) = cloned.as_object_mut() {
                    obj.remove("rawValidatedEdits");
                }
                cloned
            })
            .collect();
        root.insert("trialResults".to_string(), Value::Array(stripped_results));
        root.insert("usage".to_string(), Value::Array(self.usage.clone()));
        root.insert("pending".to_string(), Value::Array(self.pending.clone()));

        let mut ps = Map::new();
        if let Some(g) = &self.prompt_state.global {
            ps.insert("global".to_string(), Value::String(g.clone()));
        }
        if !self.prompt_state.books.is_empty() {
            let books_map: Map<String, Value> = self
                .prompt_state
                .books
                .iter()
                .map(|(k, v)| (k.clone(), Value::String(v.clone())))
                .collect();
            ps.insert("books".to_string(), Value::Object(books_map));
        }
        root.insert("promptState".to_string(), Value::Object(ps));

        if !self.rates.is_empty() {
            root.insert("rates".to_string(), Value::Array(self.rates.clone()));
        }
        Value::Object(root)
    }
}

fn read_object_array(map: &Map<String, Value>, key: &str) -> Result<Vec<Value>, AiBackupError> {
    let Some(val) = map.get(key) else {
        return Ok(Vec::new());
    };
    if val.is_null() {
        return Ok(Vec::new());
    }
    let Some(arr) = val.as_array() else {
        return Err(AiBackupError::UnsupportedFormat(format!(
            "AI 备份字段 {key} 无效"
        )));
    };
    for item in arr {
        if !item.is_object() {
            return Err(AiBackupError::UnsupportedFormat(format!(
                "AI 备份字段 {key} 含无效项"
            )));
        }
    }
    Ok(arr.clone())
}

/// GZip-compresses raw bytes and encodes as standard Base64.
pub fn gzip_compress_base64(raw: &[u8]) -> Result<String, AiBackupError> {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(raw)
        .map_err(|e| AiBackupError::GzipCompress(e.to_string()))?;
    let compressed = encoder
        .finish()
        .map_err(|e| AiBackupError::GzipCompress(e.to_string()))?;
    Ok(BASE64_STANDARD.encode(compressed))
}

/// Base64-decodes and GZip-decompresses with a strict output byte ceiling.
pub fn base64_gunzip_bounded(encoded: &str, max_bytes: usize) -> Result<Vec<u8>, AiBackupError> {
    let compressed = BASE64_STANDARD
        .decode(encoded.trim())
        .map_err(|e| AiBackupError::Base64Decode(e.to_string()))?;
    let decoder = GzDecoder::new(compressed.as_slice());
    let mut limited = decoder.take(max_bytes as u64 + 1);
    let mut out = Vec::new();
    limited
        .read_to_end(&mut out)
        .map_err(|e| AiBackupError::GzipDecompress(e.to_string()))?;
    if out.len() > max_bytes {
        return Err(AiBackupError::DecompressedTooLarge { limit: max_bytes });
    }
    Ok(out)
}

/// Encodes a structured [`AiBackupPayload`] as GZip + Base64.
pub fn encode_ai_backup_payload(payload: &AiBackupPayload) -> Result<String, AiBackupError> {
    let json = serde_json::to_string(&payload.to_value())
        .map_err(|e| AiBackupError::InvalidJson(e.to_string()))?;
    gzip_compress_base64(json.as_bytes())
}

/// Validates a JSON backup string as `fqapp.ai-backup` v1 and encodes as GZip + Base64.
pub fn encode_ai_backup_json(json_str: &str) -> Result<String, AiBackupError> {
    let raw: Value =
        serde_json::from_str(json_str).map_err(|e| AiBackupError::InvalidJson(e.to_string()))?;
    let payload = AiBackupPayload::from_value(&raw)?;
    encode_ai_backup_payload(&payload)
}

/// Decodes a Base64 + GZip AI backup string with the default 64 MiB safety limit.
pub fn decode_ai_backup_payload(encoded: &str) -> Result<AiBackupPayload, AiBackupError> {
    decode_ai_backup_payload_with_limit(encoded, DEFAULT_MAX_DECOMPRESSED_BYTES)
}

/// Decodes a Base64 + GZip AI backup string with a caller-specified byte ceiling.
pub fn decode_ai_backup_payload_with_limit(
    encoded: &str,
    max_decompressed_bytes: usize,
) -> Result<AiBackupPayload, AiBackupError> {
    let unpacked = base64_gunzip_bounded(encoded, max_decompressed_bytes)?;
    let text =
        std::str::from_utf8(&unpacked).map_err(|e| AiBackupError::InvalidUtf8(e.to_string()))?;
    let raw: Value =
        serde_json::from_str(text).map_err(|e| AiBackupError::InvalidJson(e.to_string()))?;
    AiBackupPayload::from_value(&raw)
}

/// Decodes and validates a Base64 + GZip AI backup string and returns canonical JSON.
pub fn decode_ai_backup_json(encoded: &str) -> Result<String, AiBackupError> {
    let payload = decode_ai_backup_payload(encoded)?;
    serde_json::to_string(&payload.to_value())
        .map_err(|e| AiBackupError::InvalidJson(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn roundtrip_encode_and_decode_backup_payload() {
        let payload = AiBackupPayload {
            format: AiBackupPayload::FORMAT.to_string(),
            version: 1,
            created_at: 1_700_000_000_000,
            feedback: vec![json!({"feedbackId": "fb1", "bookId": "b1"})],
            prompts: vec![json!({"promptId": "p1", "text": "规则"})],
            candidates: vec![json!({"candidateId": "c1", "bookId": "b1", "body": "候选"})],
            trials: vec![],
            trial_results: vec![json!({
                "trialId": "t1",
                "chapterId": "ch1",
                "rawValidatedEdits": [{"original": "a", "replacement": "b"}]
            })],
            usage: vec![],
            pending: vec![],
            prompt_state: AiBackupPromptState {
                global: Some("全局".to_string()),
                books: BTreeMap::from([("b1".to_string(), "书1".to_string())]),
            },
            rates: vec![],
        };

        let encoded = encode_ai_backup_payload(&payload).unwrap();
        let decoded = decode_ai_backup_payload(&encoded).unwrap();
        assert_eq!(decoded.format, "fqapp.ai-backup");
        assert_eq!(decoded.version, 1);
        assert_eq!(decoded.created_at, 1_700_000_000_000);
        assert_eq!(decoded.feedback.len(), 1);
        assert_eq!(decoded.prompt_state.global.as_deref(), Some("全局"));
        assert_eq!(
            decoded.prompt_state.books.get("b1").map(String::as_str),
            Some("书1")
        );
        // Raw model edits must be stripped in portable backups.
        assert!(decoded.trial_results[0].get("rawValidatedEdits").is_none());
    }

    #[test]
    fn rejects_invalid_format_missing_sections_and_oversized_gzip() {
        let bad_format = gzip_compress_base64(br#"{"format":"other","version":1}"#).unwrap();
        assert!(matches!(
            decode_ai_backup_payload(&bad_format),
            Err(AiBackupError::UnsupportedFormat(_))
        ));

        let missing_candidates = gzip_compress_base64(
            br#"{"format":"fqapp.ai-backup","version":1,"feedback":[],"prompts":[]}"#,
        )
        .unwrap();
        assert!(matches!(
            decode_ai_backup_payload(&missing_candidates),
            Err(AiBackupError::UnsupportedFormat(_))
        ));

        let large = "A".repeat(2048);
        let compressed = gzip_compress_base64(large.as_bytes()).unwrap();
        assert!(matches!(
            base64_gunzip_bounded(&compressed, 512),
            Err(AiBackupError::DecompressedTooLarge { limit: 512 })
        ));
    }

    #[test]
    fn encode_and_decode_json_strings() {
        let input = r#"{
            "format": "fqapp.ai-backup",
            "version": 1,
            "createdAt": 42,
            "feedback": [],
            "prompts": [],
            "candidates": []
        }"#;
        let encoded = encode_ai_backup_json(input).unwrap();
        let out_json = decode_ai_backup_json(&encoded).unwrap();
        let parsed: Value = serde_json::from_str(&out_json).unwrap();
        assert_eq!(parsed["format"], "fqapp.ai-backup");
        assert_eq!(parsed["version"], 1);
    }
}
