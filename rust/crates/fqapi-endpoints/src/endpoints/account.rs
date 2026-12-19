//! Shared plumbing for the two read-only account adapters
//! (`account_history` / `account_library`).
//!
//! Both routes take a browser cookie in a bounded POST body, pin one pooled
//! device, and issue one signed request on the shared no-redirect transport.
//! The cookie rule, the identity selection, the signed-request envelope and the
//! error envelope live here so the adapters differ only in their resource
//! paths, their parameter bounds and the shape of what they return.

use serde_json::{json, Value};

use fqapi_crypto::sign::Manager;
use fqapi_upstream::device::Device;
use fqapi_upstream::upstream::http::RawResponse;

use crate::dispatch::{Request, Response};
use crate::endpoints::Ctx;

/// Largest upstream body either account route reads.
pub(crate) const RESPONSE_LIMIT: usize = 8 * 1024 * 1024;

/// Longest cookie either route accepts. The cookie is forwarded verbatim, so an
/// oversized one is refused instead of being buffered and sent.
pub(crate) const COOKIE_MAX_LEN: usize = 12 * 1024;

/// The one rejection text both routes use for a missing or unusable login.
pub(crate) const INVALID_SESSION: &str = "未取得有效登录态，请重新在官方页面登录";

const ORIGIN: &str = "https://api5-normal-sinfonlineb.fqnovel.com";

/// Official 7.4.3.32 (`74332`) account User-Agent; kept separate from the
/// anonymous content `DEFAULT_USER_AGENT` so account alignment cannot alter
/// chapter-decryption behavior.
pub(crate) const ACCOUNT_USER_AGENT: &str =
    "com.dragon.read/74332 (Linux; U; Android 10; zh_CN; Pixel 4 XL; Build/QD1A.190821.007;tt-ok/3.12.13.4-tiktok)";

/// Official `TTTokenManager.addRequestHeader` / `account.impl.x.d` headers.
pub(crate) const TOKEN_SDK_VERSION: &str = "2";
pub(crate) const PASSPORT_SDK_VERSION: &str = "5051452";

/// Largest `X-Tt-Token` header accepted from a caller or forwarded upstream.
pub(crate) const TOKEN_MAX_LEN: usize = 4 * 1024;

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
        // 配置了官方设备身份时**优先用它**：账号的书架、分组、余额都挂在这个
        // device 下，池里随机生成的设备只能看到各自那份空数据。
        _ => {
            if let Some(ext) = fqapi_upstream::config::external_device() {
                if let Ok(device) = ctx.pool.get_by_id(&ext.device_id).await {
                    return Some(device);
                }
            }
            ctx.pool.get().await.ok()
        }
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
        // 账号请求的版本号与目标 APK（7.4.3.32 / 74332）对齐：上游对不同
        // 版本可能回不同形状的书架/分组数据，这里不该长期停在 7.3.9.32。
        ("version_code", "74332"),
        ("version_name", "7.4.3.32"),
        ("device_id", device.device_id.as_str()),
        ("iid", device.install_id.as_str()),
    ]);
    // `openudid` 与 `cdid` 也是设备身份的一部分：官方客户端两者都带，而只传
    // `device_id`/`iid` 时上游认不出这是「用户自己的那台设备」，回的是设备
    // 维度的通用数据。这两个值只对配置好的外部设备有意义。
    if !device.openudid.is_empty() {
        url.query_pairs_mut()
            .append_pair("openudid", device.openudid.as_str());
    }
    if !device.cdid.is_empty() {
        url.query_pairs_mut()
            .append_pair("cdid", device.cdid.as_str());
    }
}

/// Why a signed account request produced no usable response.
pub(crate) enum RequestFailure {
    /// The shared no-redirect transport could not be created.
    Transport,
    /// The request failed before any response arrived.
    Upstream,
}

/// 常量：会话 cookie 的键名（网页登录与站内登录都认这几个）。
pub(crate) const SESSION_COOKIE_KEYS: [&str; 3] = ["sessionid", "sessionid_ss", "sid_tt"];

/// 从 `Set-Cookie` 响应头拼出一条可直接回传的 Cookie 头。
///
/// 只保留 `name=value`，丢掉 Path/HttpOnly 等属性；同名键以后出现的值为准
/// （passport 会在续期时重发 `sessionid`）。
pub(crate) fn collect_cookies(headers: &[(String, String)]) -> String {
    let mut pairs: Vec<(String, String)> = Vec::new();
    for (name, value) in headers {
        if !name.eq_ignore_ascii_case("set-cookie") {
            continue;
        }
        let Some((key, rest)) = value.split_once('=') else {
            continue;
        };
        let key = key.trim();
        let Some(value) = rest.split(';').next().map(str::trim) else {
            continue;
        };
        if key.is_empty()
            || value.is_empty()
            || key.len() > 64
            || !key.bytes().all(|b| b.is_ascii_graphic() && b != b'=')
        {
            continue;
        }
        match pairs.iter_mut().find(|(existing, _)| existing == key) {
            Some(slot) => slot.1 = value.to_string(),
            None => pairs.push((key.to_string(), value.to_string())),
        }
    }
    pairs
        .into_iter()
        .map(|(key, value)| format!("{key}={value}"))
        .collect::<Vec<String>>()
        .join("; ")
}

/// Whether `token` is a safe `X-Tt-Token` header value (printable ASCII, bounded).
pub(crate) fn valid_token(token: &str) -> bool {
    !token.is_empty()
        && token.len() <= TOKEN_MAX_LEN
        && token.bytes().all(|b| (0x21..=0x7e).contains(&b))
}

