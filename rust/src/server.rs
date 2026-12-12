//! Loopback HTTP adapter.
//!
//! Serves `/api/v1/*` business routes to the same dispatcher the FFI bridge uses,
//! so there is exactly one business implementation. External readers
//! (Legado book sources, local tooling) use this adapter; there is no
//! built-in Web UI.
//!
//! Binding to 127.0.0.1 alone does not keep web pages out. Every request must
//! name this listener in `Host` (defeats DNS rebinding, which would otherwise
//! let a foreign page read responses) and, when it carries an `Origin`, come
//! from this listener too (defeats cross-site form POSTs to the device-bound
//! write routes, which read their arguments from the query string and so need
//! no CORS preflight). Read routes answer any local client without a
//! capability so external readers (Legado book sources, local tooling) can use
//! them; device-bound writes still require the per-launch capability. See
//! .agents/notes/implemented/bug-fix/2026-10-07-loopback-session.md.

use std::convert::Infallible;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};

use bytes::Bytes;
use fqapi_endpoints::dispatch::{dispatch, request_body_limit, Request};
use fqapi_endpoints::endpoints::Server;
use fqapi_upstream::upstream::budget::HTTP_REQUEST_TIMEOUT;
use http::{header, HeaderMap, HeaderValue, StatusCode};
use http_body_util::{BodyExt, Full};
use hyper::body::Incoming;
use hyper::rt::{Read, ReadBufCursor, Write};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use rand::RngCore;
use serde_json::json;

/// Upper bound for any request body the adapter drains. Only the routes that
/// read a body retain it, under the smaller per-route cap from
/// [`fqapi_endpoints::dispatch::request_body_limit`].
pub const MAX_REQUEST_BODY: usize = 64 * 1024 * 1024;

pub struct LoopbackHandle {
    pub port: u16,
    pub token: String,
    pub task: tokio::task::JoinHandle<()>,
}

/// Which address family the listener accepts connections on.
///
/// `Loopback` is the default and keeps the API private to this device.
/// `Lan` binds every interface so another machine on the same network can
/// reach the read routes; the Host/Origin guard widens with it (see
/// [`is_own_authority`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ListenMode {
    #[default]
    Loopback,
    Lan,
}

#[derive(Clone)]
struct AppState {
    server: Arc<Server>,
    /// The bound port, not the requested one: `serve(_, 0, _)` picks it at bind.
    port: u16,
    token: String,
    mode: ListenMode,
}

struct TokioIo<T>(T);

impl<T: tokio::io::AsyncRead + Unpin> Read for TokioIo<T> {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        mut buf: ReadBufCursor<'_>,
    ) -> Poll<std::io::Result<()>> {
        let n = unsafe {
            let mut tbuf = tokio::io::ReadBuf::uninit(buf.as_mut());
            match Pin::new(&mut self.0).poll_read(cx, &mut tbuf) {
                Poll::Ready(Ok(())) => tbuf.filled().len(),
                Poll::Ready(Err(e)) => return Poll::Ready(Err(e)),
                Poll::Pending => return Poll::Pending,
            }
        };
        unsafe {
            buf.advance(n);
        }
        Poll::Ready(Ok(()))
    }
}

impl<T: tokio::io::AsyncWrite + Unpin> Write for TokioIo<T> {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.0).poll_write(cx, buf)
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.0).poll_shutdown(cx)
    }

    fn is_write_vectored(&self) -> bool {
        self.0.is_write_vectored()
    }

    fn poll_write_vectored(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[std::io::IoSlice<'_>],
    ) -> Poll<std::io::Result<usize>> {
        Pin::new(&mut self.0).poll_write_vectored(cx, bufs)
    }
}

/// Only a busy port warrants trying the next port.
///
/// `ErrorKind::AddrInUse` is what the standard library reports on Unix and on
/// modern Windows; the raw WinSock code 10048 covers older paths that surface
/// `ErrorKind::Other` instead. Any other failure (permission, a bad address,
/// no free descriptor) is a real misconfiguration and must stay visible.
fn is_port_in_use(error: &std::io::Error) -> bool {
    #[cfg(windows)]
    if error.raw_os_error() == Some(10048) {
        return true;
    }
    error.kind() == std::io::ErrorKind::AddrInUse
}

/// Tries the requested port, then successive ports if it is occupied.
async fn bind_with_fallback(
    mut addr: std::net::SocketAddr,
) -> Result<tokio::net::TcpListener, String> {
    let requested = addr;
    loop {
        match tokio::net::TcpListener::bind(addr).await {
            Ok(listener) => {
                if addr != requested {
                    log::warn!("listen {requested} occupied; using {addr}");
                }
                return Ok(listener);
            }
            Err(error) if addr.port() != 0 && is_port_in_use(&error) => {
                let next = addr.port().checked_add(1).ok_or_else(|| {
                    format!(
                        "listen {requested}: all ports through {} are occupied",
                        addr.port()
                    )
                })?;
                addr.set_port(next);
            }
            Err(error) => return Err(format!("listen {addr}: {error}")),
        }
    }
}

