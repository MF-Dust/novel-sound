//! Comments endpoints. Port of book_reviews.go, idea_list.go,
//! book_comments_legacy.go, comment_replies.go and chapter_summary.go.

use futures::future::BoxFuture;
use serde_json::{json, Value};

use crate::endpoints::base::{
    dragon_read_headers, dragon_read_json_headers, reading724_large_screen_params,
    reading724_params, Upstream, UpstreamMode, UpstreamRequestSpec, HOST_FQNOVEL,
};
use crate::endpoints::util::{clean_item_ids, default_val, int_default, set_param};
use crate::endpoints::{Ctx, Params, Server};
use fqapi_upstream::error::{ApiError, ApiResult};

const BOOK_REVIEWS_PATH: &str = "/novel/commentapi/comment/list/";
const IDEA_LIST_PATH: &str = "/novel/commentapi/idea/list/";
const IDEA_COMMENTS_LEGACY_PATH: &str = "/reading/ugc/idea/comment_list/v";
const COMMENT_REPLIES_PATH: &str = "/novel/commentapi/reply/list/";
const CHAPTER_SUMMARY_PATH: &str = "/reading/reader/item_summary/mget/v";
const COMMENT_USER_CONFIG_GET_PATH: &str = "/novel/commentapi/user_config/get/v1/";
const COMMENT_USER_CONFIG_SET_PATH: &str = "/novel/commentapi/user_config/set/v1/";

const BOOK_COMMENTS_LEGACY_HOST: &str = "https://api3-normal-sinfonlineb.fqnovel.com";
const BOOK_COMMENTS_LEGACY_PATH: &str = "/reading/ugc/novel_comment/book/v/";

/// Go's url.PathEscape (encodePathSegment): the unreserved set plus the
/// reserved bytes 0x24 0x26 0x2B 0x3A 0x3D 0x40 (dollar, ampersand, plus,
/// colon, equals, at) are left verbatim; slash, semicolon, comma, question
/// mark and everything else (including non-ASCII bytes) are percent-encoded
/// with uppercase hex.
fn go_path_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'~'
            | 0x24
            | 0x26
            | 0x2B
            | 0x3A
            | 0x3D
            | 0x40 => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

fn split_csv(value: &str) -> Vec<String> {
    if value.trim().is_empty() {
        return Vec::new();
    }
    value
        .split(',')
        .map(|part| part.trim())
        .filter(|part| !part.is_empty())
        .map(|part| part.to_string())
        .collect()
}

/// The upstream-facing parameter set for a comment list.
struct BookReviewParams {
    book_id: String,
    group_id: String,
    group_type: i64,
    comment_source: i64,
    comment_type: i64,
    server_channel: i64,
    para_index: i64,
    item_version: String,
    insert_ids: Vec<String>,
    item_count: i64,
    count: i64,
    sort: i64,
    fold_type: i64,
    cursor: String,
}

/// bookReviewBody: builds the upstream request body.
fn book_review_body(p: &BookReviewParams) -> ApiResult<Vec<u8>> {
    let mut business = json!({
        "book_id": p.book_id,
        "comment_sort_debug": false,
        "end_offset_time": 0,
        "fold_type": p.fold_type,
        "item_count": p.item_count,
        "item_version": p.item_version,
        "max_item_count": 0,
        "need_danmaku_occlusion_face_data": false,
        "para_index": p.para_index,
        "playlet_item_duration": 0,
        "read_item_count": 0,
        "req_type": 0,
        "start_offset_time": 0,
    });
    if !p.insert_ids.is_empty() {
        business["insert_comment_ids"] = json!(p.insert_ids);
    }
    business["need_count"] = json!(p.cursor.is_empty());

    let mut body = json!({
        "business_param": business,
        "comment_source": p.comment_source,
        "comment_type": p.comment_type,
        "count": p.count,
        "group_id": p.group_id,
        "group_type": p.group_type,
        "server_channel": p.server_channel,
        "sort": p.sort,
    });
    if !p.cursor.is_empty() {
        body["cursor"] = json!(p.cursor);
    }
    serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))
}

