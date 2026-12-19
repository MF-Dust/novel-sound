//! 手机号验证码登录（发码 / 短信登录）与会话生命周期（注销 / 心跳 / 账号信息）。
//!
//! 官方 7.4.3.32 静态证据（REPORT-SMS + REA 反编译）：
//! - Host：`th1.d.a(path)` 恒拼接 `https://security.snssdk.com` + path
//! - 发码：`pf7.h.s` → `pf7.h.a(24, 1, mobile, captcha, null)` → `si1.g.o`
//!   → `POST /passport/mobile/send_code/v1/`（`type=24`, `unbind_exist=1`, `auto_read=0`）
//! - 登录：`impl.c.m` → `POST /passport/mobile/sms_login/`；
//!   `impl.c.b` → 同构参数、`POST /passport/mobile/sms_login_only/`
//! - 编码：`StringUtils.encryptWithXor` = UTF-8 每字节 `^0x05` → 小写 hex；
//!   `captcha` 明文透传，两个请求恒带 `mix_mode=1`
//! - 生命周期：`TTTokenManager.logout` → `POST /passport/user/logout/`；
//!   `token.b.e` → `GET /passport/token/beat/v2/?scene=&first_beat=`；
//!   `token.b.a` → `GET /passport/account/info/v2/`
//!
//! 登录凭据（手机号、验证码、cookie、token）只进 POST 体，不进 URL、日志或错误信封。

use serde::Deserialize;
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, collect_cookies, extract_header, failure, merge_cookie_header, no_store_json,
    push_base_query, select_device, signed_form_request, signed_request_with_token, valid_cookie,
    valid_token, RequestFailure, INVALID_SESSION, RESPONSE_LIMIT, SESSION_COOKIE_KEYS,
};
use crate::endpoints::Ctx;

const SEND_CODE_PATH: &str = "/passport/mobile/send_code/v1/";
const SMS_LOGIN_PATH: &str = "/passport/mobile/sms_login/";
const SMS_LOGIN_ONLY_PATH: &str = "/passport/mobile/sms_login_only/";
const LOGOUT_PATH: &str = "/passport/user/logout/";
const TOKEN_BEAT_PATH: &str = "/passport/token/beat/v2/";
const ACCOUNT_INFO_PATH: &str = "/passport/account/info/v2/";

/// 官方 7.4.3.32 `pf7.h.s` → `pf7.h.a(24, 1, mobile, captcha, null)` 确证的发码默认值。
const DEFAULT_CODE_TYPE: i64 = 24;
const DEFAULT_UNBIND_EXIST: i64 = 1;

/// 上游基址候选：官方 `th1.d.a(path)` 固定为 `https://security.snssdk.com`，
/// 其余两条仅在首个域名返回非 200 或网络错误时作为回退。
const HOSTS: [&str; 3] = [
    "https://security.snssdk.com",
    "https://api5-normal-sinfonlineb.fqnovel.com",
    "https://api.snssdk.com",
];

/// 官方的字符串混淆：UTF-8 每字节异或 `0x05`，转小写十六进制。
fn xor_hex(value: &str) -> String {
    let mut out = String::with_capacity(value.len() * 2);
    for byte in value.as_bytes() {
        out.push_str(&format!("{:02x}", byte ^ 0x05));
    }
    out
}

#[derive(Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum Action {
    /// 请求验证码。
    SendCode,
    /// 验证码登录。
    SmsLogin,
    /// 官方登出（`POST /passport/user/logout/`）。
    Logout,
    /// 官方 token 心跳（`GET /passport/token/beat/v2/`）。
    TokenBeat,
    /// 官方账号信息（`GET /passport/account/info/v2/`）。
    AccountInfo,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LoginRequest {
    action: Action,
    /// 手机号（纯数字，不带 +86）；仅 `send_code` / `sms_login` 必填。
    #[serde(default)]
    mobile: String,
    /// 短信验证码；`sms_login` 必填。
    #[serde(default)]
    code: String,
    /// 图形/行为验证码答案，可选，明文透传。
    #[serde(default)]
    captcha: String,
    /// 发码类型（`send_code` 用）；默认官方 `pf7.h.s` 的 24。
    #[serde(default)]
    code_type: Option<i64>,
    /// `unbind_exist`：默认官方 `pf7.h.s` 的 1。
    #[serde(default)]
    unbind_exist: Option<i64>,
    /// `is6Digits`：官方 6 位验证码开关打开时传 `"1"`。
    #[serde(default)]
    is_6_digits: bool,
    /// `check_register`：0/1 两态，只有调用方明确要求时才带。
    #[serde(default)]
    check_register: Option<i64>,
    /// `sms_login` 用：false 走 `sms_login_only`（仅登录不注册）。
    #[serde(default)]
    register: Option<bool>,
    /// 固定设备身份；不传则由后端按配置选择。
    #[serde(default)]
    device_id: String,
    /// 既有会话 cookie；`logout` / `token_beat` / `account_info` 用。
    #[serde(default)]
    cookie: String,
    /// 既有 `X-Tt-Token`；可选透传。
    #[serde(default)]
    x_tt_token: String,
    /// `logout_from`（官方 `TTTokenManager.logout` 参数）。
    #[serde(default)]
    logout_from: String,
    /// `token_beat` 的 `scene`（`boot` / `polling` / `wap_login`）。
    #[serde(default)]
    scene: String,
    /// `token_beat` 的 `first_beat`。
    #[serde(default)]
    first_beat: bool,
}

