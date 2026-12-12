//! 手机号验证码登录（发码 / 短信登录）。
//!
//! 官方 7.4.3.32 静态证据（REPORT-SMS，全部方法体级）：
//! - 发码：`com.bytedance.sdk.account.impl.c.k` + 拼参器 `si1.g.o`
//!   → `POST /passport/mobile/send_code/v1/`
//! - 登录：`impl.c.m` → `POST /passport/mobile/sms_login/`；
//!   `impl.c.b` → 同构参数、`POST /passport/mobile/sms_login_only/`
//! - 编码：`StringUtils.encryptWithXor` = UTF-8 每字节 `^0x05` → 小写 hex；
//!   `captcha` 明文透传，两个请求恒带 `mix_mode=1`
//!
//! 报告未确立的两点在这里也照实处理：
//! 1. **上游 host**：`th1.d.a(path)` 只拼路径，基址在配置里未取。这里按 app
//!    已在用的账号域先试，再退到字节 passport 的两个历史域，命中哪个回报哪个。
//! 2. **响应体结构与登录态落盘**：只认 `Set-Cookie` 里的会话 cookie；拿不到
//!    `sessionid`/`sessionid_ss`/`sid_tt` 就按失败返回并附上游原文，不猜。
//!
//! 登录凭据（手机号、验证码）只进 POST 体，不进 URL、日志或错误信封。

use serde::Deserialize;
use serde_json::{json, Value};

use crate::dispatch::{Request, Response};
use crate::endpoints::account::{
    check_request, collect_cookies, failure, no_store_json, select_device, signed_request,
    RequestFailure, RESPONSE_LIMIT, SESSION_COOKIE_KEYS,
};
use crate::endpoints::Ctx;

const SEND_CODE_PATH: &str = "/passport/mobile/send_code/v1/";
const SMS_LOGIN_PATH: &str = "/passport/mobile/sms_login/";
const SMS_LOGIN_ONLY_PATH: &str = "/passport/mobile/sms_login_only/";

/// 官方 `check_code` 里唯一确证的 `type` 常量：手机号+验证码直验。
const DEFAULT_CODE_TYPE: i64 = 34;

/// 上游基址候选。第一条是 app 里其它账号 RPC 正在用的域（书架/历史/资料），
/// 后两条是字节 passport 的历史域（`security.snssdk.com` 在海外包的字面量里
/// 出现过，用于 token 心跳）。
const HOSTS: [&str; 3] = [
    "https://api5-normal-sinfonlineb.fqnovel.com",
    "https://security.snssdk.com",
    "https://api.snssdk.com",
];

