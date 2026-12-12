//! Upstream request construction shared by all endpoints.

use std::sync::Arc;

use serde_json::Value;

use fqapi_upstream::device::Device;
use fqapi_upstream::error::{ApiError, ApiResult};
use fqapi_upstream::upstream::{ClientError, PinnedDevice, UpstreamClient, UpstreamRequest};

pub const HOST_FQNOVEL: &str = "https://api5-normal-sinfonlineb.fqnovel.com";
pub const HOST_FQNOVELA: &str = "https://api5-normal-sinfonlinea.fqnovel.com";
// 官方 7.0.9.32 抓包里搜索页走 c 域（plan/v、rank_list）；同集群，返回同构。
pub const HOST_FQNOVELC: &str = "https://api5-normal-sinfonlinec.fqnovel.com";
pub const HOST_NOVEL_SNSSDK: &str = "https://novel.snssdk.com";
pub const UA_DRAGON: &str = "com.dragon.read";
pub const UA_ANDROID_BROWSER: &str = "Mozilla/5.0 (Linux; Android 13)";
pub const CONTENT_TYPE_JSON: &str = "application/json; charset=utf-8";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UpstreamMode {
    DeviceSigned,
    Signed,
    NoSign,
}

#[derive(Debug, Clone)]
pub struct UpstreamRequestSpec {
    pub mode: UpstreamMode,
    pub method: Option<String>,
    pub raw_url: Option<String>,
    pub host: String,
    pub path: String,
    pub params: Vec<(String, String)>,
    pub body: Option<Vec<u8>>,
    pub headers: Vec<(String, String)>,
    pub pin_device: String,
}

impl Default for UpstreamRequestSpec {
    fn default() -> Self {
        UpstreamRequestSpec {
            mode: UpstreamMode::Signed,
            method: None,
            raw_url: None,
            host: String::new(),
            path: String::new(),
            params: Vec::new(),
            body: None,
            headers: Vec::new(),
            pin_device: String::new(),
        }
    }
}

pub struct Upstream {
    up: Arc<UpstreamClient>,
}

impl Upstream {
    pub fn new(up: Arc<UpstreamClient>) -> Self {
        Upstream { up }
    }

    fn build(spec: &UpstreamRequestSpec) -> UpstreamRequest {
        let method = match &spec.method {
            Some(m) if !m.is_empty() => Some(m.clone()),
            _ => {
                if spec.body.is_some() {
                    Some("POST".to_string())
                } else {
                    Some("GET".to_string())
                }
            }
        };
        let url = match &spec.raw_url {
            Some(u) if !u.is_empty() => u.clone(),
            _ => crate::endpoints::util::build_upstream_url(&spec.host, &spec.path, &spec.params),
        };
        UpstreamRequest {
            method,
            url,
            body: spec.body.clone(),
            headers: spec.headers.clone(),
            no_sign: spec.mode == UpstreamMode::NoSign,
            pin: if spec.pin_device.is_empty() {
                None
            } else {
                Some(PinnedDevice {
                    device_id: spec.pin_device.clone(),
                })
            },
        }
    }

    pub async fn raw_with_device(
        &self,
        spec: &UpstreamRequestSpec,
    ) -> ApiResult<(Vec<u8>, Device)> {
        let req = Self::build(spec);
        self.up
            .do_with_device_capped(&req, fqapi_upstream::upstream::http::API_BODY_LIMIT_BYTES)
            .await
            .map_err(map_client_error)
    }

    pub async fn raw_with_headers(
        &self,
        spec: &UpstreamRequestSpec,
    ) -> ApiResult<(Vec<u8>, Vec<(String, String)>)> {
        let req = Self::build(spec);
        self.up
            .do_request_capped(&req, fqapi_upstream::upstream::http::API_BODY_LIMIT_BYTES)
            .await
            .map_err(map_client_error)
    }

    pub async fn raw(&self, spec: &UpstreamRequestSpec) -> ApiResult<Vec<u8>> {
        match spec.mode {
            UpstreamMode::DeviceSigned => {
                let (raw, _) = self.raw_with_device(spec).await?;
                Ok(raw)
            }
            UpstreamMode::Signed | UpstreamMode::NoSign => {
                let (raw, _) = self.raw_with_headers(spec).await?;
                Ok(raw)
            }
        }
    }

