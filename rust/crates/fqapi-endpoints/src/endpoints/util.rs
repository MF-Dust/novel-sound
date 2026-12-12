//! Shared endpoint helpers, ported from `content_util.go` / `base.go`.

use serde_json::Value;

pub use fqapi_upstream::go_query_escape;

fn restore_placeholders(q: &str) -> String {
    q.replace("%7Bdevice_id%7D", "{device_id}")
        .replace("%7Binstall_id%7D", "{install_id}")
        .replace("%7Bsecret_key%7D", "{secret_key}")
}

/// Go's `encodeQuery`: sorted keys, escaped, device placeholders restored.
pub fn encode_query(items: &[(String, String)]) -> String {
    let mut v = items.to_vec();
    v.sort_by(|a, b| a.0.cmp(&b.0));
    let joined = v
        .iter()
        .map(|(k, val)| format!("{}={}", go_query_escape(k), go_query_escape(val)))
        .collect::<Vec<_>>()
        .join("&");
    restore_placeholders(&joined)
}

/// Go's `buildUpstreamURL`.
pub fn build_upstream_url(host: &str, path: &str, params: &[(String, String)]) -> String {
    let base = format!(
        "{}/{}",
        host.trim_end_matches('/'),
        path.trim_start_matches('/')
    );
    if params.is_empty() {
        return base;
    }
    format!("{}?{}", base, encode_query(params))
}

/// Go's `url.Values.Set`: replace every existing value for `key`.
pub(crate) fn set_param(params: &mut Vec<(String, String)>, key: &str, value: impl Into<String>) {
    let value = value.into();
    params.retain(|(k, _)| k != key);
    params.push((key.to_string(), value));
}

pub fn int_default(raw: &str, def: i64) -> i64 {
    if raw.is_empty() {
        return def;
    }
    raw.parse::<i64>().unwrap_or(def)
}

pub fn default_val(v: &str, def: &str) -> String {
    if v.is_empty() {
        def.to_string()
    } else {
        v.to_string()
    }
}

/// Go's `cleanItemIDs`.
pub fn clean_item_ids(raw: &str) -> String {
    let joined: String = raw.chars().filter(|c| !c.is_whitespace()).collect();
    joined.trim_matches(',').to_string()
}

/// Go's `rawJSON`: parse for pass-through.
pub fn raw_json(raw: &[u8]) -> Result<Value, fqapi_upstream::error::ApiError> {
    serde_json::from_slice(raw)
        .map_err(|e| fqapi_upstream::error::ApiError::Internal(format!("parse upstream json: {e}")))
}

/// Go's `setContentInPlace`.
pub fn set_content_in_place(
    raw: &[u8],
    plaintext: &str,
) -> Result<Value, fqapi_upstream::error::ApiError> {
    let mut v = raw_json(raw)?;
    if let Some(root) = v.as_object_mut() {
        if let Some(data) = root.get_mut("data").and_then(|d| d.as_object_mut()) {
            data.insert("content".to_string(), Value::from(plaintext));
        }
    }
    Ok(v)
}

pub fn user_agent_headers(agent: &str) -> Vec<(String, String)> {
    vec![("User-Agent".to_string(), agent.to_string())]
}

pub(crate) fn cache_bypass(params: &crate::endpoints::Params) -> bool {
    params.get("force") == Some("1") || params.get("refresh") == Some("1")
}

pub(crate) fn json_code_i64(val: &Value, field: &str) -> Option<i64> {
    let v = val.get(field)?;
    if let Some(i) = v.as_i64() {
        return Some(i);
    }
    if let Some(f) = v.as_f64() {
        return Some(f as i64);
    }
    v.as_str()?.trim().parse::<i64>().ok()
}

pub(crate) fn is_cacheable_response(val: &Value) -> bool {
    if let Some(code) = json_code_i64(val, "code") {
        return code == 0;
    }
    if let Some(err_no) = json_code_i64(val, "err_no") {
        return err_no == 0;
    }
    true
}