fn valid_mobile(value: &str) -> bool {
    (6..=15).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_digit())
}

fn valid_code(value: &str) -> bool {
    (4..=8).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_digit())
}

fn valid_captcha(value: &str) -> bool {
    value.len() <= 64 && value.bytes().all(|b| (0x20..=0x7e).contains(&b))
}

fn valid_scene(value: &str) -> bool {
    value.is_empty() || matches!(value, "boot" | "polling" | "wap_login" | "normal")
}

/// 表单/请求参数集合。发码与登录参数严格对齐官方 `si1.g.o` / `impl.c.m` / `impl.c.b`。
fn form_params(input: &LoginRequest) -> Vec<(String, String)> {
    match input.action {
        Action::SendCode => {
            let mut params = vec![
                ("mobile".into(), xor_hex(&input.mobile)),
                (
                    "type".into(),
                    xor_hex(&input.code_type.unwrap_or(DEFAULT_CODE_TYPE).to_string()),
                ),
                (
                    "unbind_exist".into(),
                    xor_hex(
                        &input
                            .unbind_exist
                            .unwrap_or(DEFAULT_UNBIND_EXIST)
                            .to_string(),
                    ),
                ),
            ];
            if !input.captcha.is_empty() {
                params.push(("captcha".into(), input.captcha.clone()));
            }
            params.push(("mix_mode".into(), "1".into()));
            if let Some(flag) = input.check_register {
                params.push(("check_register".into(), flag.to_string()));
            }
            params.push(("auto_read".into(), "0".into()));
            if input.is_6_digits {
                params.push(("is6Digits".into(), "1".into()));
            }
            params
        }
        Action::SmsLogin => {
            let mut params = vec![("mobile".into(), xor_hex(&input.mobile))];
            if !input.captcha.is_empty() {
                params.push(("captcha".into(), input.captcha.clone()));
            }
            params.push(("code".into(), xor_hex(&input.code)));
            params.push(("mix_mode".into(), "1".into()));
            params
        }
        Action::Logout => {
            let from = if input.logout_from.trim().is_empty() {
                "user_logout"
            } else {
                input.logout_from.trim()
            };
            vec![("logout_from".into(), from.into())]
        }
        Action::TokenBeat | Action::AccountInfo => Vec::new(),
    }
}

fn valid(input: &LoginRequest) -> bool {
    if !input.x_tt_token.is_empty() && !valid_token(input.x_tt_token.trim()) {
        return false;
    }
    match input.action {
        Action::SendCode => {
            valid_mobile(&input.mobile)
                && valid_captcha(&input.captcha)
                && input
                    .code_type
                    .map(|t| (1..=1000).contains(&t))
                    .unwrap_or(true)
                && input.unbind_exist.map(|u| u == 0 || u == 1).unwrap_or(true)
                && input
                    .check_register
                    .map(|flag| flag == 0 || flag == 1)
                    .unwrap_or(true)
        }
        Action::SmsLogin => {
            valid_mobile(&input.mobile) && valid_captcha(&input.captcha) && valid_code(&input.code)
        }
        Action::Logout => valid_cookie(input.cookie.trim()) && input.logout_from.len() <= 64,
        Action::TokenBeat => valid_cookie(input.cookie.trim()) && valid_scene(input.scene.trim()),
        Action::AccountInfo => valid_cookie(input.cookie.trim()),
    }
}

fn path_for(input: &LoginRequest) -> &'static str {
    match input.action {
        Action::SendCode => SEND_CODE_PATH,
        Action::SmsLogin if input.register == Some(false) => SMS_LOGIN_ONLY_PATH,
        Action::SmsLogin => SMS_LOGIN_PATH,
        Action::Logout => LOGOUT_PATH,
        Action::TokenBeat => TOKEN_BEAT_PATH,
        Action::AccountInfo => ACCOUNT_INFO_PATH,
    }
}

