//! Bounded, read-only account capture. Preserve original response JSON before
//! interpreting shelf membership, chapter order, or progress in the UI.
//!
//! Cookie rules, device selection, the signed request and the error envelope
//! are shared with `account_history`; see [`crate::endpoints::account`].

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, extract_header, failure as account_failure, no_store_json, push_base_query,
    select_device, signed_request_with_token, upstream_url, valid_cookie, valid_token,
    RequestFailure, INVALID_SESSION,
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
    /// 加入番茄书架（官方 `AddBookShelfInfoRequest`）。
    ShelfAdd,
    /// 移出番茄书架。
    ShelfDelete,
    /// 更新书架条目（分组、置顶、修改时间）。
    ShelfUpdate,
    /// 新建/改名/删除番茄书架分组
    /// （`UpdateBookShelfFolderRequest{operateData[]}`）。
    FolderUpdate,
    /// 把书放进/移出/在分组间移动
    /// （`UpdateBookShelfFolderItemRequest{operators[]}`）。
    FolderItemUpdate,
    /// 上传阅读/听书进度（官方 `UploadProgressRateRequest{books, write_mode}`）。
    ProgressUpload,
    /// 更新阅读历史（官方 `UpdateReadHistoryRequest{update_datas}`）。
    HistoryUpdate,
    /// 获取某本书的云端书签列表（官方 `GET /reading/reader/bookmark/list/`）。
    BookmarkList,
    /// 双向同步书签（官方 `SyncBookmarkRequest{add_bookmark_data, del_bookmark_ids}`）。
    BookmarkSync,
    /// 上报书架置顶（官方 `ReportBookShelfToppingRequest{datas}`）。
    ToppingReport,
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
    /// `shelf_update` 的分组名；空串表示未分组。
    #[serde(default)]
    group_name: String,
    /// `shelf_update` 的修改时间（毫秒）。0 会被上游判为 PARAM_INVALID。
    #[serde(default)]
    modify_time: i64,
    /// `folder_update` 的操作类型：`create` / `update` / `delete`。
    #[serde(default)]
    folder_operate: String,
    /// `folder_update` 的分组名（create/update 时必填）。
    #[serde(default)]
    folder_name: String,
    /// `folder_item_update` 的操作类型：`add` / `move` / `delete`。
    #[serde(default)]
    item_operate: String,
    /// `folder_item_update` 的源分组（`move` 时用）。
    #[serde(default)]
    origin_folder_id: Option<String>,
    /// `shelf_list` 增量拉取游标；0 表示全量。
    #[serde(default)]
    server_time: i64,
    /// 可选 `X-Tt-Token`，随请求附带并在上游轮换时回传。
    #[serde(default)]
    x_tt_token: String,
    /// `shelf_add` 来源：`0` = User（默认），`1` = Sync。
    #[serde(default)]
    add_book_source: u8,
    /// `progress_upload` 的条目列表（官方 `ProgressRateInfo` JSON 对象数组）。
    #[serde(default)]
    progress_items: Vec<Value>,
    /// `progress_upload` 的写入模式：`0` = PROGRESS_ONLY，`1` = PROGRESS_AND_READ_HISTORY。
    #[serde(default = "default_write_mode")]
    write_mode: u8,
    /// `history_update` 的条目列表（官方 `ReadHistoryData` JSON 对象数组）。
    #[serde(default)]
    history_items: Vec<Value>,
    /// `bookmark_sync` 待新增的书签对象列表（官方 `ApiBookmarkData` JSON 对象数组）。
    #[serde(default)]
    add_bookmark_data: Vec<Value>,
    /// `bookmark_sync` 待删除的书签 ID 列表。
    #[serde(default)]
    del_bookmark_ids: Vec<String>,
    /// `topping_report` 的置顶记录数组（官方 `ReportBookShelfToppingRequest.datas`）。
    #[serde(default)]
    topping_datas: Vec<Value>,
}

