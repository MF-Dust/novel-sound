#![allow(clippy::result_large_err)]

use std::fmt;
use std::sync::{Arc, Once};
use std::time::{Duration, Instant};

use futures::StreamExt;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, ACCEPT, AUTHORIZATION, CONTENT_TYPE};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{mpsc, watch};
use url::Url;

use crate::prompt::{
    ai_build_probe_system_prompt, ai_json_schema_projection, ai_schema_projection_hash,
    AiChatMessage, AiOutputMode,
};

pub const DEFAULT_STREAM_IDLE_TIMEOUT: Duration = Duration::from_secs(60);
const PROGRESS_EMIT_INTERVAL: Duration = Duration::from_millis(80);

/// Reasoning budget forwarded to OpenAI-compatible or DeepSeek providers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AiReasoningEffort {
    Auto,
    Off,
    Low,
    Medium,
    High,
    Max,
}

impl AiReasoningEffort {
    pub fn parse(raw: Option<&str>) -> Self {
        match raw {
            Some("off") | Some("none") | Some("disabled") => Self::Off,
            Some("low") => Self::Low,
            Some("medium") => Self::Medium,
            Some("high") => Self::High,
            Some("max") | Some("xhigh") => Self::Max,
            _ => Self::Auto,
        }
    }

    pub fn wire(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Off => "none",
            Self::Low => "low",
            Self::Medium => "medium",
            Self::High => "high",
            Self::Max => "max",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AiUsageStatus {
    Known,
    Partial,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiUsage {
    pub prompt_tokens: Option<u64>,
    pub completion_tokens: Option<u64>,
    pub total_tokens: Option<u64>,
    pub cached_tokens: Option<u64>,
    pub reasoning_tokens: Option<u64>,
    pub status: AiUsageStatus,
}

impl Default for AiUsage {
    fn default() -> Self {
        Self {
            prompt_tokens: None,
            completion_tokens: None,
            total_tokens: None,
            cached_tokens: None,
            reasoning_tokens: None,
            status: AiUsageStatus::Unknown,
        }
    }
}

impl AiUsage {
    pub fn has_any_known(&self) -> bool {
        self.prompt_tokens.is_some()
            || self.completion_tokens.is_some()
            || self.total_tokens.is_some()
            || self.cached_tokens.is_some()
            || self.reasoning_tokens.is_some()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiStreamProgress {
    pub reasoning_chars: usize,
    pub content_chars: usize,
    pub estimated_tokens: u64,
    pub attempt: u32,
    pub exact: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AiStreamEvent {
    Delta {
        content_delta: String,
        reasoning_delta: String,
    },
    Progress(AiStreamProgress),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiProviderProfile {
    pub id: String,
    pub base_url: String,
    pub output_mode: AiOutputMode,
    pub temperature: f64,
    pub reasoning_effort: AiReasoningEffort,
}

impl AiProviderProfile {
    pub fn is_deepseek(&self) -> bool {
        if self.id == "deepseek" {
            return true;
        }
        Url::parse(&self.base_url)
            .ok()
            .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()))
            .is_some_and(|h| h.ends_with("deepseek.com"))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiNetworkError {
    pub code: String,
    pub message: String,
    pub status_code: Option<u16>,
    pub retryable: bool,
    pub retry_after_ms: Option<u64>,
    pub usage: Option<AiUsage>,
    pub raw_content: Option<String>,
}

impl AiNetworkError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            status_code: None,
            retryable: false,
            retry_after_ms: None,
            usage: None,
            raw_content: None,
        }
    }
}

impl fmt::Display for AiNetworkError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for AiNetworkError {}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiProviderResponse {
    pub content: String,
    pub reasoning: String,
    pub usage: AiUsage,
    pub finish_reason: Option<String>,
    pub latency_ms: u64,
    pub raw_response_bytes: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiModelCapability {
    pub key: String,
    pub provider_id: String,
    pub endpoint: String,
    pub api_family: String,
    pub model_id: String,
    pub output_mode: AiOutputMode,
    pub schema_strict: bool,
    pub schema_projection_hash: String,
    pub ok: bool,
    pub detail: Option<String>,
}

#[derive(Debug, Clone)]
pub struct AiCompletionRequest {
    pub profile: AiProviderProfile,
    pub api_key: String,
    pub model: String,
    pub messages: Vec<AiChatMessage>,
    pub output_mode: AiOutputMode,
    pub timeout: Duration,
    pub stream_idle_timeout: Duration,
    pub stream: bool,
    pub attempt: u32,
    pub json_response: bool,
    pub allow_localhost: bool,
    pub extra_headers: Vec<(String, String)>,
}

impl AiCompletionRequest {
    pub fn new(
        profile: AiProviderProfile,
        api_key: impl Into<String>,
        model: impl Into<String>,
        messages: Vec<AiChatMessage>,
    ) -> Self {
        let output_mode = profile.output_mode;
        Self {
            profile,
            api_key: api_key.into(),
            model: model.into(),
            messages,
            output_mode,
            timeout: Duration::from_secs(120),
            stream_idle_timeout: DEFAULT_STREAM_IDLE_TIMEOUT,
            stream: false,
            attempt: 1,
            json_response: true,
            allow_localhost: false,
            extra_headers: Vec::new(),
        }
    }
}

/// Outcome of feeding a raw byte chunk into [`SseAccumulator`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SseChunkOutcome {
    Continue,
    Done,
}

/// Stateful OpenAI / DeepSeek Chat Completions SSE parser.
pub struct SseAccumulator {
    line_buf: Vec<u8>,
    pub content: String,
    pub reasoning: String,
    pub usage: AiUsage,
    pub finish_reason: Option<String>,
    attempt: u32,
    last_emit: Option<Instant>,
    last_len: usize,
    raw_api_key: String,
    trimmed_api_key: String,
}

impl SseAccumulator {
    pub fn new(attempt: u32, api_key: &str) -> Self {
        Self {
            line_buf: Vec::new(),
            content: String::new(),
            reasoning: String::new(),
            usage: AiUsage::default(),
            finish_reason: None,
            attempt,
            last_emit: None,
            last_len: 0,
            raw_api_key: api_key.to_string(),
            trimmed_api_key: api_key.trim().to_string(),
        }
    }

    pub fn feed_bytes<F>(
        &mut self,
        chunk: &[u8],
        mut on_event: F,
    ) -> Result<SseChunkOutcome, AiNetworkError>
    where
        F: FnMut(AiStreamEvent),
    {
        self.line_buf.extend_from_slice(chunk);
        while let Some(pos) = self.line_buf.iter().position(|&b| b == b'\n') {
            let mut line_bytes = self.line_buf.drain(..=pos).collect::<Vec<u8>>();
            // Drop trailing '\n' and optional '\r'.
            if line_bytes.last() == Some(&b'\n') {
                line_bytes.pop();
            }
            if line_bytes.last() == Some(&b'\r') {
                line_bytes.pop();
            }
            let line = String::from_utf8_lossy(&line_bytes);
            if self.process_line(&line, &mut on_event)? == SseChunkOutcome::Done {
                return Ok(SseChunkOutcome::Done);
            }
        }
        Ok(SseChunkOutcome::Continue)
    }

    /// Flushes any trailing partial line without `\n` and emits final progress.
    pub fn finish<F>(&mut self, mut on_event: F) -> Result<(), AiNetworkError>
    where
        F: FnMut(AiStreamEvent),
    {
        if !self.line_buf.is_empty() {
            let mut tail = std::mem::take(&mut self.line_buf);
            if tail.last() == Some(&b'\r') {
                tail.pop();
            }
            let line = String::from_utf8_lossy(&tail);
            let _ = self.process_line(&line, &mut on_event)?;
        }
        self.emit_progress(true, &mut on_event);
        Ok(())
    }

    fn process_line<F>(
        &mut self,
        line: &str,
        on_event: &mut F,
    ) -> Result<SseChunkOutcome, AiNetworkError>
    where
        F: FnMut(AiStreamEvent),
    {
        let Some(rest) = line.strip_prefix("data:") else {
            return Ok(SseChunkOutcome::Continue);
        };
        let data = rest.trim();
        if data.is_empty() {
            return Ok(SseChunkOutcome::Continue);
        }
        if data == "[DONE]" {
            return Ok(SseChunkOutcome::Done);
        }

        let parsed: Value = serde_json::from_str(data).map_err(|err| {
            let mut net_err = AiNetworkError::new(
                "API_ERROR",
                redact_key(
                    &format!("SSE JSON 解析失败：{err}"),
                    &self.raw_api_key,
                    &self.trimmed_api_key,
                ),
            );
            net_err.usage = self.usage.has_any_known().then(|| self.usage.clone());
            net_err.raw_content = Some(self.content.clone());
            net_err
        })?;

        let Some(map) = parsed.as_object() else {
            return Ok(SseChunkOutcome::Continue);
        };

        if map.get("error").is_some_and(|v| !v.is_null()) {
            let msg = extract_error_message(data, &self.raw_api_key, &self.trimmed_api_key);
            let mut err = AiNetworkError::new("API_ERROR", msg);
            err.usage = self.usage.has_any_known().then(|| self.usage.clone());
            err.raw_content = Some(self.content.clone());
            return Err(err);
        }

        if let Some(raw_usage) = map.get("usage").filter(|v| !v.is_null()) {
            self.usage = parse_usage(raw_usage);
        }

        let mut content_delta = String::new();
        let mut reasoning_delta = String::new();

        if let Some(choices) = map.get("choices").and_then(Value::as_array) {
            for choice in choices {
                let Some(choice_obj) = choice.as_object() else {
                    continue;
                };
                if let Some(delta) = choice_obj.get("delta").and_then(Value::as_object) {
                    let r_delta = delta
                        .get("reasoning_content")
                        .or_else(|| delta.get("reasoning"))
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    if !r_delta.is_empty() {
                        self.reasoning.push_str(r_delta);
                        reasoning_delta.push_str(r_delta);
                    }
                    if let Some(c_delta) = delta.get("content").and_then(Value::as_str) {
                        if !c_delta.is_empty() {
                            self.content.push_str(c_delta);
                            content_delta.push_str(c_delta);
                        }
                    }
                }
                if let Some(finish) = choice_obj.get("finish_reason").and_then(Value::as_str) {
                    if !finish.is_empty() {
                        self.finish_reason = Some(finish.to_string());
                    }
                }
            }
        }

        if !content_delta.is_empty() || !reasoning_delta.is_empty() {
            on_event(AiStreamEvent::Delta {
                content_delta,
                reasoning_delta,
            });
        }

        let total_len = self.content.len() + self.reasoning.len();
        if total_len != self.last_len {
            self.last_len = total_len;
            self.emit_progress(false, on_event);
        }

        Ok(SseChunkOutcome::Continue)
    }

    fn emit_progress<F>(&mut self, force: bool, on_event: &mut F)
    where
        F: FnMut(AiStreamEvent),
    {
        let now = Instant::now();
        if !force {
            if let Some(last) = self.last_emit {
                if now.duration_since(last) < PROGRESS_EMIT_INTERVAL {
                    return;
                }
            }
        }
        self.last_emit = Some(now);
        let estimated = estimate_stream_tokens(&self.reasoning, &self.content);
        let exact = self.usage.completion_tokens.is_some();
        on_event(AiStreamEvent::Progress(AiStreamProgress {
            reasoning_chars: self.reasoning.chars().count(),
            content_chars: self.content.chars().count(),
            estimated_tokens: self.usage.completion_tokens.unwrap_or(estimated),
            attempt: self.attempt,
            exact,
        }));
    }
}

/// Async Chat Completions client supporting SSE streaming and one-shot requests.
#[derive(Clone)]
pub struct AiChatCompletionsClient {
    client: reqwest::Client,
}

impl AiChatCompletionsClient {
    pub fn new() -> Result<Self, AiNetworkError> {
        ensure_crypto_provider();
        let tls = build_tls_config().map_err(|e| AiNetworkError::new("TLS_INIT_ERROR", e))?;
        let client = reqwest::Client::builder()
            .tls_backend_preconfigured(tls)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| AiNetworkError::new("CLIENT_INIT_ERROR", e.to_string()))?;
        Ok(Self { client })
    }

    pub fn with_client(client: reqwest::Client) -> Self {
        Self { client }
    }

    pub fn response_format(mode: AiOutputMode) -> Value {
        match mode {
            AiOutputMode::JsonObject => json!({ "type": "json_object" }),
            AiOutputMode::JsonSchema => json!({
                "type": "json_schema",
                "json_schema": {
                    "name": "ai_edits_v1",
                    "strict": true,
                    "schema": ai_json_schema_projection(),
                }
            }),
        }
    }

    pub fn endpoint(base_url: &str) -> Result<Url, AiNetworkError> {
        let mut value = base_url.trim().trim_end_matches('/').to_string();
        if !value.ends_with("/chat/completions") {
            value.push_str("/chat/completions");
        }
        Url::parse(&value).map_err(|_| AiNetworkError::new("INVALID_BASE_URL", "Base URL 无效"))
    }

    pub fn validate_base_url(base_url: &str, allow_localhost: bool) -> Result<Url, AiNetworkError> {
        let parsed = Url::parse(base_url.trim())
            .map_err(|_| AiNetworkError::new("INVALID_BASE_URL", "Base URL 无效"))?;
        let Some(host) = parsed.host_str() else {
            return Err(AiNetworkError::new("INVALID_BASE_URL", "Base URL 无效"));
        };
        if host.is_empty() {
            return Err(AiNetworkError::new("INVALID_BASE_URL", "Base URL 无效"));
        }
        if parsed.scheme() == "https" {
            return Ok(parsed);
        }
        let local = matches!(host, "localhost" | "127.0.0.1" | "::1" | "[::1]");
        if parsed.scheme() == "http" && allow_localhost && local {
            return Ok(parsed);
        }
        Err(AiNetworkError::new(
            "INSECURE_BASE_URL",
            "仅允许 HTTPS；本机 localhost 调试地址需要显式开启",
        ))
    }

    pub fn build_request_body(req: &AiCompletionRequest) -> Value {
        let mut map = serde_json::Map::new();
        map.insert("model".to_string(), json!(req.model));
        map.insert("messages".to_string(), json!(req.messages));
        map.insert("stream".to_string(), json!(req.stream));
        if req.stream {
            map.insert("stream_options".to_string(), json!({"include_usage": true}));
        }
        map.insert("temperature".to_string(), json!(req.profile.temperature));

        if req.profile.reasoning_effort != AiReasoningEffort::Auto {
            if req.profile.is_deepseek() {
                if req.profile.reasoning_effort == AiReasoningEffort::Off {
                    map.insert("thinking".to_string(), json!({"type": "disabled"}));
                } else {
                    map.insert("thinking".to_string(), json!({"type": "enabled"}));
                    map.insert(
                        "reasoning_effort".to_string(),
                        json!(req.profile.reasoning_effort.wire()),
                    );
                }
            } else {
                map.insert(
                    "reasoning_effort".to_string(),
                    json!(req.profile.reasoning_effort.wire()),
                );
            }
        }

        if req.json_response {
            map.insert(
                "response_format".to_string(),
                Self::response_format(req.output_mode),
            );
        }
        Value::Object(map)
    }

    /// Executes a streaming or one-shot completion, forwarding stream events to `events_tx`.
    pub async fn complete(
        &self,
        req: &AiCompletionRequest,
        cancel: Option<watch::Receiver<bool>>,
        events_tx: Option<mpsc::UnboundedSender<AiStreamEvent>>,
    ) -> Result<AiProviderResponse, AiNetworkError> {
        self.complete_with_callback(req, cancel, |event| {
            if let Some(tx) = &events_tx {
                let _ = tx.send(event);
            }
        })
        .await
    }

    /// Executes a streaming or one-shot completion with a synchronous event callback.
    pub async fn complete_with_callback<F>(
        &self,
        req: &AiCompletionRequest,
        mut cancel: Option<watch::Receiver<bool>>,
        mut on_event: F,
    ) -> Result<AiProviderResponse, AiNetworkError>
    where
        F: FnMut(AiStreamEvent) + Send,
    {
        if is_cancelled(&cancel) {
            return Err(aborted_error(None, None));
        }

        Self::validate_base_url(&req.profile.base_url, req.allow_localhost)?;
        let trimmed_key = req.api_key.trim();
        if trimmed_key.is_empty() {
            return Err(AiNetworkError::new("MISSING_KEY", "还没有填写 API Key"));
        }
        if req.model.trim().is_empty() {
            return Err(AiNetworkError::new("MISSING_MODEL", "还没有选择模型"));
        }

        let url = Self::endpoint(&req.profile.base_url)?;
        let body = Self::build_request_body(req);

        let mut headers = HeaderMap::new();
        let auth_val = HeaderValue::from_str(&format!("Bearer {trimmed_key}"))
            .map_err(|_| AiNetworkError::new("INVALID_HEADER", "API Key 包含无效请求头字符"))?;
        headers.insert(AUTHORIZATION, auth_val);
        headers.insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
        headers.insert(
            ACCEPT,
            HeaderValue::from_static(if req.stream {
                "text/event-stream"
            } else {
                "application/json"
            }),
        );
        for (k, v) in &req.extra_headers {
            let name = HeaderName::from_bytes(k.as_bytes()).map_err(|e| {
                AiNetworkError::new("INVALID_HEADER", format!("无效请求头名称：{e}"))
            })?;
            let val = HeaderValue::from_str(v)
                .map_err(|e| AiNetworkError::new("INVALID_HEADER", format!("无效请求头值：{e}")))?;
            headers.insert(name, val);
        }

        let started = Instant::now();
        let send_fut = self
            .client
            .post(url)
            .headers(headers)
            .body(body.to_string())
            .send();

        let response = race_timeout_and_cancel_res(req.timeout, &mut cancel, send_fut)
            .await
            .map_err(|kind| match kind {
                RaceFailure::Timeout => {
                    timeout_error("请求超时。请求可能已经到达服务商，未自动重发")
                }
                RaceFailure::Cancelled => aborted_error(None, None),
                RaceFailure::Inner(err) => AiNetworkError {
                    code: "NETWORK_ERROR".to_string(),
                    message: redact_key(&format!("网络请求失败：{err}"), &req.api_key, trimmed_key),
                    status_code: None,
                    retryable: true,
                    retry_after_ms: None,
                    usage: None,
                    raw_content: None,
                },
            })?;

        let status = response.status().as_u16();
        if (300..400).contains(&status) {
            return Err(AiNetworkError::new(
                "REDIRECT_BLOCKED",
                "服务商返回重定向，已阻止携带凭据跟随",
            ));
        }

        let retry_after_ms = response
            .headers()
            .get("retry-after")
            .and_then(|v| v.to_str().ok())
            .and_then(parse_retry_after_ms);

        if status != 200 {
            let err_bytes = race_timeout_and_cancel_res(
                req.timeout
                    .saturating_sub(started.elapsed())
                    .min(Duration::from_secs(30)),
                &mut cancel,
                response.bytes(),
            )
            .await
            .map_err(|kind| match kind {
                RaceFailure::Timeout => {
                    timeout_error("读取错误响应超时。请求可能已经到达服务商，未自动重发")
                }
                RaceFailure::Cancelled => aborted_error(None, None),
                RaceFailure::Inner(err) => AiNetworkError {
                    code: "NETWORK_ERROR".to_string(),
                    message: redact_key(&format!("网络请求失败：{err}"), &req.api_key, trimmed_key),
                    status_code: None,
                    retryable: true,
                    retry_after_ms: None,
                    usage: None,
                    raw_content: None,
                },
            })?;
            let text = String::from_utf8_lossy(&err_bytes);
            return Err(AiNetworkError {
                code: status_code_name(status).to_string(),
                message: extract_error_message(&text, &req.api_key, trimmed_key),
                status_code: Some(status),
                retryable: status == 408 || status == 429 || status >= 500,
                retry_after_ms,
                usage: None,
                raw_content: None,
            });
        }

        if req.stream {
            return self
                .consume_stream(
                    response,
                    started,
                    req,
                    trimmed_key,
                    &mut cancel,
                    &mut on_event,
                )
                .await;
        }

        let body_bytes = race_timeout_and_cancel_res(
            req.timeout.saturating_sub(started.elapsed()),
            &mut cancel,
            response.bytes(),
        )
        .await
        .map_err(|kind| match kind {
            RaceFailure::Timeout => timeout_error("请求超时。请求可能已经到达服务商，未自动重发"),
            RaceFailure::Cancelled => aborted_error(None, None),
            RaceFailure::Inner(err) => AiNetworkError {
                code: "NETWORK_ERROR".to_string(),
                message: redact_key(&format!("网络请求失败：{err}"), &req.api_key, trimmed_key),
                status_code: None,
                retryable: true,
                retry_after_ms: None,
                usage: None,
                raw_content: None,
            },
        })?;

        let raw_response_bytes = body_bytes.len();
        let text = String::from_utf8_lossy(&body_bytes);
        let parsed: Value = serde_json::from_str(&text)
            .map_err(|_| AiNetworkError::new("API_ERROR", "服务商返回了非 JSON 响应"))?;
        let Some(map) = parsed.as_object() else {
            return Err(AiNetworkError::new("API_ERROR", "服务商响应结构无效"));
        };
        let Some(choices) = map.get("choices").and_then(Value::as_array) else {
            return Err(AiNetworkError::new(
                "RESPONSE_EMPTY",
                "服务商没有返回 choices",
            ));
        };
        let Some(first) = choices.first().and_then(Value::as_object) else {
            return Err(AiNetworkError::new(
                "RESPONSE_EMPTY",
                "服务商没有返回 choices",
            ));
        };
        let message = first.get("message").and_then(Value::as_object);
        let finish_reason = first
            .get("finish_reason")
            .and_then(Value::as_str)
            .map(|s| s.to_string());

        if let Some(refusal) = message
            .and_then(|m| m.get("refusal"))
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
        {
            return Err(AiNetworkError::new(
                "REFUSAL",
                redact_key(
                    &format!("模型拒绝了本次请求：{refusal}"),
                    &req.api_key,
                    trimmed_key,
                ),
            ));
        }

        let usage = map
            .get("usage")
            .filter(|v| !v.is_null())
            .map(parse_usage)
            .unwrap_or_default();
        let content = message
            .and_then(|m| m.get("content"))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let reasoning = message
            .and_then(|m| m.get("reasoning_content").or_else(|| m.get("reasoning")))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();

        finalize_response(
            content,
            reasoning,
            usage,
            finish_reason,
            started.elapsed().as_millis() as u64,
            raw_response_bytes,
        )
    }

    async fn consume_stream<F>(
        &self,
        response: reqwest::Response,
        started: Instant,
        req: &AiCompletionRequest,
        trimmed_key: &str,
        cancel: &mut Option<watch::Receiver<bool>>,
        on_event: &mut F,
    ) -> Result<AiProviderResponse, AiNetworkError>
    where
        F: FnMut(AiStreamEvent),
    {
        let mut acc = SseAccumulator::new(req.attempt, &req.api_key);
        let mut raw_response_bytes = 0usize;
        let mut stream = response.bytes_stream();

        loop {
            let remaining = req.timeout.saturating_sub(started.elapsed());
            let next_chunk = race_timeout_and_cancel(
                remaining.min(req.stream_idle_timeout),
                cancel,
                stream.next(),
            )
            .await;
            let maybe_chunk = match next_chunk {
                Ok(c) => c,
                Err(RaceAbort::Timeout) if remaining <= req.stream_idle_timeout => {
                    return Err(AiNetworkError {
                        usage: Some(acc.usage),
                        raw_content: Some(acc.content),
                        ..timeout_error("请求总耗时超过限制，未自动重发")
                    });
                }
                Err(RaceAbort::Timeout) => {
                    return Err(AiNetworkError {
                        code: "STREAM_TIMEOUT".to_string(),
                        message: format!(
                            "输出中断：{} 秒没有收到新内容。请求可能已经到达服务商，未自动重发",
                            req.stream_idle_timeout.as_secs()
                        ),
                        status_code: None,
                        retryable: false,
                        retry_after_ms: None,
                        usage: Some(acc.usage),
                        raw_content: Some(acc.content),
                    });
                }
                Err(RaceAbort::Cancelled) => {
                    return Err(aborted_error(Some(acc.usage), Some(acc.content)));
                }
            };

            let Some(chunk_res) = maybe_chunk else {
                break;
            };
            let chunk = chunk_res.map_err(|err| AiNetworkError {
                code: "NETWORK_ERROR".to_string(),
                message: redact_key(&format!("网络请求失败：{err}"), &req.api_key, trimmed_key),
                status_code: None,
                retryable: true,
                retry_after_ms: None,
                usage: Some(acc.usage.clone()),
                raw_content: Some(acc.content.clone()),
            })?;
            raw_response_bytes += chunk.len();
            if acc.feed_bytes(&chunk, &mut *on_event)? == SseChunkOutcome::Done {
                break;
            }
        }

        acc.finish(on_event)?;
        finalize_response(
            acc.content,
            acc.reasoning,
            acc.usage,
            acc.finish_reason,
            started.elapsed().as_millis() as u64,
            raw_response_bytes,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn probe(
        &self,
        profile: &AiProviderProfile,
        api_key: &str,
        model: &str,
        output_mode: AiOutputMode,
        timeout: Duration,
        allow_localhost: bool,
        cancel: Option<watch::Receiver<bool>>,
    ) -> Result<AiModelCapability, AiNetworkError> {
        let key = ai_capability_key(&profile.id, &profile.base_url, model, output_mode)?;
        let endpoint = Self::endpoint(&profile.base_url)?.to_string();
        let mut req = AiCompletionRequest::new(
            profile.clone(),
            api_key,
            model,
            vec![
                AiChatMessage {
                    role: "system".to_string(),
                    content: ai_build_probe_system_prompt(output_mode),
                },
                AiChatMessage {
                    role: "user".to_string(),
                    content: "这是连接测试。请返回 {\"edits\":[]}。".to_string(),
                },
            ],
        );
        req.output_mode = output_mode;
        req.timeout = timeout;
        req.allow_localhost = allow_localhost;

        match self.complete(&req, cancel, None).await {
            Ok(_) => Ok(AiModelCapability {
                key,
                provider_id: profile.id.clone(),
                endpoint,
                api_family: "chat.completions".to_string(),
                model_id: model.to_string(),
                output_mode,
                schema_strict: output_mode == AiOutputMode::JsonSchema,
                schema_projection_hash: ai_schema_projection_hash(),
                ok: true,
                detail: None,
            }),
            Err(err) if err.code == "REQUEST_ABORTED" => Err(err),
            Err(err) => Ok(AiModelCapability {
                key,
                provider_id: profile.id.clone(),
                endpoint,
                api_family: "chat.completions".to_string(),
                model_id: model.to_string(),
                output_mode,
                schema_strict: false,
                schema_projection_hash: ai_schema_projection_hash(),
                ok: false,
                detail: Some(err.message),
            }),
        }
    }
}

pub fn ai_capability_key(
    provider_id: &str,
    base_url: &str,
    model_id: &str,
    mode: AiOutputMode,
) -> Result<String, AiNetworkError> {
    let endpoint = AiChatCompletionsClient::endpoint(base_url)?.to_string();
    Ok(json!([
        provider_id,
        endpoint,
        "chat.completions",
        model_id,
        mode.wire(),
        ai_schema_projection_hash(),
    ])
    .to_string())
}

fn finalize_response(
    content: String,
    reasoning: String,
    usage: AiUsage,
    finish_reason: Option<String>,
    latency_ms: u64,
    raw_response_bytes: usize,
) -> Result<AiProviderResponse, AiNetworkError> {
    if content.trim().is_empty() {
        let msg = if finish_reason.as_deref() == Some("length") {
            "模型输出被长度限制截断"
        } else {
            "模型返回了空内容"
        };
        return Err(AiNetworkError {
            code: "RESPONSE_EMPTY".to_string(),
            message: msg.to_string(),
            status_code: None,
            retryable: false,
            retry_after_ms: None,
            usage: Some(usage),
            raw_content: Some(content),
        });
    }
    if finish_reason.as_deref() == Some("length") {
        return Err(AiNetworkError {
            code: "FINISH_REASON_LENGTH".to_string(),
            message: "模型输出被长度限制截断".to_string(),
            status_code: None,
            retryable: false,
            retry_after_ms: None,
            usage: Some(usage),
            raw_content: Some(content),
        });
    }
    if finish_reason.as_deref() == Some("content_filter") {
        return Err(AiNetworkError {
            code: "FINISH_REASON_CONTENT_FILTER".to_string(),
            message: "模型输出被内容过滤".to_string(),
            status_code: None,
            retryable: false,
            retry_after_ms: None,
            usage: Some(usage),
            raw_content: Some(content),
        });
    }
    Ok(AiProviderResponse {
        content,
        reasoning,
        usage,
        finish_reason,
        latency_ms,
        raw_response_bytes,
    })
}

pub(crate) fn parse_usage(raw: &Value) -> AiUsage {
    let Some(map) = raw.as_object() else {
        return AiUsage::default();
    };
    let prompt_tokens = value_u64(map.get("prompt_tokens"));
    let completion_tokens = value_u64(map.get("completion_tokens"));
    let total_tokens = value_u64(map.get("total_tokens"));
    let prompt_details = map.get("prompt_tokens_details").and_then(Value::as_object);
    let completion_details = map
        .get("completion_tokens_details")
        .and_then(Value::as_object);
    let cached_tokens = prompt_details
        .and_then(|d| value_u64(d.get("cached_tokens")))
        .or_else(|| value_u64(map.get("prompt_cache_hit_tokens")));
    let reasoning_tokens = completion_details.and_then(|d| value_u64(d.get("reasoning_tokens")));

    let any = prompt_tokens.is_some()
        || completion_tokens.is_some()
        || total_tokens.is_some()
        || cached_tokens.is_some()
        || reasoning_tokens.is_some();
    let status = if !any {
        AiUsageStatus::Unknown
    } else if prompt_tokens.is_some() && (completion_tokens.is_some() || total_tokens.is_some()) {
        AiUsageStatus::Known
    } else {
        AiUsageStatus::Partial
    };

    AiUsage {
        prompt_tokens,
        completion_tokens,
        total_tokens,
        cached_tokens,
        reasoning_tokens,
        status,
    }
}

fn value_u64(v: Option<&Value>) -> Option<u64> {
    let val = v?;
    if let Some(u) = val.as_u64() {
        return Some(u);
    }
    val.as_f64()
        .filter(|n| n.is_finite() && *n >= 0.0)
        .map(|n| n as u64)
}

fn estimate_stream_tokens(reasoning: &str, content: &str) -> u64 {
    let mut units = 0.0f64;
    for ch in reasoning.chars().chain(content.chars()) {
        let cp = ch as u32;
        let cjk = (0x4E00..=0x9FFF).contains(&cp)
            || (0x3040..=0x30FF).contains(&cp)
            || (0xAC00..=0xD7AF).contains(&cp);
        units += if cjk { 1.0 } else { 0.25 };
    }
    units.ceil() as u64
}

fn status_code_name(status: u16) -> &'static str {
    match status {
        401 | 403 => "AUTH_ERROR",
        404 => "MODEL_OR_ENDPOINT_NOT_FOUND",
        408 => "TIMEOUT",
        429 => "RATE_LIMITED",
        500..=599 => "SERVER_ERROR",
        400 | 422 => "REQUEST_REJECTED",
        _ => "API_ERROR",
    }
}

fn parse_retry_after_ms(raw: &str) -> Option<u64> {
    let secs = raw.trim().parse::<u64>().ok()?;
    (secs > 0).then(|| secs.saturating_mul(1000))
}

fn redact_key(text: &str, raw_key: &str, trimmed_key: &str) -> String {
    let mut out = if !raw_key.is_empty() {
        text.replace(raw_key, "[REDACTED]")
    } else {
        text.to_string()
    };
    if !trimmed_key.is_empty() {
        out = out.replace(trimmed_key, "[REDACTED]");
    }
    out
}

fn extract_error_message(text: &str, raw_key: &str, trimmed_key: &str) -> String {
    if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(text) {
        let msg = map
            .get("error")
            .and_then(Value::as_object)
            .and_then(|e| e.get("message"))
            .or_else(|| map.get("message"))
            .and_then(Value::as_str);
        if let Some(m) = msg.filter(|s| !s.trim().is_empty()) {
            let safe = redact_key(m, raw_key, trimmed_key);
            return safe.chars().take(300).collect();
        }
    }
    if text.trim().is_empty() {
        "服务商请求失败".to_string()
    } else {
        format!("服务商请求失败（{} 字节）", text.len())
    }
}

fn timeout_error(message: &str) -> AiNetworkError {
    AiNetworkError {
        code: "TIMEOUT".to_string(),
        message: message.to_string(),
        status_code: None,
        retryable: false,
        retry_after_ms: None,
        usage: None,
        raw_content: None,
    }
}

fn aborted_error(usage: Option<AiUsage>, raw_content: Option<String>) -> AiNetworkError {
    AiNetworkError {
        code: "REQUEST_ABORTED".to_string(),
        message: "请求已停止。请求可能已经到达服务商，未自动重发".to_string(),
        status_code: None,
        retryable: false,
        retry_after_ms: None,
        usage,
        raw_content,
    }
}

fn is_cancelled(cancel: &Option<watch::Receiver<bool>>) -> bool {
    cancel.as_ref().is_some_and(|rx| *rx.borrow())
}

async fn wait_for_cancel(cancel: &mut Option<watch::Receiver<bool>>) {
    let Some(rx) = cancel.as_mut() else {
        std::future::pending::<()>().await;
        return;
    };
    if *rx.borrow() {
        return;
    }
    while rx.changed().await.is_ok() {
        if *rx.borrow() {
            return;
        }
    }
    std::future::pending::<()>().await;
}

enum RaceAbort {
    Timeout,
    Cancelled,
}

enum RaceFailure<E> {
    Timeout,
    Cancelled,
    Inner(E),
}

async fn race_timeout_and_cancel<F, T>(
    timeout: Duration,
    cancel: &mut Option<watch::Receiver<bool>>,
    fut: F,
) -> Result<T, RaceAbort>
where
    F: std::future::Future<Output = T>,
{
    tokio::select! {
        biased;
        _ = wait_for_cancel(cancel) => Err(RaceAbort::Cancelled),
        _ = tokio::time::sleep(timeout) => Err(RaceAbort::Timeout),
        _ = std::future::ready(()), if timeout.is_zero() => Err(RaceAbort::Timeout),
        res = fut => Ok(res),
    }
}

async fn race_timeout_and_cancel_res<F, T, E>(
    timeout: Duration,
    cancel: &mut Option<watch::Receiver<bool>>,
    fut: F,
) -> Result<T, RaceFailure<E>>
where
    F: std::future::Future<Output = Result<T, E>>,
{
    match race_timeout_and_cancel(timeout, cancel, fut).await {
        Ok(Ok(v)) => Ok(v),
        Ok(Err(e)) => Err(RaceFailure::Inner(e)),
        Err(RaceAbort::Timeout) => Err(RaceFailure::Timeout),
        Err(RaceAbort::Cancelled) => Err(RaceFailure::Cancelled),
    }
}

fn ensure_crypto_provider() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

fn build_tls_config() -> Result<rustls::ClientConfig, String> {
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| format!("tls protocol versions: {e}"))?
        .with_root_certificates(roots)
        .with_no_client_auth();
    Ok(config)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_profile(id: &str, base_url: &str) -> AiProviderProfile {
        AiProviderProfile {
            id: id.to_string(),
            base_url: base_url.to_string(),
            output_mode: AiOutputMode::JsonObject,
            temperature: 0.2,
            reasoning_effort: AiReasoningEffort::Auto,
        }
    }

    #[test]
    fn endpoint_and_url_validation_match_dart() {
        assert_eq!(
            AiChatCompletionsClient::endpoint("https://api.deepseek.com/")
                .unwrap()
                .as_str(),
            "https://api.deepseek.com/chat/completions"
        );
        assert_eq!(
            AiChatCompletionsClient::endpoint("https://api.openai.com/v1")
                .unwrap()
                .as_str(),
            "https://api.openai.com/v1/chat/completions"
        );
        assert_eq!(
            AiChatCompletionsClient::endpoint("https://api.openai.com/v1/chat/completions")
                .unwrap()
                .as_str(),
            "https://api.openai.com/v1/chat/completions"
        );

        assert!(
            AiChatCompletionsClient::validate_base_url("https://api.openai.com/v1", false).is_ok()
        );
        assert_eq!(
            AiChatCompletionsClient::validate_base_url("http://example.com/v1", false)
                .unwrap_err()
                .code,
            "INSECURE_BASE_URL"
        );
        assert_eq!(
            AiChatCompletionsClient::validate_base_url("http://127.0.0.1:8080/v1", false)
                .unwrap_err()
                .code,
            "INSECURE_BASE_URL"
        );
        assert!(
            AiChatCompletionsClient::validate_base_url("http://127.0.0.1:8080/v1", true).is_ok()
        );
        assert!(AiChatCompletionsClient::validate_base_url("http://[::1]:8080/v1", true).is_ok());
    }

    #[test]
    fn request_body_handles_deepseek_and_openai_reasoning() {
        let mut ds = test_profile("deepseek", "https://api.deepseek.com");
        ds.reasoning_effort = AiReasoningEffort::Off;
        let req_off = AiCompletionRequest::new(ds.clone(), "sk-123", "deepseek-chat", vec![]);
        let body_off = AiChatCompletionsClient::build_request_body(&req_off);
        assert_eq!(body_off["thinking"]["type"], "disabled");
        assert!(body_off.get("reasoning_effort").is_none());

        ds.reasoning_effort = AiReasoningEffort::High;
        let req_high = AiCompletionRequest::new(ds, "sk-123", "deepseek-reasoner", vec![]);
        let body_high = AiChatCompletionsClient::build_request_body(&req_high);
        assert_eq!(body_high["thinking"]["type"], "enabled");
        assert_eq!(body_high["reasoning_effort"], "high");

        let mut oai = test_profile("openai", "https://api.openai.com/v1");
        oai.reasoning_effort = AiReasoningEffort::Medium;
        let mut req_oai = AiCompletionRequest::new(oai, "sk-123", "gpt-5", vec![]);
        req_oai.output_mode = AiOutputMode::JsonSchema;
        let body_oai = AiChatCompletionsClient::build_request_body(&req_oai);
        assert_eq!(body_oai["reasoning_effort"], "medium");
        assert!(body_oai.get("thinking").is_none());
        assert_eq!(body_oai["response_format"]["type"], "json_schema");
    }

    #[test]
    fn sse_accumulator_parses_split_utf8_deltas_reasoning_and_usage() {
        let mut acc = SseAccumulator::new(1, "sk-secret");
        let mut events = Vec::new();

        let sse_payload = concat!(
            ": keepalive\n",
            "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"思\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"edits\\\":[]}\"},\"finish_reason\":\"stop\"}]}\n",
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"total_tokens\":15,\"prompt_tokens_details\":{\"cached_tokens\":4},\"completion_tokens_details\":{\"reasoning_tokens\":2}}}\n",
            "data: [DONE]\n"
        );
        // Split across a multi-byte UTF-8 character ("思" is 3 bytes) to verify buffering.
        let bytes = sse_payload.as_bytes();
        let split_at = sse_payload.find("思").unwrap() + 1;
        assert_eq!(
            acc.feed_bytes(&bytes[..split_at], |ev| events.push(ev))
                .unwrap(),
            SseChunkOutcome::Continue
        );
        assert_eq!(
            acc.feed_bytes(&bytes[split_at..], |ev| events.push(ev))
                .unwrap(),
            SseChunkOutcome::Done
        );
        acc.finish(|ev| events.push(ev)).unwrap();

        assert_eq!(acc.reasoning, "思");
        assert_eq!(acc.content, "{\"edits\":[]}");
        assert_eq!(acc.finish_reason.as_deref(), Some("stop"));
        assert_eq!(acc.usage.prompt_tokens, Some(10));
        assert_eq!(acc.usage.completion_tokens, Some(5));
        assert_eq!(acc.usage.cached_tokens, Some(4));
        assert_eq!(acc.usage.reasoning_tokens, Some(2));
        assert_eq!(acc.usage.status, AiUsageStatus::Known);
        assert!(events.iter().any(|e| matches!(
            e,
            AiStreamEvent::Progress(p) if p.exact && p.estimated_tokens == 5
        )));
    }

    #[test]
    fn sse_accumulator_redacts_api_key_in_error_events() {
        let mut acc = SseAccumulator::new(1, " sk-secret-key ");
        let err = acc
            .feed_bytes(
                b"data: {\"error\":{\"message\":\"bad key sk-secret-key rejected\"}}\n",
                |_| {},
            )
            .unwrap_err();
        assert_eq!(err.code, "API_ERROR");
        assert!(!err.message.contains("sk-secret-key"));
        assert!(err.message.contains("[REDACTED]"));
    }

    #[tokio::test]
    async fn stream_deadline_keeps_partial_output_even_when_idle_timeout_is_longer() {
        use std::io::{Read, Write};
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (finish, wait) = std::sync::mpsc::channel::<()>();
        let server = std::thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            // Drain the request; the byte count is irrelevant for this stub server.
            let _drained = socket.read(&mut [0; 4096]).unwrap();
            socket.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n").unwrap();
            let _ = wait.recv_timeout(Duration::from_secs(3));
        });
        let client = AiChatCompletionsClient::new().unwrap();
        let mut req = AiCompletionRequest::new(test_profile("test", &url), "test", "test", vec![]);
        req.allow_localhost = true;
        req.stream = true;
        req.timeout = Duration::from_millis(500);
        req.stream_idle_timeout = Duration::from_secs(2);
        let err = client.complete(&req, None, None).await.unwrap_err();
        drop(finish);
        server.join().unwrap();
        assert_eq!(err.code, "TIMEOUT");
        assert_eq!(err.raw_content.as_deref(), Some("partial"));
        assert!(!err.retryable);
    }

    #[tokio::test]
    async fn complete_aborts_immediately_when_watch_is_cancelled() {
        let client = AiChatCompletionsClient::new().unwrap();
        let (tx, rx) = watch::channel(true);
        let req = AiCompletionRequest::new(
            test_profile("openai", "https://api.openai.com/v1"),
            "sk-test",
            "gpt-5",
            vec![AiChatMessage {
                role: "user".to_string(),
                content: "hi".to_string(),
            }],
        );
        let err = client.complete(&req, Some(rx), None).await.unwrap_err();
        assert_eq!(err.code, "REQUEST_ABORTED");
        drop(tx);
    }
}
