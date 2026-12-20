//! 20-item chunked bookshelf push / delete / group write batch builders and orchestration.
//!
//! Mirrors `lib/services/fanqie_account_service.dart` and aligns request payloads
//! with `fqapi_endpoints::endpoints::account_library`.

use std::fmt;
use std::future::Future;
use std::pin::Pin;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use thiserror::Error;

use fqapi_endpoints::dispatch::Request;
use fqapi_endpoints::endpoints::account_library;
use fqapi_endpoints::endpoints::Ctx;

/// Official batch chunk size used by `FanqieAccountService` for shelf push/delete/folder ops.
pub const SHELF_BATCH_SIZE: usize = 20;

/// Maximum book IDs allowed per `account_library` endpoint request.
pub const ENDPOINT_MAX_BOOK_IDS: usize = 50;

/// Maximum folder name length accepted by `account_library`.
pub const FOLDER_NAME_MAX_CHARS: usize = 40;

/// Maximum group name length accepted by `account_library`.
pub const GROUP_NAME_MAX_CHARS: usize = 64;

/// Internal route path handled by `fqapi_endpoints::endpoints::account_library::handle`.
pub const ACCOUNT_LIBRARY_PATH: &str = "/api/v1/account/fanqie/library";

#[derive(Debug, Error)]
pub enum OpsError {
    #[error("尚未登录番茄账号")]
    NotLoggedIn,
    #[error("书架操作参数无效: {0}")]
    InvalidInput(String),
    #[error("{message}")]
    UpstreamRejected { code: Option<i64>, message: String },
    #[error("{0}")]
    UnconfirmedGroupWrite(String),
    #[error("请求执行失败: {0}")]
    Transport(String),
    #[error("序列化失败: {0}")]
    Serialization(#[from] serde_json::Error),
}

/// Account identity (`user_name` + `expand_user_avatar` / `user_avatar`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqieAccountIdentity {
    pub name: String,
    pub avatar_url: Option<String>,
}

impl FanqieAccountIdentity {
    pub fn is_empty(&self) -> bool {
        self.name.is_empty() && self.avatar_url.as_deref().unwrap_or("").is_empty()
    }

    pub fn from_payload(payload: &Value) -> Option<Self> {
        let data = payload.get("data")?.as_object()?;
        let name = data
            .get("user_name")
            .and_then(value_as_trimmed_string)
            .unwrap_or_default();
        let avatar = data
            .get("expand_user_avatar")
            .or_else(|| data.get("user_avatar"))
            .and_then(value_as_trimmed_string)
            .unwrap_or_default();
        if name.is_empty() && avatar.is_empty() {
            return None;
        }
        Some(Self {
            name,
            avatar_url: if avatar.is_empty() {
                None
            } else {
                Some(avatar)
            },
        })
    }
}

/// Official bookshelf collection folder (`bookshelf_folder`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqieFolder {
    pub id: String,
    pub name: String,
    pub item_count: i64,
}

impl FanqieFolder {
    pub fn list_from_payload(payload: &Value) -> Vec<Self> {
        let Some(folders) = payload
            .get("data")
            .and_then(Value::as_object)
            .and_then(|d| d.get("folders"))
            .and_then(Value::as_array)
        else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for raw in folders {
            let Some(map) = raw.as_object() else {
                continue;
            };
            let Some(id) = map.get("folder_id").and_then(parse_i64) else {
                continue;
            };
            let name = map
                .get("folder_name")
                .and_then(value_as_trimmed_string)
                .unwrap_or_default();
            let item_count = map.get("item_count").and_then(parse_i64).unwrap_or(0);
            out.push(Self {
                id: id.to_string(),
                name,
                item_count,
            });
        }
        out
    }
}

/// Result of creating a folder: success carries folder id; failure carries upstream message.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqieFolderResult {
    pub id: Option<String>,
    pub error: Option<String>,
}

impl FanqieFolderResult {
    pub fn success(id: impl Into<String>) -> Self {
        Self {
            id: Some(id.into()),
            error: None,
        }
    }

    pub fn failure(error: impl Into<String>) -> Self {
        Self {
            id: None,
            error: Some(error.into()),
        }
    }

    pub fn ok(&self) -> bool {
        self.id.is_some()
    }
}

/// Result summary of a chunked shelf push (`added`, `removed`, `grouped`, `failed_batches`).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqiePushResult {
    pub added: usize,
    pub removed: usize,
    pub grouped: usize,
    pub failed_batches: usize,
}

impl FanqiePushResult {
    pub fn is_empty(&self) -> bool {
        self.added == 0 && self.removed == 0 && self.grouped == 0
    }
}

impl fmt::Display for FanqiePushResult {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "新增 {} · 移除 {} · 分组 {}",
            self.added, self.removed, self.grouped
        )
    }
}

/// Summary of one completed pull/sync run (`FanqieSyncSummary`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FanqieSyncSummary {
    pub shelf: usize,
    #[serde(default)]
    pub groups: usize,
    #[serde(default)]
    pub group_assignments: usize,
    pub history: usize,
    pub books: usize,
    pub matched: usize,
    pub unresolved: usize,
    pub shelf_source_failed: bool,
    pub finished_at: String,
}

/// Resource types accepted by `fqapi_endpoints::endpoints::account_library::handle`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LibraryResource {
    ShelfList,
    ShelfInfo,
    FolderList,
    ShelfAdd,
    ShelfDelete,
    ShelfUpdate,
    FolderUpdate,
    FolderItemUpdate,
    ProgressUpload,
    HistoryUpdate,
    BookmarkList,
    BookmarkSync,
    ToppingReport,
}

/// Operation kinds for `folder_update`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderOperate {
    Create,
    Update,
    Delete,
}

impl FolderOperate {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Create => "create",
            Self::Update => "update",
            Self::Delete => "delete",
        }
    }

    /// Upstream `BookShelfFolderOperateType`: Create=1, Delete=2, Update=3.
    pub fn upstream_code(self) -> u8 {
        match self {
            Self::Create => 1,
            Self::Delete => 2,
            Self::Update => 3,
        }
    }
}