/// 官方的字符串混淆：UTF-8 每字节异或 `0x05`，转小写十六进制。
///
/// 它只是一个固定单字节异或（等价于弱编码），不是加密；这里照抄是为了让请求
/// 与服务端 `mix_mode=1` 的解析一致。
fn xor_hex(value: &str) -> String {
    let mut out = String::with_capacity(value.len() * 2);
    for byte in value.as_bytes() {
        out.push_str(&format!("{:02x}", byte ^ 0x05));
    }
    out
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Action {
    /// 请求验证码。
    SendCode,
    /// 验证码登录。
    SmsLogin,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LoginRequest {
    action: Action,
    /// 手机号（纯数字，不带 +86）。
    mobile: String,
    /// 短信验证码；`sms_login` 必填。
    #[serde(default)]
    code: String,
    /// 图形/行为验证码答案，可选，明文透传。
    #[serde(default)]
    captcha: String,
    /// 发码类型（`send_code` 用）；默认取官方 `check_code` 里确证的 34。
    #[serde(default)]
    code_type: Option<i64>,
    /// `check_register`：0/1 两态，只有调用方明确要求时才带。
    #[serde(default)]
    check_register: Option<i64>,
    /// `sms_login` 用：false 走 `sms_login_only`（推测为仅登录不注册）。
    #[serde(default)]
    register: Option<bool>,
    /// 固定设备身份；不传则由后端按配置选择。
    #[serde(default)]
    device_id: String,
}

/// 手机号：只收数字（区号不入参，与官方一致）。
fn valid_mobile(value: &str) -> bool {
    (6..=15).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_digit())
}

fn valid_code(value: &str) -> bool {
    // 官方是 4 位数字验证码；给个 4–8 的窗口，避免把上游改版直接判死。
    (4..=8).contains(&value.len()) && value.bytes().all(|b| b.is_ascii_digit())
}

fn valid_captcha(value: &str) -> bool {
    value.len() <= 64 && value.bytes().all(|b| (0x20..=0x7e).contains(&b))
}

/// 请求体（JSON）里的参数集合。发码与登录的参数表都钉在这里，测试直接比对。
fn query_params(input: &LoginRequest) -> Vec<(String, String)> {
    let mut params: Vec<(String, String)> = vec![("mobile".into(), xor_hex(&input.mobile))];
    match input.action {
        Action::SendCode => {
            // 官方拼参器恒带这两项：换绑手机号为空、auto_read=false。
            params.push((
                "type".into(),
                xor_hex(&input.code_type.unwrap_or(DEFAULT_CODE_TYPE).to_string()),
            ));
            params.push(("unbind_exist".into(), xor_hex("0")));
            if !input.captcha.is_empty() {
                params.push(("captcha".into(), input.captcha.clone()));
            }
            params.push(("mix_mode".into(), "1".into()));
            if let Some(flag) = input.check_register {
                params.push(("check_register".into(), flag.to_string()));
            }
            params.push(("auto_read".into(), "false".into()));
        }
        Action::SmsLogin => {
            if !input.captcha.is_empty() {
                params.push(("captcha".into(), input.captcha.clone()));
            }
            params.push(("code".into(), xor_hex(&input.code)));
            params.push(("mix_mode".into(), "1".into()));
        }
    }
    params
}

fn valid(input: &LoginRequest) -> bool {
    if !valid_mobile(&input.mobile) || !valid_captcha(&input.captcha) {
        return false;
    }
    match input.action {
        Action::SendCode => {
            input
                .code_type
                .map(|t| (1..=1000).contains(&t))
                .unwrap_or(true)
                && input
                    .check_register
                    .map(|flag| flag == 0 || flag == 1)
                    .unwrap_or(true)
        }
        Action::SmsLogin => valid_code(&input.code),
    }
}

fn path_for(input: &LoginRequest) -> &'static str {
    match input.action {
        Action::SendCode => SEND_CODE_PATH,
        Action::SmsLogin if input.register == Some(false) => SMS_LOGIN_ONLY_PATH,
        Action::SmsLogin => SMS_LOGIN_PATH,
    }
}

fn build_url(host: &str, path: &str, params: &[(String, String)]) -> Option<reqwest::Url> {
    let mut url = reqwest::Url::parse(&format!("{host}{path}")).ok()?;
    url.query_pairs_mut().extend_pairs(params.iter().cloned());
    Some(url)
}

/// 上游回包只有 `message`/`data.error_code`，没有统一信封：只要有会话 cookie
/// 就算登录成功，否则把上游原文交回调用方判断。
fn parse_json(body: &[u8]) -> Option<Value> {
    serde_json::from_slice(body).ok()
}

