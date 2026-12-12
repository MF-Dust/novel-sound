//! `content` endpoint.

use futures::future::BoxFuture;
use serde_json::{Map, Value};

use crate::endpoints::base::{dragon_read_headers, Upstream, UpstreamMode, UpstreamRequestSpec};
use crate::endpoints::dhcontent::fetch_novel_reader_content;
use crate::endpoints::full::get_chapters;
use crate::endpoints::util::json_code_i64;
use crate::endpoints::{Ctx, Params, Server};
use fqapi_reader::html_parser::{parse_chapter_cache_text, parse_chapter_html};
use fqapi_reader::ParsedChapter;
use fqapi_upstream::error::{ApiError, ApiResult};

pub(crate) const CONTENT_FULL_URL: &str = "https://reading.snssdk.com/reading/reader/full/v/";
pub(crate) const CONTENT_BATCH_URL: &str =
    "https://api5-normal-sinfonlineb.fqnovel.com/reading/reader/batch_full/v";

/// Go's `buildContentURL` (full/batch
/// reading API; only the post-processing differs).
pub(crate) fn build_content_url(item_id: &str, api_type: &str) -> String {
    if api_type == "full" {
        format!(
            "{CONTENT_FULL_URL}?aid=1967&app_name=novelapp&channel=0&device_platform=android&device_id={{device_id}}&device_type=Honor10&item_id={item_id}&os_version=0&version_code=66.9"
        )
    } else {
        format!(
            "{CONTENT_BATCH_URL}?aid=1967&app_name=novelapp&channel=0&device_platform=android&device_id={{device_id}}&device_type=Honor10&os_version=0&version_code=66.9&book_id=0&item_ids={item_id}&novel_text_type=1&req_type=1"
        )
    }
}

async fn handle_single(
    ctx: &Ctx,
    item_id: &str,
    api_type: &str,
    book_id_hint: &str,
) -> ApiResult<Value> {
    let up = Upstream::new(ctx.up.clone());
    let (raw, dev) = up
        .raw_with_device(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            raw_url: Some(build_content_url(item_id, api_type)),
            headers: dragon_read_headers(),
            ..Default::default()
        })
        .await?;

    let mut payload: Value = serde_json::from_slice(&raw)
        .map_err(|e| ApiError::Internal(format!("parse upstream json: {e}")))?;
    drop(raw);
    let content = payload
        .get("data")
        .and_then(|d| d.get("content"))
        .and_then(|c| c.as_str())
        .unwrap_or("");
    if content.is_empty() {
        return Ok(payload);
    }

    match fqapi_crypto::crypto::decrypt_upstream(content, &dev.secret_key) {
        Ok(plain) => {
            let text = String::from_utf8_lossy(&plain).into_owned();
            if let Some(data) = payload.get_mut("data").and_then(Value::as_object_mut) {
                data.insert("content".to_string(), Value::String(text));
            }
            Ok(payload)
        }
        Err(err) => {
            let mut book_id = book_id_hint.to_string();
            if book_id.is_empty() {
                book_id = payload
                    .get("data")
                    .and_then(|d| d.get("novel_data"))
                    .and_then(|n| n.get("book_id"))
                    .and_then(|b| b.as_str())
                    .unwrap_or("")
                    .to_string();
            }
            match fallback_single_from_full(ctx, payload, item_id, &book_id).await {
                Ok(v) => Ok(v),
                Err(_) => Err(ApiError::Internal(format!("decrypt content: {err}"))),
            }
        }
    }
}

async fn fallback_single_from_full(
    ctx: &Ctx,
    mut payload: Value,
    item_id: &str,
    book_id: &str,
) -> ApiResult<Value> {
    if book_id.is_empty() {
        return Err(ApiError::Internal(
            "missing book_id for full fallback".to_string(),
        ));
    }
    let full_resp = get_chapters(ctx, book_id, &[item_id.to_string()]).await?;
    let (content, title, ok) = full_item_content(&full_resp, item_id);
    if !ok {
        return Err(ApiError::Internal(
            "full fallback content missing".to_string(),
        ));
    }
    let content = if !title.is_empty() && !content.contains(&title) {
        format!("{title}\n{content}")
    } else {
        content
    };
    if let Some(data) = payload.get_mut("data").and_then(Value::as_object_mut) {
        data.insert("content".to_string(), Value::String(content));
    }
    Ok(payload)
}