/// Case-insensitive lookup for a single response header (returns the last
/// non-empty value if duplicated).
pub(crate) fn extract_header(headers: &[(String, String)], target: &str) -> String {
    headers
        .iter()
        .rev()
        .find(|(name, value)| name.eq_ignore_ascii_case(target) && !value.trim().is_empty())
        .map(|(_, value)| value.trim().to_string())
        .unwrap_or_default()
}

/// Merges `Set-Cookie` updates into an existing `Cookie` header without
/// dropping keys not refreshed by the current response.
pub(crate) fn merge_cookie_header(existing: &str, headers: &[(String, String)]) -> String {
    let mut pairs: Vec<(String, String)> = Vec::new();
    let mut upsert = |key: &str, value: &str| {
        let key = key.trim();
        let value = value.trim();
        if key.is_empty()
            || value.is_empty()
            || key.len() > 64
            || !key.bytes().all(|b| b.is_ascii_graphic() && b != b'=')
        {
            return;
        }
        match pairs.iter_mut().find(|(existing_k, _)| existing_k == key) {
            Some(slot) => slot.1 = value.to_string(),
            None => pairs.push((key.to_string(), value.to_string())),
        }
    };
    for part in existing.split(';') {
        if let Some((key, value)) = part.trim().split_once('=') {
            upsert(key, value);
        }
    }
    for (name, value) in headers {
        if !name.eq_ignore_ascii_case("set-cookie") {
            continue;
        }
        if let Some((key, rest)) = value.split_once('=') {
            if let Some(val) = rest.split(';').next() {
                upsert(key, val);
            }
        }
    }
    pairs
        .into_iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<String>>()
        .join("; ")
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
    signed_request_with_token(url, cookie, None, method, body).await
}

/// Same as [`signed_request`], additionally attaching `X-Tt-Token` and the
/// official passport/token SDK version headers (`TTTokenManager.addRequestHeader`).
pub(crate) async fn signed_request_with_token(
    url: &reqwest::Url,
    cookie: &str,
    x_tt_token: Option<&str>,
    method: &str,
    body: Option<Vec<u8>>,
) -> Result<RawResponse, RequestFailure> {
    let client = fqapi_upstream::upstream::http::account_transport()
        .map_err(|_| RequestFailure::Transport)?;
    let mut headers = Manager::new().generate_headers(url.query().unwrap_or(""), body.as_deref());
    let token = x_tt_token.map(str::trim).filter(|t| valid_token(t));
    // 只记 cookie 的键名与长度，不记值：用于确认请求真的带上了登录态。
    let cookie_keys: Vec<&str> = cookie
        .split(';')
        .filter_map(|part| part.trim().split_once('=').map(|(k, _)| k))
        .filter(|k| !k.is_empty())
        .collect();
    log::info!(
        "account request {} {} cookie_bytes={} cookie_keys={} has_tt_token={}",
        method,
        url.path(),
        cookie.len(),
        cookie_keys.join(","),
        token.is_some(),
    );
    // 登录请求不带 cookie（还没有登录态）：空串表示不附加 Cookie 头，
    // 传输、上限与错误处理仍与其它账号请求完全一致。
    if !cookie.is_empty() {
        headers.push(("Cookie".into(), cookie.to_owned()));
    }
    if let Some(token) = token {
        headers.push(("X-Tt-Token".into(), token.to_owned()));
    }
    headers.push(("sdk-version".into(), TOKEN_SDK_VERSION.into()));
    headers.push(("passport-sdk-version".into(), PASSPORT_SDK_VERSION.into()));
    headers.push(("User-Agent".into(), ACCOUNT_USER_AGENT.into()));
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

/// Issues a signed `application/x-www-form-urlencoded` POST request matching
/// official ByteDance passport SDK (`com.bytedance.sdk.account.impl.x.c`).
pub(crate) async fn signed_form_request(
    url: &reqwest::Url,
    cookie: &str,
    x_tt_token: Option<&str>,
    form_pairs: &[(String, String)],
) -> Result<RawResponse, RequestFailure> {
    let client = fqapi_upstream::upstream::http::account_transport()
        .map_err(|_| RequestFailure::Transport)?;
    let body = url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(form_pairs.iter().map(|(k, v)| (k.as_str(), v.as_str())))
        .finish()
        .into_bytes();
    let mut headers = Manager::new().generate_headers(url.query().unwrap_or(""), Some(&body));
    let token = x_tt_token.map(str::trim).filter(|t| valid_token(t));
    log::info!(
        "account form POST {} cookie_bytes={} has_tt_token={}",
        url.path(),
        cookie.len(),
        token.is_some(),
    );
    if !cookie.is_empty() {
        headers.push(("Cookie".into(), cookie.to_owned()));
    }
    if let Some(token) = token {
        headers.push(("X-Tt-Token".into(), token.to_owned()));
    }
    headers.push(("sdk-version".into(), TOKEN_SDK_VERSION.into()));
    headers.push(("passport-sdk-version".into(), PASSPORT_SDK_VERSION.into()));
    headers.push(("User-Agent".into(), ACCOUNT_USER_AGENT.into()));
    headers.push((
        "Content-Type".into(),
        "application/x-www-form-urlencoded".into(),
    ));
    client
        .request_body_bounded("POST", url.as_str(), &headers, body, RESPONSE_LIMIT)
        .await
        .map_err(|_| RequestFailure::Upstream)
}
