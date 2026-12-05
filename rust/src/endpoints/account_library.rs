//! Bounded, read-only account capture. Preserve original response JSON before
//! interpreting shelf membership, chapter order, or progress in the UI.
//!
//! Cookie rules, device selection, the signed request and the error envelope
//! are shared with `account_history`; see [`crate::endpoints::account`].

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, failure as account_failure, no_store_json, push_base_query, select_device,
    signed_request, upstream_url, valid_cookie, RequestFailure, INVALID_SESSION,
};
use crate::endpoints::Ctx;

#[derive(Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
enum Resource {
    History,
    ShelfList,
    ShelfInfo,
    ProgressList,
    ProgressBatch,
    FolderList,
    FolderDetail,
    Topping,
    Tabs,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CaptureRequest {
    cookie: String,
    device_id: Option<String>,
    resource: Resource,
    #[serde(default)]
    offset: u32,
    #[serde(default)]
    book_type: u32,
    #[serde(default)]
    book_ids: Vec<String>,
    folder_id: Option<String>,
}

fn capture_failure(
    resource: Resource,
    device_id: &str,
    upstream_status: u16,
    message: &str,
) -> Response {
    // Keep the selected identity even when the first upstream call fails so
    // the next resource cannot silently select a different pooled device.
    no_store_json(
        200,
        &json!({
            "code": 0,
            "resource": resource,
            "device_id": device_id,
            "upstream_status": upstream_status,
            "payload": null,
            "error": message,
        }),
    )
}

fn numeric_id(value: &str) -> Option<i64> {
    if value.is_empty() || value.len() > 19 || !value.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    value.parse::<i64>().ok().filter(|id| *id > 0)
}

pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    if let Some(response) = check_request(req, "请使用 POST 采集书架数据", "书架采集参数无效或过长")
    {
        return response;
    }
    let input: CaptureRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return account_failure(400, "书架采集参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie) {
        return account_failure(400, INVALID_SESSION);
    }
    if input.offset > 100_000
        || !matches!(input.book_type, 0..=6 | 35)
        || input.book_ids.len() > 50
        || input.book_ids.iter().any(|id| numeric_id(id).is_none())
        || input
            .folder_id
            .as_deref()
            .is_some_and(|id| numeric_id(id).is_none())
        || input
            .device_id
            .as_deref()
            .is_some_and(|id| numeric_id(id).is_none())
        || (matches!(input.resource, Resource::ProgressBatch) && input.book_ids.is_empty())
        || (matches!(input.resource, Resource::FolderDetail) && input.folder_id.is_none())
    {
        return account_failure(400, "书架采集参数超出允许范围");
    }
    // An account capture retains one identity. Failure never silently rotates
    // a caller-pinned device, and cookie-bearing requests do not enter retries.
    let Some(device) = select_device(ctx, input.device_id.as_deref()).await else {
        return account_failure(503, "采集所需设备不可用，请重新开始采集");
    };
    // Paths and methods come exclusively from the inspected official RPCs.
    let (method, path) = match input.resource {
        Resource::History => ("GET", "/reading/bookapi/read_history/list/v1/"),
        Resource::ShelfList => ("GET", "/reading/bookapi/bookshelf/list/v1/"),
        Resource::ShelfInfo => ("GET", "/reading/bookapi/bookshelf/info/v1/"),
        Resource::ProgressList => ("GET", "/reading/bookapi/read_progress/list/v1/"),
        Resource::ProgressBatch => ("POST", "/reading/bookapi/read_progress/get/v1/"),
        Resource::FolderList => ("POST", "/reading/distribution/bookshelf_folder/list/v1/"),
        Resource::FolderDetail => ("POST", "/reading/distribution/bookshelf_folder/detail/v1/"),
        Resource::Topping => ("GET", "/reading/bookapi/bookshelf/topping/get/v1/"),
        Resource::Tabs => ("GET", "/reading/bookapi/bookshelf/tab/v1/"),
    };
    let Some(mut url) = upstream_url(path) else {
        return account_failure(500, "书架采集接口配置无效");
    };
    push_base_query(&mut url, &device);
    let mut body = None;
    match input.resource {
        Resource::History => {
            url.query_pairs_mut().extend_pairs([
                ("book_type", input.book_type.to_string()),
                ("limit", "0".into()),
                ("offset", input.offset.to_string()),
                ("last_min_read_timestamp_ms", "0".into()),
                ("full_field", "true".into()),
                ("is_first_load", "true".into()),
                ("query_soft_deleted", "false".into()),
            ]);
        }
        Resource::ShelfList => {
            url.query_pairs_mut().append_pair("server_time", "0");
        }
        Resource::ProgressList => {
            // Single first page only. Do not claim completeness until each
            // content type's progress timestamp/pagination semantics are known.
            // Match the request model's absent optional type/timestamp fields;
            // use explicit per-type book IDs for complete batch enrichment.
            url.query_pairs_mut().append_pair("limit", "0");
        }
        Resource::ProgressBatch => {
            let ids: Vec<i64> = input
                .book_ids
                .iter()
                .filter_map(|id| numeric_id(id))
                .collect();
            let mut types = serde_json::Map::new();
            types.insert(input.book_type.to_string(), json!(ids));
            body = Some(json!({"book_ids": types}));
        }
        Resource::FolderList => {
            body = Some(json!({
                "offset": input.offset, "count": 50, "preview_items_limit": 50,
                "target_id": "", "has_detail": true
            }));
        }
        Resource::FolderDetail => {
            body = Some(json!({
                "folder_id": input.folder_id.as_deref().and_then(numeric_id),
                "offset": input.offset, "limit": 50, "target_id": "", "has_detail": true
            }));
        }
        Resource::Topping => {
            url.query_pairs_mut().append_pair("min_data_version", "0");
        }
        Resource::Tabs => {
            url.query_pairs_mut().append_pair("session_data", "");
        }
        Resource::ShelfInfo => {}
    }
    let body = match body.map(|value| serde_json::to_vec(&value)).transpose() {
        Ok(body) => body,
        Err(_) => return account_failure(500, "无法构造书架采集请求"),
    };
    // Shared no-redirect transport: a collection run issues many requests and
    // must not rebuild the TLS client for each one.
    let upstream = match signed_request(&url, cookie, method, body).await {
        Ok(upstream) => upstream,
        Err(RequestFailure::Transport) => return account_failure(503, "无法初始化书架采集连接"),
        Err(RequestFailure::Upstream) => {
            return capture_failure(
                input.resource,
                &device.device_id,
                0,
                "无法读取番茄书架数据，请稍后重试",
            );
        }
    };
    // Preserve error JSON too: the archive must distinguish rejected,
    // unsupported, and empty resources without exposing response headers.
    let payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(payload) => payload,
        Err(_) => {
            return capture_failure(
                input.resource,
                &device.device_id,
                upstream.status,
                "番茄书架响应不是受支持的 JSON 数据",
            );
        }
    };
    no_store_json(
        200,
        &json!({
            "code": 0,
            "resource": input.resource,
            "device_id": device.device_id,
            "upstream_status": upstream.status,
            "payload": payload,
        }),
    )
}
