//! Value types shared by the transfer engine and its manager.
//!
//! Every shape here mirrors the Dart side (`lib/services/audio_download_transfer.dart`,
//! `lib/services/download_resume_store.dart`, `lib/services/audio_downloader.dart`) so a
//! journal/record written by either implementation stays interchangeable.

use std::fmt;
use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;

/// Longest accepted `item_id` / `tone_id` component (`_safe` in the Dart resume store).
pub const MAX_KEY_LEN: usize = 128;
/// Voice the app falls back to when a book has no explicit tone (`AudioSource.toneId`).
pub const DEFAULT_TONE_ID: &str = "0";

/// Dart: `RegExp(r'^[A-Za-z0-9_-]{1,128}$')`. Both components must match; the Dart
/// `DownloadKey` constructor throws for an empty `toneId`, so an empty component is
/// rejected here too and `DEFAULT_TONE_ID` is the documented fallback.
pub fn is_safe_key_component(value: &str) -> bool {
    let bytes = value.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= MAX_KEY_LEN
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
}

/// Rejected download key component. Carries only the JSON field name, never the value.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DownloadKeyError {
    field: &'static str,
}

impl DownloadKeyError {
    pub fn field(&self) -> &'static str {
        self.field
    }
}

impl fmt::Display for DownloadKeyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "invalid download key: {} must match ^[A-Za-z0-9_-]{{1,{MAX_KEY_LEN}}}$",
            self.field
        )
    }
}

impl std::error::Error for DownloadKeyError {}

/// `audio:{item_id}|{tone_id}` storage key plus the `{item_id}__{tone_id}.m4a` file name.
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadKey {
    item_id: String,
    tone_id: String,
}

impl DownloadKey {
    /// Validates both components exactly like the Dart constructor.
    pub fn audio(
        item_id: impl Into<String>,
        tone_id: impl Into<String>,
    ) -> Result<Self, DownloadKeyError> {
        let item_id = item_id.into();
        let tone_id = tone_id.into();
        if !is_safe_key_component(&item_id) {
            return Err(DownloadKeyError { field: "itemId" });
        }
        if !is_safe_key_component(&tone_id) {
            return Err(DownloadKeyError { field: "toneId" });
        }
        Ok(Self { item_id, tone_id })
    }

    /// Audio key for a chapter whose book has no explicit voice.
    pub fn audio_with_default_tone(item_id: impl Into<String>) -> Result<Self, DownloadKeyError> {
        Self::audio(item_id, DEFAULT_TONE_ID)
    }

    pub fn item_id(&self) -> &str {
        &self.item_id
    }

    pub fn tone_id(&self) -> &str {
        &self.tone_id
    }

    /// Dart: `'${kind.name}:$itemId|$toneId'`.
    pub fn storage_key(&self) -> String {
        format!("audio:{}|{}", self.item_id, self.tone_id)
    }

    /// Dart: `'${itemId}__$toneId.m4a'`.
    pub fn file_name(&self) -> String {
        format!("{}__{}.m4a", self.item_id, self.tone_id)
    }

    /// Dart: `AudioDownloader.taskId` (`'$itemId|$toneId'`).
    pub fn task_id(&self) -> String {
        format!("{}|{}", self.item_id, self.tone_id)
    }
}

/// One hex-encoded SHA-256 digest.
pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())
}

/// Dart: `DownloadIdentity.uriDigest` — SHA-256 over the absolute URI string.
pub fn uri_digest(url: &Url) -> String {
    sha256_hex(url.as_str().as_bytes())
}

/// Dart: `DownloadIdentity.strongTag` — only a genuinely strong, quoted ETag is safe to
/// replay in `If-Range`; weak (`W/`) and unquoted tags are dropped.
pub fn strong_tag(header: Option<&str>) -> Option<String> {
    let value = header?;
    let bytes = value.as_bytes();
    if bytes.len() < 2 || bytes[0] != b'"' || bytes[bytes.len() - 1] != b'"' {
        return None;
    }
    let inner = &bytes[1..bytes.len() - 1];
    let valid = inner
        .iter()
        .all(|b| *b == 0x21 || (0x23..=0x7e).contains(b) || *b >= 0x80);
    valid.then(|| value.to_string())
}

/// Exact stream identity of a stored `.part`/`.m4a` file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadIdentity {
    pub container_id: String,
    pub key_hex: String,
    pub rendition: String,
    /// Raw decoded height retained as part of the exact stream identity.
    pub height: i64,
    /// Decoded short edge used for the quality tier. Zero means unknown.
    #[serde(default)]
    pub quality_height: i64,
    pub total: u64,
    #[serde(default)]
    pub requested_digest: Option<String>,
    #[serde(default)]
    pub effective_digest: Option<String>,
    #[serde(default, rename = "strongETag")]
    pub strong_etag: Option<String>,
}

impl DownloadIdentity {
    /// Serialized exactly like the Dart resume-store map (camelCase keys).
    pub fn to_json(&self) -> String {
        serde_json::to_string(self).unwrap_or_default()
    }