/// Operation kinds for `folder_item_update`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FolderItemOperate {
    Add,
    Move,
    Delete,
}

impl FolderItemOperate {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Add => "add",
            Self::Move => "move",
            Self::Delete => "delete",
        }
    }

    /// Upstream `BookShelfFolderItemOperateType`: Add=1, Delete=2, Move=3.
    pub fn upstream_code(self) -> u8 {
        match self {
            Self::Add => 1,
            Self::Delete => 2,
            Self::Move => 3,
        }
    }
}

/// Request payload matching `CaptureRequest` in `fqapi_endpoints::endpoints::account_library`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LibraryBatchRequest {
    pub cookie: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_id: Option<String>,
    pub resource: LibraryResource,
    #[serde(default)]
    pub offset: u32,
    #[serde(default)]
    pub book_type: u32,
    #[serde(default)]
    pub book_ids: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub folder_id: Option<String>,
    #[serde(default)]
    pub group_name: String,
    #[serde(default)]
    pub modify_time: i64,
    #[serde(default)]
    pub folder_operate: String,
    #[serde(default)]
    pub folder_name: String,
    #[serde(default)]
    pub item_operate: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origin_folder_id: Option<String>,
    #[serde(default, skip_serializing_if = "is_zero_i64")]
    pub server_time: i64,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub x_tt_token: String,
    #[serde(default, skip_serializing_if = "is_zero_u8")]
    pub add_book_source: u8,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub progress_items: Vec<Value>,
    #[serde(
        default = "default_write_mode",
        skip_serializing_if = "is_default_write_mode"
    )]
    pub write_mode: u8,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub history_items: Vec<Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub add_bookmark_data: Vec<Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub del_bookmark_ids: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub topping_datas: Vec<Value>,
}

fn is_zero_i64(v: &i64) -> bool {
    *v == 0
}

fn is_zero_u8(v: &u8) -> bool {
    *v == 0
}

fn default_write_mode() -> u8 {
    1
}

fn is_default_write_mode(v: &u8) -> bool {
    *v == 1
}

impl LibraryBatchRequest {
    fn base(cookie: &str, device_id: Option<&str>, resource: LibraryResource) -> Self {
        Self {
            cookie: cookie.trim().to_owned(),
            device_id: device_id
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned),
            resource,
            offset: 0,
            book_type: 0,
            book_ids: Vec::new(),
            folder_id: None,
            group_name: String::new(),
            modify_time: 0,
            folder_operate: String::new(),
            folder_name: String::new(),
            item_operate: String::new(),
            origin_folder_id: None,
            server_time: 0,
            x_tt_token: String::new(),
            add_book_source: 0,
            progress_items: Vec::new(),
            write_mode: 1,
            history_items: Vec::new(),
            add_bookmark_data: Vec::new(),
            del_bookmark_ids: Vec::new(),
            topping_datas: Vec::new(),
        }
    }

    /// Encodes this batch request into an `fqapi_endpoints::dispatch::Request` targeting
    /// `account_library::handle`.
    pub fn to_endpoint_request(&self) -> Result<Request, OpsError> {
        let body = serde_json::to_vec(self)?;
        Ok(Request {
            method: "POST".to_owned(),
            path: ACCOUNT_LIBRARY_PATH.to_owned(),
            query: String::new(),
            body,
        })
    }
}

/// Validates a Fanqie numeric ID (`1..=19` ASCII digits, strictly positive `i64`),
/// matching `account_library::numeric_id`.
pub fn is_valid_numeric_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 19
        && value.bytes().all(|b| b.is_ascii_digit())
        && value.parse::<i64>().is_ok_and(|id| id > 0)
}

/// Splits `book_ids` deterministically into batches of at most `chunk_size` elements.
///
/// When `chunk_size == 0`, defaults to `SHELF_BATCH_SIZE` (20).
pub fn chunk_book_ids(book_ids: &[String], chunk_size: usize) -> Vec<Vec<String>> {
    let size = if chunk_size == 0 {
        SHELF_BATCH_SIZE
    } else {
        chunk_size
    };
    book_ids.chunks(size).map(|c| c.to_vec()).collect()
}

fn require_cookie(cookie: &str) -> Result<&str, OpsError> {
    let trimmed = cookie.trim();
    if trimmed.is_empty() {
        return Err(OpsError::NotLoggedIn);
    }
    Ok(trimmed)
}

fn validate_optional_numeric_id(id: Option<&str>, label: &str) -> Result<(), OpsError> {
    if let Some(val) = id {
        let trimmed = val.trim();
        if !trimmed.is_empty() && !is_valid_numeric_id(trimmed) {
            return Err(OpsError::InvalidInput(format!("{label} 无效: {trimmed}")));
        }
    }
    Ok(())
}

/// Builds 20-item `shelf_add` batch requests.
pub fn build_shelf_add_batches(
    cookie: &str,
    device_id: Option<&str>,
    book_ids: &[String],
) -> Result<Vec<LibraryBatchRequest>, OpsError> {
    let cookie = require_cookie(cookie)?;
    validate_optional_numeric_id(device_id, "device_id")?;
    let mut batches = Vec::new();
    for chunk in chunk_book_ids(book_ids, SHELF_BATCH_SIZE) {
        let mut req = LibraryBatchRequest::base(cookie, device_id, LibraryResource::ShelfAdd);
        req.book_ids = chunk;
        batches.push(req);
    }
    Ok(batches)
}

/// Builds 20-item `shelf_delete` batch requests.
pub fn build_shelf_delete_batches(
    cookie: &str,
    device_id: Option<&str>,
    book_ids: &[String],
) -> Result<Vec<LibraryBatchRequest>, OpsError> {
    let cookie = require_cookie(cookie)?;
    validate_optional_numeric_id(device_id, "device_id")?;
    let mut batches = Vec::new();
    for chunk in chunk_book_ids(book_ids, SHELF_BATCH_SIZE) {
        let mut req = LibraryBatchRequest::base(cookie, device_id, LibraryResource::ShelfDelete);
        req.book_ids = chunk;
        batches.push(req);
    }
    Ok(batches)
}

