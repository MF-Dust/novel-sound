//! Portable library backup validation, normalization, and encoding.
//! Matches `lib/models/library_backup.dart` and `ShelfGroupStore.validateOrganization`.

use std::collections::HashSet;
use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Map, Value};

pub const BACKUP_FORMAT: &str = "fqapp.library-backup";
pub const MAX_BACKUP_BYTES: usize = 16 * 1024 * 1024;
const MAX_RECORDS: usize = 10_000;
const MAX_CATEGORIES: usize = 1_000;
const MAX_GROUPS: usize = 1_000;
const MAX_ASSIGNMENTS: usize = 10_000;
const MAX_TIMESTAMP_MS: i64 = 8_640_000_000_000_000;
const MAX_TEXT_UTF16: usize = 8_192;
const MAX_GROUP_NAME_UTF16: usize = 30;
const MAX_INT32: i64 = 2_147_483_647;
const UNFILED: &str = "_unfiled";

static ID_PATTERN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^[A-Za-z0-9_-]{1,128}$").expect("valid backup id regex"));
static GROUP_PATTERN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^g[0-9a-z]+-[0-9a-z]+$").expect("valid group id regex"));
static LOCAL_CONTENT_ID_PATTERN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^local_[0-9]+_[a-f0-9]+$").expect("valid local id regex"));

#[inline]
fn utf16_len(s: &str) -> usize {
    if s.is_ascii() {
        s.len()
    } else {
        s.encode_utf16().count()
    }
}

fn is_portable_kind(kind: &str) -> bool {
    matches!(kind, "book" | "audio")
}

fn is_shelf_kind(kind: &str) -> bool {
    matches!(kind, "book" | "audio" | "manga" | "video" | "manju")
}

fn is_group_id(value: &str) -> bool {
    !value.starts_with('_') && value.len() <= 80 && GROUP_PATTERN.is_match(value)
}

fn is_assignment_group(value: &str) -> bool {
    value == UNFILED || is_group_id(value)
}

fn parse_content_key(key: &str) -> Option<(&str, &str)> {
    let colon = key.find(':')?;
    if colon == 0 {
        return None;
    }
    let kind = &key[..colon];
    let content_id = &key[colon + 1..];
    if !is_shelf_kind(kind) || !ID_PATTERN.is_match(content_id) {
        return None;
    }
    Some((kind, content_id))
}

fn is_local_content_key(key: &str) -> bool {
    match parse_content_key(key) {
        Some((_, id)) => LOCAL_CONTENT_ID_PATTERN.is_match(id),
        None => true,
    }
}

fn portable_cover(value: &str) -> String {
    if let Ok(uri) = url::Url::parse(value) {
        let scheme = uri.scheme();
        if (scheme == "https" || scheme == "http")
            && uri.has_host()
            && uri.username().is_empty()
            && uri.password().is_none()
        {
            return value.to_string();
        }
    }
    String::new()
}

fn validate_id(value: Option<&Value>) -> Result<String, String> {
    let Some(text) = value.and_then(Value::as_str) else {
        return Err("备份含无效作品标识或本地书籍记录".into());
    };
    if !ID_PATTERN.is_match(text) || text.starts_with("local_") {
        return Err("备份含无效作品标识或本地书籍记录".into());
    }
    Ok(text.to_string())
}

fn validate_int(value: Option<&Value>, label: &str, max: i64) -> Result<i64, String> {
    let Some(raw) = value.and_then(Value::as_i64) else {
        return Err(format!("备份字段 {label} 无效"));
    };
    if raw < 0 || raw > max {
        return Err(format!("备份字段 {label} 无效"));
    }
    Ok(raw)
}

fn validate_text(value: Option<&Value>, label: &str) -> Result<String, String> {
    let Some(v) = value else {
        return Ok(String::new());
    };
    if v.is_null() {
        return Ok(String::new());
    }
    let Some(text) = v.as_str() else {
        return Err(format!("备份字段 {label} 无效或过长"));
    };
    if utf16_len(text) > MAX_TEXT_UTF16 {
        return Err(format!("备份字段 {label} 无效或过长"));
    }
    Ok(text.to_string())
}

fn validate_categories(value: Option<&Value>) -> Result<Vec<String>, String> {
    let Some(v) = value else {
        return Ok(Vec::new());
    };
    if v.is_null() {
        return Ok(Vec::new());
    }
    let Some(list) = v.as_array() else {
        return Err("备份字段 categories 无效或过多".into());
    };
    if list.len() > MAX_CATEGORIES {
        return Err("备份字段 categories 无效或过多".into());
    }
    let mut out = Vec::new();
    for entry in list {
        let Some(text) = entry.as_str() else {
            return Err("备份字段 categories 无效或过长".into());
        };
        if utf16_len(text) > 256 {
            return Err("备份字段 categories 无效或过长".into());
        }
        if !text.is_empty() {
            out.push(text.to_string());
        }
    }
    Ok(out)
}

