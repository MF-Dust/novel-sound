//! Signed upstream requests with device-pool rotation.

use std::sync::Arc;
use std::time::Duration;

use fqapi_crypto::sign::Manager;

use crate::cache::CacheStore;
use crate::device::{Device, DevicePool};
use crate::upstream::http::{HttpTransport, TransportError};

pub const DEFAULT_USER_AGENT: &str = "com.dragon.read/66732 (Linux; U; Android 10; zh_CN; Pixel 4 XL; Build/QD1A.190821.007;tt-ok/3.12.13.4-tiktok)";

/// HTTP codes treated as device-auth failures.
///
/// Only statuses that reject the identity itself. Upstream business codes such
/// as 10001/10002 arrive in a 200 JSON body, never as an HTTP status, so they
/// must not be compared against one here.
fn is_auth_fail_status(status: u16) -> bool {
    matches!(status, 401 | 403)
}

/// Statuses that mean "try again later", not "this device is bad": an
/// overloaded server (429) or a transient server fault (5xx).
fn is_retryable_status(status: u16) -> bool {
    status == 429 || (500..=599).contains(&status)
}

/// Same-device retries for a transient failure (transport error, 429, 5xx).
const TRANSIENT_RETRIES: usize = 2;

/// First same-device backoff. Doubles per retry, capped at [RETRY_AFTER_CAP].
const TRANSIENT_BACKOFF: Duration = Duration::from_millis(200);

/// Upper bound for one retry delay, including a server `Retry-After` hint.
const RETRY_AFTER_CAP: Duration = Duration::from_secs(5);

/// Parses `Retry-After` as delta-seconds. The HTTP-date form is ignored (the
/// upstream always sends seconds) and the result is capped so a hostile or
/// misconfigured value cannot stall a request.
fn parse_retry_after(value: Option<&str>) -> Option<Duration> {
    let secs = value?.trim().parse::<u64>().ok()?;
    Some(Duration::from_secs(secs).min(RETRY_AFTER_CAP))
}

#[derive(Debug, Clone)]
pub enum ClientError {
    /// A definite auth rejection: triggers device replacement.
    DeviceFailed(String),
    /// A transient failure (transport error, 429, 5xx). It says nothing about
    /// the device, so it is retried on the same identity.
    Transient {
        message: String,
        retry_after: Option<Duration>,
    },
    Http(String),
    Other(String),
}

impl ClientError {
    pub fn is_device_failed(&self) -> bool {
        matches!(self, ClientError::DeviceFailed(_))
    }
}

