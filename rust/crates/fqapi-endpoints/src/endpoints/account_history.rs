//! Account history adapter aligned with official 7.4.3.32
//! (`GetReadHistoryRequest` / `GetReadHistoryResponse`).
//!
//! Cookie rules, device selection, the signed request and the error envelope
//! are shared with `account_library`; see [`crate::endpoints::account`].

use serde::Deserialize;
use serde_json::Value;

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, extract_header, failure, no_store_json, push_base_query, select_device,
    signed_request_with_token, upstream_url, valid_cookie, valid_token, RequestFailure,
    INVALID_SESSION, RESPONSE_LIMIT,
};
use crate::endpoints::Ctx;

const HISTORY_PATH: &str = "/reading/bookapi/read_history/list/v1/";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HistoryRequest {
    cookie: String,
    offset: u32,
    last_min_read_timestamp_ms: u64,
    is_first_load: bool,
    device_id: Option<String>,
    #[serde(default)]
    book_type: u32,
    #[serde(default = "default_full_field")]
    full_field: bool,
    #[serde(default)]
    x_tt_token: String,
}

fn default_full_field() -> bool {
    true
}

pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    if let Some(response) = check_request(req, "请使用 POST 读取历史", "历史读取参数无效或过长")
    {
        return response;
    }
    let input: HistoryRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "历史读取参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie)
        || input.offset > 100_000
        || !matches!(input.book_type, 0..=6 | 35)
        || input.last_min_read_timestamp_ms > 8_640_000_000_000_000
        || (!input.x_tt_token.is_empty() && !valid_token(input.x_tt_token.trim()))
    {
        return failure(400, INVALID_SESSION);
    }
    let Some(device) = select_device(ctx, input.device_id.as_deref()).await else {
        return failure(503, "读取历史所需设备不可用，请重新开始导入");
    };
    let Some(mut url) = upstream_url(HISTORY_PATH) else {
        return failure(500, "历史接口配置无效");
    };
    push_base_query(&mut url, &device);
    url.query_pairs_mut().extend_pairs([
        ("book_type", input.book_type.to_string()),
        ("limit", "0".into()),
        ("offset", input.offset.to_string()),
        (
            "last_min_read_timestamp_ms",
            input.last_min_read_timestamp_ms.to_string(),
        ),
        (
            "full_field",
            if input.full_field { "true" } else { "false" }.into(),
        ),
        (
            "is_first_load",
            if input.is_first_load { "true" } else { "false" }.into(),
        ),
        ("query_soft_deleted", "false".into()),
    ]);
    let req_token = {
        let t = input.x_tt_token.trim();
        if t.is_empty() {
            None
        } else {
            Some(t)
        }
    };
    let upstream = match signed_request_with_token(&url, cookie, req_token, "GET", None).await {
        Ok(response) => response,
        Err(RequestFailure::Transport) => return failure(503, "无法初始化历史读取连接"),
        Err(RequestFailure::Upstream) => return failure(502, "无法连接番茄历史接口，请稍后重试"),
    };
    if upstream.status != 200 {
        return failure(502, "番茄未接受历史读取请求，网页登录态可能不兼容 App 接口");
    }
    if upstream.body.len() > RESPONSE_LIMIT {
        return failure(502, "番茄历史响应过大，已停止读取");
    }
    let next_token = extract_header(&upstream.headers, "x-tt-token");
    let mut payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(Value::Object(payload)) => Value::Object(payload),
        _ => return failure(502, "番茄历史响应格式不受支持"),
    };
    if payload.get("code").and_then(Value::as_i64) != Some(0) {
        return failure(
            401,
            "读取历史未获授权，请重新登录；网页账号可能无法读取 App 历史",
        );
    }
    if !payload
        .pointer("/data/data_list")
        .is_some_and(Value::is_array)
    {
        return failure(502, "响应未包含历史列表，未将其当作空历史导入");
    }
    payload["_fqapp_device_id"] = Value::String(device.device_id);
    if !next_token.is_empty() {
        payload["_fqapp_x_tt_token"] = Value::String(next_token);
    }
    no_store_json(200, &payload)
}
