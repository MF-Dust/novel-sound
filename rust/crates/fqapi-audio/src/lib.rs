//! Resumable, priority-queued offline audio downloads for fqapp.
//!
//! Splits cleanly into three layers:
//! - [`types`]: validated keys, stream identities, transfer parameters, and UI snapshots.
//! - [`transfer`]: single-file HTTP transfer with `Range`/`If-Range` resume and atomic `.part` -> `.m4a` promotion.
//! - [`manager`]: concurrency-limited `(index, seq)` priority queue with pause/resume/discard and retry policy.

pub mod manager;
pub mod playback;
pub mod transfer;
pub mod types;

pub use manager::{
    AudioDownloadManager, AudioDownloadManagerConfig, AudioDownloadRequest, AudioTransferRunner,
    HttpTransferRunner, ProgressSink, TransferFuture, MAX_ATTEMPTS, RETRY_BACKOFF,
    SNAPSHOT_INTERVAL,
};
pub use playback::*;
pub use transfer::{
    build_audio_client, build_audio_client_with, parse_content_range, transfer_audio_file,
    AudioPaths, ContentRange, TransferError, CONNECT_TIMEOUT, READ_TIMEOUT,
};
pub use types::{
    is_retryable_audio_failure, is_safe_key_component, retryable_status, sha256_hex, strong_tag,
    uri_digest, AudioDownloadStatus, AudioDownloadTaskSnapshot, AudioSource, AudioTransferParams,
    AudioTransferResult, DownloadIdentity, DownloadKey, DownloadKeyError, TransferProgressEvent,
    DEFAULT_TONE_ID, MAX_KEY_LEN,
};

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::future::Future;
    use std::path::PathBuf;
    use std::pin::Pin;
    use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};
    use tokio::sync::{watch, Notify};
    use url::Url;

    use super::*;

    static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);

    struct TempDir {
        path: PathBuf,
    }

    impl TempDir {
        fn new(tag: &str) -> Self {
            let nanos = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|elapsed| elapsed.as_nanos())
                .unwrap_or(0);
            let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
            let path = std::env::temp_dir().join(format!(
                "fqapi-audio-{tag}-{}-{seq}-{nanos}",
                std::process::id()
            ));
            std::fs::create_dir_all(&path).expect("create temp dir");
            Self { path }
        }

        fn path(&self) -> &std::path::Path {
            &self.path
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.path);
        }
    }

    fn make_payload(len: usize, seed: u8) -> Vec<u8> {
        (0..len)
            .map(|i| (((i.wrapping_mul(31)).wrapping_add(seed as usize)) & 0xff) as u8)
            .collect()
    }

    #[derive(Debug, Clone)]
    struct RecordedRequest {
        method: String,
        path: String,
        headers: HashMap<String, String>,
    }

    type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;
    type RequestHandler =
        Arc<dyn Fn(RecordedRequest, TcpStream) -> BoxFuture<'static, ()> + Send + Sync>;

    struct MockServer {
        base_url: String,
        requests: Arc<Mutex<Vec<RecordedRequest>>>,
        handle: tokio::task::JoinHandle<()>,
    }

    impl MockServer {
        async fn start(handler: RequestHandler) -> Self {
            let listener = TcpListener::bind("127.0.0.1:0")
                .await
                .expect("bind loopback");
            let addr = listener.local_addr().expect("local addr");
            let requests = Arc::new(Mutex::new(Vec::new()));
            let requests_bg = Arc::clone(&requests);
            let handle = tokio::spawn(async move {
                while let Ok((mut stream, _)) = listener.accept().await {
                    let handler = Arc::clone(&handler);
                    let requests = Arc::clone(&requests_bg);
                    tokio::spawn(async move {
                        let Some(req) = read_http_request(&mut stream).await else {
                            return;
                        };
                        requests.lock().unwrap().push(req.clone());
                        handler(req, stream).await;
                    });
                }
            });
            Self {
                base_url: format!("http://{addr}"),
                requests,
                handle,
            }
        }

        fn url(&self, path: &str) -> Url {
            Url::parse(&format!("{}{}", self.base_url, path)).expect("valid mock url")
        }

        fn recorded(&self) -> Vec<RecordedRequest> {
            self.requests.lock().unwrap().clone()
        }
    }

    impl Drop for MockServer {
        fn drop(&mut self) {
            self.handle.abort();
        }
    }

    async fn read_http_request(stream: &mut TcpStream) -> Option<RecordedRequest> {
        let mut buf = Vec::with_capacity(2048);
        let mut scratch = [0u8; 1024];
        let header_end = loop {
            if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                break pos;
            }
            let n = stream.read(&mut scratch).await.ok()?;
            if n == 0 {
                return None;
            }
            buf.extend_from_slice(&scratch[..n]);
            if buf.len() > 64 * 1024 {
                return None;
            }
        };
        let raw = std::str::from_utf8(&buf[..header_end]).ok()?;
        let mut lines = raw.split("\r\n");
        let request_line = lines.next()?;
        let mut parts = request_line.split_whitespace();
        let method = parts.next()?.to_string();
        let path = parts.next()?.to_string();
        let mut headers = HashMap::new();
        for line in lines {
            if let Some((name, value)) = line.split_once(':') {
                headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
            }
        }
        Some(RecordedRequest {
            method,
            path,
            headers,
        })
    }

    async fn write_http_response(
        stream: &mut TcpStream,
        status: &str,
        extra_headers: &[(&str, String)],
        body: &[u8],
        chunk_size: usize,
    ) {
        let mut head = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\n", body.len());
        for (name, value) in extra_headers {
            head.push_str(&format!("{name}: {value}\r\n"));
        }
        head.push_str("Connection: close\r\n\r\n");
        if stream.write_all(head.as_bytes()).await.is_err() {
            return;
        }
        if chunk_size == 0 || body.is_empty() {
            let _ = stream.write_all(body).await;
        } else {
            for chunk in body.chunks(chunk_size) {
                if stream.write_all(chunk).await.is_err() {
                    return;
                }
                let _ = stream.flush().await;
            }
        }
        let _ = stream.shutdown().await;
    }

    #[tokio::test]
    async fn full_download_promotes_part_atomically() {
        let dir = TempDir::new("full");
        let payload = Arc::new(make_payload(300 * 1024 + 137, 11));
        let server_payload = Arc::clone(&payload);

        let server = MockServer::start(Arc::new(move |_req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                write_http_response(
                    &mut stream,
                    "200 OK",
                    &[("ETag", "\"full-v1\"".to_string())],
                    &body,
                    64 * 1024,
                )
                .await;
            })
        }))
        .await;

        let url = server.url("/chapter_1.m4a");
        let key = DownloadKey::audio_with_default_tone("ch_full").expect("key");
        let source = AudioSource::new(url.clone(), "container_1", "deadbeef");
        let params = AudioTransferParams::new(key.clone(), source, dir.path());

        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let mut events = Vec::new();
        let result = transfer_audio_file(params, cancel_rx, |event| events.push(event))
            .await
            .expect("full download succeeds");

        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve paths");
        assert_eq!(result.final_path, paths.final_path());
        assert_eq!(result.bytes, payload.len() as u64);
        assert_eq!(result.strong_etag.as_deref(), Some("\"full-v1\""));
        assert_eq!(result.effective_digest, uri_digest(&url));

        assert!(paths.final_path().is_file());
        assert!(!paths.part().exists(), ".part must be promoted away");
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);

        assert!(!events.is_empty());
        assert_eq!(events.first().unwrap().received, 0);
        assert_eq!(events.last().unwrap().received, payload.len() as u64);
        assert_eq!(events.last().unwrap().total, Some(payload.len() as u64));
        assert!(
            events.len() >= 3,
            "expected initial, throttled intermediate, and final progress events, got {:?}",
            events
        );

        let recorded = server.recorded();
        assert_eq!(recorded.len(), 1);
        assert_eq!(recorded[0].method, "GET");
        assert_eq!(
            recorded[0]
                .headers
                .get("accept-encoding")
                .map(String::as_str),
            Some("identity")
        );
    }

    #[tokio::test]
    async fn range_resume_206_verifies_content_range_and_if_range() {
        let dir = TempDir::new("resume206");
        let payload = Arc::new(make_payload(4096, 23));
        let prefix_len = 1500usize;

        // 1. Valid 206 resume with matching Content-Range and If-Range ETag.
        let server_payload = Arc::clone(&payload);
        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                if req.path == "/resume.m4a" {
                    let range_hdr = req.headers.get("range").map(String::as_str);
                    let if_range = req.headers.get("if-range").map(String::as_str);
                    assert_eq!(range_hdr, Some("bytes=1500-"));
                    assert_eq!(if_range, Some("\"resume-v1\""));
                    let total = body.len();
                    write_http_response(
                        &mut stream,
                        "206 Partial Content",
                        &[
                            (
                                "Content-Range",
                                format!("bytes {prefix_len}-{}/{total}", total - 1),
                            ),
                            ("ETag", "\"resume-v1\"".to_string()),
                        ],
                        &body[prefix_len..],
                        0,
                    )
                    .await;
                } else if req.headers.contains_key("range") {
                    // Simulate a stale ETag returned alongside 206; client must reject and
                    // restart from byte 0.
                    let total = body.len();
                    write_http_response(
                        &mut stream,
                        "206 Partial Content",
                        &[
                            ("Content-Range", format!("bytes 1000-{}/{total}", total - 1)),
                            ("ETag", "\"changed-v2\"".to_string()),
                        ],
                        &body[1000..],
                        0,
                    )
                    .await;
                } else {
                    write_http_response(
                        &mut stream,
                        "200 OK",
                        &[("ETag", "\"changed-v2\"".to_string())],
                        &body,
                        0,
                    )
                    .await;
                }
            })
        }))
        .await;

        let key = DownloadKey::audio("ch_resume", "tone1").expect("key");
        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve");
        std::fs::write(paths.part(), &payload[..prefix_len]).expect("seed .part");

        let url = server.url("/resume.m4a");
        let source = AudioSource::new(url.clone(), "c_resume", "k_resume");
        let stored = source.identity(
            payload.len() as u64,
            &url,
            strong_tag(Some("\"resume-v1\"")),
        );
        let params = AudioTransferParams::new(key.clone(), source, dir.path())
            .with_stored_identity(Some(stored));
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let result = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect("206 resume succeeds");

        assert_eq!(result.bytes, payload.len() as u64);
        assert_eq!(result.strong_etag.as_deref(), Some("\"resume-v1\""));
        assert!(!paths.part().exists());
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);

        // 2. ETag mismatch on 206 triggers clean fallback to full 200 download.
        let key_mismatch = DownloadKey::audio("ch_mismatch", "tone1").expect("key");
        let paths_mismatch = AudioPaths::resolve(dir.path(), &key_mismatch)
            .await
            .expect("resolve");
        std::fs::write(paths_mismatch.part(), vec![0xaa; 1000]).expect("seed stale .part");

        let mismatch_url = server.url("/mismatch.m4a");
        let mismatch_source = AudioSource::new(mismatch_url.clone(), "c_mis", "k_mis");
        let mismatch_stored = mismatch_source.identity(
            payload.len() as u64,
            &mismatch_url,
            strong_tag(Some("\"old-v1\"")),
        );
        let mismatch_params =
            AudioTransferParams::new(key_mismatch.clone(), mismatch_source, dir.path())
                .with_stored_identity(Some(mismatch_stored));
        let (_cancel_tx2, cancel_rx2) = watch::channel(false);
        let res2 = transfer_audio_file(mismatch_params, cancel_rx2, |_| {})
            .await
            .expect("fallback 200 succeeds");
        assert_eq!(res2.bytes, payload.len() as u64);
        assert_eq!(
            std::fs::read(paths_mismatch.final_path()).unwrap(),
            *payload
        );

        let recorded = server.recorded();
        let mismatch_reqs: Vec<&RecordedRequest> = recorded
            .iter()
            .filter(|r| r.path == "/mismatch.m4a")
            .collect();
        assert_eq!(mismatch_reqs.len(), 2);
        assert_eq!(
            mismatch_reqs[0].headers.get("range").map(String::as_str),
            Some("bytes=1000-")
        );
        assert_eq!(
            mismatch_reqs[0].headers.get("if-range").map(String::as_str),
            Some("\"old-v1\"")
        );
        assert!(!mismatch_reqs[1].headers.contains_key("range"));
    }

    #[tokio::test]
    async fn orphan_part_without_identity_is_overwritten_instead_of_spliced() {
        let dir = TempDir::new("orphan");
        let payload = Arc::new(make_payload(4096, 91));
        let stale_prefix_len = 1000usize;
        let server_payload = Arc::clone(&payload);

        // A changed source answers our resume with the new tail (`DEF`); trusting that
        // 206 simply because it starts at our offset concatenates it onto the stale
        // orphan prefix (`XYZ`).
        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                if let Some(range_hdr) = req.headers.get("range") {
                    assert_eq!(range_hdr, &format!("bytes={stale_prefix_len}-"));
                    let total = body.len();
                    write_http_response(
                        &mut stream,
                        "206 Partial Content",
                        &[
                            (
                                "Content-Range",
                                format!("bytes {stale_prefix_len}-{}/{total}", total - 1),
                            ),
                            ("ETag", "\"orphan-v2\"".to_string()),
                        ],
                        &body[stale_prefix_len..],
                        0,
                    )
                    .await;
                } else {
                    write_http_response(
                        &mut stream,
                        "200 OK",
                        &[("ETag", "\"orphan-v2\"".to_string())],
                        &body,
                        0,
                    )
                    .await;
                }
            })
        }))
        .await;

        let key = DownloadKey::audio("ch_orphan", "tone1").expect("key");
        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve");
        std::fs::write(paths.part(), vec![0xaa; stale_prefix_len]).expect("seed orphan .part");

        let params = AudioTransferParams::new(
            key.clone(),
            AudioSource::new(server.url("/orphan.m4a"), "c_orphan", "k_orphan"),
            dir.path(),
        );
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let result = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect("orphan part is replaced by a full download");

        assert_eq!(result.bytes, payload.len() as u64);
        assert!(!paths.part().exists());
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);

        let recorded = server.recorded();
        assert_eq!(recorded.len(), 1, "an orphan part must not be resumed");
        assert!(
            !recorded[0].headers.contains_key("range"),
            "no Range may be sent without a trusted identity"
        );
    }

    #[tokio::test]
    async fn stale_identity_from_another_source_is_overwritten() {
        let dir = TempDir::new("stale-source");
        let payload = Arc::new(make_payload(4096, 17));
        let server_payload = Arc::clone(&payload);

        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                assert!(
                    !req.headers.contains_key("range"),
                    "a part from another source must not be resumed"
                );
                write_http_response(
                    &mut stream,
                    "200 OK",
                    &[("ETag", "\"stale-v2\"".to_string())],
                    &body,
                    0,
                )
                .await;
            })
        }))
        .await;

        let key = DownloadKey::audio("ch_stale", "tone1").expect("key");
        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve");
        std::fs::write(paths.part(), &payload[..1000]).expect("seed stale .part");

        let url = server.url("/stale.m4a");
        let source = AudioSource::new(url.clone(), "c_stale", "k_stale");
        // The journal identity belongs to a different container: `part_len <= total` and
        // the key match, but the stream is not the one on disk.
        let other = AudioSource::new(url, "c_other", "k_stale").identity(
            payload.len() as u64,
            &server.url("/stale.m4a"),
            strong_tag(Some("\"stale-v2\"")),
        );
        let params = AudioTransferParams::new(key.clone(), source, dir.path())
            .with_stored_identity(Some(other));
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let result = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect("stale part is overwritten");

        assert_eq!(result.bytes, payload.len() as u64);
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);
    }

    #[tokio::test]
    async fn verified_part_survives_a_200_that_ignores_range() {
        let dir = TempDir::new("prefix-verify");
        let payload = Arc::new(make_payload(4096, 37));
        let prefix_len = 1500usize;
        let server_payload = Arc::clone(&payload);

        // The server drops the Range header and replays the whole stream; the client must
        // verify the stored prefix against those bytes before appending the remainder.
        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                let expected = format!("bytes={prefix_len}-");
                assert_eq!(
                    req.headers.get("range").map(String::as_str),
                    Some(expected.as_str())
                );
                write_http_response(
                    &mut stream,
                    "200 OK",
                    &[("ETag", "\"prefix-v1\"".to_string())],
                    &body,
                    0,
                )
                .await;
            })
        }))
        .await;

        let key = DownloadKey::audio("ch_prefix", "tone1").expect("key");
        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve");
        std::fs::write(paths.part(), &payload[..prefix_len]).expect("seed verified .part");

        let url = server.url("/prefix.m4a");
        let source = AudioSource::new(url.clone(), "c_prefix", "k_prefix");
        let stored = source.identity(
            payload.len() as u64,
            &url,
            strong_tag(Some("\"prefix-v1\"")),
        );
        let params = AudioTransferParams::new(key.clone(), source, dir.path())
            .with_stored_identity(Some(stored));
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let result = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect("verified prefix resumes through prefix verification");

        assert_eq!(result.bytes, payload.len() as u64);
        assert!(!paths.part().exists());
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);
    }

    #[tokio::test]
    async fn http_403_stale_url_and_retryable_classification() {
        let dir = TempDir::new("stale403");
        let server = MockServer::start(Arc::new(|req, mut stream| {
            Box::pin(async move {
                let status = match req.path.as_str() {
                    "/403" => "403 Forbidden",
                    "/410" => "410 Gone",
                    _ => "404 Not Found",
                };
                write_http_response(&mut stream, status, &[], &[], 0).await;
            })
        }))
        .await;

        let key = DownloadKey::audio_with_default_tone("ch_403").expect("key");
        let params = AudioTransferParams::new(
            key.clone(),
            AudioSource::new(server.url("/403"), "c403", "k403"),
            dir.path(),
        );
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let err = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect_err("403 must fail with StaleUrl");
        assert!(matches!(err, TransferError::StaleUrl));
        assert_eq!(err.to_string(), "stale-url");
        // StaleUrl renders as "stale-url" so the Dart/Rust classifier marks it retryable
        // (eligible for URL refresh), unlike a plain non-refreshable HTTP 403 error.
        assert!(err.retryable());

        let params_410 = AudioTransferParams::new(
            key.clone(),
            AudioSource::new(server.url("/410"), "c410", "k410"),
            dir.path(),
        );
        let (_cancel_tx2, cancel_rx2) = watch::channel(false);
        let err_410 = transfer_audio_file(params_410, cancel_rx2, |_| {})
            .await
            .expect_err("410 must fail with StaleUrl");
        assert!(matches!(err_410, TransferError::StaleUrl));

        let params_404 = AudioTransferParams::new(
            key,
            AudioSource::new(server.url("/404"), "c404", "k404"),
            dir.path(),
        );
        let (_cancel_tx3, cancel_rx3) = watch::channel(false);
        let err_404 = transfer_audio_file(params_404, cancel_rx3, |_| {})
            .await
            .expect_err("404 must fail with HttpStatus(404)");
        assert!(matches!(err_404, TransferError::HttpStatus(404)));
        assert!(!err_404.retryable());

        assert!(!TransferError::HttpStatus(403).retryable());
        assert!(TransferError::HttpStatus(408).retryable());
        assert!(TransferError::HttpStatus(429).retryable());
        assert!(TransferError::HttpStatus(500).retryable());
        assert!(TransferError::HttpStatus(503).retryable());

        assert!(is_retryable_audio_failure("stale-url"));
        assert!(is_retryable_audio_failure("下载超时"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 408）"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 429）"));
        assert!(is_retryable_audio_failure("下载失败（HTTP 502）"));
        assert!(!is_retryable_audio_failure("下载失败（HTTP 403）"));
        assert!(!is_retryable_audio_failure("下载失败（HTTP 404）"));
        for fixed in [
            "无效的章节或音色",
            "取流结果与章节不匹配",
            "该章没有可下载的音频地址",
            "无效的剧集 ID",
            "该集没有可下载的播放地址",
        ] {
            assert!(!is_retryable_audio_failure(fixed));
        }
    }

    #[tokio::test]
    async fn transport_errors_do_not_expose_the_signed_url() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let port = listener.local_addr().expect("addr").port();
        drop(listener);

        let dir = TempDir::new("redact");
        let key = DownloadKey::audio_with_default_tone("ch_redact").expect("key");
        let url =
            url::Url::parse(&format!("http://127.0.0.1:{port}/a.m4a?sign=topsecret")).expect("url");
        let params = AudioTransferParams::new(key, AudioSource::new(url, "c", "k"), dir.path());
        let (_cancel_tx, cancel_rx) = watch::channel(false);
        let err = transfer_audio_file(params, cancel_rx, |_| {})
            .await
            .expect_err("nothing listens on the port");
        assert!(matches!(err, TransferError::Transport(_)), "{err:?}");
        assert!(!err.to_string().contains("topsecret"), "{err}");
    }

    #[tokio::test]
    async fn mid_stream_cancellation_preserves_part_for_resume() {
        let dir = TempDir::new("cancel");
        let first_half_len = 262_144usize;
        let payload = Arc::new(make_payload(307_200, 57));
        let server_payload = Arc::clone(&payload);

        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let body = Arc::clone(&server_payload);
            Box::pin(async move {
                if let Some(range_hdr) = req.headers.get("range") {
                    assert_eq!(range_hdr, &format!("bytes={first_half_len}-"));
                    assert_eq!(
                        req.headers.get("if-range").map(String::as_str),
                        Some("\"cancel-v1\"")
                    );
                    let total = body.len();
                    write_http_response(
                        &mut stream,
                        "206 Partial Content",
                        &[
                            (
                                "Content-Range",
                                format!("bytes {first_half_len}-{}/{total}", total - 1),
                            ),
                            ("ETag", "\"cancel-v1\"".to_string()),
                        ],
                        &body[first_half_len..],
                        0,
                    )
                    .await;
                } else {
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nETag: \"cancel-v1\"\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    if stream.write_all(head.as_bytes()).await.is_err() {
                        return;
                    }
                    if stream.write_all(&body[..first_half_len]).await.is_err() {
                        return;
                    }
                    let _ = stream.flush().await;
                    // Hold the rest of the stream until the client cancels and drops the socket.
                    let mut drain = [0u8; 64];
                    let _ = tokio::time::timeout(Duration::from_secs(10), stream.read(&mut drain))
                        .await;
                }
            })
        }))
        .await;

        let key = DownloadKey::audio_with_default_tone("ch_cancel").expect("key");
        let url = server.url("/cancel.m4a");
        let source = AudioSource::new(url.clone(), "c_cancel", "k_cancel");
        let params = AudioTransferParams::new(key.clone(), source.clone(), dir.path());

        let (cancel_tx, cancel_rx) = watch::channel(false);
        let err = transfer_audio_file(params, cancel_rx, move |event| {
            if event.received >= first_half_len as u64 {
                let _ = cancel_tx.send(true);
            }
        })
        .await
        .expect_err("mid-stream cancel must return Cancelled");
        assert!(err.is_cancelled());

        let paths = AudioPaths::resolve(dir.path(), &key)
            .await
            .expect("resolve");
        assert!(!paths.final_path().exists());
        assert!(paths.part().is_file(), ".part must survive cancellation");
        let saved = std::fs::read(paths.part()).expect("read .part");
        assert_eq!(saved.len(), first_half_len);
        assert_eq!(saved, payload[..first_half_len]);

        // Resume from the preserved .part and finish the download.
        let stored = source.identity(
            payload.len() as u64,
            &url,
            strong_tag(Some("\"cancel-v1\"")),
        );
        let resume_params =
            AudioTransferParams::new(key, source, dir.path()).with_stored_identity(Some(stored));
        let (_cancel_tx2, cancel_rx2) = watch::channel(false);
        let done = transfer_audio_file(resume_params, cancel_rx2, |_| {})
            .await
            .expect("resume after cancel succeeds");
        assert_eq!(done.bytes, payload.len() as u64);
        assert!(!paths.part().exists());
        assert_eq!(std::fs::read(paths.final_path()).unwrap(), *payload);
    }

    #[tokio::test]
    async fn manager_concurrency_priority_and_pause_resume() {
        struct Gate {
            open: std::sync::atomic::AtomicBool,
            notify: Notify,
        }

        impl Gate {
            fn new() -> Self {
                Self {
                    open: std::sync::atomic::AtomicBool::new(false),
                    notify: Notify::new(),
                }
            }

            async fn wait(&self) {
                loop {
                    if self.open.load(Ordering::Acquire) {
                        return;
                    }
                    self.notify.notified().await;
                }
            }

            fn release(&self) {
                self.open.store(true, Ordering::Release);
                self.notify.notify_waiters();
            }
        }

        struct Tracker {
            active: AtomicUsize,
            max_active: AtomicUsize,
            started_paths: Mutex<Vec<String>>,
            started_notify: Notify,
            gate_b: Gate,
            gate_c: Gate,
            gate_d: Gate,
            gate_e: Gate,
        }

        let dir = TempDir::new("manager");
        let payload_a = Arc::new(make_payload(300 * 1024, 71));
        let payload_small = Arc::new(make_payload(4096, 83));
        let a_prefix_len = 262_144usize;

        let tracker = Arc::new(Tracker {
            active: AtomicUsize::new(0),
            max_active: AtomicUsize::new(0),
            started_paths: Mutex::new(Vec::new()),
            started_notify: Notify::new(),
            gate_b: Gate::new(),
            gate_c: Gate::new(),
            gate_d: Gate::new(),
            gate_e: Gate::new(),
        });

        let tracker_srv = Arc::clone(&tracker);
        let a_body_srv = Arc::clone(&payload_a);
        let small_body_srv = Arc::clone(&payload_small);

        let server = MockServer::start(Arc::new(move |req, mut stream| {
            let tracker = Arc::clone(&tracker_srv);
            let a_body = Arc::clone(&a_body_srv);
            let small_body = Arc::clone(&small_body_srv);
            Box::pin(async move {
                let current = tracker.active.fetch_add(1, Ordering::SeqCst) + 1;
                tracker.max_active.fetch_max(current, Ordering::SeqCst);
                tracker.started_paths.lock().unwrap().push(req.path.clone());
                tracker.started_notify.notify_waiters();

                match req.path.as_str() {
                    "/a.m4a" => {
                        if let Some(range_hdr) = req.headers.get("range") {
                            assert_eq!(range_hdr, &format!("bytes={a_prefix_len}-"));
                            let total = a_body.len();
                            write_http_response(
                                &mut stream,
                                "206 Partial Content",
                                &[(
                                    "Content-Range",
                                    format!("bytes {a_prefix_len}-{}/{total}", total - 1),
                                )],
                                &a_body[a_prefix_len..],
                                0,
                            )
                            .await;
                        } else {
                            let head = format!(
                                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                                a_body.len()
                            );
                            if stream.write_all(head.as_bytes()).await.is_ok()
                                && stream.write_all(&a_body[..a_prefix_len]).await.is_ok()
                            {
                                let _ = stream.flush().await;
                                let mut drain = [0u8; 64];
                                let _ = tokio::time::timeout(
                                    Duration::from_secs(10),
                                    stream.read(&mut drain),
                                )
                                .await;
                            }
                        }
                    }
                    "/b.m4a" => {
                        tracker.gate_b.wait().await;
                        write_http_response(&mut stream, "200 OK", &[], &small_body, 0).await;
                    }
                    "/c.m4a" => {
                        tracker.gate_c.wait().await;
                        write_http_response(&mut stream, "200 OK", &[], &small_body, 0).await;
                    }
                    "/d.m4a" => {
                        tracker.gate_d.wait().await;
                        write_http_response(&mut stream, "200 OK", &[], &small_body, 0).await;
                    }
                    "/e.m4a" => {
                        tracker.gate_e.wait().await;
                        write_http_response(&mut stream, "200 OK", &[], &small_body, 0).await;
                    }
                    other => panic!("unexpected path: {other}"),
                }

                tracker.active.fetch_sub(1, Ordering::SeqCst);
            })
        }))
        .await;

        let config = AudioDownloadManagerConfig {
            snapshot_interval: None,
            ..Default::default()
        };
        let manager = AudioDownloadManager::with_config(dir.path(), config);
        assert_eq!(manager.concurrency(), 2);

        let key_a = DownloadKey::audio_with_default_tone("ch_a").expect("key a");
        let key_b = DownloadKey::audio_with_default_tone("ch_b").expect("key b");
        let key_c = DownloadKey::audio_with_default_tone("ch_c").expect("key c");
        let key_d = DownloadKey::audio_with_default_tone("ch_d").expect("key d");
        let key_e = DownloadKey::audio_with_default_tone("ch_e").expect("key e");

        let make_req = |key: &DownloadKey, path: &str, index: i64| {
            AudioDownloadRequest::new(
                key.clone(),
                path,
                index,
                AudioSource::new(server.url(path), format!("c_{index}"), "k"),
            )
        };

        // Fill both concurrency slots with A and B. A carries the stored identity a
        // publisher records for its part, so its paused `.part` may resume.
        let a_url = server.url("/a.m4a");
        let identity_a = AudioSource::new(a_url.clone(), "c_10", "k").identity(
            payload_a.len() as u64,
            &a_url,
            None,
        );
        manager.enqueue(make_req(&key_a, "/a.m4a", 10).with_stored_identity(Some(identity_a)));
        manager.enqueue(make_req(&key_b, "/b.m4a", 20));

        // Wait until both A and B are active on the server and A wrote >= 270_000 bytes.
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let both_started = tracker.started_paths.lock().unwrap().len() >= 2;
                let a_progressed = manager
                    .snapshot(&key_a)
                    .is_some_and(|s| s.received >= a_prefix_len as u64);
                if both_started && a_progressed {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("A and B occupy both slots");

        // Enqueue C (index 5, seq 3), D (index 1, seq 4), E (index 5, seq 5).
        manager.enqueue(make_req(&key_c, "/c.m4a", 5));
        manager.enqueue(make_req(&key_d, "/d.m4a", 1));
        manager.enqueue(make_req(&key_e, "/e.m4a", 5));
        assert_eq!(tracker.max_active.load(Ordering::SeqCst), 2);
        assert_eq!(
            manager.snapshot(&key_c).unwrap().status,
            AudioDownloadStatus::Waiting
        );
        assert_eq!(
            manager.snapshot(&key_d).unwrap().status,
            AudioDownloadStatus::Waiting
        );
        assert_eq!(
            manager.snapshot(&key_e).unwrap().status,
            AudioDownloadStatus::Waiting
        );

        // Pause A -> frees a slot, so D (smallest index = 1) must start next.
        assert!(manager.pause(&key_a));
        let paused_snap = manager
            .wait_for_status(&key_a, AudioDownloadStatus::Paused, Duration::from_secs(5))
            .await
            .expect("A becomes paused");
        assert!(paused_snap.received >= a_prefix_len as u64);
        let paths_a = AudioPaths::resolve(dir.path(), &key_a).await.unwrap();
        assert!(paths_a.part().is_file());
        assert_eq!(std::fs::read(paths_a.part()).unwrap().len(), a_prefix_len);

        tokio::time::timeout(Duration::from_secs(5), async {
            while tracker.started_paths.lock().unwrap().len() < 3 {
                tracker.started_notify.notified().await;
            }
        })
        .await
        .expect("D starts in freed slot");

        // Release B -> frees a slot, so C (index 5, seq 3) must beat E (index 5, seq 5).
        tracker.gate_b.release();
        manager
            .wait_for_status(
                &key_b,
                AudioDownloadStatus::Completed,
                Duration::from_secs(5),
            )
            .await
            .expect("B completes");
        tokio::time::timeout(Duration::from_secs(5), async {
            while tracker.started_paths.lock().unwrap().len() < 4 {
                tracker.started_notify.notified().await;
            }
        })
        .await
        .expect("C starts next");

        // Release D, C, E so the queue drains.
        tracker.gate_d.release();
        tracker.gate_c.release();
        tracker.gate_e.release();
        tokio::time::timeout(Duration::from_secs(5), async {
            while tracker.started_paths.lock().unwrap().len() < 5 {
                tracker.started_notify.notified().await;
            }
        })
        .await
        .expect("E starts after C");

        // Resume A -> its stored identity lets the transfer resume the `.part` via 206.
        assert!(manager.resume(&key_a));
        tokio::time::timeout(Duration::from_secs(5), manager.wait_idle())
            .await
            .expect("manager becomes idle");

        let a_requests: Vec<RecordedRequest> = server
            .recorded()
            .into_iter()
            .filter(|request| request.path == "/a.m4a")
            .collect();
        assert_eq!(a_requests.len(), 2);
        assert!(!a_requests[0].headers.contains_key("range"));
        let resumed_range = format!("bytes={a_prefix_len}-");
        assert_eq!(
            a_requests[1].headers.get("range").map(String::as_str),
            Some(resumed_range.as_str())
        );

        assert_eq!(tracker.max_active.load(Ordering::SeqCst), 2);
        let started = tracker.started_paths.lock().unwrap().clone();
        assert_eq!(started.len(), 6);
        assert!(started[..2].contains(&"/a.m4a".to_string()));
        assert!(started[..2].contains(&"/b.m4a".to_string()));
        assert_eq!(&started[2..], &["/d.m4a", "/c.m4a", "/e.m4a", "/a.m4a"]);

        for (key, expected) in [
            (&key_a, payload_a.as_slice()),
            (&key_b, payload_small.as_slice()),
            (&key_c, payload_small.as_slice()),
            (&key_d, payload_small.as_slice()),
            (&key_e, payload_small.as_slice()),
        ] {
            let snap = manager.snapshot(key).expect("snapshot");
            assert_eq!(snap.status, AudioDownloadStatus::Completed);
            assert_eq!(snap.received, expected.len() as u64);
            assert_eq!(snap.total, Some(expected.len() as u64));
            assert!(snap.error.is_none());

            let paths = AudioPaths::resolve(dir.path(), key).await.unwrap();
            assert!(!paths.part().exists());
            assert_eq!(std::fs::read(paths.final_path()).unwrap(), expected);
        }
    }

    #[tokio::test]
    async fn rejects_path_traversal_and_symlink_escapes_outside_offline_dir() {
        for (item, tone) in [
            ("..", "0"),
            ("../escape", "0"),
            ("a/b", "0"),
            ("a\\b", "0"),
            ("bad\0id", "0"),
            ("item", "../tone"),
            ("item", ""),
            ("", "0"),
        ] {
            assert!(
                DownloadKey::audio(item, tone).is_err(),
                "expected invalid key for ({item:?}, {tone:?})"
            );
        }

        let root = TempDir::new("escape");
        let offline_dir = root.path().join("offline");
        let outside_dir = root.path().join("outside");
        std::fs::create_dir_all(&offline_dir).unwrap();
        std::fs::create_dir_all(&outside_dir).unwrap();

        let outside_part_target = outside_dir.join("secret.part");
        std::fs::write(&outside_part_target, b"untouched").unwrap();
        let outside_final_target = outside_dir.join("secret.m4a");
        std::fs::write(&outside_final_target, b"untouched-final").unwrap();

        #[cfg(unix)]
        {
            let key_part = DownloadKey::audio("sym_part", "0").unwrap();
            let part_link = offline_dir.join(format!("{}.part", key_part.file_name()));
            std::os::unix::fs::symlink(&outside_part_target, &part_link).unwrap();

            let err_resolve = AudioPaths::resolve(&offline_dir, &key_part)
                .await
                .expect_err("symlinked .part escaping offline_dir must fail");
            assert!(matches!(err_resolve, TransferError::UnsafePath(_)));

            let params = AudioTransferParams::new(
                key_part,
                AudioSource::new(
                    Url::parse("http://127.0.0.1:1/never.m4a").unwrap(),
                    "c1",
                    "k1",
                ),
                &offline_dir,
            );
            let (_cancel_tx, cancel_rx) = watch::channel(false);
            let err_transfer = transfer_audio_file(params, cancel_rx, |_| {})
                .await
                .expect_err("transfer must reject symlinked .part before network IO");
            assert!(matches!(err_transfer, TransferError::UnsafePath(_)));
            assert_eq!(std::fs::read(&outside_part_target).unwrap(), b"untouched");

            let key_final = DownloadKey::audio("sym_final", "0").unwrap();
            let final_link = offline_dir.join(key_final.file_name());
            std::os::unix::fs::symlink(&outside_final_target, &final_link).unwrap();

            let err_final = AudioPaths::resolve(&offline_dir, &key_final)
                .await
                .expect_err("symlinked .m4a escaping offline_dir must fail");
            assert!(matches!(err_final, TransferError::UnsafePath(_)));
            assert_eq!(
                std::fs::read(&outside_final_target).unwrap(),
                b"untouched-final"
            );

            // Even a symlink targeting a path inside offline_dir must be rejected.
            let inner_target = offline_dir.join("inner.bin");
            std::fs::write(&inner_target, b"inner").unwrap();
            let key_inner = DownloadKey::audio("sym_inner", "0").unwrap();
            let inner_link = offline_dir.join(format!("{}.part", key_inner.file_name()));
            std::os::unix::fs::symlink(&inner_target, &inner_link).unwrap();
            let err_inner = AudioPaths::resolve(&offline_dir, &key_inner)
                .await
                .expect_err("any symlink leaf must be rejected");
            assert!(matches!(err_inner, TransferError::UnsafePath(_)));
        }
    }
}