/// `fullItemContent`.
pub fn full_item_content(v: &Value, item_id: &str) -> (String, String, bool) {
    let item = match v
        .get("data")
        .and_then(|d| d.get("item_infos"))
        .and_then(|i| i.get(item_id))
    {
        Some(i) => i,
        None => return (String::new(), String::new(), false),
    };
    let content = item
        .get("content")
        .and_then(|c| c.as_str())
        .unwrap_or("")
        .to_string();
    let title = item
        .get("title")
        .and_then(|t| t.as_str())
        .unwrap_or("")
        .to_string();
    let ok = !content.trim().is_empty();
    (content, title, ok)
}

async fn handle_batch(ctx: &Ctx, item_ids: &str) -> ApiResult<Value> {
    let up = Upstream::new(ctx.up.clone());
    let (raw, dev) = up
        .raw_with_device(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            raw_url: Some(build_content_url(item_ids, "batch")),
            headers: dragon_read_headers(),
            ..Default::default()
        })
        .await?;

    let mut root: Value = serde_json::from_slice(&raw)
        .map_err(|e| ApiError::Internal(format!("parse upstream json: {e}")))?;
    if !matches!(
        root.get("data").and_then(|d| d.as_object()),
        Some(d) if !d.is_empty()
    ) {
        return Ok(root);
    }
    // Take the map out of `root` instead of cloning it: every chapter body was
    // copied once only to replace the original immediately afterwards.
    let data = root
        .as_object_mut()
        .and_then(|root_obj| root_obj.get_mut("data"))
        .and_then(|d| d.as_object_mut())
        .expect("data is a non-empty object, checked above");

    let mut out: Map<String, Value> = Map::new();
    for (id, item) in std::mem::take(data) {
        match item {
            Value::Object(mut m) => {
                let enc = m
                    .get("content")
                    .and_then(|c| c.as_str())
                    .unwrap_or("")
                    .to_string();
                if !enc.is_empty() {
                    let plain = fqapi_crypto::crypto::decrypt_upstream(&enc, &dev.secret_key)
                        .map_err(|err| {
                            ApiError::Internal(format!("decrypt content for chapter {id}: {err}"))
                        })?;
                    m.insert(
                        "content".to_string(),
                        Value::from(String::from_utf8_lossy(&plain).into_owned()),
                    );
                }
                out.insert(id, Value::Object(m));
            }
            other => {
                out.insert(id, other);
            }
        }
    }
    if let Some(root_obj) = root.as_object_mut() {
        root_obj.insert("data".to_string(), Value::Object(out));
    }
    Ok(root)
}

fn handle<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let item_ids = params.get_str("item_ids");
        if item_ids.is_empty() {
            return Err(ApiError::BadRequest(
                "missing item_ids parameter".to_string(),
            ));
        }
        let api_type = crate::endpoints::util::default_val(&params.get_str("api_type"), "full");

        let batch = item_ids.contains(',') || api_type == "batch";
        if batch {
            return handle_batch(ctx, &item_ids).await;
        }
        if api_type == "novel" {
            return fetch_novel_reader_content(ctx, &item_ids).await;
        }
        handle_single(ctx, &item_ids, &api_type, &params.get_str("book_id")).await
    })
}

pub fn register(s: &mut Server) {
    s.add_route("content", handle);
}

fn extract_chapter_text_recursive(value: &Value, depth: usize) -> String {
    if depth > 7 || value.is_null() {
        return String::new();
    }
    if let Some(obj) = value.as_object() {
        for key in ["content", "text", "article_content", "body"] {
            if let Some(candidate) = obj.get(key).and_then(Value::as_str) {
                if !candidate.trim().is_empty() {
                    return candidate.to_string();
                }
            }
        }
        for nested in obj.values() {
            let result = extract_chapter_text_recursive(nested, depth + 1);
            if !result.is_empty() {
                return result;
            }
        }
    } else if let Some(arr) = value.as_array() {
        for nested in arr {
            let result = extract_chapter_text_recursive(nested, depth + 1);
            if !result.is_empty() {
                return result;
            }
        }
    }
    String::new()
}