/// ideaListBody: builds the upstream request body.
fn idea_list_body(item_id: &str, item_version: &str, comment_source: i64) -> ApiResult<Vec<u8>> {
    let body = json!({
        "comment_source": comment_source,
        "compliance_status": 0,
        "item_id": item_id,
        "item_version": item_version,
        "server_channel": 7,
    });
    serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))
}

/// Extracts the upstream business error code from either lowercase
/// (`code`) or uppercase Thrift-style (`Code` / `BaseResp.StatusCode`) envelopes.
fn upstream_error_code(v: &Value) -> Option<i64> {
    if let Some(c) = value_as_i64(v.get("code")) {
        return Some(c);
    }
    if let Some(c) = value_as_i64(v.get("Code")) {
        return Some(c);
    }
    let base = v.get("BaseResp").or_else(|| v.get("base_resp"))?;
    value_as_i64(base.get("StatusCode").or_else(|| base.get("status_code")))
}

fn value_as_i64(v: Option<&Value>) -> Option<i64> {
    match v? {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

fn legacy_offset(cursor: &str) -> String {
    let trimmed = cursor.trim();
    if trimmed.is_empty() {
        return "0".to_string();
    }
    if let Ok(n) = trimmed.parse::<i64>() {
        return n.max(0).to_string();
    }
    if let Ok(obj) = serde_json::from_str::<Value>(trimmed) {
        if let Some(n) = value_as_i64(obj.get("offset")) {
            return n.max(0).to_string();
        }
    }
    "0".to_string()
}

fn should_fallback_legacy_idea_comments(p: &BookReviewParams, resp: &Value) -> bool {
    p.group_type == 15
        && p.comment_source == 2
        && p.comment_type == 1
        && !p.book_id.is_empty()
        && !p.group_id.is_empty()
        && !p.item_version.is_empty()
        && upstream_error_code(resp) == Some(110001)
}

/// Normalizes `/reading/ugc/idea/comment_list/v` into the
/// `/novel/commentapi/comment/list/` envelope expected by the Flutter shell.
fn normalize_legacy_idea_comments(legacy: &Value) -> Value {
    if upstream_error_code(legacy) != Some(0) {
        return legacy.clone();
    }
    let Some(data) = legacy.get("data").and_then(Value::as_object) else {
        return legacy.clone();
    };
    let Some(comments) = data.get("comments").and_then(Value::as_array) else {
        return legacy.clone();
    };

    let mut data_list = Vec::with_capacity(comments.len());
    for c in comments {
        let Some(cm) = c.as_object() else {
            continue;
        };
        let user = cm.get("user_info").and_then(Value::as_object);
        let user_str = |key: &str| {
            user.and_then(|u| u.get(key))
                .and_then(Value::as_str)
                .unwrap_or("")
        };
        let is_author = user
            .and_then(|u| u.get("is_author"))
            .and_then(Value::as_bool)
            .unwrap_or(false);

        let mut images = Vec::new();
        if let Some(img_data) = cm.get("image_data").and_then(Value::as_array) {
            for img in img_data {
                let url = img
                    .get("web_url")
                    .or_else(|| img.get("expand_web_url"))
                    .or_else(|| img.get("web_uri"))
                    .or_else(|| img.get("url"))
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .trim();
                if !url.is_empty() {
                    images.push(json!({ "web_url": url }));
                }
            }
        }
        if images.is_empty() {
            if let Some(img_urls) = cm.get("image_url").and_then(Value::as_array) {
                for url in img_urls {
                    if let Some(s) = url.as_str().map(str::trim).filter(|s| !s.is_empty()) {
                        images.push(json!({ "web_url": s }));
                    }
                }
            }
        }

        let reply_count = value_as_i64(cm.get("reply_count"))
            .or_else(|| value_as_i64(cm.get("reply_cnt")))
            .unwrap_or(0);
        let has_author_digg = cm
            .get("has_author_digg")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let mut comment_obj = json!({
            "comment_id": cm.get("comment_id").and_then(Value::as_str).unwrap_or(""),
            "common": {
                "content": {
                    "text": cm.get("text").and_then(Value::as_str).unwrap_or(""),
                    "image_data_list": {
                        "image_data": images,
                    },
                },
                "create_timestamp": value_as_i64(cm.get("create_timestamp")).unwrap_or(0),
                "user_info": {
                    "base_info": {
                        "user_name": user_str("user_name"),
                        "user_avatar": user_str("user_avatar"),
                        "expand_user_avatar": user_str("expand_user_avatar"),
                        "user_id_str": cm.get("creator_id").and_then(Value::as_str).unwrap_or(""),
                    },
                    "user_tag": {
                        "is_author": is_author,
                    },
                },
            },
            "stat": {
                "digg_count": value_as_i64(cm.get("digg_count")).unwrap_or(0),
                "reply_count": reply_count,
                "read_duration": value_as_i64(cm.get("read_duration")).unwrap_or(0),
            },
            "user_action": {
                "author_digg_time": if has_author_digg { 1 } else { 0 },
            },
        });
        if let Some(perm) = cm.get("permission_executed_by").and_then(Value::as_i64) {
            comment_obj["permission_executed_by"] = json!(perm);
        }
        data_list.push(json!({ "comment": comment_obj }));
    }

    let total = value_as_i64(data.get("count")).unwrap_or(data_list.len() as i64);
    let has_more = data
        .get("has_more")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let cursor = value_as_i64(data.get("next_offset"))
        .map(|n| n.to_string())
        .unwrap_or_default();

    json!({
        "code": 0,
        "message": "success",
        "data": {
            "common_list_info": {
                "total": total,
                "has_more": has_more,
                "cursor": cursor,
            },
            "data_list": data_list,
        },
    })
}

async fn fetch_legacy_idea_comments(ctx: &Ctx, p: &BookReviewParams) -> ApiResult<Value> {
    let mut query = reading724_params();
    set_param(&mut query, "book_id", &p.book_id);
    set_param(&mut query, "item_id", &p.group_id);
    set_param(&mut query, "item_version", &p.item_version);
    set_param(&mut query, "para_index", p.para_index.to_string());
    set_param(&mut query, "count", p.count.to_string());
    set_param(&mut query, "offset", legacy_offset(&p.cursor));

    let legacy = Upstream::new(ctx.up.clone())
        .json(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            host: HOST_FQNOVEL.to_string(),
            path: IDEA_COMMENTS_LEGACY_PATH.to_string(),
            params: query,
            headers: dragon_read_headers(),
            ..Default::default()
        })
        .await?;
    Ok(normalize_legacy_idea_comments(&legacy))
}

fn handle_book_reviews<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        // A book review is a comment on the book itself, so the container
        // defaults to the book id.
        let group_id = default_val(&params.get_str("group_id"), &book_id);
        if group_id.is_empty() {
            return Err(ApiError::BadRequest(
                "缺少参数: book_id 或 group_id 至少需要一个".to_string(),
            ));
        }

        let review_params = BookReviewParams {
            book_id,
            group_id: group_id.clone(),
            group_type: int_default(&params.get_str("group_type"), 1),
            comment_source: int_default(&params.get_str("comment_source"), 1),
            comment_type: int_default(&params.get_str("comment_type"), 2),
            server_channel: int_default(&params.get_str("server_channel"), 7),
            para_index: int_default(&params.get_str("para_index"), 0),
            item_version: params.get_str("item_version"),
            insert_ids: split_csv(&params.get_str("insert_comment_ids")),
            item_count: int_default(&params.get_str("item_count"), 0),
            count: int_default(&params.get_str("count"), 20),
            sort: int_default(&params.get_str("sort"), 1),
            fold_type: int_default(&params.get_str("fold_type"), 1),
            cursor: params.get_str("cursor"),
        };
        let body = book_review_body(&review_params)?;

        let primary = Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                method: Some("POST".to_string()),
                host: HOST_FQNOVEL.to_string(),
                path: format!("{BOOK_REVIEWS_PATH}{}/v1", go_path_escape(&group_id)),
                params: reading724_params(),
                body: Some(body),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await?;

        if should_fallback_legacy_idea_comments(&review_params, &primary) {
            return match fetch_legacy_idea_comments(ctx, &review_params).await {
                Ok(val) if upstream_error_code(&val) == Some(0) => Ok(val),
                Ok(val) => {
                    log::warn!(
                        "legacy idea comments returned error code={:?}; keeping primary error",
                        upstream_error_code(&val)
                    );
                    Ok(primary)
                }
                Err(err) => {
                    log::warn!("legacy idea comments fallback failed: {err}");
                    Ok(primary)
                }
            };
        }
        Ok(primary)
    })
}