fn validate_common(raw: &Map<String, Value>) -> Result<Map<String, Value>, String> {
    let Some(kind) = raw.get("kind").and_then(Value::as_str) else {
        return Err("备份含未知作品类型".into());
    };
    if !is_portable_kind(kind) {
        return Err("备份含未知作品类型".into());
    }
    let mut clean = Map::new();
    clean.insert("id".into(), Value::String(validate_id(raw.get("id"))?));
    clean.insert("kind".into(), Value::String(kind.to_string()));
    for key in ["title", "cover", "author", "badge", "ep"] {
        let text = validate_text(raw.get(key), key)?;
        let stored = if key == "cover" {
            portable_cover(&text)
        } else {
            text
        };
        clean.insert(key.into(), Value::String(stored));
    }
    Ok(clean)
}

fn validate_groups(value: Option<&Value>) -> Result<Option<Value>, String> {
    let Some(v) = value else {
        return Ok(None);
    };
    if v.is_null() {
        return Ok(None);
    }
    let Some(obj) = v.as_object() else {
        return Err("分类数据格式有误".into());
    };
    if obj.is_empty() {
        return Ok(None);
    }
    if obj.get("version").and_then(Value::as_i64) != Some(1) {
        return Err("分类数据格式有误".into());
    }
    let Some(groups_in) = obj.get("groups").and_then(Value::as_object) else {
        return Err("分类数据格式有误".into());
    };
    let Some(assignments_in) = obj.get("assignments").and_then(Value::as_object) else {
        return Err("分类数据格式有误".into());
    };
    if groups_in.len() > MAX_GROUPS || assignments_in.len() > MAX_ASSIGNMENTS {
        return Err("分类数据格式有误".into());
    }

    let mut groups_out = Map::new();
    for (key, raw_group) in groups_in {
        if !is_group_id(key) {
            return Err("分类数据格式有误".into());
        }
        let Some(gobj) = raw_group.as_object() else {
            return Err("分类数据格式有误".into());
        };
        let Some(name) = gobj.get("name").and_then(Value::as_str) else {
            return Err("分类数据格式有误".into());
        };
        if name.trim().is_empty() || utf16_len(name) > MAX_GROUP_NAME_UTF16 {
            return Err("分类数据格式有误".into());
        }
        let Some(at) = gobj.get("at").and_then(Value::as_i64) else {
            return Err("分类数据格式有误".into());
        };
        if at < 0 {
            return Err("分类数据格式有误".into());
        }
        let deleted = match gobj.get("deleted") {
            None => false,
            Some(Value::Bool(b)) => *b,
            Some(_) => return Err("分类数据格式有误".into()),
        };
        let mut clean = Map::new();
        clean.insert("name".into(), Value::String(name.trim().to_string()));
        clean.insert("at".into(), Value::from(at));
        clean.insert("deleted".into(), Value::Bool(deleted));
        groups_out.insert(key.clone(), Value::Object(clean));
    }

    let mut assignments_out = Map::new();
    for (key, raw_assign) in assignments_in {
        if utf16_len(key) > 256 || parse_content_key(key).is_none() || is_local_content_key(key) {
            return Err("分类书籍格式有误".into());
        }
        let Some(aobj) = raw_assign.as_object() else {
            return Err("分类书籍格式有误".into());
        };
        let Some(group) = aobj.get("group").and_then(Value::as_str) else {
            return Err("分类书籍格式有误".into());
        };
        if utf16_len(group) > 80 || !is_assignment_group(group) {
            return Err("分类书籍格式有误".into());
        }
        let Some(at) = aobj.get("at").and_then(Value::as_i64) else {
            return Err("分类书籍格式有误".into());
        };
        if at < 0 {
            return Err("分类书籍格式有误".into());
        }
        let mut clean = Map::new();
        clean.insert("group".into(), Value::String(group.to_string()));
        clean.insert("at".into(), Value::from(at));
        assignments_out.insert(key.clone(), Value::Object(clean));
    }

    if groups_out.is_empty() && assignments_out.is_empty() {
        return Ok(None);
    }

    let mut out = Map::new();
    out.insert("version".into(), Value::from(1));
    out.insert("groups".into(), Value::Object(groups_out));
    out.insert("assignments".into(), Value::Object(assignments_out));
    Ok(Some(Value::Object(out)))
}