/// Builds 20-item `shelf_update` batch requests for assigning ordinary bookshelf groups.
pub fn build_shelf_update_batches(
    cookie: &str,
    device_id: Option<&str>,
    book_ids: &[String],
    group_name: &str,
    modify_time_ms: i64,
) -> Result<Vec<LibraryBatchRequest>, OpsError> {
    let cookie = require_cookie(cookie)?;
    validate_optional_numeric_id(device_id, "device_id")?;
    if book_ids.is_empty() {
        return Err(OpsError::InvalidInput("book_ids 不能为空".into()));
    }
    if modify_time_ms <= 0 {
        return Err(OpsError::InvalidInput("modify_time 必须大于 0".into()));
    }
    if group_name.chars().count() > GROUP_NAME_MAX_CHARS {
        return Err(OpsError::InvalidInput(format!(
            "group_name 不能超过 {GROUP_NAME_MAX_CHARS} 个字符"
        )));
    }
    for id in book_ids {
        if !is_valid_numeric_id(id) {
            return Err(OpsError::InvalidInput(format!("book_id 无效: {id}")));
        }
    }
    let mut batches = Vec::new();
    for chunk in chunk_book_ids(book_ids, SHELF_BATCH_SIZE) {
        let mut req = LibraryBatchRequest::base(cookie, device_id, LibraryResource::ShelfUpdate);
        req.book_ids = chunk;
        req.group_name = group_name.to_owned();
        req.modify_time = modify_time_ms;
        batches.push(req);
    }
    Ok(batches)
}

/// Builds a `folder_update` request (`create`, `update`, or `delete`).
pub fn build_folder_update_request(
    cookie: &str,
    device_id: Option<&str>,
    operate: FolderOperate,
    folder_id: Option<&str>,
    folder_name: &str,
    modify_time_ms: i64,
) -> Result<LibraryBatchRequest, OpsError> {
    let cookie = require_cookie(cookie)?;
    validate_optional_numeric_id(device_id, "device_id")?;
    validate_optional_numeric_id(folder_id, "folder_id")?;
    let trimmed_name = folder_name.trim();
    if operate != FolderOperate::Delete && trimmed_name.is_empty() {
        return Err(OpsError::InvalidInput("分组名不能为空".into()));
    }
    if trimmed_name.chars().count() > FOLDER_NAME_MAX_CHARS {
        return Err(OpsError::InvalidInput(format!(
            "分组名不能超过 {FOLDER_NAME_MAX_CHARS} 个字符"
        )));
    }
    let mut req = LibraryBatchRequest::base(cookie, device_id, LibraryResource::FolderUpdate);
    req.folder_operate = operate.as_str().to_owned();
    req.folder_name = trimmed_name.to_owned();
    req.folder_id = folder_id.map(|s| s.trim().to_owned());
    req.modify_time = modify_time_ms;
    Ok(req)
}

/// Builds 20-item `folder_item_update` batch requests (`add`, `move`, or `delete`).
pub fn build_folder_item_batches(
    cookie: &str,
    device_id: Option<&str>,
    operate: FolderItemOperate,
    folder_id: &str,
    book_ids: &[String],
    modify_time_ms: i64,
    origin_folder_id: Option<&str>,
) -> Result<Vec<LibraryBatchRequest>, OpsError> {
    let cookie = require_cookie(cookie)?;
    validate_optional_numeric_id(device_id, "device_id")?;
    if !is_valid_numeric_id(folder_id) {
        return Err(OpsError::InvalidInput(format!(
            "folder_id 无效: {folder_id}"
        )));
    }
    validate_optional_numeric_id(origin_folder_id, "origin_folder_id")?;
    if book_ids.is_empty() {
        return Ok(Vec::new());
    }
    let mut batches = Vec::new();
    for chunk in chunk_book_ids(book_ids, SHELF_BATCH_SIZE) {
        let mut req =
            LibraryBatchRequest::base(cookie, device_id, LibraryResource::FolderItemUpdate);
        req.item_operate = operate.as_str().to_owned();
        req.folder_id = Some(folder_id.to_owned());
        req.book_ids = chunk;
        req.modify_time = modify_time_ms;
        req.origin_folder_id = origin_folder_id.map(ToOwned::to_owned);
        batches.push(req);
    }
    Ok(batches)
}

/// Builds the upstream `book_data` payload for `shelf_update` from a shelf snapshot,
/// preserving `is_pin`, `has_shown`, `asterisked`, and `book_name`, and rejecting deleted
/// or absent novels (mirroring `account_library::shelf_group_update`).
pub fn build_shelf_group_update_payload(
    snapshot: &Value,
    book_ids: &[String],
    group_name: &str,
    modify_time_ms: i64,
) -> Option<Value> {
    if book_ids.is_empty() || modify_time_ms <= 0 {
        return None;
    }
    if snapshot["code"].as_i64() != Some(0) && snapshot["code"].as_str() != Some("0") {
        return None;
    }
    let data = &snapshot["data"];
    let update = &data["book_shelf_info_update"];
    let matches_novel = |row: &Value, id: &str| {
        (row["book_type"].as_i64() == Some(0) || row["book_type"].as_str() == Some("0"))
            && ["book_id_str", "book_id"].iter().any(|key| {
                row[*key].as_str() == Some(id)
                    || row[*key]
                        .as_i64()
                        .is_some_and(|value| value.to_string() == id)
            })
    };
    let rows = [
        data["book_shelf_info_all"].as_array(),
        update["book_shelf_info"].as_array(),
    ];
    let mut entries = Vec::with_capacity(book_ids.len());
    for id in book_ids {
        if update["del_book_data"]
            .as_array()
            .is_some_and(|deleted| deleted.iter().any(|row| matches_novel(row, id)))
        {
            return None;
        }
        let row = rows
            .iter()
            .rev()
            .flatten()
            .flat_map(|rows| rows.iter())
            .find(|row| matches_novel(row, id))?;
        if row["is_delete"].as_bool() == Some(true) || row["is_delete"].as_i64() == Some(1) {
            return None;
        }
        let mut entry = json!({
            "book_id": id,
            "book_type": 0,
            "group_name": group_name,
            "modify_time": modify_time_ms,
            "is_pin": row["is_pin"].as_bool().unwrap_or(false),
            "has_shown": row["has_shown"].as_bool().unwrap_or(false),
            "asterisked": row["asterisked"].as_bool().unwrap_or(false),
        });
        if let Some(name) = row["book_name"].as_str() {
            entry["book_name"] = json!(name);
        }
        entries.push(entry);
    }
    Some(json!({"book_data": entries}))
}

