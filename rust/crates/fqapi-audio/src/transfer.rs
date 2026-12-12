//! Resumable, cancellable audio transfer with strict `.part` ownership.
//!
//! Protocol parity with `lib/services/audio_download_transfer.dart`: `Accept-Encoding:
//! identity` everywhere, `Range`/`If-Range` only for a verified part, `206` answers are
//! checked against `Content-Range`, a `200` that ignores `Range` is prefix-verified, and
//! the final file only appears through an atomic `.part` -> `.m4a` rename.

use std::io::SeekFrom;
use std::path::{Path, PathBuf};
use std::time::Duration;

use fqapi_upstream::network::policy;
use reqwest::header::{ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_RANGE, ETAG, IF_RANGE, RANGE};
use reqwest::{Client, Response};
use tokio::fs;
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::sync::watch;

use crate::types::{
    is_retryable_audio_failure, is_safe_key_component, strong_tag, uri_digest, AudioSource,
    AudioTransferParams, AudioTransferResult, DownloadIdentity, DownloadKey, TransferProgressEvent,
};

/// Dart `audioDownloadConnectTimeout`.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
/// Dart `audioDownloadReadTimeout` (applies to the header reply and every body chunk).
pub const READ_TIMEOUT: Duration = Duration::from_secs(20);
/// Progress is throttled by 256 KiB just like the Dart transfer loop.
const PROGRESS_STEP: u64 = 256 * 1024;

/// Why one transfer attempt failed. Messages follow the Dart reasons so
/// [`TransferError::retryable`] can share the Dart classification.
#[derive(Debug)]
pub enum TransferError {
    /// Pause/discard won the race: the `.part` was flushed and kept.
    Cancelled,
    /// `403`/`410` — the resolved URL expired and must be refreshed.
    StaleUrl,
    HttpStatus(u16),
    /// Server answered with a shape this protocol cannot resume safely.
    Protocol(String),
    /// Header or body read exceeded the read timeout.
    Timeout,
    /// Non-identity `Content-Encoding`: byte offsets would no longer line up.
    Encoding(String),
    /// `.part`/`.m4a` would resolve outside `offline_dir` or is a symlink.
    UnsafePath(String),
    /// Connection-level failure (reset, DNS, TLS, ...).
    Transport(String),
    Io(std::io::Error),
}

impl TransferError {
    /// Dart `isRetryableAudioDownloadFailure` applied to the rendered reason.
    pub fn retryable(&self) -> bool {
        match self {
            Self::Cancelled => false,
            other => is_retryable_audio_failure(&other.to_string()),
        }
    }

    pub fn is_cancelled(&self) -> bool {
        matches!(self, Self::Cancelled)
    }
}

impl std::fmt::Display for TransferError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Cancelled => write!(f, "下载已取消"),
            Self::StaleUrl => write!(f, "stale-url"),
            Self::HttpStatus(code) => write!(f, "下载失败（HTTP {code}）"),
            Self::Protocol(reason) => write!(f, "{reason}"),
            Self::Timeout => write!(f, "下载超时"),
            Self::Encoding(_) => write!(f, "下载响应编码无效"),
            Self::UnsafePath(reason) => write!(f, "下载路径无效（{reason}）"),
            Self::Transport(reason) => write!(f, "{reason}"),
            Self::Io(error) => write!(f, "{error}"),
        }
    }
}

impl std::error::Error for TransferError {}

impl From<std::io::Error> for TransferError {
    fn from(error: std::io::Error) -> Self {
        Self::Io(error)
    }
}

fn map_transport(error: reqwest::Error) -> TransferError {
    if error.is_timeout() {
        TransferError::Timeout
    } else {
        TransferError::Transport(error.to_string())
    }
}

/// `.part` and `.m4a` for one key, proven to live directly inside `offline_dir`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioPaths {
    root: PathBuf,
    part: PathBuf,
    final_path: PathBuf,
}

impl AudioPaths {
    /// Creates `offline_dir`, canonicalizes it and refuses any key that would step
    /// outside it (`..`, separators) or any pre-existing symlink at either leaf.
    pub async fn resolve(offline_dir: &Path, key: &DownloadKey) -> Result<Self, TransferError> {
        if !is_safe_key_component(key.item_id()) || !is_safe_key_component(key.tone_id()) {
            return Err(TransferError::UnsafePath(
                "key contains path metadata".into(),
            ));
        }
        let file_name = key.file_name();
        if file_name.contains(['/', '\\', '\0']) || file_name.contains("..") {
            return Err(TransferError::UnsafePath(
                "file name contains path metadata".into(),
            ));
        }
        fs::create_dir_all(offline_dir).await?;
        let root = fs::canonicalize(offline_dir).await?;
        let final_path = root.join(&file_name);
        let part = root.join(format!("{file_name}.part"));
        for leaf in [&final_path, &part] {
            Self::check_leaf(&root, leaf).await?;
        }
        Ok(Self {
            root,
            part,
            final_path,
        })
    }