    pub async fn json(&self, spec: &UpstreamRequestSpec) -> ApiResult<Value> {
        let raw = self.raw(spec).await?;
        crate::endpoints::util::raw_json(&raw)
    }
}

pub(crate) async fn cached_upstream_raw(
    ctx: &crate::endpoints::Ctx,
    cache: &fqapi_upstream::cache::TtlCache<Arc<Vec<u8>>>,
    key: String,
    bypass: bool,
    spec: &UpstreamRequestSpec,
) -> ApiResult<crate::endpoints::EndpointBody> {
    if !bypass {
        if let Some(cached) = cache.get(&key) {
            return Ok(crate::endpoints::EndpointBody::SharedJson(cached));
        }
    }
    let raw = Upstream::new(ctx.up.clone()).raw(spec).await?;
    if crate::endpoints::util::validate_raw_json_cacheable(&raw)? {
        let arc = Arc::new(raw);
        cache.insert(key, arc.clone());
        return Ok(crate::endpoints::EndpointBody::SharedJson(arc));
    }
    Ok(crate::endpoints::EndpointBody::RawJson(raw))
}

pub fn map_client_error(err: ClientError) -> ApiError {
    match err {
        ClientError::DeviceFailed(m) => ApiError::Internal(format!("device failed: {m}")),
        ClientError::Transient { message, .. } => ApiError::Internal(message),
        ClientError::Http(m) => ApiError::Internal(m),
        ClientError::Other(m) => ApiError::Internal(m),
    }
}

pub fn dragon_read_headers() -> Vec<(String, String)> {
    crate::endpoints::util::user_agent_headers(UA_DRAGON)
}

pub fn dragon_read_json_headers() -> Vec<(String, String)> {
    vec![
        ("User-Agent".to_string(), UA_DRAGON.to_string()),
        ("Content-Type".to_string(), CONTENT_TYPE_JSON.to_string()),
    ]
}

/// Go's `reading724Params` (content_util.go): the 7.2.4.32 query bag every
/// reading endpoint starts from. The order is the Go map's literal order and
/// is kept so tests can pin the exact bag; the wire encoding sorts keys.
pub(crate) fn reading724_params() -> Vec<(String, String)> {
    [
        ("iid", "{install_id}"),
        ("device_id", "{device_id}"),
        ("ac", "wifi"),
        ("channel", "xiaomi_1967_64"),
        ("aid", "1967"),
        ("app_name", "novelapp"),
        ("version_code", "72432"),
        ("version_name", "7.2.4.32"),
        ("device_platform", "android"),
        ("os", "android"),
        ("ssmix", "a"),
        ("device_type", "25053RT47C"),
        ("device_brand", "Redmi"),
        ("language", "zh"),
        ("os_api", "36"),
        ("os_version", "16"),
        ("manifest_version_code", "72432"),
        ("resolution", "1280*2620"),
        ("dpi", "520"),
        ("update_version_code", "72432"),
        ("host_abi", "arm64-v8a"),
        ("dragon_device_type", "phone"),
        ("pv_player", "72432"),
        ("compliance_status", "0"),
        ("need_personal_recommend", "1"),
        ("player_so_load", "1"),
        ("is_android_pad_screen", "0"),
        ("rom_version", "miui_V816_OS3.0.9.0.WOLCNXM"),
    ]
    .iter()
    .map(|(k, v)| (k.to_string(), v.to_string()))
    .collect()
}

/// [reading724_params] in [`Params`](crate::endpoints::Params) form, for the
/// handlers that mutate the bag with `Params::set`.
pub(crate) fn reading724_query() -> crate::endpoints::Params {
    crate::endpoints::Params::from_pairs(reading724_params())
}

/// Go's `reading724LargeScreenParams` (content_util.go): same bag with the
/// large-screen resolution.
pub(crate) fn reading724_large_screen_params() -> Vec<(String, String)> {
    let mut params = reading724_params();
    crate::endpoints::util::set_param(&mut params, "resolution", "1280*2772");
    params
}