impl std::fmt::Display for ClientError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ClientError::DeviceFailed(m) => write!(f, "device failed: {m}"),
            ClientError::Transient { message, .. } => f.write_str(message),
            ClientError::Http(m) => f.write_str(m),
            ClientError::Other(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for ClientError {}

/// Reuses a specific pooled device (identified by device_id) instead of drawing
/// the next one from the rotation.
#[derive(Debug, Clone)]
pub struct PinnedDevice {
    pub device_id: String,
}

/// One signed upstream call. `body = None` means GET.
#[derive(Debug, Clone, Default)]
pub struct UpstreamRequest {
    pub method: Option<String>,
    pub url: String,
    pub body: Option<Vec<u8>>,
    pub headers: Vec<(String, String)>,
    pub no_sign: bool,
    pub pin: Option<PinnedDevice>,
}

pub struct UpstreamClient {
    http: HttpTransport,
    sign: Manager,
    pool: Arc<DevicePool>,
    max_retries: usize,
    pub cache: CacheStore,
}

impl UpstreamClient {
    pub fn new(pool: Arc<DevicePool>, sign: Manager) -> Result<Self, String> {
        Ok(UpstreamClient {
            http: HttpTransport::new(15)?,
            sign,
            pool,
            max_retries: 3,
            cache: CacheStore::new(),
        })
    }

    pub fn cache(&self) -> &CacheStore {
        &self.cache
    }

    /// Capped variant for JSON/API calls.
    pub async fn do_request_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        self.do_resp(req, Some(body_limit), !req.no_sign).await
    }

    async fn do_resp(
        &self,
        req: &UpstreamRequest,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let target = &req.url;
        let parsed =
            url::Url::parse(target).map_err(|e| ClientError::Other(format!("parse url: {e}")))?;

        let method = match &req.method {
            Some(m) if !m.is_empty() => m.clone(),
            _ => {
                if req.body.is_some() {
                    "POST".to_string()
                } else {
                    "GET".to_string()
                }
            }
        };

        let mut headers: Vec<(String, String)> =
            vec![("User-Agent".to_string(), DEFAULT_USER_AGENT.to_string())];
        for (k, v) in &req.headers {
            headers.retain(|(hk, _)| !hk.eq_ignore_ascii_case(k));
            headers.push((k.clone(), v.clone()));
        }

        let query = parsed.query().unwrap_or("");
        if !req.no_sign {
            let sig = self.sign.generate_headers(query, req.body.as_deref());
            for (k, v) in sig {
                headers.retain(|(hk, _)| !hk.eq_ignore_ascii_case(&k));
                headers.push((k, v));
            }
        }

        let resp = self
            .http
            .request_with_limit(
                &method,
                target,
                &headers,
                req.body.clone(),
                None,
                body_limit,
            )
            .await
            .map_err(|e| match e {
                // A connection reset or read timeout says nothing about the
                // device: retry it on the same identity instead of retiring a
                // pooled device over a network hiccup.
                TransportError::Network(m) => ClientError::Transient {
                    message: m,
                    retry_after: None,
                },
                // A local size limit is not a device fault: retiring the
                // device here would rotate identities over a response that was
                // merely too large.
                TransportError::TooLarge(m) => ClientError::Other(m),
            })?;

        if resp.status != 200 {
            if is_auth_fail_status(resp.status) && auth_is_device_failure {
                return Err(ClientError::DeviceFailed(format!("HTTP {}", resp.status)));
            }
            if is_retryable_status(resp.status) {
                return Err(ClientError::Transient {
                    message: format!("HTTP {}", resp.status),
                    retry_after: parse_retry_after(resp.header("retry-after")),
                });
            }
            return Err(ClientError::Http(format!("HTTP {}", resp.status)));
        }
        Ok((resp.body, resp.headers))
    }

    /// Runs one signed attempt, retrying transient failures (transport error,
    /// 429/5xx) on the same identity with a short backoff. A `Retry-After` hint
    /// is honoured up to [RETRY_AFTER_CAP].
    async fn do_resp_with_transient_retry(
        &self,
        mut request_for_attempt: impl FnMut() -> Result<UpstreamRequest, ClientError>,
        body_limit: Option<usize>,
        auth_is_device_failure: bool,
    ) -> Result<(Vec<u8>, Vec<(String, String)>), ClientError> {
        let mut attempt = 0;
        let mut delay = TRANSIENT_BACKOFF;
        loop {
            let send = async {
                let req = request_for_attempt()?;
                self.do_resp(&req, body_limit, auth_is_device_failure).await
            };
            let result = send.await;
            match result {
                Err(err @ ClientError::Transient { retry_after, .. })
                    if attempt < TRANSIENT_RETRIES =>
                {
                    if !super::budget::retry_pause(retry_after.unwrap_or(delay)).await {
                        return Err(err);
                    }
                    delay = (delay * 2).min(RETRY_AFTER_CAP);
                    attempt += 1;
                }
                result => return result,
            }
        }
    }

    /// Fetches a device, substitutes placeholders, signs, and retries with a
    /// fresh device only on device-class failures (definite auth rejections).
    /// Transient failures stay on the same device and get their own bounded
    /// retry budget.
    pub async fn do_with_device_capped(
        &self,
        req: &UpstreamRequest,
        body_limit: usize,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        self.do_with_device_inner(req, Some(body_limit)).await
    }

    async fn do_with_device_inner(
        &self,
        req: &UpstreamRequest,
        body_limit: Option<usize>,
    ) -> Result<(Vec<u8>, Device), ClientError> {
        let mut last_err: Option<ClientError> = None;
        let mut pin = req.pin.clone();

        for _attempt in 0..self.max_retries {
            let mut next_pin = pin.clone();
            let dev = match &next_pin {
                Some(p) => match self.pool.get_by_id(&p.device_id).await {
                    Ok(d) => d,
                    Err(_) => {
                        // A pin miss (device rotated out) falls back to the
                        // pool rotation on the next attempt.
                        next_pin = None;
                        self.pool
                            .get()
                            .await
                            .map_err(|e| ClientError::Other(format!("get device: {e}")))?
                    }
                },
                None => self
                    .pool
                    .get()
                    .await
                    .map_err(|e| ClientError::Other(format!("get device: {e}")))?,
            };

            let mut attempt = req.clone();
            attempt.url = substitute_device(&req.url, &dev);
            attempt.pin = None;

            match self
                .do_resp_with_transient_retry(|| Ok(attempt.clone()), body_limit, !attempt.no_sign)
                .await
            {
                Ok((data, _)) => return Ok((data, dev)),
                Err(err) => {
                    last_err = Some(err.clone());
                    if err.is_device_failed() {
                        if super::budget::remaining().is_some_and(|left| left.is_zero()) {
                            return Err(err);
                        }
                        let _ = self.pool.replace_failed(&dev.device_id).await;
                        pin = None;
                        if !super::budget::retry_pause(Duration::from_millis(100)).await {
                            return Err(err);
                        }
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(ClientError::Other(format!(
            "device request failed after {} retries: {}",
            self.max_retries,
            last_err.map(|e| e.to_string()).unwrap_or_default()
        )))
    }
}

pub fn substitute_device(raw_url: &str, dev: &Device) -> String {
    // Pools written before `openudid` was tracked have an empty value, so fall
    // back to this device's own id rather than emitting an empty query
    // parameter, which upstream would read as a malformed request.
    let openudid = if dev.openudid.is_empty() {
        &dev.device_id
    } else {
        &dev.openudid
    };
    raw_url
        .replace("{device_id}", &dev.device_id)
        .replace("{install_id}", &dev.install_id)
        .replace("{secret_key}", &dev.secret_key)
        .replace("{cdid}", &dev.cdid)
        .replace("{openudid}", openudid)
}