pub(crate) fn parse_novel_chapter_payload(
    payload: &Value,
    base_url: Option<&str>,
) -> Result<ParsedChapter, String> {
    if let Some(code) = json_code_i64(payload, "code") {
        if code != 0 {
            return Err(format!("upstream error: code {code}"));
        }
    }
    let data = payload
        .get("data")
        .and_then(Value::as_object)
        .ok_or_else(|| "图文正文尚未解密".to_string())?;
    if data.get("content_decrypted").and_then(Value::as_bool) != Some(true) {
        return Err("图文正文尚未解密".to_string());
    }
    let html = data
        .get("content")
        .and_then(Value::as_str)
        .ok_or_else(|| "图文正文尚未解密".to_string())?;
    let parsed = parse_chapter_html(html, base_url);
    if parsed.blocks.is_empty() {
        return Err("正文为空".to_string());
    }
    Ok(parsed)
}

pub(crate) fn parse_plain_chapter_payload(payload: &Value) -> Result<ParsedChapter, String> {
    if let Some(code) = json_code_i64(payload, "code") {
        if code != 0 {
            return Err(format!("upstream error: code {code}"));
        }
    }
    let raw_text = extract_chapter_text_recursive(payload, 0);
    if raw_text.trim().is_empty() {
        return Err("正文为空".to_string());
    }
    let normalized = if raw_text.contains('<') {
        parse_chapter_html(&raw_text, None).legacy_text
    } else {
        raw_text
    };
    let parsed = parse_chapter_cache_text(&normalized)?;
    if parsed.blocks.is_empty() {
        return Err("正文为空".to_string());
    }
    Ok(parsed)
}

/// Dispatches `/api/v1/chapters/{item_id}/novel` directly in Rust, falling back
/// to `/api/v1/chapters/{item_id}` (plain-text `full`) if needed, and parses
/// the result into `fqapi_reader::ParsedChapter` without re-serializing JSON.
pub async fn fetch_and_parse_chapter(
    server: &Server,
    item_id: &str,
    base_url: Option<&str>,
) -> Result<ParsedChapter, String> {
    let trimmed = item_id.trim();
    if trimmed.is_empty() || trimmed.contains(',') {
        return Err("missing or invalid item_id parameter".to_string());
    }

    let mut novel_params = Params::new();
    novel_params.set("item_ids", trimmed);
    novel_params.set("api_type", "novel");

    let novel_result = if let Some(handler) = server.handler("content") {
        handler(&server.ctx, &novel_params).await
    } else {
        fetch_novel_reader_content(&server.ctx, trimmed).await
    };

    if let Ok(payload) = novel_result {
        if let Ok(parsed) = parse_novel_chapter_payload(&payload, base_url) {
            return Ok(parsed);
        }
    }

    let mut full_params = Params::new();
    full_params.set("item_ids", trimmed);
    let full_payload = if let Some(handler) = server.handler("content") {
        handler(&server.ctx, &full_params).await
    } else {
        handle_single(&server.ctx, trimmed, "full", "").await
    }
    .map_err(|e| e.message().to_string())?;

    parse_plain_chapter_payload(&full_payload)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn parses_novel_payload_and_rejects_unencrypted() {
        let unencrypted = json!({
            "code": 0,
            "data": { "content": "ciphertext" }
        });
        assert_eq!(
            parse_novel_chapter_payload(&unencrypted, None).unwrap_err(),
            "图文正文尚未解密"
        );

        let decrypted = json!({
            "code": 0,
            "data": {
                "content_decrypted": true,
                "content": "<p idx=\"1\">第一段</p><img src=\"/img/1.png\" width=\"100\" height=\"200\">"
            }
        });
        let parsed =
            parse_novel_chapter_payload(&decrypted, Some("http://127.0.0.1:9999/")).unwrap();
        assert!(parsed.illustrations_checked);
        assert_eq!(parsed.blocks.len(), 2);
        assert_eq!(parsed.blocks[0].text, "第一段");
        assert!(parsed.blocks[1].is_image);
        assert_eq!(parsed.blocks[1].url, "http://127.0.0.1:9999/img/1.png");
    }

    #[test]
    fn parses_plain_fallback_payload() {
        let plain = json!({
            "code": 0,
            "data": {
                "content": "<p>标题</p><p>正文&amp;内容</p>"
            }
        });
        let parsed = parse_plain_chapter_payload(&plain).unwrap();
        assert!(!parsed.illustrations_checked);
        assert_eq!(parsed.blocks.len(), 2);
        assert_eq!(parsed.blocks[0].text, "标题");
        assert_eq!(parsed.blocks[1].text, "正文&内容");
    }
}