fn handle_idea_list<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let item_id = params.get_str("item_id");
        if item_id.is_empty() {
            return Err(ApiError::BadRequest("缺少item_id参数".to_string()));
        }

        let body = idea_list_body(
            &item_id,
            &params.get_str("item_version"),
            int_default(&params.get_str("comment_source"), 3),
        )?;

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                method: Some("POST".to_string()),
                host: HOST_FQNOVEL.to_string(),
                path: format!("{IDEA_LIST_PATH}{}/v1/", go_path_escape(&item_id)),
                params: reading724_params(),
                body: Some(body),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await
    })
}

fn handle_book_comments_legacy<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        if book_id.is_empty() {
            return Err(ApiError::BadRequest("缺少book_id参数".to_string()));
        }
        let count = default_val(&params.get_str("count"), "10");
        let offset = default_val(&params.get_str("offset"), "0");

        let query: Vec<(String, String)> = vec![
            ("app_name".to_string(), "novelapp".to_string()),
            ("channel".to_string(), "0".to_string()),
            ("book_id".to_string(), book_id),
            ("device_type".to_string(), "Honor10".to_string()),
            ("aid".to_string(), "1967".to_string()),
            ("version_name".to_string(), "5.1.5.32".to_string()),
            ("count".to_string(), count),
            ("os_version".to_string(), "9.3.5".to_string()),
            ("device_platform".to_string(), "android".to_string()),
            ("version_code".to_string(), "515".to_string()),
            ("device_id".to_string(), "{device_id}".to_string()),
            ("offset".to_string(), offset),
        ];

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: BOOK_COMMENTS_LEGACY_HOST.to_string(),
                path: BOOK_COMMENTS_LEGACY_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

