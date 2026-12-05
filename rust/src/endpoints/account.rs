//! Shared plumbing for the two read-only account adapters
//! (`account_history` / `account_library`).
//!
//! Both routes take a browser cookie in a bounded POST body, pin one pooled
//! device, and issue one signed request on the shared no-redirect transport.
//! The cookie rule, the identity selection, the signed-request envelope and the
//! error envelope live here so the adapters differ only in their resource
//! paths, their parameter bounds and the shape of what they return.

use serde_json::{json, Value};

use crate::device::Device;
use crate::dispatch::{Request, Response};
use crate::endpoints::Ctx;
use crate::sign::Manager;
use crate::upstream::http::RawResponse;

/// Largest upstream body either account route reads.
pub(crate) const RESPONSE_LIMIT: usize = 8 * 1024 * 1024;

/// Longest cookie either route accepts. The cookie is forwarded verbatim, so an
/// oversized one is refused instead of being buffered and sent.
pub(crate) const COOKIE_MAX_LEN: usize = 12 * 1024;

/// The one rejection text both routes use for a missing or unusable login.
pub(crate) const INVALID_SESSION: &str = "未取得有效登录态，请重新在官方页面登录";

const ORIGIN: &str = "https://api5-normal-sinfonlineb.fqnovel.com";

/// A JSON response that must never be cached: every account payload and error
/// goes through here.
pub(crate) fn no_store_json(status: u16, payload: &Value) -> Response {
    let mut response = Response::json(status, payload);
    response
        .headers
        .push(("cache-control".into(), "no-store".into()));
    response
}

/// The shared error envelope `{"success": false, "error": ...}`.
pub(crate) fn failure(status: u16, message: &str) -> Response {
    no_store_json(status, &json!({"success": false, "error": message}))
}

/// Rejects anything both account routes refuse up front: they are `POST`-only,
/// take no query string, and read a bounded body. `None` means the request is
/// acceptable; only the two error texts differ, so they are the arguments.
///
/// The FFI path needs its own limit as well as the loopback adapter's limit.
pub(crate) fn check_request(
    req: &Request,
    method_message: &str,
    shape_message: &str,
) -> Option<Response> {
    if req.method != "POST" {
        let mut response = failure(405, method_message);
        response.headers.push(("allow".into(), "POST".into()));
        return Some(response);
    }
    if req.body.len() > crate::dispatch::ACCOUNT_REQUEST_BODY_LIMIT || !req.query.is_empty() {
        return Some(failure(400, shape_message));
    }
    None
}

/// Whether `cookie` is a browser session cookie worth forwarding at all: the
/// cookie is passed to an account endpoint verbatim, so it must be printable
/// ASCII carrying a non-empty session value.
pub(crate) fn valid_cookie(cookie: &str) -> bool {
    let has_session = cookie.split(';').any(|part| {
        part.trim().split_once('=').is_some_and(|(key, value)| {
            matches!(key, "sessionid" | "sessionid_ss" | "sid_tt") && !value.is_empty()
        })
    });
    !cookie.is_empty()
        && cookie.len() <= COOKIE_MAX_LEN
        && cookie.bytes().all(|b| (0x20..=0x7e).contains(&b))
        && has_session
}

/// Selects the identity an account request runs under. A caller-pinned device
/// is never replaced: a failed pin surfaces as `None` (and the route's own 503)
/// instead of silently rotating to another pooled device under the same account.
pub(crate) async fn select_device(ctx: &Ctx, device_id: Option<&str>) -> Option<Device> {
    match device_id {
        Some(id) if !id.is_empty() => ctx.pool.get_by_id(id).await.ok(),
        _ => ctx.pool.get().await.ok(),
    }
}

/// Builds `{ORIGIN}{path}`. Paths and methods come exclusively from the
/// inspected official RPCs; no caller-provided URL, path or method is accepted.
pub(crate) fn upstream_url(path: &str) -> Option<reqwest::Url> {
    reqwest::Url::parse(&format!("{ORIGIN}{path}")).ok()
}

/// The query every account RPC starts from: the app identity plus the pinned
/// device. Each adapter appends only its resource-specific parameters after it.
pub(crate) fn push_base_query(url: &mut reqwest::Url, device: &Device) {
    url.query_pairs_mut().extend_pairs([
        ("aid", "1967"),
        ("app_name", "novelapp"),
        ("device_platform", "android"),
        ("version_code", "73932"),
        ("version_name", "7.3.9.32"),
        ("device_id", device.device_id.as_str()),
        ("iid", device.install_id.as_str()),
    ]);
}

/// Why a signed account request produced no usable response.
pub(crate) enum RequestFailure {
    /// The shared no-redirect transport could not be created.
    Transport,
    /// The request failed before any response arrived.
    Upstream,
}

/// Issues one signed, cookie-bearing account request.
///
/// Separate no-redirect transport (shared process-wide: never forward an
/// account cookie across a redirect, and never persist cookies or retry against
/// other identities). Rebuilding the TLS client per request was pure overhead,
/// so it is fetched once here.
pub(crate) async fn signed_request(
    url: &reqwest::Url,
    cookie: &str,
    method: &str,
    body: Option<Vec<u8>>,
) -> Result<RawResponse, RequestFailure> {
    let client =
        crate::upstream::http::account_transport().map_err(|_| RequestFailure::Transport)?;
    let mut headers = Manager::new().generate_headers(url.query().unwrap_or(""), body.as_deref());
    headers.push(("Cookie".into(), cookie.to_owned()));
    headers.push((
        "User-Agent".into(),
        crate::upstream::client::DEFAULT_USER_AGENT.into(),
    ));
    let result = match body {
        Some(body) => {
            headers.push((
                "Content-Type".into(),
                "application/json; charset=utf-8".into(),
            ));
            client
                .request_body_bounded(method, url.as_str(), &headers, body, RESPONSE_LIMIT)
                .await
        }
        None => {
            client
                .request_bounded(method, url.as_str(), &headers, RESPONSE_LIMIT)
                .await
        }
    };
    result.map_err(|_| RequestFailure::Upstream)
}