pub async fn serve(
    server: Arc<Server>,
    port: u16,
    mode: ListenMode,
) -> Result<LoopbackHandle, String> {
    let host: std::net::IpAddr = match mode {
        ListenMode::Loopback => std::net::Ipv4Addr::LOCALHOST.into(),
        ListenMode::Lan => std::net::Ipv4Addr::UNSPECIFIED.into(),
    };
    let listener = bind_with_fallback(std::net::SocketAddr::new(host, port)).await?;
    let local = listener
        .local_addr()
        .map_err(|e| format!("local addr: {e}"))?;
    let mut entropy = [0u8; 32];
    rand::rngs::OsRng
        .try_fill_bytes(&mut entropy)
        .map_err(|_| "session entropy unavailable")?;
    let token = hex::encode(entropy);
    let state = AppState {
        server,
        port: local.port(),
        token: token.clone(),
        mode,
    };
    let task = tokio::spawn(async move {
        loop {
            let stream = tokio::select! {
                _ = state.server.lifetime.cancelled() => break,
                accepted = listener.accept() => match accepted {
                    Ok((stream, _)) => stream,
                    Err(_) => {
                        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
                        continue;
                    }
                }
            };
            let conn_state = state.clone();
            tokio::spawn(async move {
                let lifetime = conn_state.server.lifetime.clone();
                let service = service_fn(move |req| handler(conn_state.clone(), req));
                let conn = http1::Builder::new().serve_connection(TokioIo(stream), service);
                tokio::pin!(conn);
                tokio::select! {
                    _ = conn.as_mut() => {}
                    _ = lifetime.cancelled() => {
                        conn.as_mut().graceful_shutdown();
                        let _ = conn.await;
                    }
                }
            });
        }
    });
    Ok(LoopbackHandle {
        port: local.port(),
        token,
        task,
    })
}

fn is_loopback_name(host: &str) -> bool {
    host == "127.0.0.1" || host.eq_ignore_ascii_case("localhost")
}

/// `authority` (a `Host` value or the part of an `Origin` after the scheme)
/// names this listener. Hosts compare case-insensitively; the port must be
/// explicit because the listener never runs on 80.
///
/// In `Lan` mode another device addresses this listener by one of the phone's
/// interface addresses, which the core cannot enumerate without holding the
/// list stale across a network change. It therefore accepts any **IP
/// literal** and still refuses every domain name - which is what keeps DNS
/// rebinding out: an attacker page resolves its own domain to this address, but
/// the browser then sends that domain in `Host`, and a name never matches.
fn is_own_authority(authority: &str, port: u16, mode: ListenMode) -> bool {
    let Some((host, p)) = authority.rsplit_once(':') else {
        return false;
    };
    if p.parse::<u16>().ok() != Some(port) {
        return false;
    }
    if is_loopback_name(host) {
        return true;
    }
    mode == ListenMode::Lan && host.parse::<std::net::IpAddr>().is_ok()
}

fn is_own_origin(origin: &str, port: u16, mode: ListenMode) -> bool {
    origin
        .get(..7)
        .filter(|scheme| scheme.eq_ignore_ascii_case("http://"))
        .is_some_and(|_| is_own_authority(&origin[7..], port, mode))
}

/// Refusal reason, or `None` when the request may be dispatched. A missing
/// `Host` is refused (HTTP/1.1 requires it; every real client sends it). A
/// missing `Origin` is allowed: native clients and same-origin GETs omit it.
/// `Origin: null` (sandboxed frames, file pages) is foreign.
fn refusal(headers: &HeaderMap, port: u16, mode: ListenMode) -> Option<&'static str> {
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok());
    if !host.is_some_and(|h| is_own_authority(h, port, mode)) {
        return Some("host not allowed");
    }
    if let Some(origin) = headers.get(header::ORIGIN) {
        if !origin.to_str().is_ok_and(|o| is_own_origin(o, port, mode)) {
            return Some("origin not allowed");
        }
    }
    None
}

fn empty_status_response(status: StatusCode) -> http::Response<Full<Bytes>> {
    let mut response = http::Response::new(Full::new(Bytes::new()));
    *response.status_mut() = status;
    response
}

fn refuse(status: StatusCode, message: &str) -> http::Response<Full<Bytes>> {
    let body =
        serde_json::to_vec(&json!({ "success": false, "error": message })).unwrap_or_default();
    http::Response::builder()
        .status(status)
        .header(
            header::CONTENT_TYPE,
            HeaderValue::from_static("application/json; charset=utf-8"),
        )
        .body(Full::new(Bytes::from(body)))
        .unwrap_or_else(|_| empty_status_response(status))
}