    async fn check_leaf(root: &Path, leaf: &Path) -> Result<(), TransferError> {
        if leaf.parent() != Some(root) || leaf.file_name().is_none() {
            return Err(TransferError::UnsafePath("path escapes offline_dir".into()));
        }
        match fs::symlink_metadata(leaf).await {
            Ok(meta) if meta.file_type().is_symlink() => match fs::canonicalize(leaf).await {
                Ok(target) if !target.starts_with(root) => Err(TransferError::UnsafePath(
                    "symlink escapes offline_dir".into(),
                )),
                _ => Err(TransferError::UnsafePath("leaf is a symlink".into())),
            },
            _ => Ok(()),
        }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn part(&self) -> &Path {
        &self.part
    }

    pub fn final_path(&self) -> &Path {
        &self.final_path
    }

    /// Length of an existing resumable `.part`; zero when nothing was saved yet.
    pub async fn part_len(&self) -> Result<u64, TransferError> {
        match fs::symlink_metadata(&self.part).await {
            Ok(meta) if meta.file_type().is_symlink() => {
                Err(TransferError::UnsafePath("part is a symlink".into()))
            }
            Ok(meta) if meta.is_file() => Ok(meta.len()),
            Ok(_) => Err(TransferError::UnsafePath("part is not a file".into())),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(0),
            Err(error) => Err(TransferError::Io(error)),
        }
    }

    /// Deletes only a regular `.part`; a symlink or directory is reported, never followed.
    pub async fn remove_part(&self) -> Result<bool, TransferError> {
        match fs::symlink_metadata(&self.part).await {
            Ok(meta) if meta.file_type().is_symlink() => {
                Err(TransferError::UnsafePath("part is a symlink".into()))
            }
            Ok(meta) if meta.is_file() => {
                fs::remove_file(&self.part).await?;
                Ok(true)
            }
            Ok(_) => Err(TransferError::UnsafePath("part is not a file".into())),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
            Err(error) => Err(TransferError::Io(error)),
        }
    }
}

/// Shared client for audio transfers: process-default ring provider plus the runtime
/// proxy policy, exactly like `rust/src/desktop_fetch.rs`.
pub fn build_audio_client() -> Result<Client, TransferError> {
    build_audio_client_with(CONNECT_TIMEOUT)
}

pub fn build_audio_client_with(connect_timeout: Duration) -> Result<Client, TransferError> {
    let _ = rustls::crypto::ring::default_provider().install_default();
    let policy = policy();
    policy
        .configure(Client::builder())
        .connect_timeout(connect_timeout)
        .pool_idle_timeout(Duration::from_secs(120))
        .build()
        .map_err(|error| TransferError::Transport(format!("build audio client: {error}")))
}

/// Parsed `Content-Range: bytes start-end/total`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContentRange {
    pub start: u64,
    pub end: u64,
    pub total: u64,
}

impl ContentRange {
    pub fn length(&self) -> u64 {
        self.end.saturating_sub(self.start) + 1
    }
}

fn parse_digits(text: &str) -> Option<u64> {
    if text.is_empty() || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

/// Dart `_ContentRange.parse`, including its rejection rules.
pub fn parse_content_range(header: &str) -> Option<ContentRange> {
    let mut split = header.trim().splitn(2, |c: char| c.is_ascii_whitespace());
    let unit = split.next()?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let span = split.next()?.trim();
    let (range, total) = span.split_once('/')?;
    let (start, end) = range.split_once('-')?;
    let start = parse_digits(start)?;
    let end = parse_digits(end)?;
    let total = parse_digits(total)?;
    if end < start || total <= end {
        return None;
    }
    Some(ContentRange { start, end, total })
}

fn header_value(response: &Response, name: reqwest::header::HeaderName) -> Option<String> {
    response
        .headers()
        .get(name)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string)
}

fn check_cancelled(cancel: &watch::Receiver<bool>) -> Result<(), TransferError> {
    if *cancel.borrow() {
        Err(TransferError::Cancelled)
    } else {
        Ok(())
    }
}

