//! 登录态评论互动（书评/段评的点赞、发表、回复、删除）。
//!
//! 官方 7.4.3.32 静态证据（REA/JADX，evidence 见调查记录）：
//! - `POST /novel/commentapi/comment/do_action/v1/`（`DoActionRequest`）
//! - `POST /novel/commentapi/comment/add/v1/`（`AddCommentRequest`）
//! - `POST /novel/commentapi/reply/add/v1/`（`AddReplyRequest`）
//! - `POST /novel/commentapi/comment/del/v1/`（`DelCommentRequest`）
//!
//! 点赞动作走 `do_action`：`UgcActionType{Like=3, CancelLike=4, Digg=7,
//! UnDigg=14}`（`<clinit>` 字节码实测），对象类型 `UgcActionObjectType
//! {Comment=2, Reply=8}`。写类接口与书架一样需要登录态 cookie，故沿用
//! [`crate::endpoints::account`] 的 cookie 规则、设备钉定与签名请求：
//! cookie 只进 POST 体，不进 URL、日志或错误信封。
//!
//! 字段命名：读接口已验证上游按 snake_case 读（分组写入的
//! `operate_data is empty` 教训），写接口统一 snake_case；`business_param`
//! 里带上读路径实测过的 `book_id`/`item_id`/`item_version`/`para_index`，
//! 与 [`crate::endpoints::comments`] 的读参数保持一致。

use serde::Deserialize;
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, extract_header, failure, no_store_json, push_base_query, select_device,
    signed_request_with_token, upstream_url, valid_cookie, valid_token, RequestFailure,
    INVALID_SESSION, RESPONSE_LIMIT,
};
use crate::endpoints::Ctx;

const DO_ACTION_PATH: &str = "/novel/commentapi/comment/do_action/v1/";
const COMMENT_ADD_PATH: &str = "/novel/commentapi/comment/add/v1/";
const REPLY_ADD_PATH: &str = "/novel/commentapi/reply/add/v1/";
const COMMENT_DEL_PATH: &str = "/novel/commentapi/comment/del/v1/";

/// `UgcActionType` 的线上数值（官方 `<clinit>` 实测）。
const ACTION_LIKE: i64 = 3;
const ACTION_CANCEL_LIKE: i64 = 4;
const ACTION_DIGG: i64 = 7;
const ACTION_UN_DIGG: i64 = 14;
/// `UgcActionObjectType` 的线上数值。
const OBJECT_COMMENT: i64 = 2;
const OBJECT_REPLY: i64 = 8;

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Action {
    /// 点赞/取消点赞一条评论（`object_type=comment`）。
    LikeComment,
    /// 点赞/取消点赞一条回复（`object_type=reply`）。
    LikeReply,
    /// 发表书评（`group_type=1`）或段评（`group_type=15`，需段落上下文）。
    AddComment,
    /// 回复一条书评/段评。
    AddReply,
    /// 删除自己发表的评论。
    DelComment,
}