/// Extracts `device_id` from an `account_library` response envelope.
pub fn extract_device_id(envelope: &Value) -> Option<String> {
    envelope
        .get("device_id")
        .and_then(value_as_trimmed_string)
        .filter(|s| !s.is_empty())
}

/// Extracts the inner upstream business code (`payload.code`).
pub fn upstream_code(envelope: &Value) -> Option<i64> {
    envelope
        .get("payload")
        .and_then(Value::as_object)
        .and_then(|inner| inner.get("code"))
        .and_then(parse_i64)
}

/// Extracts the inner upstream message (`payload.message`), trimmed if non-empty.
pub fn upstream_message(envelope: &Value) -> Option<String> {
    envelope
        .get("payload")
        .and_then(Value::as_object)
        .and_then(|inner| inner.get("message"))
        .and_then(value_as_trimmed_string)
        .filter(|s| !s.is_empty())
}

/// Validates a `shelf_update` response envelope matching `FanqieAccountService.writeShelfGroup`.
pub fn validate_shelf_group_write_response(envelope: &Value) -> Result<(), OpsError> {
    let status = envelope.get("upstream_status").and_then(parse_i64);
    let code = upstream_code(envelope);
    if !status.is_some_and(|s| (200..300).contains(&s)) || code != Some(0) {
        let msg = upstream_message(envelope).unwrap_or_else(|| "番茄没有确认分组写入".into());
        return Err(OpsError::UpstreamRejected { code, message: msg });
    }
    let Some(data) = envelope
        .get("payload")
        .and_then(Value::as_object)
        .and_then(|p| p.get("data"))
        .and_then(Value::as_object)
    else {
        return Err(OpsError::UnconfirmedGroupWrite(
            "有小说未获番茄确认，请刷新官方书架核对".into(),
        ));
    };
    for key in ["error_update_info", "retryable_update_info"] {
        if let Some(failures) = data.get(key) {
            if !failures.is_null() && !failures.as_array().is_some_and(|arr| arr.is_empty()) {
                return Err(OpsError::UnconfirmedGroupWrite(
                    "有小说未获番茄确认，请刷新官方书架核对".into(),
                ));
            }
        }
    }
    Ok(())
}

/// Abstraction over dispatching a [`LibraryBatchRequest`] to `fqapi_endpoints::endpoints::account_library`.
pub trait LibraryExecutor: Send + Sync {
    fn execute<'a>(
        &'a self,
        request: LibraryBatchRequest,
    ) -> Pin<Box<dyn Future<Output = Result<Value, OpsError>> + Send + 'a>>;
}

/// Live executor wired directly into `fqapi_endpoints::endpoints::account_library::handle`.
pub struct EndpointLibraryExecutor<'a> {
    ctx: &'a Ctx,
}

impl<'a> EndpointLibraryExecutor<'a> {
    pub fn new(ctx: &'a Ctx) -> Self {
        Self { ctx }
    }
}

impl<'a> LibraryExecutor for EndpointLibraryExecutor<'a> {
    fn execute<'b>(
        &'b self,
        request: LibraryBatchRequest,
    ) -> Pin<Box<dyn Future<Output = Result<Value, OpsError>> + Send + 'b>> {
        Box::pin(async move {
            let req = request.to_endpoint_request()?;
            let resp = account_library::handle(self.ctx, &req).await;
            let body: Value = serde_json::from_slice(&resp.body)
                .map_err(|e| OpsError::Transport(format!("无效响应 JSON: {e}")))?;
            if resp.status >= 400 || body.get("success") == Some(&Value::Bool(false)) {
                let message = body
                    .get("error")
                    .and_then(Value::as_str)
                    .unwrap_or("书架接口请求失败")
                    .to_owned();
                return Err(OpsError::UpstreamRejected {
                    code: None,
                    message,
                });
            }
            Ok(body)
        })
    }
}

fn is_batch_envelope_ok(envelope: &Value) -> bool {
    if envelope.get("success") == Some(&Value::Bool(false)) {
        return false;
    }
    if let Some(status) = envelope.get("upstream_status").and_then(parse_i64) {
        if !(200..300).contains(&status) {
            return false;
        }
    }
    !(envelope.get("payload").is_some_and(Value::is_null)
        && envelope.get("error").is_some_and(Value::is_string))
}

/// Pushes local shelf additions and removals in deterministic 20-item batches.
///
/// Mirrors `FanqieAccountService.pushShelf`: failing one chunk does not abort subsequent chunks.
pub async fn push_shelf<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    add_ids: &[String],
    remove_ids: &[String],
) -> Result<FanqiePushResult, OpsError> {
    let add_batches = build_shelf_add_batches(cookie, device_id.as_deref(), add_ids)?;
    let remove_batches = build_shelf_delete_batches(cookie, device_id.as_deref(), remove_ids)?;

    let mut result = FanqiePushResult::default();

    for mut batch in add_batches {
        if batch.device_id.is_none() {
            batch.device_id = device_id.clone();
        }
        let count = batch.book_ids.len();
        match executor.execute(batch).await {
            Ok(env) if is_batch_envelope_ok(&env) => {
                remember_device(device_id, &env);
                result.added += count;
            }
            _ => {
                result.failed_batches += 1;
            }
        }
    }

    for mut batch in remove_batches {
        if batch.device_id.is_none() {
            batch.device_id = device_id.clone();
        }
        let count = batch.book_ids.len();
        match executor.execute(batch).await {
            Ok(env) if is_batch_envelope_ok(&env) => {
                remember_device(device_id, &env);
                result.removed += count;
            }
            _ => {
                result.failed_batches += 1;
            }
        }
    }

    Ok(result)
}

