//! The single request dispatcher shared by the FFI bridge and the loopback
//! HTTP adapter. Port of `router.go` `Server.ServeHTTP`.
//!
//! Architecture decision and consequences:
//! .agents/notes/implemented/architecture/2026-09-23-rust-native-core-migration.md
//!
//! There is exactly one business implementation: Flutter reaches it over
//! flutter_rust_bridge and external HTTP clients (Legado book sources, local
//! tooling) reach it over the loopback adapter.

use serde_json::json;

use crate::endpoints::{router, EndpointBody, Params, Server};
use fqapi_upstream::error::ApiError;

#[derive(Debug, Clone, Default)]
pub struct Request {
    pub method: String,
    pub path: String,
    pub query: String,
    pub body: Vec<u8>,
}

#[derive(Debug, Clone)]
pub struct Response {
    pub status: u16,
    pub content_type: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

const JSON_CT: &str = "application/json; charset=utf-8";

impl Response {
    pub fn json(status: u16, value: &serde_json::Value) -> Self {
        Response {
            status,
            content_type: JSON_CT.to_string(),
            headers: Vec::new(),
            body: serde_json::to_vec(value).unwrap_or_default(),
        }
    }

    pub fn text(status: u16, content_type: impl Into<String>, body: Vec<u8>) -> Self {
        Response {
            status,
            content_type: content_type.into(),
            headers: Vec::new(),
            body,
        }
    }
}

/// Routes whose handler reads the POST body rather than URL/query arguments.
const ACCOUNT_HISTORY_PATH: &str = "/api/v1/account/fanqie/history";
const ACCOUNT_LIBRARY_PATH: &str = "/api/v1/account/fanqie/library";
const ACCOUNT_PROFILE_PATH: &str = "/api/v1/account/fanqie/profile";
const ACCOUNT_COMMENT_PATH: &str = "/api/v1/account/fanqie/comment";
const ACCOUNT_LOGIN_PATH: &str = "/api/v1/account/fanqie/login";

/// Largest body the account routes accept. Both handlers reject anything
/// above this, so the loopback adapter refuses it before buffering.
pub const ACCOUNT_REQUEST_BODY_LIMIT: usize = 16 * 1024;

/// Routes that read the request body. The loopback adapter retains and
/// forwards the body for exactly these paths; every other route ignores
/// bodies, so draining them is enough.
pub fn request_body_limit(path: &str) -> Option<usize> {
    match path {
        ACCOUNT_HISTORY_PATH | ACCOUNT_LIBRARY_PATH | ACCOUNT_PROFILE_PATH
        | ACCOUNT_COMMENT_PATH | ACCOUNT_LOGIN_PATH => Some(ACCOUNT_REQUEST_BODY_LIMIT),
        _ => None,
    }
}

pub async fn dispatch(server: &Server, req: &Request) -> Response {
    let path = req.path.as_str();
    let ctx = &server.ctx;

    // Account credentials belong in a bounded POST body, never in route/query
    // parameters, endpoint error logs, or the anonymous rotating device pool.
    if path == ACCOUNT_HISTORY_PATH {
        return crate::endpoints::account_history::handle(ctx, req).await;
    }
    if path == ACCOUNT_LIBRARY_PATH {
        return crate::endpoints::account_library::handle(ctx, req).await;
    }
    if path == ACCOUNT_PROFILE_PATH {
        return crate::endpoints::account_profile::handle(ctx, req).await;
    }
    if path == ACCOUNT_COMMENT_PATH {
        return crate::endpoints::account_comment::handle(ctx, req).await;
    }
    if path == ACCOUNT_LOGIN_PATH {
        return crate::endpoints::account_login::handle(ctx, req).await;
    }

    if path == "/health" {
        let devices = ctx.pool.count().await;
        return Response::json(200, &json!({ "status": "ok", "devices": devices }));
    }

    let mut params = Params::parse(&req.query);
    let m = match router::match_rest_path(path, &params) {
        Some(m) => m,
        None => {
            if ctx.cfg.anti_crawler.enabled && !ctx.cfg.anti_crawler.redirect_url.is_empty() {
                // A 302 without Location is not a redirect; clients just show
                // the body. The URL stays in the body for the FFI transport,
                // which surfaces status and body only.
                let url = ctx.cfg.anti_crawler.redirect_url.clone();
                let mut response =
                    Response::text(302, "text/plain; charset=utf-8", url.clone().into_bytes());
                response.headers.push(("location".to_string(), url));
                return response;
            }
            return Response::json(
                404,
                &json!({ "success": false, "error": format!("not found: {path}") }),
            );
        }
    };
    params = m.params;

    // Sessions opened by recommend pagination are bound to the device that
    // opened them; pin it so page N+1 does not rotate to a different device.
    let raw_ep = server.raw_handler(m.api);
    let ep = if raw_ep.is_none() {
        server.handler(m.api)
    } else {
        None
    };
    if raw_ep.is_none() && ep.is_none() {
        return Response::json(
            404,
            &json!({ "success": false, "error": format!("unsupported api type: {}", m.api) }),
        );
    }

    if let Some(pin) = router::pin_from_session(&mut params, &ctx.pool).await {
        params.set(crate::endpoints::INTERNAL_DEVICE_PIN_KEY, pin);
    }

    if let Some(raw_ep) = raw_ep {
        return match raw_ep(ctx, &params).await {
            Ok(EndpointBody::SharedJson(arc)) => {
                if ctx.filters.is_noop() {
                    Response::text(200, JSON_CT, (*arc).clone())
                } else if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&arc) {
                    let data = ctx.filters.apply(path, v);
                    Response::json(200, &data)
                } else {
                    Response::text(200, JSON_CT, (*arc).clone())
                }
            }
            Ok(EndpointBody::RawJson(raw)) => {
                if ctx.filters.is_noop() {
                    Response::text(200, JSON_CT, raw)
                } else if let Ok(v) = serde_json::from_slice::<serde_json::Value>(&raw) {
                    let data = ctx.filters.apply(path, v);
                    Response::json(200, &data)
                } else {
                    Response::text(200, JSON_CT, raw)
                }
            }
            Ok(EndpointBody::Json(data)) => {
                let data = ctx.filters.apply(path, data);
                Response::json(200, &data)
            }
            Err(e) => {
                log::warn!("api {} failed: {}", m.api, e.message());
                error_response(&e)
            }
        };
    }

    let ep = ep.expect("checked above");
    match ep(ctx, &params).await {
        Ok(mut data) => {
            data = ctx.filters.apply(path, data);
            Response::json(200, &data)
        }
        Err(e) => {
            // Release builds have no console; this is the only trace a
            // business failure leaves in logcat (tag fqapi_core).
            log::warn!("api {} failed: {}", m.api, e.message());
            error_response(&e)
        }
    }
}

fn error_response(e: &ApiError) -> Response {
    Response::json(
        e.status(),
        &json!({ "success": false, "error": e.message() }),
    )
}