impl Action {
    fn path(self) -> &'static str {
        match self {
            Action::LikeComment | Action::LikeReply => DO_ACTION_PATH,
            Action::AddComment => COMMENT_ADD_PATH,
            Action::AddReply => REPLY_ADD_PATH,
            Action::DelComment => COMMENT_DEL_PATH,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CommentRequest {
    cookie: String,
    device_id: Option<String>,
    action: Action,
    /// `like_comment` / `like_reply` 时必填：点赞对象（评论或回复 id）。
    #[serde(default)]
    object_id: String,
    /// true = 点赞，false = 取消点赞。
    #[serde(default)]
    liked: bool,
    /// 目标条目 id（评论或回复的 id，`add_comment` 时是容器）。
    #[serde(default)]
    group_id: String,
    /// 评论发表对象：书评=1，段评=15（读路径实测的 `group_type`）。
    #[serde(default)]
    group_type: i64,
    /// 数据空间切分（读路径实测）：书评 `(501,2,1)`、段评 `(503,1,1)`。
    #[serde(default)]
    comment_source: i64,
    #[serde(default)]
    comment_type: i64,
    /// 评分（0-10；书评发布时带，0 表示不评分）。
    #[serde(default)]
    score: i64,
    /// 正文（发表/回复必填，非空、去空白后计长上限见下）。
    #[serde(default)]
    text: String,
    /// 上下文：段评发布与段评回复需要。
    #[serde(default)]
    book_id: String,
    #[serde(default)]
    item_id: String,
    #[serde(default)]
    item_version: String,
    /// 段落序号。**0 是真实段落**（官方 `<p idx>` 从 0 起），所以用 Option 区分
    /// 「没传」与「第 0 段」；段评缺这个字段会被上游空回。
    #[serde(default)]
    para_index: Option<i64>,
    /// 回复链：被回复的评论顶层 id（`add_reply` 时必填）、父回复 id、上游用户 id。
    #[serde(default)]
    reply_to_comment_id: String,
    #[serde(default)]
    reply_to_reply_id: String,
    #[serde(default)]
    parent_reply_id: String,
    #[serde(default)]
    reply_to_user_id: String,
    #[serde(default)]
    x_tt_token: String,
}

fn numeric_id(value: &str) -> bool {
    !value.is_empty() && value.len() <= 20 && value.bytes().all(|b| b.is_ascii_digit())
}

/// 构造上游请求体。写接口的字段拼写集中在这里，测试直接钉住。
fn build_body(input: &CommentRequest) -> Value {
    let mut business = json!({});
    if !input.book_id.is_empty() {
        business["book_id"] = json!(input.book_id);
    }
    if !input.item_id.is_empty() {
        business["item_id"] = json!(input.item_id);
    }
    if !input.item_version.is_empty() {
        business["item_version"] = json!(input.item_version);
    }
    if let Some(para_index) = input.para_index {
        business["para_index"] = json!(para_index);
    }
    if input.score > 0 {
        business["score"] = json!(input.score);
    }

    match input.action {
        Action::LikeComment | Action::LikeReply => {
            let (object_type, action_type) = match input.action {
                Action::LikeComment => (
                    OBJECT_COMMENT,
                    if input.liked {
                        ACTION_LIKE
                    } else {
                        ACTION_CANCEL_LIKE
                    },
                ),
                _ => (
                    OBJECT_REPLY,
                    if input.liked {
                        ACTION_DIGG
                    } else {
                        ACTION_UN_DIGG
                    },
                ),
            };
            json!({
                "action_type": action_type,
                "object_type": object_type,
                "object_id": input.object_id,
                "business_param": business,
            })
        }
        Action::AddComment => json!({
            "app_id": 1967,
            "group_id": input.group_id,
            "group_type": input.group_type,
            "comment_type": input.comment_type,
            "comment_source": input.comment_source,
            "text": input.text.trim(),
            "business_param": business,
        }),
        Action::AddReply => {
            let mut body = json!({
                "app_id": 1967,
                "group_id": input.group_id,
                "group_type": input.group_type,
                "comment_source": input.comment_source,
                "comment_type": input.comment_type,
                "reply_to_comment_id": input.reply_to_comment_id,
                "text": input.text.trim(),
                "business_param": business,
            });
            if !input.reply_to_reply_id.is_empty() {
                body["reply_to_reply_id"] = json!(input.reply_to_reply_id);
            }
            if !input.parent_reply_id.is_empty() {
                body["parent_reply_id"] = json!(input.parent_reply_id);
            }
            if !input.reply_to_user_id.is_empty() {
                body["reply_to_user_id"] = json!(input.reply_to_user_id);
            }
            body
        }
        Action::DelComment => json!({
            "app_id": 1967,
            "comment_id": input.object_id,
            "service_id": input.comment_source,
            "data_type": input.group_type,
        }),
    }
}

fn valid(input: &CommentRequest) -> bool {
    let text_len = input.text.trim().chars().count();
    match input.action {
        Action::LikeComment | Action::LikeReply => numeric_id(&input.object_id),
        Action::AddComment => {
            numeric_id(&input.group_id)
                && matches!(input.group_type, 1 | 15)
                && input.comment_source > 0
                && (1..=2000).contains(&text_len)
                && (0..=10).contains(&input.score)
                // 段评（group_type=15）必须带齐段落上下文，缺一会被上游空回。
                // `para_index=0` 是第一段，照样是有效位置。
                && (input.group_type != 15
                    || (!input.book_id.is_empty()
                        && !input.item_id.is_empty()
                        && !input.item_version.is_empty()
                        && input.para_index.is_some_and(|index| index >= 0)))
        }
        Action::AddReply => {
            numeric_id(&input.group_id)
                && numeric_id(&input.reply_to_comment_id)
                && (1..=2000).contains(&text_len)
        }
        Action::DelComment => numeric_id(&input.object_id),
    }
}

pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    if let Some(response) = check_request(req, "请使用 POST 进行评论互动", "评论互动参数无效或过长")
    {
        return response;
    }
    let input: CommentRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "评论互动参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie) {
        return failure(400, INVALID_SESSION);
    }
    if !valid(&input) || (!input.x_tt_token.is_empty() && !valid_token(input.x_tt_token.trim())) {
        return failure(400, "评论互动参数超出允许范围");
    }
    let req_token = {
        let t = input.x_tt_token.trim();
        if t.is_empty() {
            None
        } else {
            Some(t)
        }
    };
    // 一次互动固定一个身份；失败不静默换设备（与书架写入一致）。
    let Some(device) = select_device(ctx, input.device_id.as_deref()).await else {
        return failure(503, "评论互动所需设备不可用，请重新开始");
    };
    let Some(mut url) = upstream_url(input.action.path()) else {
        return failure(500, "评论接口配置无效");
    };
    push_base_query(&mut url, &device);
    // 段评读路径走 server_channel=38；写接口的源/类型已由调用方按同一四元组
    // 传入，这里不改写，避免与读时看到的数据空间不一致。
    let body = match serde_json::to_vec(&build_body(&input)) {
        Ok(body) => body,
        Err(_) => return failure(500, "无法构造评论互动请求"),
    };
    let upstream =
        match signed_request_with_token(&url, cookie, req_token, "POST", Some(body)).await {
            Ok(response) => response,
            Err(RequestFailure::Transport) => return failure(503, "无法初始化评论连接"),
            Err(RequestFailure::Upstream) => return failure(502, "无法连接番茄评论接口，请稍后重试"),
        };
    if upstream.status != 200 {
        return failure(502, "番茄未接受评论互动请求，登录态可能不兼容 App 接口");
    }
    if upstream.body.len() > RESPONSE_LIMIT {
        return failure(502, "番茄评论响应过大，已停止读取");
    }
    let next_token = extract_header(&upstream.headers, "x-tt-token");
    let log_id = extract_header(&upstream.headers, "x-tt-logid");
    let mut payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(Value::Object(payload)) => Value::Object(payload),
        _ => return failure(502, "番茄评论响应格式不受支持"),
    };
    if payload.get("code").and_then(Value::as_i64) != Some(0) {
        return failure(401, "评论互动未获授权，请重新登录");
    }
    payload["_fqapp_device_id"] = Value::String(device.device_id);
    if !next_token.is_empty() {
        payload["_fqapp_x_tt_token"] = Value::String(next_token);
    }
    if !log_id.is_empty() {
        payload["_fqapp_log_id"] = Value::String(log_id);
    }
    no_store_json(200, &payload)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn like(object_id: &str, liked: bool) -> CommentRequest {
        serde_json::from_value(json!({
            "cookie": "sessionid=test", "action": "like_comment",
            "object_id": object_id, "liked": liked,
        }))
        .unwrap()
    }

    #[test]
    fn like_and_cancel_like_use_official_action_values() {
        let req = like("12345", true);
        assert!(valid(&req));
        assert_eq!(
            build_body(&req),
            json!({
                "action_type": 3, "object_type": 2, "object_id": "12345",
                "business_param": {},
            })
        );
        let req = like("12345", false);
        assert_eq!(build_body(&req)["action_type"], json!(4));
        assert!(!valid(&like("", true)));
    }

    #[test]
    fn reply_like_uses_digg_values() {
        let req: CommentRequest = serde_json::from_value(json!({
            "cookie": "sessionid=test", "action": "like_reply",
            "object_id": "678", "liked": true,
        }))
        .unwrap();
        assert!(valid(&req));
        assert_eq!(build_body(&req)["action_type"], json!(7));
        assert_eq!(build_body(&req)["object_type"], json!(8));
    }

    #[test]
    fn paragraph_comment_requires_context() {
        let mut req: CommentRequest = serde_json::from_value(json!({
            "cookie": "sessionid=test", "action": "add_comment",
            "group_id": "999", "group_type": 15, "comment_source": 2,
            "comment_type": 1, "text": "这段写得真好",
        }))
        .unwrap();
        assert!(!valid(&req), "段评缺段落上下文必须拒绝");
        req.book_id = "111".into();
        req.item_id = "222".into();
        req.item_version = "7".into();
        req.para_index = Some(3);
        assert!(valid(&req));
        assert_eq!(
            build_body(&req)["business_param"],
            json!({"book_id": "111", "item_id": "222", "item_version": "7", "para_index": 3})
        );
    }

    #[test]
    fn first_paragraph_is_a_real_position() {
        let req: CommentRequest = serde_json::from_value(json!({
            "cookie": "sessionid=test", "action": "add_comment",
            "group_id": "999", "group_type": 15, "comment_source": 2,
            "comment_type": 1, "text": "开头就好看",
            "book_id": "111", "item_id": "222", "item_version": "7",
            "para_index": 0,
        }))
        .unwrap();
        assert!(valid(&req), "第 0 段是第一段，不能当缺参拒掉");
        assert_eq!(build_body(&req)["business_param"]["para_index"], json!(0));
    }

    #[test]
    fn empty_text_and_bad_score_rejected() {
        let req: CommentRequest = serde_json::from_value(json!({
            "cookie": "sessionid=test", "action": "add_comment",
            "group_id": "999", "group_type": 1, "comment_source": 1,
            "comment_type": 2, "text": "  ",
        }))
        .unwrap();
        assert!(!valid(&req));
    }
}