/// Writes an ordinary bookshelf group across 20-item batches and validates upstream confirmation.
pub async fn write_shelf_group<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    book_ids: &[String],
    group_name: &str,
    modify_time_ms: i64,
) -> Result<usize, OpsError> {
    let batches = build_shelf_update_batches(
        cookie,
        device_id.as_deref(),
        book_ids,
        group_name,
        modify_time_ms,
    )?;
    let mut updated = 0usize;
    for mut batch in batches {
        if batch.device_id.is_none() {
            batch.device_id = device_id.clone();
        }
        let count = batch.book_ids.len();
        let envelope = executor.execute(batch).await?;
        remember_device(device_id, &envelope);
        validate_shelf_group_write_response(&envelope)?;
        updated += count;
    }
    Ok(updated)
}

/// Lists the account's bookshelf collection folders (`folder_list`).
pub async fn list_folders<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
) -> Result<Vec<FanqieFolder>, OpsError> {
    let cookie = require_cookie(cookie)?;
    let req = LibraryBatchRequest::base(cookie, device_id.as_deref(), LibraryResource::FolderList);
    let envelope = executor.execute(req).await?;
    remember_device(device_id, &envelope);
    let Some(payload) = envelope.get("payload") else {
        return Ok(Vec::new());
    };
    Ok(FanqieFolder::list_from_payload(payload))
}

/// Creates a bookshelf collection folder, falling back to `list_folders` if the response
/// omits the created folder row (mirroring `FanqieAccountService.createFolder`).
pub async fn create_folder<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    name: &str,
    modify_time_ms: i64,
) -> FanqieFolderResult {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return FanqieFolderResult::failure("分组名不能为空");
    }
    let req = match build_folder_update_request(
        cookie,
        device_id.as_deref(),
        FolderOperate::Create,
        None,
        trimmed,
        modify_time_ms,
    ) {
        Ok(req) => req,
        Err(OpsError::NotLoggedIn) => {
            return FanqieFolderResult::failure("未取得登录态，请重新登录");
        }
        Err(e) => return FanqieFolderResult::failure(e.to_string()),
    };

    let envelope = match executor.execute(req).await {
        Ok(env) => env,
        Err(OpsError::UpstreamRejected { message, .. }) if !message.trim().is_empty() => {
            return FanqieFolderResult::failure(message);
        }
        Err(e) => return FanqieFolderResult::failure(friendly_folder_error(&e.to_string())),
    };
    remember_device(device_id, &envelope);

    if let Some(code) = upstream_code(&envelope) {
        if code != 0 {
            let msg =
                upstream_message(&envelope).unwrap_or_else(|| format!("新建分组失败（{code}）"));
            return FanqieFolderResult::failure(msg);
        }
    }

    if let Some(payload) = envelope.get("payload") {
        let created = FanqieFolder::list_from_payload(payload);
        if let Some(first) = created.first() {
            return FanqieFolderResult::success(first.id.clone());
        }
    }

    if let Ok(all) = list_folders(executor, cookie, device_id).await {
        if let Some(found) = all.iter().find(|f| f.name == trimmed) {
            return FanqieFolderResult::success(found.id.clone());
        }
    }

    FanqieFolderResult::failure("分组已提交但未能确认，请刷新查看")
}

/// Adds, moves, or deletes books in a bookshelf collection folder in 20-item batches.
#[allow(clippy::too_many_arguments)]
pub async fn put_books_in_folder<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    folder_id: &str,
    book_ids: &[String],
    operate: FolderItemOperate,
    modify_time_ms: i64,
    origin_folder_id: Option<&str>,
) -> Result<usize, OpsError> {
    let batches = build_folder_item_batches(
        cookie,
        device_id.as_deref(),
        operate,
        folder_id,
        book_ids,
        modify_time_ms,
        origin_folder_id,
    )?;
    let mut ok = 0usize;
    for mut batch in batches {
        if batch.device_id.is_none() {
            batch.device_id = device_id.clone();
        }
        let count = batch.book_ids.len();
        if let Ok(env) = executor.execute(batch).await {
            if is_batch_envelope_ok(&env) {
                remember_device(device_id, &env);
                ok += count;
            }
        }
    }
    Ok(ok)
}

/// Result summary of a chunked shelf push with failed IDs and updated session metadata.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FanqiePushDetailedResult {
    pub added: usize,
    pub removed: usize,
    pub failed_add_ids: Vec<String>,
    pub failed_remove_ids: Vec<String>,
    pub device_id: Option<String>,
    pub x_tt_token: Option<String>,
}

/// Pushes local shelf additions and removals in deterministic 20-item batches while
/// tracking rotated `x_tt_token`, pinned `device_id`, and exact failed IDs for retry.
pub async fn push_shelf_with_session<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    x_tt_token: &mut Option<String>,
    add_ids: &[String],
    remove_ids: &[String],
    modify_time_ms: i64,
) -> Result<FanqiePushDetailedResult, OpsError> {
    let mut add_batches = build_shelf_add_batches(cookie, device_id.as_deref(), add_ids)?;
    let remove_batches = build_shelf_delete_batches(cookie, device_id.as_deref(), remove_ids)?;
    for batch in &mut add_batches {
        batch.modify_time = modify_time_ms;
    }

    let mut result = FanqiePushDetailedResult::default();
    for mut batch in add_batches {
        apply_session(&mut batch, device_id, x_tt_token);
        let ids = batch.book_ids.clone();
        match executor.execute(batch).await {
            Ok(env) => {
                remember_device(device_id, &env);
                remember_token(x_tt_token, &env);
                if is_batch_envelope_ok(&env) && upstream_code(&env).unwrap_or(0) == 0 {
                    result.added += ids.len();
                } else {
                    result.failed_add_ids.extend(ids);
                }
            }
            Err(_) => result.failed_add_ids.extend(ids),
        }
    }

    for mut batch in remove_batches {
        apply_session(&mut batch, device_id, x_tt_token);
        let ids = batch.book_ids.clone();
        match executor.execute(batch).await {
            Ok(env) => {
                remember_device(device_id, &env);
                remember_token(x_tt_token, &env);
                if is_batch_envelope_ok(&env) && upstream_code(&env).unwrap_or(0) == 0 {
                    result.removed += ids.len();
                } else {
                    result.failed_remove_ids.extend(ids);
                }
            }
            Err(_) => result.failed_remove_ids.extend(ids),
        }
    }
    result.device_id = device_id.clone();
    result.x_tt_token = x_tt_token.clone();
    Ok(result)
}