    pub fn from_json(raw: &str) -> Option<Self> {
        serde_json::from_str(raw).ok()
    }

    /// Dart `verified`: same container/key/rendition/height/quality tier and a part file
    /// that cannot have come from a different (longer) stream.
    pub fn is_compatible(&self, source: &AudioSource, part_len: u64) -> bool {
        self.container_id == source.container_id
            && self.key_hex == source.key_hex
            && self.rendition == source.rendition
            && self.height == source.height
            && self.quality_height == source.quality_height
            && part_len <= self.total
    }
}

/// What the caller resolved for this chapter; the URL is short-lived and may 403.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioSource {
    pub url: Url,
    pub container_id: String,
    pub key_hex: String,
    pub rendition: String,
    /// Raw decoded height retained as part of the exact stream identity.
    pub height: i64,
    /// Decoded short edge for quality tiers. Audio transfers leave this at 0.
    pub quality_height: i64,
}

impl AudioSource {
    pub fn new(url: Url, container_id: impl Into<String>, key_hex: impl Into<String>) -> Self {
        Self {
            url,
            container_id: container_id.into(),
            key_hex: key_hex.into(),
            rendition: String::new(),
            height: 0,
            quality_height: 0,
        }
    }

    pub fn with_stream(
        mut self,
        rendition: impl Into<String>,
        height: i64,
        quality_height: i64,
    ) -> Self {
        self.rendition = rendition.into();
        self.height = height;
        self.quality_height = quality_height;
        self
    }

    /// Dart: `containerId.isEmpty || height < 0 || qualityHeight < 0 || keyHex.length > 128`.
    pub fn valid(&self) -> bool {
        !self.container_id.is_empty()
            && self.height >= 0
            && self.quality_height >= 0
            && self.key_hex.len() <= MAX_KEY_LEN
    }

    pub fn identity(&self, total: u64, effective: &Url, tag: Option<String>) -> DownloadIdentity {
        DownloadIdentity {
            container_id: self.container_id.clone(),
            key_hex: self.key_hex.clone(),
            rendition: self.rendition.clone(),
            height: self.height,
            quality_height: self.quality_height,
            total,
            requested_digest: Some(uri_digest(&self.url)),
            effective_digest: Some(uri_digest(effective)),
            strong_etag: tag,
        }
    }
}

/// Everything one transfer attempt needs. Timeouts default to the Dart constants.
#[derive(Debug, Clone)]
pub struct AudioTransferParams {
    pub key: DownloadKey,
    pub source: AudioSource,
    pub offline_dir: PathBuf,
    /// Identity persisted by an earlier attempt, when one survived a restart.
    pub stored_identity: Option<DownloadIdentity>,
    pub connect_timeout: Duration,
    pub read_timeout: Duration,
    /// Whether to atomically rename `.part` to final `.m4a` at completion.
    pub promote: bool,
}

impl AudioTransferParams {
    pub fn new(key: DownloadKey, source: AudioSource, offline_dir: impl Into<PathBuf>) -> Self {
        Self {
            key,
            source,
            offline_dir: offline_dir.into(),
            stored_identity: None,
            connect_timeout: Duration::from_secs(10),
            read_timeout: Duration::from_secs(20),
            promote: true,
        }
    }

    pub fn with_promote(mut self, promote: bool) -> Self {
        self.promote = promote;
        self
    }

    pub fn with_stored_identity(mut self, identity: Option<DownloadIdentity>) -> Self {
        self.stored_identity = identity;
        self
    }

    pub fn with_timeouts(mut self, connect: Duration, read: Duration) -> Self {
        self.connect_timeout = connect;
        self.read_timeout = read;
        self
    }
}

/// Result of a promoted download.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioTransferResult {
    pub final_path: PathBuf,
    pub bytes: u64,
    pub strong_etag: Option<String>,
    pub requested_digest: String,
    pub effective_digest: String,
}

/// One progress sample; `total` is unknown until the server states a length.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TransferProgressEvent {
    pub received: u64,
    pub total: Option<u64>,
}

impl TransferProgressEvent {
    pub fn new(received: u64, total: Option<u64>) -> Self {
        Self { received, total }
    }
}

/// Dart `AudioDownloadStatus`, same names on the wire.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AudioDownloadStatus {
    Waiting,
    Downloading,
    Paused,
    Completed,
    Failed,
}

impl AudioDownloadStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Waiting => "waiting",
            Self::Downloading => "downloading",
            Self::Paused => "paused",
            Self::Completed => "completed",
            Self::Failed => "failed",
        }
    }
}

/// Immutable task view published to the UI (Dart `AudioDownloadTask`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioDownloadTaskSnapshot {
    pub item_id: String,
    pub tone_id: String,
    pub title: String,
    pub index: i64,
    pub status: AudioDownloadStatus,
    pub received: u64,
    #[serde(default)]
    pub total: Option<u64>,
    #[serde(default)]
    pub error: Option<String>,
}