async fn handler(
    state: AppState,
    req: http::Request<Incoming>,
) -> Result<http::Response<Full<Bytes>>, Infallible> {
    use crate::api::{race_dispatch, RaceOutcome};

    let token = state.server.lifetime.child_token();
    // Body collection, dispatch, retries and file setup share this deadline.
    // The returned stream observes shutdown, not a whole-file time limit.
    let response = match race_dispatch(
        &token,
        Some(HTTP_REQUEST_TIMEOUT),
        handle_request(state, req),
    )
    .await
    {
        RaceOutcome::Cancelled => refuse(StatusCode::from_u16(499).unwrap(), "request cancelled"),
        RaceOutcome::TimedOut => refuse(StatusCode::GATEWAY_TIMEOUT, "request deadline exceeded"),
        RaceOutcome::Done(response) => response,
    };
    Ok(response)
}

async fn handle_request(
    state: AppState,
    req: http::Request<Incoming>,
) -> http::Response<Full<Bytes>> {
    // Refuse before touching the body so a foreign page cannot make us read it.
    if let Some(reason) = refusal(req.headers(), state.port, state.mode) {
        return refuse(StatusCode::FORBIDDEN, reason);
    }
    let prefix = format!("/_session/{}", state.token);
    let path = req.uri().path();
    let scoped = path
        .strip_prefix(&prefix)
        .filter(|rest| rest.is_empty() || rest.starts_with('/'));
    let request_path = scoped.unwrap_or(path).to_string();
    let declared = req
        .headers()
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<u64>().ok());
    if declared.is_some_and(|len| len > MAX_REQUEST_BODY as u64) {
        return refuse(StatusCode::PAYLOAD_TOO_LARGE, "request body too large");
    }

    let method = req.method().to_string();
    let uri = req.uri().clone();
    // Only the account routes read a request body; every other route takes
    // its arguments from the URL, so those bodies are drained in bounded
    // frames without being retained.
    let body = match request_body_limit(&request_path) {
        Some(limit) => match read_request_body(req.into_body(), limit).await {
            Ok(body) => body,
            Err(status) => return refuse(status, body_error_message(status)),
        },
        None => {
            if let Err(status) = discard_request_body(req.into_body()).await {
                return refuse(status, body_error_message(status));
            }
            Vec::new()
        }
    };
    let server = state.server;
    let request = Request {
        method,
        path: request_path,
        query: uri.query().unwrap_or("").to_string(),
        body,
    };
    let resp = dispatch(&server, &request).await;

    let status = StatusCode::from_u16(resp.status).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    let mut builder = http::Response::builder()
        .status(status)
        .header(header::REFERRER_POLICY, "no-referrer")
        .header(header::CACHE_CONTROL, "no-store")
        .header(
            header::CONTENT_TYPE,
            HeaderValue::from_str(&resp.content_type)
                .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream")),
        );
    for (name, value) in &resp.headers {
        if let (Ok(n), Ok(v)) = (
            header::HeaderName::from_bytes(name.as_bytes()),
            HeaderValue::from_str(value),
        ) {
            builder = builder.header(n, v);
        }
    }

    builder
        .body(Full::new(Bytes::from(resp.body)))
        .unwrap_or_else(|_| empty_status_response(StatusCode::INTERNAL_SERVER_ERROR))
}

fn body_error_message(status: StatusCode) -> &'static str {
    if status == StatusCode::PAYLOAD_TOO_LARGE {
        "request body too large"
    } else {
        "failed to read request body"
    }
}

/// Reads a request body into memory, refusing once it exceeds `limit`.
async fn read_request_body(mut body: Incoming, limit: usize) -> Result<Vec<u8>, StatusCode> {
    let mut out = Vec::new();
    while let Some(frame) = body.frame().await {
        let frame = frame.map_err(|_| StatusCode::BAD_REQUEST)?;
        if let Ok(data) = frame.into_data() {
            if out.len().saturating_add(data.len()) > limit {
                return Err(StatusCode::PAYLOAD_TOO_LARGE);
            }
            out.extend_from_slice(&data);
        }
    }
    Ok(out)
}

async fn discard_request_body(mut body: Incoming) -> Result<(), StatusCode> {
    let mut consumed = 0usize;
    while let Some(frame) = body.frame().await {
        let frame = frame.map_err(|_| StatusCode::BAD_REQUEST)?;
        if let Ok(data) = frame.into_data() {
            consumed = consumed.saturating_add(data.len());
            if consumed > MAX_REQUEST_BODY {
                return Err(StatusCode::PAYLOAD_TOO_LARGE);
            }
        }
    }
    Ok(())
}