/// Writes an ordinary bookshelf group across 20-item batches while preserving token/device rotation.
pub async fn write_shelf_group_with_session<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    x_tt_token: &mut Option<String>,
    book_ids: &[String],
    group_name: &str,
    modify_time_ms: i64,
) -> Result<usize, OpsError> {
    let batches = build_shelf_update_batches(
        cookie,
        device_id.as_deref(),
        book_ids,
        group_name,
        modify_time_ms,
    )?;
    let mut updated = 0usize;
    for mut batch in batches {
        apply_session(&mut batch, device_id, x_tt_token);
        let count = batch.book_ids.len();
        let envelope = executor.execute(batch).await?;
        remember_device(device_id, &envelope);
        remember_token(x_tt_token, &envelope);
        validate_shelf_group_write_response(&envelope)?;
        updated += count;
    }
    Ok(updated)
}

/// Lists the account's bookshelf collection folders while preserving token/device rotation.
pub async fn list_folders_with_session<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    x_tt_token: &mut Option<String>,
) -> Result<Vec<FanqieFolder>, OpsError> {
    let cookie = require_cookie(cookie)?;
    let mut req =
        LibraryBatchRequest::base(cookie, device_id.as_deref(), LibraryResource::FolderList);
    apply_session(&mut req, device_id, x_tt_token);
    let envelope = executor.execute(req).await?;
    remember_device(device_id, &envelope);
    remember_token(x_tt_token, &envelope);
    let Some(payload) = envelope.get("payload") else {
        return Ok(Vec::new());
    };
    Ok(FanqieFolder::list_from_payload(payload))
}

/// Creates a bookshelf collection folder while preserving token/device rotation.
pub async fn create_folder_with_session<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    x_tt_token: &mut Option<String>,
    name: &str,
    modify_time_ms: i64,
) -> FanqieFolderResult {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return FanqieFolderResult::failure("分组名不能为空");
    }
    let mut req = match build_folder_update_request(
        cookie,
        device_id.as_deref(),
        FolderOperate::Create,
        None,
        trimmed,
        modify_time_ms,
    ) {
        Ok(req) => req,
        Err(OpsError::NotLoggedIn) => {
            return FanqieFolderResult::failure("未取得登录态，请重新登录");
        }
        Err(e) => return FanqieFolderResult::failure(e.to_string()),
    };
    apply_session(&mut req, device_id, x_tt_token);

    let envelope = match executor.execute(req).await {
        Ok(env) => env,
        Err(OpsError::UpstreamRejected { message, .. }) if !message.trim().is_empty() => {
            return FanqieFolderResult::failure(message);
        }
        Err(e) => return FanqieFolderResult::failure(friendly_folder_error(&e.to_string())),
    };
    remember_device(device_id, &envelope);
    remember_token(x_tt_token, &envelope);

    if let Some(code) = upstream_code(&envelope) {
        if code != 0 {
            let msg =
                upstream_message(&envelope).unwrap_or_else(|| format!("新建分组失败（{code}）"));
            return FanqieFolderResult::failure(msg);
        }
    }

    if let Some(payload) = envelope.get("payload") {
        let created = FanqieFolder::list_from_payload(payload);
        if let Some(first) = created.first() {
            return FanqieFolderResult::success(first.id.clone());
        }
    }

    if let Ok(all) = list_folders_with_session(executor, cookie, device_id, x_tt_token).await {
        if let Some(found) = all.iter().find(|f| f.name == trimmed) {
            return FanqieFolderResult::success(found.id.clone());
        }
    }

    FanqieFolderResult::failure("分组已提交但未能确认，请刷新查看")
}

/// Adds, moves, or deletes books in a bookshelf collection folder while preserving token/device rotation.
#[allow(clippy::too_many_arguments)]
pub async fn put_books_in_folder_with_session<E: LibraryExecutor + ?Sized>(
    executor: &E,
    cookie: &str,
    device_id: &mut Option<String>,
    x_tt_token: &mut Option<String>,
    folder_id: &str,
    book_ids: &[String],
    operate: FolderItemOperate,
    modify_time_ms: i64,
    origin_folder_id: Option<&str>,
) -> Result<usize, OpsError> {
    let batches = build_folder_item_batches(
        cookie,
        device_id.as_deref(),
        operate,
        folder_id,
        book_ids,
        modify_time_ms,
        origin_folder_id,
    )?;
    let mut ok = 0usize;
    for mut batch in batches {
        apply_session(&mut batch, device_id, x_tt_token);
        let count = batch.book_ids.len();
        if let Ok(env) = executor.execute(batch).await {
            remember_device(device_id, &env);
            remember_token(x_tt_token, &env);
            if is_batch_envelope_ok(&env) && upstream_code(&env).unwrap_or(0) == 0 {
                ok += count;
            }
        }
    }
    Ok(ok)
}

fn apply_session(
    batch: &mut LibraryBatchRequest,
    device_id: &Option<String>,
    x_tt_token: &Option<String>,
) {
    if batch.device_id.is_none() {
        batch.device_id = device_id.clone();
    }
    if batch.x_tt_token.is_empty() {
        if let Some(tok) = x_tt_token
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            batch.x_tt_token = tok.to_owned();
        }
    }
}