impl AudioDownloadTaskSnapshot {
    pub fn new(key: &DownloadKey, title: impl Into<String>, index: i64) -> Self {
        Self {
            item_id: key.item_id().to_string(),
            tone_id: key.tone_id().to_string(),
            title: title.into(),
            index,
            status: AudioDownloadStatus::Waiting,
            received: 0,
            total: None,
            error: None,
        }
    }

    /// Dart: `'$itemId|$toneId'`.
    pub fn task_id(&self) -> String {
        format!("{}|{}", self.item_id, self.tone_id)
    }
}

/// Fixed reasons that must never be retried: re-resolving cannot change them.
const NON_RETRYABLE_REASONS: [&str; 5] = [
    "无效的章节或音色",
    "取流结果与章节不匹配",
    "该章没有可下载的音频地址",
    "无效的剧集 ID",
    "该集没有可下载的播放地址",
];

/// HTTP codes worth another attempt (Dart: 408 / 429 / >= 500).
pub fn retryable_status(code: u16) -> bool {
    code == 408 || code == 429 || code >= 500
}

/// First `HTTP <3 digits>` occurrence, mirroring Dart's `RegExp(r'HTTP (\d{3})')`.
fn http_status_in(reason: &str) -> Option<u16> {
    let bytes = reason.as_bytes();
    let mut index = 0;
    while let Some(offset) = reason[index..].find("HTTP ") {
        let start = index + offset + "HTTP ".len();
        let digits = bytes.get(start..start + 3)?;
        if digits.iter().all(u8::is_ascii_digit) {
            return std::str::from_utf8(digits).ok()?.parse().ok();
        }
        index = start;
    }
    None
}

/// Dart `isRetryableAudioDownloadFailure` (L13-27): transport/unknown failures retry,
/// fixed catalogue/permission messages never do, HTTP statuses follow 408/429/5xx.
pub fn is_retryable_audio_failure(reason: &str) -> bool {
    if NON_RETRYABLE_REASONS.contains(&reason) {
        return false;
    }
    match http_status_in(reason) {
        Some(code) => retryable_status(code),
        None => true,
    }
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn key_validation_matches_dart_regex() {
        assert!(DownloadKey::audio("chapter_1-A", "tone-2").is_ok());
        assert!(DownloadKey::audio("", "0").is_err());
        assert!(DownloadKey::audio("item", "").is_err());
        assert!(DownloadKey::audio("../escape", "0").is_err());
        assert!(DownloadKey::audio("a/b", "0").is_err());
        assert!(DownloadKey::audio("a".repeat(129), "0").is_err());
        assert!(DownloadKey::audio("a".repeat(128), "0").is_ok());
        let key = DownloadKey::audio_with_default_tone("item").expect("default tone");
        assert_eq!(key.tone_id(), DEFAULT_TONE_ID);
        assert_eq!(key.storage_key(), "audio:item|0");
        assert_eq!(key.file_name(), "item__0.m4a");
        assert_eq!(key.task_id(), "item|0");
    }

    #[test]
    fn strong_tag_rejects_weak_and_unquoted() {
        assert_eq!(strong_tag(Some("W/\"abc\"")), None);
        assert_eq!(strong_tag(Some("abc")), None);
        assert_eq!(strong_tag(Some("\"\"")), Some("\"\"".into()));
        assert_eq!(strong_tag(Some("\"a b\"")), None);
        assert_eq!(strong_tag(Some("\"v1\"")), Some("\"v1\"".into()));
    }

    #[test]
    fn retryable_classification_matches_dart() {
        for fixed in NON_RETRYABLE_REASONS {
            assert!(!is_retryable_audio_failure(fixed));
        }
        assert!(is_retryable_audio_failure("下载超时"));
        assert!(is_retryable_audio_failure("stale-url"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 408）"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 429）"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 503）"));
        assert!(!is_retryable_audio_failure("下载失败（HTTP 403）"));
        assert!(!is_retryable_audio_failure("下载失败（HTTP 404）"));
    }

    #[test]
    fn identity_round_trips_like_the_dart_map() {
        let url = Url::parse("https://cdn.example.com/a.m4a?sig=1").expect("url");
        let source = AudioSource::new(url.clone(), "c1", "k1").with_stream("r1", 900, 0);
        assert!(source.valid());
        let identity = source.identity(42, &url, strong_tag(Some("\"v1\"")));
        assert_eq!(identity.requested_digest, Some(uri_digest(&url)));
        let json = identity.to_json();
        assert!(json.contains("\"qualityHeight\":0"));
        assert!(json.contains("\"strongETag\":\"\\\"v1\\\"\""));
        assert_eq!(DownloadIdentity::from_json(&json), Some(identity.clone()));
        assert!(identity.is_compatible(&source, 42));
        assert!(!identity.is_compatible(&source, 43));
    }
}