/// Validates and normalizes one `LibraryBackup` JSON object against the strict
/// portable allowlist.
pub fn normalize_backup_value(raw: &Value) -> Result<Value, String> {
    let Some(root) = raw.as_object() else {
        return Err("备份记录格式无效".into());
    };
    if root.get("format").and_then(Value::as_str) != Some(BACKUP_FORMAT)
        || root.get("version").and_then(Value::as_i64) != Some(1)
    {
        return Err("不是受支持的 FQApp 备份，请使用兼容版本导出的文件".into());
    }
    let created_at = validate_int(root.get("createdAt"), "备份时间", MAX_TIMESTAMP_MS)?;

    let Some(shelf_in) = root.get("shelf").and_then(Value::as_array) else {
        return Err("备份列表无效或超过 10000 条".into());
    };
    if shelf_in.len() > MAX_RECORDS {
        return Err("备份列表无效或超过 10000 条".into());
    }
    let mut shelf_out = Vec::with_capacity(shelf_in.len());
    let mut shelf_keys = HashSet::with_capacity(shelf_in.len());
    for entry in shelf_in {
        let Some(rec) = entry.as_object() else {
            return Err("备份记录格式无效".into());
        };
        let mut clean = validate_common(rec)?;
        let id = clean["id"].as_str().unwrap_or_default();
        let kind = clean["kind"].as_str().unwrap_or_default();
        let key = format!("shelf_v1:{kind}:{id}");
        if !shelf_keys.insert(key) {
            return Err("备份中有重复的收藏".into());
        }
        let intro = validate_text(rec.get("intro"), "简介")?;
        if !intro.is_empty() {
            clean.insert("intro".into(), Value::String(intro));
        }
        let categories = validate_categories(rec.get("categories"))?;
        if !categories.is_empty() {
            clean.insert(
                "categories".into(),
                Value::Array(categories.into_iter().map(Value::String).collect()),
            );
        }
        if let Some(cs) = rec.get("creationStatus").filter(|v| !v.is_null()) {
            clean.insert(
                "creationStatus".into(),
                Value::from(validate_int(Some(cs), "连载状态", MAX_INT32)?),
            );
        }
        if let Some(wn) = rec.get("wordNumber").filter(|v| !v.is_null()) {
            let num = validate_int(Some(wn), "字数", MAX_INT32)?;
            if num > 0 {
                clean.insert("wordNumber".into(), Value::from(num));
            }
        }
        clean.insert(
            "addedAt".into(),
            Value::from(validate_int(
                rec.get("addedAt"),
                "收藏时间",
                MAX_TIMESTAMP_MS,
            )?),
        );
        shelf_out.push(Value::Object(clean));
    }

    let Some(history_in) = root.get("history").and_then(Value::as_array) else {
        return Err("备份列表无效或超过 10000 条".into());
    };
    if history_in.len() > MAX_RECORDS {
        return Err("备份列表无效或超过 10000 条".into());
    }
    let mut history_out = Vec::with_capacity(history_in.len());
    let mut history_keys = HashSet::with_capacity(history_in.len());
    for entry in history_in {
        let Some(rec) = entry.as_object() else {
            return Err("备份记录格式无效".into());
        };
        let mut clean = validate_common(rec)?;
        for key in ["bookId", "chapterId", "toneId", "requestedToneId"] {
            if let Some(v) = rec.get(key) {
                if !v.is_null() && v.as_str() != Some("") {
                    clean.insert(key.into(), Value::String(validate_id(Some(v))?));
                }
            }
        }
        let identity = format!(
            "{}:{}",
            clean["kind"].as_str().unwrap_or("book"),
            clean["id"].as_str().unwrap_or_default()
        );
        if !history_keys.insert(identity) {
            return Err("备份中有重复的进度".into());
        }
        for key in [
            "time",
            "episode",
            "chapterCount",
            "positionVersion",
            "textOffset",
        ] {
            if let Some(v) = rec.get(key).filter(|v| !v.is_null()) {
                let max = if key == "time" {
                    MAX_TIMESTAMP_MS
                } else {
                    MAX_INT32
                };
                clean.insert(key.into(), Value::from(validate_int(Some(v), key, max)?));
            }
        }
        for key in ["position", "maxScroll", "progress", "duration", "rate"] {
            if let Some(v) = rec.get(key).filter(|v| !v.is_null()) {
                let Some(num) = v.as_f64() else {
                    return Err(format!("备份字段 {key} 无效"));
                };
                let max = if key == "progress" {
                    1.0
                } else if key == "rate" {
                    10.0
                } else {
                    1e12
                };
                if !num.is_finite() || num < 0.0 || num > max {
                    return Err(format!("备份字段 {key} 无效"));
                }
                clean.insert(key.into(), Value::from(num));
            }
        }
        for key in [
            "autoAdvance",
            "completed",
            "fanqieImported",
            "automaticTone",
        ] {
            if let Some(v) = rec.get(key).filter(|v| !v.is_null()) {
                let Some(b) = v.as_bool() else {
                    return Err(format!("备份字段 {key} 无效"));
                };
                clean.insert(key.into(), Value::Bool(b));
            }
        }
        history_out.push(Value::Object(clean));
    }

    let excluded = match root.get("excludedLocalRecords") {
        None | Some(Value::Null) => 0,
        Some(v) => validate_int(Some(v), "排除条数", MAX_INT32)?,
    };

    let mut out = Map::new();
    out.insert("format".into(), Value::String(BACKUP_FORMAT.into()));
    out.insert("version".into(), Value::from(1));
    out.insert("createdAt".into(), Value::from(created_at));
    out.insert("shelf".into(), Value::Array(shelf_out));
    out.insert("history".into(), Value::Array(history_out));
    out.insert("excludedLocalRecords".into(), Value::from(excluded));
    if let Some(groups) = validate_groups(root.get("groups"))? {
        out.insert("groups".into(), groups);
    }
    Ok(Value::Object(out))
}