/// Resolves once the channel flips to `true`; a dropped sender cancels as well.
async fn wait_cancelled(cancel: &mut watch::Receiver<bool>) {
    if *cancel.borrow() {
        return;
    }
    loop {
        if cancel.changed().await.is_err() || *cancel.borrow() {
            return;
        }
    }
}

/// Appends into `.part`, by default verifying the byte prefix a `200` that ignored
/// `Range` hands back against what is already on disk.
struct BodyWriter {
    sink: fs::File,
    prefix_reader: Option<fs::File>,
    valid_range: bool,
    total: u64,
    prefix: u64,
    compared: u64,
    received: u64,
    installed: bool,
    since_publish: u64,
}

impl BodyWriter {
    async fn open(
        paths: &AudioPaths,
        valid_range: bool,
        total: u64,
        old_len: u64,
        prefix: u64,
    ) -> Result<Self, TransferError> {
        let sink = fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(paths.part())
            .await?;
        let prefix_reader = if prefix > 0 {
            Some(fs::File::open(paths.part()).await?)
        } else {
            None
        };
        Ok(Self {
            sink,
            prefix_reader,
            valid_range,
            total,
            prefix,
            compared: 0,
            received: if valid_range { old_len } else { 0 },
            installed: false,
            since_publish: 0,
        })
    }

    async fn start(&mut self) -> Result<(), TransferError> {
        if self.valid_range || self.prefix == 0 {
            let retained = if self.valid_range { self.received } else { 0 };
            self.install(retained).await?;
        }
        Ok(())
    }

    async fn install(&mut self, retained: u64) -> Result<(), TransferError> {
        if !self.valid_range {
            self.sink.set_len(retained).await?;
        }
        self.sink.seek(SeekFrom::Start(retained)).await?;
        self.received = retained;
        self.installed = true;
        Ok(())
    }

    /// Returns the value to publish when the 256 KiB progress step was crossed.
    async fn push(&mut self, chunk: &[u8]) -> Result<Option<u64>, TransferError> {
        let mut append_from = 0usize;
        if !self.installed {
            let compare_count = (chunk.len() as u64).min(self.prefix - self.compared) as usize;
            let mut previous = vec![0u8; compare_count];
            let Some(reader) = self.prefix_reader.as_mut() else {
                return Err(TransferError::Protocol("下载半成品校验失败".into()));
            };
            reader.read_exact(&mut previous).await?;
            let equal = previous
                .iter()
                .zip(chunk.iter())
                .take_while(|(left, right)| left == right)
                .count();
            self.compared += equal as u64;
            append_from = equal;
            if equal == compare_count && self.compared < self.prefix {
                return Ok(self.publish(chunk.len()));
            }
            self.prefix_reader = None;
            let compared = self.compared;
            self.install(compared).await?;
            self.prefix = compared;
        }
        let append = chunk.len() - append_from;
        if append as u64 > self.total - self.received {
            return Err(TransferError::Protocol("下载文件超过声明总长度".into()));
        }
        if append > 0 {
            self.sink.write_all(&chunk[append_from..]).await?;
            self.received += append as u64;
        }
        Ok(self.publish(chunk.len()))
    }

    fn publish(&mut self, chunk_len: usize) -> Option<u64> {
        self.since_publish += chunk_len as u64;
        if self.since_publish < PROGRESS_STEP {
            return None;
        }
        self.since_publish = 0;
        Some(if self.installed {
            self.received
        } else {
            self.compared
        })
    }

    /// Flushes durability to the OS cache; the atomic promotion still follows.
    async fn finish(&mut self) -> Result<(), TransferError> {
        self.sink.flush().await?;
        self.sink.sync_data().await?;
        Ok(())
    }

    /// Pause path: keep every received byte, just make sure it reached the file.
    async fn abort(&mut self) {
        let _ = self.sink.flush().await;
    }
}