fn build_url(
    host: &str,
    path: &str,
    device: &fqapi_upstream::device::Device,
    input: &LoginRequest,
) -> Option<url::Url> {
    let mut url = url::Url::parse(&format!("{host}{path}")).ok()?;
    push_base_query(&mut url, device);
    if input.action == Action::TokenBeat {
        let scene = if input.scene.trim().is_empty() {
            "polling"
        } else {
            input.scene.trim()
        };
        url.query_pairs_mut().extend_pairs([
            ("scene", scene),
            (
                "first_beat",
                if input.first_beat { "true" } else { "false" },
            ),
        ]);
    }
    Some(url)
}

fn parse_json(body: &[u8]) -> Option<Value> {
    serde_json::from_slice(body).ok()
}

fn upstream_error_code(payload: Option<&Value>) -> Option<i64> {
    let payload = payload?;
    payload
        .pointer("/data/error_code")
        .and_then(Value::as_i64)
        .or_else(|| payload.get("error_code").and_then(Value::as_i64))
        .or_else(|| payload.get("code").and_then(Value::as_i64))
}

fn upstream_message(payload: Option<&Value>) -> String {
    let Some(payload) = payload else {
        return String::new();
    };
    let candidates = [
        payload.pointer("/data/description"),
        payload.pointer("/data/message"),
        payload.get("description"),
        payload.get("message"),
    ];
    for candidate in candidates.into_iter().flatten() {
        if let Some(text) = candidate.as_str() {
            let text = text.trim();
            if !text.is_empty() {
                return text.chars().take(200).collect();
            }
        }
    }
    String::new()
}

fn passport_ok(payload: Option<&Value>) -> bool {
    let Some(payload) = payload else {
        return false;
    };
    if let Some(code) = upstream_error_code(Some(payload)) {
        return code == 0;
    }
    match payload.get("message").and_then(Value::as_str) {
        Some("success") => true,
        Some("error") => false,
        _ => true,
    }
}

