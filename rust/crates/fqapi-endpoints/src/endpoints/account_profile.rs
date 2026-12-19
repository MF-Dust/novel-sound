//! 账号资料与 VIP 状态（`/api/novel/account/v1/*`）。
//!
//! 静态证据（官方 7.4.3.32，dex 字符串表 classes4.dex）：
//! - `GET /api/novel/account/v1/info/` → `NovelAccountInfo{balance, ticket}`
//! - `GET /api/novel/account/v1/vip/info/` → `VipInfo{isVip, updateTime,
//!   vipPriceInfo}`，请求模型 `RequestVipInfo` 无字段
//!
//! 这两条走的是官方 SDK 的 account 簇，和书架/历史一样需要登录态，所以沿用
//! [`crate::endpoints::account`] 的 cookie 规则、设备钉定和签名请求：cookie
//! 只进 POST 体，不进 URL、日志或错误信封。
//!
//! 余额与会员状态属于账号敏感数据，响应一律 `cache-control: no-store`。

use serde::Deserialize;
use serde_json::Value;

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, extract_header, failure, no_store_json, push_base_query, select_device,
    signed_request_with_token, upstream_url, valid_cookie, valid_token, RequestFailure,
    INVALID_SESSION, RESPONSE_LIMIT,
};
use crate::endpoints::Ctx;

const ACCOUNT_INFO_PATH: &str = "/api/novel/account/v1/info/";
const ACCOUNT_VIP_PATH: &str = "/api/novel/account/v1/vip/info/";

/// 当前登录用户的公开资料（昵称、头像、会员标记）。
///
/// 不传 `user_id` 时上游回的就是**当前登录用户**，所以这条路由不需要调用方
/// 先知道自己的 uid —— cookie 本身就确定了身份。响应字段来自
/// `UserBaseInfo`：`user_name`、`user_avatar`、`expand_user_avatar`。
const USER_PROFILE_PATH: &str = "/reading/user/basic_info/get/v";

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Resource {
    /// 账户余额与代金券。
    Info,
    /// 会员状态。
    Vip,
    /// 当前登录用户的昵称与头像。
    User,
}

impl Resource {
    fn path(self) -> &'static str {
        match self {
            Resource::Info => ACCOUNT_INFO_PATH,
            Resource::Vip => ACCOUNT_VIP_PATH,
            Resource::User => USER_PROFILE_PATH,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ProfileRequest {
    cookie: String,
    device_id: Option<String>,
    resource: Resource,
    #[serde(default)]
    x_tt_token: String,
}

pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    if let Some(response) = check_request(req, "请使用 POST 读取账号资料", "账号资料参数无效或过长")
    {
        return response;
    }
    let input: ProfileRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "账号资料参数无效"),
    };
    let cookie = input.cookie.trim();
    if !valid_cookie(cookie)
        || (!input.x_tt_token.is_empty() && !valid_token(input.x_tt_token.trim()))
    {
        return failure(400, INVALID_SESSION);
    }
    let req_token = {
        let t = input.x_tt_token.trim();
        if t.is_empty() {
            None
        } else {
            Some(t)
        }
    };
    // 一次账号资料读取固定一个身份；失败不静默换设备。
    let Some(device) = select_device(ctx, input.device_id.as_deref()).await else {
        return failure(503, "读取账号资料所需设备不可用，请重新开始");
    };
    let Some(mut url) = upstream_url(input.resource.path()) else {
        return failure(500, "账号资料接口配置无效");
    };
    push_base_query(&mut url, &device);
    let upstream = match signed_request_with_token(&url, cookie, req_token, "GET", None).await {
        Ok(response) => response,
        Err(RequestFailure::Transport) => return failure(503, "无法初始化账号资料连接"),
        Err(RequestFailure::Upstream) => return failure(502, "无法连接番茄账号接口，请稍后重试"),
    };
    if upstream.status != 200 {
        return failure(502, "番茄未接受账号资料请求，网页登录态可能不兼容 App 接口");
    }
    if upstream.body.len() > RESPONSE_LIMIT {
        return failure(502, "番茄账号资料响应过大，已停止读取");
    }
    let next_token = extract_header(&upstream.headers, "x-tt-token");
    let mut payload: Value = match serde_json::from_slice(&upstream.body) {
        Ok(Value::Object(payload)) => Value::Object(payload),
        _ => return failure(502, "番茄账号资料响应格式不受支持"),
    };
    if payload.get("code").and_then(Value::as_i64) != Some(0) {
        return failure(401, "读取账号资料未获授权，请重新登录");
    }
    payload["_fqapp_device_id"] = Value::String(device.device_id);
    if !next_token.is_empty() {
        payload["_fqapp_x_tt_token"] = Value::String(next_token);
    }
    no_store_json(200, &payload)
}