/// Decodes UTF-8 JSON bytes (stripping optional BOM) and returns canonical JSON.
pub fn decode_and_validate_backup(bytes: &[u8]) -> Result<String, String> {
    if bytes.len() > MAX_BACKUP_BYTES {
        return Err("备份文件超过 16 MB".into());
    }
    let text = std::str::from_utf8(bytes).map_err(|_| "文件不是有效的 UTF-8 JSON 备份")?;
    let text = text.strip_prefix('\u{FEFF}').unwrap_or(text);
    let raw: Value = serde_json::from_str(text).map_err(|_| "文件不是有效的 UTF-8 JSON 备份")?;
    let clean = normalize_backup_value(&raw)?;
    serde_json::to_string(&clean).map_err(|e| format!("序列化备份失败：{e}"))
}

/// Validates JSON text and encodes canonical UTF-8 backup bytes (<= 16 MiB).
pub fn validate_and_encode_backup(json_text: &str) -> Result<Vec<u8>, String> {
    if json_text.len() > MAX_BACKUP_BYTES {
        return Err("备份数据超过 16 MB".into());
    }
    let raw: Value = serde_json::from_str(json_text).map_err(|_| "备份记录格式无效")?;
    let clean = normalize_backup_value(&raw)?;
    let bytes = serde_json::to_vec(&clean).map_err(|e| format!("序列化备份失败：{e}"))?;
    if bytes.len() > MAX_BACKUP_BYTES {
        return Err("备份数据超过 16 MB".into());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_and_strips_bom_and_unsafe_cover() {
        let raw = "\u{FEFF}{\"format\":\"fqapp.library-backup\",\"version\":1,\"createdAt\":1000,\"shelf\":[{\"id\":\"123\",\"kind\":\"book\",\"title\":\"测试\",\"cover\":\"https://user:pass@example.com/a.jpg\",\"author\":\"甲\",\"badge\":\"\",\"ep\":\"\",\"addedAt\":2000}],\"history\":[],\"groups\":{\"version\":1,\"groups\":{},\"assignments\":{}}}";
        let normalized = decode_and_validate_backup(raw.as_bytes()).unwrap();
        let val: Value = serde_json::from_str(&normalized).unwrap();
        assert_eq!(val["shelf"][0]["cover"], "");
        assert!(val.get("groups").is_none());
    }

    #[test]
    fn rejects_local_ids_and_duplicates() {
        let raw = br#"{"format":"fqapp.library-backup","version":1,"createdAt":1000,"shelf":[{"id":"local_123_ab","kind":"book","title":"t","addedAt":1}],"history":[]}"#;
        assert!(decode_and_validate_backup(raw).is_err());

        let dup = br#"{"format":"fqapp.library-backup","version":1,"createdAt":1000,"shelf":[{"id":"1","kind":"book","addedAt":1},{"id":"1","kind":"book","addedAt":2}],"history":[]}"#;
        assert!(decode_and_validate_backup(dup).is_err());
    }
}