fn handle_comment_replies<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let comment_id = params.get_str("comment_id");
        let group_id = params.get_str("group_id");
        let book_id = params.get_str("book_id");
        if comment_id.is_empty() || group_id.is_empty() || book_id.is_empty() {
            return Err(ApiError::BadRequest(
                "缺少参数: comment_id / group_id / book_id 均为必填".to_string(),
            ));
        }

        // 官方 7.0.9.32 抓包（`POST /novel/commentapi/reply/list/{comment_id}/v1`）
        // 记的是书评回复：`comment_source=501`、`comment_type=2`、`group_type=1`、
        // `count=20`，`business_param` 只有 `book_id` 与 `need_count`。
        //
        // 上游按 `(comment_source, comment_type, group_type[, server_channel])`
        // 四元组切分评论数据空间，错任何一个都不会报错：照样 HTTP 200 + `code=0`，
        // 只是 `reply_list` 为空、`comment_list_info.total=0`，界面就把「回复 3」
        // 显示成空白。段评回复需要 `comment_source=503`、`comment_type=1`、
        // `group_type=1`、`server_channel=38`（以及可选的段落上下文）。
        let source = int_default(&params.get_str("comment_source"), 501);
        let comment_type = int_default(&params.get_str("comment_type"), 2);
        let group_type = int_default(&params.get_str("group_type"), 1);
        let mut body = json!({
            "business_param": {
                "book_id": book_id,
                "need_count": true,
            },
            "comment_id": comment_id,
            "comment_source": source,
            "comment_type": comment_type,
            "count": int_default(&params.get_str("count"), 20).clamp(1, 50),
            "group_id": group_id,
            "group_type": group_type,
        });
        if let Ok(channel) = params.get_str("server_channel").trim().parse::<i64>() {
            body["server_channel"] = json!(channel);
        }
        let item_id = params.get_str("item_id");
        if !item_id.is_empty() {
            body["business_param"]["item_id"] = json!(item_id);
        }
        let item_version = params.get_str("item_version");
        if !item_version.is_empty() {
            body["business_param"]["item_version"] = json!(item_version);
        }
        if let Ok(para_index) = params.get_str("para_index").trim().parse::<i64>() {
            body["business_param"]["para_index"] = json!(para_index);
        }
        let cursor = params.get_str("cursor");
        if !cursor.is_empty() {
            body["cursor"] = json!(cursor);
        }
        let body = serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))?;

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: format!("{COMMENT_REPLIES_PATH}{}/v1/", go_path_escape(&comment_id)),
                params: reading724_large_screen_params(),
                body: Some(body),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await
    })
}