fn default_write_mode() -> u8 {
    1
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

fn shelf_group_update(snapshot: &Value, input: &CaptureRequest) -> Option<Value> {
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
        data["book_shelf_info_update"]["book_shelf_info"].as_array(),
    ];
    let mut entries = Vec::with_capacity(input.book_ids.len());
    for id in &input.book_ids {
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
            "book_type": 0, // ReadingBookType.Read
            "group_name": input.group_name,
            "modify_time": input.modify_time,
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
        || input.server_time < 0
        || input.add_book_source > 1
        || input.write_mode > 1
        || (!input.x_tt_token.is_empty() && !valid_token(input.x_tt_token.trim()))
        || input.book_ids.len() > 50
        || input.progress_items.len() > 50
        || input.history_items.len() > 50
        || input.add_bookmark_data.len() > 50
        || input.del_bookmark_ids.len() > 50
        || input.topping_datas.len() > 50
        || input.book_ids.iter().any(|id| numeric_id(id).is_none())
        || input.del_bookmark_ids.iter().any(|id| id.trim().is_empty() || id.len() > 64)
        || input
            .folder_id
            .as_deref()
            .is_some_and(|id| numeric_id(id).is_none())
        || input
            .device_id
            .as_deref()
            .is_some_and(|id| numeric_id(id).is_none())
        || (matches!(input.resource, Resource::ProgressBatch | Resource::BookmarkList)
            && input.book_ids.is_empty())
        || (matches!(input.resource, Resource::ProgressUpload) && input.progress_items.is_empty())
        || (matches!(input.resource, Resource::HistoryUpdate) && input.history_items.is_empty())
        || (matches!(input.resource, Resource::BookmarkSync)
            && input.add_bookmark_data.is_empty()
            && input.del_bookmark_ids.is_empty())
        || (matches!(input.resource, Resource::ToppingReport) && input.topping_datas.is_empty())
        || (matches!(input.resource, Resource::FolderDetail) && input.folder_id.is_none())
        || (matches!(input.resource, Resource::FolderUpdate)
            && !matches!(
                input.folder_operate.as_str(),
                "create" | "update" | "delete"
            ))
        || (matches!(input.resource, Resource::FolderUpdate)
            && input.folder_operate != "delete"
            && input.folder_name.trim().is_empty())
        || (matches!(input.resource, Resource::FolderItemUpdate)
            && !matches!(input.item_operate.as_str(), "add" | "move" | "delete"))
        || (matches!(input.resource, Resource::FolderItemUpdate)
            && input.book_ids.is_empty())
        || input.folder_name.chars().count() > 40
        // 写入侧必须有目标。
        || (matches!(
            input.resource,
            Resource::ShelfAdd | Resource::ShelfDelete | Resource::ShelfUpdate
        ) && input.book_ids.is_empty())
        || (matches!(input.resource, Resource::ShelfUpdate) && input.modify_time <= 0)
        || input.group_name.chars().count() > 64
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
        Resource::ShelfAdd => ("POST", "/reading/bookapi/bookshelf/add/v1/"),
        Resource::ShelfDelete => ("POST", "/reading/bookapi/bookshelf/delete/v1/"),
        Resource::ShelfUpdate => ("POST", "/reading/bookapi/bookshelf/update/v1/"),
        Resource::FolderUpdate => ("POST", "/reading/distribution/bookshelf_folder/update/v1/"),
        Resource::FolderItemUpdate => (
            "POST",
            "/reading/distribution/bookshelf_folder/item/update/v1/",
        ),
        Resource::ProgressUpload => ("POST", "/reading/bookapi/read_progress/upload/v1/"),
        Resource::HistoryUpdate => ("POST", "/reading/bookapi/read_history/update/v1/"),
        Resource::BookmarkList => ("GET", "/reading/reader/bookmark/list/"),
        Resource::BookmarkSync => ("POST", "/reading/reader/bookmark/sync/"),
        Resource::ToppingReport => ("POST", "/reading/bookapi/bookshelf/topping/report/v1/"),
    };
    let Some(mut url) = upstream_url(path) else {
        return account_failure(500, "书架采集接口配置无效");
    };
    push_base_query(&mut url, &device);
    let x_tt_token = {
        let t = input.x_tt_token.trim();
        if t.is_empty() {
            None
        } else {
            Some(t)
        }
    };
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
            url.query_pairs_mut()
                .append_pair("server_time", &input.server_time.to_string());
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
            // 查「自己的」收藏夹时**省略 target_id**（官方保留模型默认
            // null）。只有个人主页那条链才会显式传目标用户 id。
            body = Some(json!({
                "offset": input.offset, "count": 20, "preview_items_limit": 4,
                "has_detail": true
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
        // 写入侧：官方 7.4.3.32 Kotlinx Serialization 线缆字段均为 snake_case：
        // `AddBookShelfInfoRequest`: book_id, identify_data, add_book_source, extra
        // `AddBookShelfSource`: User=0, Sync=1
        Resource::ShelfAdd => {
            let Some(payload_body) = build_shelf_add_body(&input) else {
                return account_failure(400, "加入书架需要有效的 book_ids");
            };
            body = Some(payload_body);
        }
        // `DeleteBookShelfInfoRequest`: book_id, identify_data
        Resource::ShelfDelete => {
            let Some(payload_body) = build_shelf_delete_body(&input) else {
                return account_failure(400, "移出书架需要有效的 book_ids");
            };
            body = Some(payload_body);
        }
        // The APK's update takes a shelf row, not a group-only patch. Read the
        // current row on the same device so we don't reset pin/star state or
        // try to update books absent from the remote shelf.
        Resource::ShelfUpdate => {
            let Some(mut read_url) = upstream_url("/reading/bookapi/bookshelf/list/v1/") else {
                return account_failure(500, "书架接口配置无效");
            };
            push_base_query(&mut read_url, &device);
            read_url.query_pairs_mut().append_pair("server_time", "0");
            let snapshot = signed_request_with_token(&read_url, cookie, x_tt_token, "GET", None)
                .await
                .ok()
                .filter(|response| (200..300).contains(&response.status))
                .and_then(|response| serde_json::from_slice::<Value>(&response.body).ok());
            let Some(update_body) = snapshot
                .as_ref()
                .and_then(|data| shelf_group_update(data, &input))
            else {
                return account_failure(409, "未能在番茄书架确认所选小说，本次未写入");
            };
            body = Some(update_body);
        }
        // 分组本身：`UpdateBookShelfFolderRequest{operateData[]:
        // BookShelfFolderOperateData{folderId, folderName, isPublish,
        // modifyTime, operateType}}`。
        //
        // 枚举 `BookShelfFolderOperateType{Create, Update, Delete}` 的数值在
        // Kotlin `<clinit>` 里，静态分析取不到（与 FanRankType 同一限制），
        // 所以这里用自然声明顺序：Create=1, Update=2, Delete=3。
        Resource::FolderUpdate => {
            // `BookShelfFolderOperateType{Create=1, Delete=2, Update=3}`。
            // **不是声明顺序**：线上序列化器写的是 `getValue()`，Delete 排在
            // Update 前面。按声明顺序猜会把「改名」发成「删除」。
            let operate_type = match input.folder_operate.as_str() {
                "create" => 1,
                "delete" => 2,
                _ => 3, // update
            };
            let folder_id = input.folder_id.as_deref().and_then(numeric_id).unwrap_or(0);
            // 字段名用 snake_case：上游报的错是 `operate_data is empty`，
            // 说明它按 snake_case 读，camelCase 的 `operateData` 被忽略。
            body = Some(json!({
                "operate_data": [{
                    "folder_id": folder_id,
                    "folder_name": input.folder_name.trim(),
                    "is_publish": false,
                    "modify_time": input.modify_time,
                    "operate_type": operate_type,
                }],
            }));
        }
        // 书与分组的关系：`UpdateBookShelfFolderItemRequest{operators[]:
        // BookShelfFolderItemOperateData{bookType, contentType, folderId,
        // itemId, modifyTime, operateType, originFolderId}}`。
        //
        // `BookShelfFolderItemOperateType{Add, Move, Delete}` 同理取自然顺序
        // Add=1, Move=2, Delete=3。`originFolderId` 对 Move 才有意义，其余传 0。
        Resource::FolderItemUpdate => {
            // `BookShelfFolderItemOperateType{Add=1, Delete=2, Move=3}`。
            // 同上：Delete 在 Move 之前，按声明顺序猜会把「移动」发成「删除」。
            let operate_type = match input.item_operate.as_str() {
                "add" => 1,
                "delete" => 2,
                _ => 3, // move
            };
            let folder_id = input.folder_id.as_deref().and_then(numeric_id).unwrap_or(0);
            let origin_folder_id = input
                .origin_folder_id
                .as_deref()
                .and_then(numeric_id)
                .unwrap_or(0);
            let operators: Vec<serde_json::Value> = input
                .book_ids
                .iter()
                .filter(|id| numeric_id(id).is_some())
                .map(|id| {
                    // `BookShelfFolderItemOperateData` 经 `ReadingBookType` 映射：
                    // Read = 0, Listen = 1, Watch = 2（默认 0 为小说）。
                    json!({
                        "item_id": id,
                        "book_type": input.book_type,
                        "folder_id": folder_id,
                        "origin_folder_id": origin_folder_id,
                        "modify_time": input.modify_time,
                        "operate_type": operate_type,
                    })
                })
                .collect();
            if operators.is_empty() {
                return account_failure(400, "分组操作需要有效的 book_ids");
            }
            body = Some(json!({ "operators": operators }));
        }
        // 官方 `UploadProgressRateRequest`: books[], write_mode
        // (`UploadProgressWriteMode`: PROGRESS_ONLY=0, PROGRESS_AND_READ_HISTORY=1)
        Resource::ProgressUpload => {
            let Some(payload_body) = build_progress_upload_body(&input) else {
                return account_failure(400, "进度上传参数无效");
            };
            body = Some(payload_body);
        }
        // 官方 `UpdateReadHistoryRequest`: update_datas[]
        Resource::HistoryUpdate => {
            let Some(payload_body) = build_history_update_body(&input) else {
                return account_failure(400, "历史更新参数无效");
            };
            body = Some(payload_body);
        }
        // 官方 `ListBookmarkRequest`: book_id, limit, offset
        Resource::BookmarkList => {
            let Some(book_id) = input.book_ids.first() else {
                return account_failure(400, "查询书签需要 book_id");
            };
            url.query_pairs_mut().extend_pairs([
                ("book_id", book_id.as_str()),
                ("limit", "50"),
                ("offset", &input.offset.to_string()),
            ]);
        }
        // 官方 `SyncBookmarkRequest`: add_bookmark_data, del_bookmark_ids
        Resource::BookmarkSync => {
            body = Some(build_bookmark_sync_body(&input));
        }
        // 官方 `ReportBookShelfToppingRequest`: datas
        Resource::ToppingReport => {
            body = Some(json!({ "datas": input.topping_datas }));
        }
    }
    let body = match body.map(|value| serde_json::to_vec(&value)).transpose() {
        Ok(body) => body,
        Err(_) => return account_failure(500, "无法构造书架采集请求"),
    };
    // Shared no-redirect transport: a collection run issues many requests and
    // must not rebuild the TLS client for each one.
    let upstream = match signed_request_with_token(&url, cookie, x_tt_token, method, body).await {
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
    let next_token = extract_header(&upstream.headers, "x-tt-token");
    let log_id = extract_header(&upstream.headers, "x-tt-logid");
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
    let mut envelope = json!({
        "code": 0,
        "resource": input.resource,
        "device_id": device.device_id,
        "upstream_status": upstream.status,
        "payload": payload,
    });
    if !next_token.is_empty() {
        envelope["x_tt_token"] = json!(next_token);
    }
    if !log_id.is_empty() {
        envelope["log_id"] = json!(log_id);
    }
    no_store_json(200, &envelope)
}

fn build_shelf_add_body(input: &CaptureRequest) -> Option<Value> {
    let ids: Vec<&String> = input
        .book_ids
        .iter()
        .filter(|id| numeric_id(id).is_some())
        .collect();
    if ids.is_empty() {
        return None;
    }
    let identify_data: Vec<Value> = ids
        .iter()
        .map(|id| {
            let mut item = json!({
                "book_id": id,
                "book_type": input.book_type,
                "asterisked": false,
            });
            if input.modify_time > 0 {
                item["modify_time"] = json!(input.modify_time);
            }
            item
        })
        .collect();
    Some(json!({
        "book_id": ids,
        "identify_data": identify_data,
        "add_book_source": input.add_book_source,
        "extra": "",
    }))
}

fn build_shelf_delete_body(input: &CaptureRequest) -> Option<Value> {
    let ids: Vec<&String> = input
        .book_ids
        .iter()
        .filter(|id| numeric_id(id).is_some())
        .collect();
    if ids.is_empty() {
        return None;
    }
    let identify_data: Vec<Value> = ids
        .iter()
        .map(|id| {
            json!({
                "book_id": id,
                "book_type": input.book_type,
                "asterisked": false,
            })
        })
        .collect();
    Some(json!({
        "book_id": ids,
        "identify_data": identify_data,
    }))
}

fn build_progress_upload_body(input: &CaptureRequest) -> Option<Value> {
    if input.progress_items.is_empty() {
        return None;
    }
    let mut books = Vec::with_capacity(input.progress_items.len());
    for raw in &input.progress_items {
        let obj = raw.as_object()?;
        let book_id = obj
            .get("book_id")
            .and_then(Value::as_str)
            .filter(|id| numeric_id(id).is_some())?;
        let item_id = obj
            .get("item_id")
            .and_then(Value::as_str)
            .filter(|id| numeric_id(id).is_some())
            .unwrap_or(book_id);
        let read_ts = obj
            .get("read_timestamp_ms")
            .and_then(Value::as_i64)
            .filter(|ts| *ts > 0)?;
        let mut entry = json!({
            "book_id": book_id,
            "item_id": item_id,
            "book_type": obj.get("book_type").and_then(Value::as_i64).unwrap_or(0),
            "read_timestamp_ms": read_ts,
        });
        for key in [
            "progress_rate",
            "item_progress_rate",
            "page_progress_rate",
            "page_index",
            "paragraph_id",
            "paragraph_offset",
            "current_play_time",
            "player_cumulative_total_duration",
            "is_listen_mode",
            "listen_and_read",
            "chapter_id",
            "tone_id",
            "check_timestamp",
        ] {
            if let Some(value) = obj.get(key) {
                entry[key] = value.clone();
            }
        }
        books.push(entry);
    }
    Some(json!({
        "books": books,
        "write_mode": input.write_mode,
    }))
}

fn build_history_update_body(input: &CaptureRequest) -> Option<Value> {
    if input.history_items.is_empty() {
        return None;
    }
    let mut update_datas = Vec::with_capacity(input.history_items.len());
    for raw in &input.history_items {
        let obj = raw.as_object()?;
        let book_id = obj
            .get("book_id")
            .and_then(Value::as_str)
            .filter(|id| numeric_id(id).is_some())?;
        let book_type = obj.get("book_type").and_then(Value::as_i64).unwrap_or(0);
        let read_ts = obj
            .get("read_timestamp_ms")
            .and_then(Value::as_i64)
            .filter(|ts| *ts > 0)?;
        let mut entry = json!({
            "book_id": book_id,
            "book_type": book_type,
            "read_timestamp_ms": read_ts,
            "is_delete": obj.get("is_delete").and_then(Value::as_bool).unwrap_or(false),
        });
        for key in [
            "update_timestamp_ms",
            "current_play_position",
            "player_accumulate_total_time",
            "is_listen_mode",
            "chapter_index",
            "use_soft_delete",
        ] {
            if let Some(value) = obj.get(key) {
                entry[key] = value.clone();
            }
        }
        update_datas.push(entry);
    }
    Some(json!({ "update_datas": update_datas }))
}

fn build_bookmark_sync_body(input: &CaptureRequest) -> Value {
    json!({
        "add_bookmark_data": input.add_bookmark_data,
        "del_bookmark_ids": input.del_bookmark_ids,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bookshelf_group_write_preserves_flags_and_requires_a_remote_novel() {
        let input: CaptureRequest = serde_json::from_value(json!({
            "resource": "shelf_update", "cookie": "sessionid=test",
            "book_ids": ["123"], "group_name": "看完的", "modify_time": 1000,
        }))
        .unwrap();
        let mut snapshot = json!({"code": 0, "data": {"book_shelf_info_all": [
            {"book_id": 123, "book_type": 0, "asterisked": true, "is_pin": true}
        ]}});
        assert_eq!(
            shelf_group_update(&snapshot, &input),
            Some(json!({"book_data": [{
                "book_id": "123", "book_type": 0, "group_name": "看完的", "modify_time": 1000,
                "asterisked": true, "is_pin": true, "has_shown": false,
            }]}))
        );
        snapshot["data"]["book_shelf_info_update"] = json!({"del_book_data": [{
            "book_id": "123", "book_type": 0
        }]});
        assert!(shelf_group_update(&snapshot, &input).is_none());
        snapshot["data"].as_object_mut().unwrap().clear();
        assert!(shelf_group_update(&snapshot, &input).is_none());
    }

    #[test]
    fn shelf_add_and_delete_use_official_snake_case_payloads() {
        let add: CaptureRequest = serde_json::from_value(json!({
            "resource": "shelf_add", "cookie": "sessionid=test",
            "book_ids": ["123", "456"], "add_book_source": 1, "modify_time": 1000,
        }))
        .unwrap();
        assert_eq!(
            build_shelf_add_body(&add),
            Some(json!({
                "book_id": ["123", "456"],
                "identify_data": [
                    {"book_id": "123", "book_type": 0, "asterisked": false, "modify_time": 1000},
                    {"book_id": "456", "book_type": 0, "asterisked": false, "modify_time": 1000},
                ],
                "add_book_source": 1,
                "extra": "",
            }))
        );

        let del: CaptureRequest = serde_json::from_value(json!({
            "resource": "shelf_delete", "cookie": "sessionid=test",
            "book_ids": ["123"], "book_type": 1,
        }))
        .unwrap();
        assert_eq!(
            build_shelf_delete_body(&del),
            Some(json!({
                "book_id": ["123"],
                "identify_data": [
                    {"book_id": "123", "book_type": 1, "asterisked": false},
                ],
            }))
        );
    }

    #[test]
    fn progress_upload_and_history_update_match_official_wire_names() {
        let prog: CaptureRequest = serde_json::from_value(json!({
            "resource": "progress_upload", "cookie": "sessionid=test",
            "write_mode": 1,
            "progress_items": [{
                "book_id": "71234567890",
                "item_id": "71234567891",
                "book_type": 0,
                "read_timestamp_ms": 1700000000000i64,
                "item_progress_rate": 42,
                "progress_rate": 15,
            }],
        }))
        .unwrap();
        assert_eq!(
            build_progress_upload_body(&prog),
            Some(json!({
                "books": [{
                    "book_id": "71234567890",
                    "item_id": "71234567891",
                    "book_type": 0,
                    "read_timestamp_ms": 1700000000000i64,
                    "item_progress_rate": 42,
                    "progress_rate": 15,
                }],
                "write_mode": 1,
            }))
        );

        let hist: CaptureRequest = serde_json::from_value(json!({
            "resource": "history_update", "cookie": "sessionid=test",
            "history_items": [{
                "book_id": "71234567890",
                "book_type": 0,
                "read_timestamp_ms": 1700000000000i64,
                "is_delete": false,
            }],
        }))
        .unwrap();
        assert_eq!(
            build_history_update_body(&hist),
            Some(json!({
                "update_datas": [{
                    "book_id": "71234567890",
                    "book_type": 0,
                    "read_timestamp_ms": 1700000000000i64,
                    "is_delete": false,
                }],
            }))
        );

        let bm: CaptureRequest = serde_json::from_value(json!({
            "resource": "bookmark_sync", "cookie": "sessionid=test",
            "add_bookmark_data": [{"book_id": "71234567890", "item_id": "71234567891"}],
            "del_bookmark_ids": ["bm-1"],
        }))
        .unwrap();
        assert_eq!(
            build_bookmark_sync_body(&bm),
            json!({
                "add_bookmark_data": [{"book_id": "71234567890", "item_id": "71234567891"}],
                "del_bookmark_ids": ["bm-1"],
            })
        );
    }
}