fn remember_token(slot: &mut Option<String>, envelope: &Value) {
    let candidate = envelope
        .get("x_tt_token")
        .or_else(|| envelope.get("_fqapp_x_tt_token"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty());
    if let Some(tok) = candidate {
        if slot.as_deref() != Some(tok) {
            *slot = Some(tok.to_owned());
        }
    }
}

fn remember_device(slot: &mut Option<String>, envelope: &Value) {
    if slot.as_deref().is_some_and(|s| !s.is_empty()) {
        return;
    }
    if let Some(id) = extract_device_id(envelope) {
        *slot = Some(id);
    }
}

fn friendly_folder_error(text: &str) -> String {
    if text.contains("超时") || text.contains("timeout") {
        "网络超时，请稍后重试".into()
    } else {
        "新建分组失败，请稍后重试".into()
    }
}

fn value_as_trimmed_string(value: &Value) -> Option<String> {
    match value {
        Value::String(s) => Some(s.trim().to_owned()),
        Value::Number(n) => Some(n.to_string()),
        _ => None,
    }
}

fn parse_i64(value: &Value) -> Option<i64> {
    match value {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;

    type ResponderFn =
        Box<dyn Fn(usize, &LibraryBatchRequest) -> Result<Value, OpsError> + Send + Sync>;

    struct MockExecutor {
        recorded: Mutex<Vec<LibraryBatchRequest>>,
        responder: ResponderFn,
    }

    impl MockExecutor {
        fn new<F>(f: F) -> Self
        where
            F: Fn(usize, &LibraryBatchRequest) -> Result<Value, OpsError> + Send + Sync + 'static,
        {
            Self {
                recorded: Mutex::new(Vec::new()),
                responder: Box::new(f),
            }
        }

        fn requests(&self) -> Vec<LibraryBatchRequest> {
            self.recorded.lock().unwrap().clone()
        }
    }

    impl LibraryExecutor for MockExecutor {
        fn execute<'a>(
            &'a self,
            request: LibraryBatchRequest,
        ) -> Pin<Box<dyn Future<Output = Result<Value, OpsError>> + Send + 'a>> {
            Box::pin(async move {
                let idx = {
                    let mut guard = self.recorded.lock().unwrap();
                    let idx = guard.len();
                    guard.push(request.clone());
                    idx
                };
                (self.responder)(idx, &request)
            })
        }
    }

    #[test]
    fn splits_45_ids_into_deterministic_20_20_5_batches() {
        let ids: Vec<String> = (1..=45).map(|i| i.to_string()).collect();
        let add = build_shelf_add_batches("sessionid=abc", Some("999"), &ids).unwrap();
        assert_eq!(add.len(), 3);
        assert_eq!(add[0].book_ids.len(), 20);
        assert_eq!(add[1].book_ids.len(), 20);
        assert_eq!(add[2].book_ids.len(), 5);
        assert_eq!(add[0].book_ids[0], "1");
        assert_eq!(add[2].book_ids[4], "45");
        assert_eq!(add[0].resource, LibraryResource::ShelfAdd);
        assert_eq!(add[0].device_id.as_deref(), Some("999"));

        let del = build_shelf_delete_batches("sessionid=abc", None, &ids[..20]).unwrap();
        assert_eq!(del.len(), 1);
        assert_eq!(del[0].resource, LibraryResource::ShelfDelete);
    }

    #[test]
    fn builds_shelf_group_update_payload_and_preserves_flags() {
        let snapshot = json!({
            "code": 0,
            "data": {
                "book_shelf_info_all": [
                    {
                        "book_id": 123,
                        "book_type": 0,
                        "book_name": "测试书",
                        "asterisked": true,
                        "is_pin": true
                    }
                ],
                "book_shelf_info_update": {
                    "del_book_data": [
                        {"book_id": "999", "book_type": 0}
                    ]
                }
            }
        });

        let payload =
            build_shelf_group_update_payload(&snapshot, &["123".into()], "看完的", 1700000000)
                .unwrap();
        assert_eq!(
            payload,
            json!({
                "book_data": [{
                    "book_id": "123",
                    "book_type": 0,
                    "group_name": "看完的",
                    "modify_time": 1700000000,
                    "is_pin": true,
                    "has_shown": false,
                    "asterisked": true,
                    "book_name": "测试书"
                }]
            })
        );

        assert!(
            build_shelf_group_update_payload(&snapshot, &["999".into()], "看完的", 1700000000)
                .is_none()
        );
    }

    #[tokio::test]
    async fn push_shelf_aggregates_partial_batch_success_and_pins_device() {
        let add_ids: Vec<String> = (1..=25).map(|i| i.to_string()).collect();
        let remove_ids: Vec<String> = (100..=120).map(|i| i.to_string()).collect();

        let exec = MockExecutor::new(|idx, _req| {
            // Second add batch fails; all other batches succeed.
            if idx == 1 {
                return Err(OpsError::Transport("timeout".into()));
            }
            Ok(json!({
                "code": 0,
                "device_id": "55555",
                "upstream_status": 200,
                "payload": {"code": 0}
            }))
        });

        let mut device_id = None;
        let res = push_shelf(
            &exec,
            "sessionid=test",
            &mut device_id,
            &add_ids,
            &remove_ids,
        )
        .await
        .unwrap();

        assert_eq!(device_id.as_deref(), Some("55555"));
        assert_eq!(res.added, 20);
        assert_eq!(res.removed, 21);
        assert_eq!(res.failed_batches, 1);
        assert_eq!(res.to_string(), "新增 20 · 移除 21 · 分组 0");

        let reqs = exec.requests();
        assert_eq!(reqs.len(), 4);
        assert_eq!(reqs[0].device_id, None);
        // Subsequent batches reuse the device_id remembered from batch 0.
        assert_eq!(reqs[1].device_id.as_deref(), Some("55555"));
        assert_eq!(reqs[2].device_id.as_deref(), Some("55555"));
        assert_eq!(reqs[3].device_id.as_deref(), Some("55555"));
    }

    #[tokio::test]
    async fn write_shelf_group_rejects_unconfirmed_entries() {
        let exec_bad = MockExecutor::new(|_, _| {
            Ok(json!({
                "code": 0,
                "device_id": "10",
                "upstream_status": 200,
                "payload": {
                    "code": 0,
                    "data": {
                        "error_update_info": [{"book_id": "123"}]
                    }
                }
            }))
        });

        let mut dev = None;
        let err = write_shelf_group(
            &exec_bad,
            "sessionid=ok",
            &mut dev,
            &["123".into()],
            "在看",
            1000,
        )
        .await
        .unwrap_err();
        assert!(matches!(err, OpsError::UnconfirmedGroupWrite(_)));

        let exec_ok = MockExecutor::new(|_, _| {
            Ok(json!({
                "code": 0,
                "device_id": "10",
                "upstream_status": 200,
                "payload": {
                    "code": 0,
                    "data": {
                        "error_update_info": [],
                        "retryable_update_info": null
                    }
                }
            }))
        });
        let updated = write_shelf_group(
            &exec_ok,
            "sessionid=ok",
            &mut dev,
            &["123".into()],
            "在看",
            1000,
        )
        .await
        .unwrap();
        assert_eq!(updated, 1);
    }

    #[tokio::test]
    async fn create_folder_uses_fallback_list_and_put_books_chunks_by_20() {
        let exec = MockExecutor::new(|idx, req| match (idx, req.resource) {
            (0, LibraryResource::FolderUpdate) => Ok(json!({
                "code": 0,
                "device_id": "77",
                "upstream_status": 200,
                "payload": {"code": 0, "data": {"folders": []}}
            })),
            (1, LibraryResource::FolderList) => Ok(json!({
                "code": 0,
                "device_id": "77",
                "upstream_status": 200,
                "payload": {
                    "code": 0,
                    "data": {
                        "folders": [
                            {"folder_id": 888, "folder_name": "收藏夹A", "item_count": 0}
                        ]
                    }
                }
            })),
            (_, LibraryResource::FolderItemUpdate) => Ok(json!({
                "code": 0,
                "device_id": "77",
                "upstream_status": 200,
                "payload": {"code": 0}
            })),
            _ => unreachable!(),
        });

        let mut dev = None;
        let folder = create_folder(&exec, "sessionid=ok", &mut dev, " 收藏夹A ", 5000).await;
        assert!(folder.ok());
        assert_eq!(folder.id.as_deref(), Some("888"));

        let ids: Vec<String> = (1..=23).map(|i| i.to_string()).collect();
        let moved = put_books_in_folder(
            &exec,
            "sessionid=ok",
            &mut dev,
            "888",
            &ids,
            FolderItemOperate::Move,
            5001,
            Some("111"),
        )
        .await
        .unwrap();
        assert_eq!(moved, 23);

        let reqs = exec.requests();
        assert_eq!(reqs.len(), 4);
        assert_eq!(reqs[2].book_ids.len(), 20);
        assert_eq!(reqs[3].book_ids.len(), 3);
        assert_eq!(reqs[2].item_operate, "move");
        assert_eq!(reqs[2].origin_folder_id.as_deref(), Some("111"));
    }

    #[test]
    fn parses_account_identity_and_endpoint_request_serialization() {
        let identity = FanqieAccountIdentity::from_payload(&json!({
            "data": {
                "user_name": " 读者一号 ",
                "user_avatar": "https://a.example/small.png",
                "expand_user_avatar": "https://a.example/large.png"
            }
        }))
        .unwrap();
        assert_eq!(identity.name, "读者一号");
        assert_eq!(
            identity.avatar_url.as_deref(),
            Some("https://a.example/large.png")
        );

        let req = build_shelf_add_batches("sessionid=ok", Some("123"), &["456".into()])
            .unwrap()
            .into_iter()
            .next()
            .unwrap()
            .to_endpoint_request()
            .unwrap();
        assert_eq!(req.method, "POST");
        assert_eq!(req.path, ACCOUNT_LIBRARY_PATH);
        let parsed: Value = serde_json::from_slice(&req.body).unwrap();
        assert_eq!(parsed["resource"], json!("shelf_add"));
        assert_eq!(parsed["book_ids"], json!(["456"]));
    }

    #[tokio::test]
    async fn create_folder_preserves_rejection_and_ignores_unrelated_folder() {
        let reject_exec = MockExecutor::new(|_, _| {
            Err(OpsError::UpstreamRejected {
                code: Some(400),
                message: "已经有同名的收藏夹".into(),
            })
        });
        let mut dev = None;
        let mut tok = None;
        let rejected =
            create_folder_with_session(&reject_exec, "sessionid=ok", &mut dev, &mut tok, "重复", 1)
                .await;
        assert!(!rejected.ok());
        assert_eq!(rejected.error.as_deref(), Some("已经有同名的收藏夹"));

        let mismatch_exec = MockExecutor::new(|idx, req| match (idx, req.resource) {
            (0, LibraryResource::FolderUpdate) => Ok(json!({
                "code": 0,
                "device_id": "77",
                "upstream_status": 200,
                "payload": {"code": 0, "data": {"folders": []}}
            })),
            (1, LibraryResource::FolderList) => Ok(json!({
                "code": 0,
                "device_id": "77",
                "upstream_status": 200,
                "payload": {
                    "code": 0,
                    "data": {
                        "folders": [
                            {"folder_id": 999, "folder_name": "其他分组", "item_count": 3}
                        ]
                    }
                }
            })),
            _ => unreachable!(),
        });
        let unconfirmed = create_folder_with_session(
            &mismatch_exec,
            "sessionid=ok",
            &mut dev,
            &mut tok,
            "新分组",
            2,
        )
        .await;
        assert!(!unconfirmed.ok());
        assert_eq!(
            unconfirmed.error.as_deref(),
            Some("分组已提交但未能确认，请刷新查看")
        );
    }
}
