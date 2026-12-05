use super::super::*;

/// P1-9: the download must stream chunk by chunk (never hold the whole
/// file in memory) and enforce the per-file cap, both from an
/// advertised `Content-Length` and from the running byte count.
/// A local TCP server stands in for the upstream host.
async fn serve_once(body: Vec<u8>, advertised: Option<u64>) -> (u16, tokio::task::JoinHandle<()>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind test server");
    let port = listener.local_addr().expect("test server addr").port();
    let handle = tokio::spawn(async move {
        if let Ok((mut socket, _)) = listener.accept().await {
            let mut buf = [0u8; 4096];
            let _ = socket.read(&mut buf).await;
            let header = match advertised {
                Some(len) => {
                    format!("HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: {len}\r\n\r\n")
                }
                None => "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".to_string(),
            };
            let _ = socket.write_all(header.as_bytes()).await;
            let _ = socket.write_all(&body).await;
            let _ = socket.shutdown().await;
        }
    });
    (port, handle)
}

fn ensure_test_crypto_provider() {
    // The streaming client is built with rustls-no-provider, so it
    // needs the process-wide default provider the upstream transport
    // normally installs at startup. Mirror `upstream/http.rs`.
    let _ = rustls::crypto::ring::default_provider().install_default();
}

#[tokio::test]
async fn stream_download_writes_body_without_whole_file_buffer() {
    ensure_test_crypto_provider();
    let body: Vec<u8> = (0..10_000u32).map(|i| (i % 251) as u8).collect();
    let (port, server) = serve_once(body.clone(), Some(body.len() as u64)).await;
    let dir = std::env::temp_dir().join(format!(
        "fqapp-stream-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::create_dir_all(&dir);
    let part = dir.join("ep.mp4.part");
    let url = format!("http://127.0.0.1:{port}/ep.mp4");
    let total = stream_download_to_file(&url, UA_WINDOWS_BROWSER, &part)
        .await
        .expect("stream download");
    assert_eq!(total, body.len() as u64);
    assert_eq!(std::fs::read(&part).expect("read part"), body);
    let _ = server.await;
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn stream_download_rejects_lying_content_length() {
    ensure_test_crypto_provider();
    let body = vec![b'x'; 64];
    let (port, server) = serve_once(body, Some(MAX_VIDEO_DOWNLOAD_BYTES + 1)).await;
    let dir = std::env::temp_dir().join(format!(
        "fqapp-stream-cap-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::create_dir_all(&dir);
    let part = dir.join("ep.mp4.part");
    let url = format!("http://127.0.0.1:{port}/ep.mp4");
    let err = stream_download_to_file(&url, UA_WINDOWS_BROWSER, &part)
        .await
        .expect_err("lying Content-Length must be rejected");
    assert!(err.contains("content-length"), "unexpected error: {err}");
    assert!(
        !part.exists(),
        "no file must be created on precheck failure"
    );
    let _ = server.await;
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test]
async fn stream_download_enforces_cap_from_running_total() {
    ensure_test_crypto_provider();
    // No advertised length: the running byte count must stop the
    // download. A small cap keeps the test fast.
    let body = vec![b'y'; 100];
    let (port, server) = serve_once(body, None).await;
    let dir = std::env::temp_dir().join(format!(
        "fqapp-stream-total-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::create_dir_all(&dir);
    let part = dir.join("ep.mp4.part");
    let url = format!("http://127.0.0.1:{port}/ep.mp4");
    // Exercise the same loop with a small cap via the test-only seam.
    let err = stream_download_to_file_with_cap(&url, UA_WINDOWS_BROWSER, &part, 10)
        .await
        .expect_err("stream past the cap must be rejected");
    assert!(err.contains("exceeds cap"), "unexpected error: {err}");
    let _ = server.await;
    let _ = std::fs::remove_dir_all(&dir);
}