/// Whether a `206` answer to our own `Range` request is provably the same stream.
#[allow(clippy::too_many_arguments)]
fn range_is_valid(
    use_range: bool,
    status: u16,
    old_len: u64,
    range: Option<ContentRange>,
    content_len: Option<u64>,
    stored: Option<&DownloadIdentity>,
    effective_digest: &str,
    tag_header: Option<&str>,
    tag: Option<&str>,
    encoding: Option<&str>,
) -> bool {
    if !use_range || status != 206 {
        return false;
    }
    let Some(range) = range else {
        return false;
    };
    if range.start != old_len {
        return false;
    }
    if let Some(old) = stored {
        if range.total != old.total {
            return false;
        }
        if old.effective_digest.as_deref() != Some(effective_digest) {
            return false;
        }
        if tag_header.is_some() && tag != old.strong_etag.as_deref() {
            return false;
        }
    }
    if let Some(len) = content_len {
        if len != range.length() {
            return false;
        }
    }
    if let Some(encoding) = encoding {
        if !encoding.eq_ignore_ascii_case("identity") {
            return false;
        }
    }
    true
}

/// Downloads one chapter into `offline_dir`, resuming a verified `.part` when possible.
///
/// Cancellation never deletes `.part`: the writer is flushed and the attempt returns
/// [`TransferError::Cancelled`], so a later attempt resumes from the saved offset.
pub async fn transfer_audio_file(
    params: AudioTransferParams,
    mut cancel: watch::Receiver<bool>,
    mut progress: impl FnMut(TransferProgressEvent) + Send,
) -> Result<AudioTransferResult, TransferError> {
    let source: AudioSource = params.source.clone();
    if !source.valid() {
        return Err(TransferError::Protocol("下载来源或记录无效".into()));
    }
    let paths = AudioPaths::resolve(&params.offline_dir, &params.key).await?;
    let stored = params.stored_identity.clone();
    let mut old_len = paths.part_len().await?;
    let verified = stored
        .as_ref()
        .is_some_and(|old| old.is_compatible(&source, old_len));
    // Only a trusted identity may resume. An orphan `.part` (no journal entry, or one
    // from another stream) has unknown provenance: a `206` answer to our own `Range`
    // would splice those stale bytes onto the new body, and `Content-Range` alone cannot
    // prove the prefix belongs to the current source. Such a part is overwritten from
    // byte 0 by the full `200` response instead.
    let mut can_resume = old_len > 0 && verified;
    let client = build_audio_client_with(params.connect_timeout)?;
    let mut range_rejected = false;
    let mut reset_done = false;

    loop {
        check_cancelled(&cancel)?;
        let use_range = can_resume && !range_rejected && old_len > 0;
        let mut request = client
            .get(source.url.clone())
            .header(ACCEPT_ENCODING, "identity");
        if use_range {
            request = request.header(RANGE, format!("bytes={old_len}-"));
            if let Some(tag) = stored.as_ref().and_then(|old| old.strong_etag.clone()) {
                // Only a strong ETag may gate a resume; weak tags are never replayed.
                request = request.header(IF_RANGE, tag);
            }
        }

        let mut response = tokio::select! {
            biased;
            () = wait_cancelled(&mut cancel) => return Err(TransferError::Cancelled),
            result = tokio::time::timeout(params.read_timeout, request.send()) => match result {
                Err(_) => return Err(TransferError::Timeout),
                Ok(Err(error)) => return Err(map_transport(error)),
                Ok(Ok(response)) => response,
            },
        };
        check_cancelled(&cancel)?;

        let status = response.status().as_u16();
        if status == 403 || status == 410 {
            return Err(TransferError::StaleUrl);
        }
        let effective = response.url().clone();
        let effective_digest = uri_digest(&effective);
        let encoding = header_value(&response, CONTENT_ENCODING);
        let tag_header = header_value(&response, ETAG);
        let tag = strong_tag(tag_header.as_deref());
        let range = header_value(&response, CONTENT_RANGE)
            .as_deref()
            .and_then(parse_content_range);
        let content_len = response.content_length();
        let valid_range = range_is_valid(
            use_range,
            status,
            old_len,
            range,
            content_len,
            stored.as_ref(),
            &effective_digest,
            tag_header.as_deref(),
            tag.as_deref(),
            encoding.as_deref(),
        );

        if use_range && status == 206 && !valid_range {
            // The server answered a different span than we asked for: drop the Range
            // and restart from byte 0 instead of trusting a mismatched body.
            range_rejected = true;
            continue;
        }
        if use_range && status == 416 {
            if reset_done {
                return Err(TransferError::HttpStatus(416));
            }
            // The saved offset is beyond the current stream: discard it and retry once
            // from zero without Range.
            reset_done = true;
            paths.remove_part().await?;
            old_len = 0;
            can_resume = false;
            range_rejected = true;
            progress(TransferProgressEvent::new(0, None));
            continue;
        }
        if status != 200 && !valid_range {
            return Err(TransferError::HttpStatus(status));
        }
        if let Some(encoding) = encoding.as_deref() {
            if !encoding.eq_ignore_ascii_case("identity") {
                return Err(TransferError::Encoding(encoding.to_string()));
            }
        }

        let total = if valid_range {
            range.map(|range| range.total).unwrap_or(0)
        } else {
            content_len.unwrap_or(0)
        };
        if total == 0 {
            // Nothing trustworthy to align byte offsets with; leave `.part` untouched so
            // the next attempt can still resume it.
            return Err(TransferError::Protocol(
                "服务器未提供有效的文件总长度".into(),
            ));
        }
        let allowance = if valid_range {
            range.map(|range| range.length()).unwrap_or(0)
        } else {
            total
        };
        let identity = source.identity(
            total,
            &effective,
            if valid_range {
                tag.clone()
                    .or_else(|| stored.as_ref().and_then(|old| old.strong_etag.clone()))
            } else {
                tag.clone()
            },
        );
        let prefix = if !valid_range && verified {
            old_len.min(total)
        } else {
            0
        };

        let mut writer = BodyWriter::open(&paths, valid_range, total, old_len, prefix).await?;
        writer.start().await?;
        progress(TransferProgressEvent::new(writer.received, Some(total)));

        let mut response_received = 0u64;
        loop {
            if *cancel.borrow() {
                writer.abort().await;
                return Err(TransferError::Cancelled);
            }
            let next = tokio::select! {
                biased;
                () = wait_cancelled(&mut cancel) => None,
                result = tokio::time::timeout(params.read_timeout, response.chunk()) => match result {
                    Err(_) => {
                        writer.abort().await;
                        return Err(TransferError::Timeout);
                    }
                    Ok(Err(error)) => {
                        writer.abort().await;
                        return Err(map_transport(error));
                    }
                    Ok(Ok(chunk)) => Some(chunk),
                },
            };
            let Some(chunk) = next else {
                if *cancel.borrow() {
                    writer.abort().await;
                    return Err(TransferError::Cancelled);
                }
                break;
            };
            let Some(chunk) = chunk else {
                break;
            };
            if chunk.len() as u64 > allowance.saturating_sub(response_received) {
                writer.abort().await;
                return Err(TransferError::Protocol("下载响应超过声明长度".into()));
            }
            response_received += chunk.len() as u64;
            match writer.push(&chunk).await {
                Ok(Some(received)) => {
                    progress(TransferProgressEvent::new(received, Some(total)));
                }
                Ok(None) => {}
                Err(error) => {
                    writer.abort().await;
                    return Err(error);
                }
            }
        }

        check_cancelled(&cancel)?;
        if response_received != allowance || !writer.installed || writer.received != total {
            writer.abort().await;
            return Err(TransferError::Protocol("下载不完整".into()));
        }
        writer.finish().await?;
        drop(writer);
        if paths.part_len().await? != total {
            return Err(TransferError::Protocol("下载文件长度发生变化".into()));
        }
        progress(TransferProgressEvent::new(total, Some(total)));
        if params.promote {
            fs::rename(paths.part(), paths.final_path()).await?;
        }
        return Ok(AudioTransferResult {
            final_path: if params.promote {
                paths.final_path().to_path_buf()
            } else {
                paths.part().to_path_buf()
            },
            bytes: total,
            strong_etag: identity.strong_etag,
            requested_digest: identity
                .requested_digest
                .unwrap_or_else(|| crate::types::uri_digest(&params.source.url)),
            effective_digest: identity
                .effective_digest
                .unwrap_or_else(|| effective_digest.clone()),
        });
    }
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn content_range_parsing_matches_dart() {
        let range = parse_content_range("bytes 10-19/100").expect("range");
        assert_eq!(range.start, 10);
        assert_eq!(range.end, 19);
        assert_eq!(range.total, 100);
        assert_eq!(range.length(), 10);
        assert!(parse_content_range("Bytes  0-0/1").is_some());
        assert!(parse_content_range("bytes 10-19/*").is_none());
        assert!(parse_content_range("bytes 10-19/19").is_none());
        assert!(parse_content_range("bytes 20-19/100").is_none());
        assert!(parse_content_range("items 0-1/2").is_none());
        assert!(parse_content_range("").is_none());
    }

    #[test]
    fn unsafe_key_components_are_rejected_before_io() {
        assert!(DownloadKey::audio("..", "0").is_err());
        assert!(DownloadKey::audio("a/../b", "0").is_err());
    }
}