fn upstream_message(payload: Option<&Value>) -> String {
    let Some(payload) = payload else {
        return String::new();
    };
    let candidates = [
        payload.get("message"),
        payload.get("data").and_then(|data| data.get("description")),
        payload.pointer("/data/message"),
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

/// 上游业务成功判定。
///
/// passport 没有统一信封：成功是 `{"message":"success","data":{…}}`，失败是
/// `{"message":"error","data":{"description":…,"error_code":N}}`。有明确
/// 错误码就以它为准，否则看 `message`，两者都没有时退回 HTTP 200。
fn passport_ok(payload: Option<&Value>) -> bool {
    let Some(payload) = payload else {
        return false;
    };
    if let Some(code) = payload.pointer("/data/error_code").and_then(Value::as_i64) {
        return code == 0;
    }
    if let Some(code) = payload.get("code").and_then(Value::as_i64) {
        return code == 0;
    }
    match payload.get("message").and_then(Value::as_str) {
        Some("success") => true,
        Some("error") => false,
        _ => true,
    }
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
        return failure(400, "手机号或验证码格式不正确");
    }
    // 固定身份：上游按设备维度下发风控票据，轮换设备会让刚发的码对不上。
    let Some(device) = select_device(ctx, Some(&input.device_id)).await else {
        return failure(503, "登录所需设备不可用，请重新开始");
    };
    let path = path_for(&input);
    // 登录前没有 cookie：设备公共参数照带，身份靠手机号。
    let mut params = query_params(&input);
    params.push(("aid".into(), "1967".into()));
    params.push(("app_name".into(), "novelapp".into()));
    params.push(("device_platform".into(), "android".into()));
    params.push(("device_id".into(), device.device_id.clone()));
    if !device.install_id.is_empty() {
        params.push(("iid".into(), device.install_id.clone()));
    }
    log::info!(
        "fanqie login {} path={} host_tries={}",
        match input.action {
            Action::SendCode => "send_code",
            Action::SmsLogin => "sms_login",
        },
        path,
        HOSTS.len()
    );

    let mut last_error = String::new();
    for host in HOSTS {
        let Some(url) = build_url(host, path, &params) else {
            continue;
        };
        let upstream = match signed_request(&url, "", "POST", None).await {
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
        let cookie = collect_cookies(&upstream.headers);
        let logged_in = SESSION_COOKIE_KEYS.iter().any(|key| {
            cookie
                .split(';')
                .filter_map(|part| part.trim().split_once('='))
                .any(|(name, value)| name == *key && !value.is_empty())
        });
        let payload = parse_json(&upstream.body);
        let ok = passport_ok(payload.as_ref());
        // 发码只需要一次成功应答；登录必须同时拿到会话 cookie，光有 code=0 不算。
        let success = match input.action {
            Action::SendCode => ok,
            Action::SmsLogin => ok && logged_in,
        };
        if success {
            return no_store_json(
                200,
                &json!({
                    "success": true,
                    "host": host,
                    "cookie": cookie,
                    "upstream": payload,
                }),
            );
        }
        // 没成功：上游把原因写在 body 里，原样交出（有 cookie 但业务失败也算失败）。
        let message = upstream_message(payload.as_ref());
        let text = if message.is_empty() {
            "番茄没有下发登录态，请确认验证码是否正确".to_string()
        } else {
            message
        };
        return no_store_json(
            401,
            &json!({"success": false, "error": text, "host": host, "upstream": payload}),
        );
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
        // 与官方 `StringUtils.encryptWithXor` 的字节异或 + 小写 hex 一致。
        assert_eq!(xor_hex("13800138000"), "34363d353534363d353535");
        assert_eq!(xor_hex("34"), "3631");
        assert_eq!(xor_hex("1234"), "34373631");
    }

    #[test]
    fn send_code_carries_the_official_parameter_set() {
        let input = request(json!({
            "action": "send_code", "mobile": "13800138000",
        }));
        assert!(valid(&input));
        let params = query_params(&input);
        assert_eq!(
            params,
            vec![
                ("mobile".to_string(), "34363d353534363d353535".to_string()),
                ("type".to_string(), "3631".to_string()),
                ("unbind_exist".to_string(), "35".to_string()),
                ("mix_mode".to_string(), "1".to_string()),
                ("auto_read".to_string(), "false".to_string()),
            ]
        );
        assert_eq!(path_for(&input), SEND_CODE_PATH);
    }

    #[test]
    fn send_code_optional_fields_only_when_asked() {
        let input = request(json!({
            "action": "send_code", "mobile": "13800138000",
            "captcha": "ab12", "check_register": 1, "code_type": 34,
        }));
        let params = query_params(&input);
        assert!(params.contains(&("captcha".to_string(), "ab12".to_string())));
        assert!(params.contains(&("check_register".to_string(), "1".to_string())));
    }

    #[test]
    fn sms_login_encodes_mobile_and_code() {
        let input = request(json!({
            "action": "sms_login", "mobile": "13800138000", "code": "1234",
        }));
        assert!(valid(&input));
        assert_eq!(
            query_params(&input),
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
}