fn extract_str(payload: Option<&Value>, pointer: &str) -> Option<String> {
    payload
        .and_then(|p| p.pointer(pointer))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

pub async fn handle(ctx: &Ctx, req: &Request) -> Response {
    if let Some(response) = check_request(req, "请使用 POST 进行番茄登录", "登录参数无效或过长")
    {
        return response;
    }
    let input: LoginRequest = match serde_json::from_slice(&req.body) {
        Ok(input) => input,
        Err(_) => return failure(400, "登录参数无效"),
    };
    if !valid(&input) {
        let msg = match input.action {
            Action::Logout | Action::TokenBeat | Action::AccountInfo => INVALID_SESSION,
            _ => "手机号或验证码格式不正确",
        };
        return failure(400, msg);
    }
    // 固定身份：上游按设备维度下发风控票据与 token，轮换设备会让刚发的码或会话对不上。
    let Some(device) = select_device(ctx, Some(&input.device_id)).await else {
        return failure(503, "登录所需设备不可用，请重新开始");
    };
    let path = path_for(&input);
    let params = form_params(&input);
    let req_cookie = input.cookie.trim();
    let req_token = {
        let t = input.x_tt_token.trim();
        if t.is_empty() {
            None
        } else {
            Some(t)
        }
    };
    log::info!(
        "fanqie login {} path={} host_tries={} has_cookie={} has_token={}",
        match input.action {
            Action::SendCode => "send_code",
            Action::SmsLogin => "sms_login",
            Action::Logout => "logout",
            Action::TokenBeat => "token_beat",
            Action::AccountInfo => "account_info",
        },
        path,
        HOSTS.len(),
        !req_cookie.is_empty(),
        req_token.is_some(),
    );

    let mut last_error = String::new();
    for host in HOSTS {
        let Some(url) = build_url(host, path, &device, &input) else {
            continue;
        };
        let upstream = match input.action {
            Action::SendCode | Action::SmsLogin => {
                signed_form_request(&url, "", req_token, &params).await
            }
            Action::Logout => signed_form_request(&url, req_cookie, req_token, &params).await,
            Action::TokenBeat | Action::AccountInfo => {
                signed_request_with_token(&url, req_cookie, req_token, "GET", None).await
            }
        };
        let upstream = match upstream {
            Ok(response) => response,
            Err(RequestFailure::Transport) => return failure(503, "无法初始化登录连接"),
            Err(RequestFailure::Upstream) => {
                last_error = "无法连接番茄登录接口".to_string();
                continue;
            }
        };
        if upstream.status != 200 {
            last_error = format!("番茄登录接口返回 HTTP {}", upstream.status);
            continue;
        }
        if upstream.body.len() > RESPONSE_LIMIT {
            return failure(502, "番茄登录响应过大，已停止读取");
        }
        let cookie = if req_cookie.is_empty() {
            collect_cookies(&upstream.headers)
        } else {
            merge_cookie_header(req_cookie, &upstream.headers)
        };
        let x_tt_token = extract_header(&upstream.headers, "x-tt-token");
        let log_id = extract_header(&upstream.headers, "x-tt-logid");
        let logged_in = SESSION_COOKIE_KEYS.iter().any(|key| {
            cookie
                .split(';')
                .filter_map(|part| part.trim().split_once('='))
                .any(|(name, value)| name == *key && !value.is_empty())
        });
        let payload = parse_json(&upstream.body);
        let ok = passport_ok(payload.as_ref());
        let error_code = upstream_error_code(payload.as_ref());
        let success = match input.action {
            Action::SendCode | Action::Logout | Action::TokenBeat | Action::AccountInfo => ok,
            Action::SmsLogin => ok && logged_in,
        };
        if success {
            let mut body = json!({
                "success": true,
                "host": host,
                "device_id": device.device_id,
                "cookie": cookie,
                "upstream": payload,
            });
            if !x_tt_token.is_empty() {
                body["x_tt_token"] = json!(x_tt_token);
            }
            if !log_id.is_empty() {
                body["log_id"] = json!(log_id);
            }
            return no_store_json(200, &body);
        }
        let message = upstream_message(payload.as_ref());
        let text = if message.is_empty() {
            match input.action {
                Action::SmsLogin => "番茄没有下发登录态，请确认验证码是否正确".to_string(),
                _ => "番茄账号接口拒绝了本次请求".to_string(),
            }
        } else {
            message
        };
        let mut body = json!({
            "success": false,
            "error": text,
            "host": host,
            "device_id": device.device_id,
            "upstream": payload,
        });
        if let Some(code) = error_code {
            body["error_code"] = json!(code);
        }
        if let Some(captcha) = extract_str(payload.as_ref(), "/data/captcha") {
            body["captcha"] = json!(captcha);
        }
        if let Some(conf) = extract_str(
            payload.as_ref(),
            "/data/verify_center_secondary_decision_conf",
        ) {
            body["verify_conf"] = json!(conf);
        }
        if error_code == Some(1075) {
            if let Some(cancel_token) = extract_str(payload.as_ref(), "/data/token") {
                body["cancel_token"] = json!(cancel_token);
            }
        }
        if !x_tt_token.is_empty() {
            body["x_tt_token"] = json!(x_tt_token);
        }
        if !log_id.is_empty() {
            body["log_id"] = json!(log_id);
        }
        return no_store_json(401, &body);
    }
    failure(
        502,
        if last_error.is_empty() {
            "番茄登录接口不可用"
        } else {
            last_error.as_str()
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(value: Value) -> LoginRequest {
        serde_json::from_value(value).unwrap()
    }

    #[test]
    fn xor_matches_the_official_helper() {
        assert_eq!(xor_hex("13800138000"), "34363d353534363d353535");
        assert_eq!(xor_hex("24"), "3731");
        assert_eq!(xor_hex("1"), "34");
        assert_eq!(xor_hex("1234"), "34373631");
    }

    #[test]
    fn primary_host_matches_official_security_snssdk() {
        assert_eq!(HOSTS[0], "https://security.snssdk.com");
    }

    #[test]
    fn send_code_carries_the_official_74332_parameter_set() {
        let input = request(json!({
            "action": "send_code", "mobile": "13800138000",
        }));
        assert!(valid(&input));
        assert_eq!(
            form_params(&input),
            vec![
                ("mobile".to_string(), "34363d353534363d353535".to_string()),
                ("type".to_string(), "3731".to_string()),
                ("unbind_exist".to_string(), "34".to_string()),
                ("mix_mode".to_string(), "1".to_string()),
                ("auto_read".to_string(), "0".to_string()),
            ]
        );
        assert_eq!(path_for(&input), SEND_CODE_PATH);
    }

    #[test]
    fn send_code_optional_fields_only_when_asked() {
        let input = request(json!({
            "action": "send_code", "mobile": "13800138000",
            "captcha": "ab12", "check_register": 1, "code_type": 24,
            "unbind_exist": 0, "is_6_digits": true,
        }));
        let params = form_params(&input);
        assert!(params.contains(&("captcha".to_string(), "ab12".to_string())));
        assert!(params.contains(&("check_register".to_string(), "1".to_string())));
        assert!(params.contains(&("unbind_exist".to_string(), "35".to_string())));
        assert!(params.contains(&("is6Digits".to_string(), "1".to_string())));
    }

    #[test]
    fn sms_login_encodes_mobile_and_code() {
        let input = request(json!({
            "action": "sms_login", "mobile": "13800138000", "code": "1234",
        }));
        assert!(valid(&input));
        assert_eq!(
            form_params(&input),
            vec![
                ("mobile".to_string(), "34363d353534363d353535".to_string()),
                ("code".to_string(), "34373631".to_string()),
                ("mix_mode".to_string(), "1".to_string()),
            ]
        );
        assert_eq!(path_for(&input), SMS_LOGIN_PATH);
    }

    #[test]
    fn sms_login_only_switches_the_path() {
        let input = request(json!({
            "action": "sms_login", "mobile": "13800138000", "code": "1234",
            "register": false,
        }));
        assert_eq!(path_for(&input), SMS_LOGIN_ONLY_PATH);
    }

    #[test]
    fn lifecycle_actions_route_to_official_passport_paths() {
        let logout = request(json!({
            "action": "logout", "cookie": "sessionid=abc",
        }));
        assert!(valid(&logout));
        assert_eq!(path_for(&logout), LOGOUT_PATH);
        assert_eq!(
            form_params(&logout),
            vec![("logout_from".to_string(), "user_logout".to_string())]
        );

        let beat = request(json!({
            "action": "token_beat", "cookie": "sessionid=abc",
            "scene": "boot", "first_beat": true,
        }));
        assert!(valid(&beat));
        assert_eq!(path_for(&beat), TOKEN_BEAT_PATH);

        let info = request(json!({
            "action": "account_info", "cookie": "sessionid=abc",
        }));
        assert!(valid(&info));
        assert_eq!(path_for(&info), ACCOUNT_INFO_PATH);
    }

    #[test]
    fn rejects_bad_input() {
        assert!(!valid(&request(
            json!({"action": "sms_login", "mobile": "13800138000"})
        )));
        assert!(!valid(&request(
            json!({"action": "sms_login", "mobile": "13800138000", "code": "12"})
        )));
        assert!(!valid(&request(
            json!({"action": "send_code", "mobile": "138-0013"})
        )));
        assert!(!valid(&request(
            json!({"action": "send_code", "mobile": "13800138000", "check_register": 2})
        )));
        assert!(!valid(&request(json!({"action": "logout", "cookie": ""}))));
        assert!(!valid(&request(
            json!({"action": "token_beat", "cookie": "sessionid=abc", "scene": "bogus"})
        )));
    }

    #[test]
    fn passport_envelope_decides_success() {
        assert!(passport_ok(Some(
            &json!({"message": "success", "data": {}})
        )));
        assert!(!passport_ok(Some(&json!({
            "message": "error",
            "data": {"description": "验证码错误", "error_code": 1001}
        }))));
        assert!(passport_ok(Some(&json!({"data": {"error_code": 0}}))));
        assert!(!passport_ok(None));
    }

    #[test]
    fn cookies_keep_session_values_and_drop_attributes() {
        let headers = vec![
            (
                "set-cookie".to_string(),
                "sessionid=abc123; Path=/; Domain=.fqnovel.com; HttpOnly".to_string(),
            ),
            ("Set-Cookie".to_string(), "sid_tt=xyz; Path=/".to_string()),
            (
                "set-cookie".to_string(),
                "sessionid=abc456; Path=/".to_string(),
            ),
            ("set-cookie".to_string(), "empty=; Path=/".to_string()),
        ];
        let cookie = collect_cookies(&headers);
        assert_eq!(cookie, "sessionid=abc456; sid_tt=xyz");
    }

    #[test]
    fn extracts_cancel_captcha_and_secondary_verify_fields() {
        let payload = json!({
            "message": "error",
            "data": {
                "error_code": 2046,
                "verify_center_secondary_decision_conf": "{\"scene\":\"sms\"}",
                "captcha": "BASE64IMG",
                "token": "CANCEL_TOK"
            }
        });
        assert_eq!(upstream_error_code(Some(&payload)), Some(2046));
        assert_eq!(
            extract_str(
                Some(&payload),
                "/data/verify_center_secondary_decision_conf"
            )
            .as_deref(),
            Some("{\"scene\":\"sms\"}")
        );
        assert_eq!(
            extract_str(Some(&payload), "/data/captcha").as_deref(),
            Some("BASE64IMG")
        );
        assert_eq!(
            extract_str(Some(&payload), "/data/token").as_deref(),
            Some("CANCEL_TOK")
        );
    }
}