fn handle_chapter_summary<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let item_ids = params.get_str("item_ids");
        if item_ids.is_empty() {
            return Err(ApiError::BadRequest("缺少item_ids参数".to_string()));
        }
        // clean whitespace/stray commas
        let item_ids = clean_item_ids(&item_ids);

        // book_id is optional context in the REST route.
        let book_id = params.get_str("book_id");

        let mut query = reading724_params();
        set_param(&mut query, "item_ids", &item_ids);
        set_param(&mut query, "book_id", &book_id);

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: CHAPTER_SUMMARY_PATH.to_string(),
                params: query,
                headers: dragon_read_headers(),
                ..Default::default()
            })
            .await
    })
}

fn handle_comment_user_config<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        if book_id.trim().is_empty() {
            return Err(ApiError::BadRequest(
                "missing book_id parameter".to_string(),
            ));
        }
        let comment_source = int_default(&params.get_str("comment_source"), 1501);
        let body = serde_json::to_vec(&json!({
            "book_id": book_id,
            "comment_source": comment_source,
        }))
        .map_err(|e| ApiError::Internal(e.to_string()))?;

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: COMMENT_USER_CONFIG_GET_PATH.to_string(),
                params: reading724_params(),
                body: Some(body),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await
    })
}

fn handle_comment_user_config_set<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let raw_config = params.get_str("config");
        if raw_config.trim().is_empty() {
            return Err(ApiError::BadRequest("缺少 config 参数".to_string()));
        }
        let parsed: Value = serde_json::from_str(&raw_config)
            .map_err(|e| ApiError::BadRequest(format!("config 不是合法 JSON: {e}")))?;
        if !parsed.is_object() {
            return Err(ApiError::BadRequest("config 必须是 JSON 对象".to_string()));
        }
        let body = serde_json::to_vec(&json!({ "config": parsed }))
            .map_err(|e| ApiError::Internal(e.to_string()))?;

        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                host: HOST_FQNOVEL.to_string(),
                path: COMMENT_USER_CONFIG_SET_PATH.to_string(),
                params: reading724_params(),
                body: Some(body),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("book_reviews", handle_book_reviews);
    s.add_route("idea_list", handle_idea_list);
    s.add_route("book_comments_legacy", handle_book_comments_legacy);
    s.add_route("comment_replies", handle_comment_replies);
    s.add_route("chapter_summary", handle_chapter_summary);
    s.add_route("comment_user_config", handle_comment_user_config);
    s.add_route("comment_user_config_set", handle_comment_user_config_set);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn paragraph_params() -> BookReviewParams {
        BookReviewParams {
            book_id: "7276384138653862966".to_string(),
            group_id: "7276663560427471412".to_string(),
            group_type: 15,
            comment_source: 2,
            comment_type: 1,
            server_channel: 38,
            para_index: 0,
            item_version: "v1".to_string(),
            insert_ids: Vec::new(),
            item_count: 0,
            count: 20,
            sort: 1,
            fold_type: 1,
            cursor: String::new(),
        }
    }

    #[test]
    fn fallback_triggers_only_for_paragraph_110001() {
        let p = paragraph_params();
        let thrift_err = json!({
            "BaseResp": { "StatusCode": 110001, "StatusMessage": "unknown error" },
            "Code": 110001,
            "Message": "未知异常",
        });
        assert!(should_fallback_legacy_idea_comments(&p, &thrift_err));
        assert!(should_fallback_legacy_idea_comments(
            &p,
            &json!({ "code": 110001, "message": "未知异常" })
        ));
        assert!(!should_fallback_legacy_idea_comments(
            &p,
            &json!({ "code": 0, "data": {} })
        ));
        assert!(!should_fallback_legacy_idea_comments(
            &p,
            &json!({ "code": 103001, "message": "bad param" })
        ));

        let mut book_review = p;
        book_review.group_type = 1;
        book_review.comment_source = 1;
        book_review.comment_type = 2;
        assert!(!should_fallback_legacy_idea_comments(
            &book_review,
            &thrift_err
        ));
    }

    #[test]
    fn normalizes_legacy_idea_comments_payload() {
        let legacy = json!({
            "code": 0,
            "data": {
                "count": 80970,
                "has_more": true,
                "next_offset": 20,
                "comments": [
                    {
                        "comment_id": "7570599807827051326",
                        "creator_id": "104957777655",
                        "create_timestamp": 1762671359,
                        "text": "从现在开始每一句话都是伏笔[笑]",
                        "digg_count": 249,
                        "reply_count": 1,
                        "read_duration": 6249,
                        "has_author_digg": true,
                        "image_data": [
                            { "web_uri": "https://example.test/a.jpg", "expand_web_url": "https://example.test/a_big.jpg" }
                        ],
                        "image_url": [
                            "https://example.test/a.jpg",
                            "https://example.test/a_dup.jpg"
                        ],
                        "permission_executed_by": { "3": 0, "4": 0 },
                        "user_info": {
                            "user_name": "间谟",
                            "user_avatar": "https://example.test/u.jpg",
                            "expand_user_avatar": "https://example.test/u_big.jpg",
                            "is_author": true
                        }
                    }
                ]
            }
        });

        let normalized = normalize_legacy_idea_comments(&legacy);
        assert_eq!(normalized["code"], 0);
        assert_eq!(normalized["data"]["common_list_info"]["total"], 80970);
        assert_eq!(normalized["data"]["common_list_info"]["has_more"], true);
        assert_eq!(normalized["data"]["common_list_info"]["cursor"], "20");

        let comment = &normalized["data"]["data_list"][0]["comment"];
        assert_eq!(comment["comment_id"], "7570599807827051326");
        assert_eq!(
            comment["common"]["content"]["text"],
            "从现在开始每一句话都是伏笔[笑]"
        );
        let imgs = comment["common"]["content"]["image_data_list"]["image_data"]
            .as_array()
            .unwrap();
        assert_eq!(imgs.len(), 1);
        assert_eq!(imgs[0]["web_url"], "https://example.test/a_big.jpg");
        assert_eq!(
            comment["common"]["user_info"]["base_info"]["user_name"],
            "间谟"
        );
        assert_eq!(
            comment["common"]["user_info"]["user_tag"]["is_author"],
            true
        );
        assert_eq!(comment["stat"]["digg_count"], 249);
        assert_eq!(comment["stat"]["reply_count"], 1);
        assert_eq!(comment["stat"]["read_duration"], 6249);
        assert_eq!(comment["user_action"]["author_digg_time"], 1);
        assert!(comment.get("permission_executed_by").is_none());
    }

    #[test]
    fn legacy_offset_parses_plain_and_json_cursors() {
        assert_eq!(legacy_offset(""), "0");
        assert_eq!(legacy_offset("20"), "20");
        assert_eq!(legacy_offset(r#"{"offset":40}"#), "40");
        assert_eq!(legacy_offset("-5"), "0");
    }
}
