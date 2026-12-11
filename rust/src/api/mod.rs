//! flutter_rust_bridge surface - the public entry point of the Rust core.
//!
//! Architecture decision and consequences:
//! .agents/notes/implemented/architecture/2026-09-23-rust-native-core-migration.md
//! Behaviour contract: docs/migration/rust-migration-contracts.md
//!
//! Flutter calls [request] for every backend call; the loopback HTTP adapter
//! (`server.rs`) serves the same routes to external HTTP clients. Requests
//! carry an id so they can be cancelled: cancelling drops the in-flight dispatch
//! future, which tears down the awaiting reqwest call, any retry backoff and
//! any not-yet-submitted write. A write that the filesystem has already accepted
//! is not rolled back - Tokio file I/O is not cancellable once submitted - so
//! cancellation is a "stop the work", not a transaction.

use std::collections::HashMap;
use std::future::Future;
#[cfg(target_os = "android")]
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use once_cell::sync::Lazy;
use tokio::sync::RwLock;
use tokio_util::sync::CancellationToken;

use crate::config::Config;
use crate::device::DevicePool;
use crate::dispatch::Response;
use crate::endpoints::{Ctx, Server};
use crate::filter::FilterManager;
use crate::sign::Manager;
use crate::upstream::UpstreamClient;

pub use crate::reader::{
    AiSnapshotDto, BlockDialogueRangesDto, BlockReplacementDto, DialogueRangeDto, ParsedBlkSpan,
    ParsedChapter, ParsedChapterBlock, PreparedChapterResult, ReplacementRuleInput,
    RuleValidationOutcome, TextOffsetEditDto, TextOffsetStageDto,
};

#[derive(Debug, Clone)]
pub struct BridgeResponse {
    pub status: u16,
    pub content_type: String,
    pub body: Vec<u8>,
}

struct Core {
    generation: u64,
    server: Arc<Server>,
    port: u16,
    token: String,
    task: Option<tokio::task::JoinHandle<()>>,
}

static CORE: Lazy<RwLock<Option<Arc<Core>>>> = Lazy::new(|| RwLock::new(None));
/// Serializes the whole initialization and shutdown state machine. Concurrent
/// `init` callers therefore share one startup and all observe `"running"`
/// instead of racing for the listening port.
static INIT_LOCK: Lazy<tokio::sync::Mutex<()>> = Lazy::new(|| tokio::sync::Mutex::new(()));
static GENERATION: AtomicU64 = AtomicU64::new(0);
/// In-flight calls keyed by request id. Each entry remembers the core
/// generation it belongs to, so cleanup after a restart can only remove its own
/// entry and never a newer core's registration.
static INFLIGHT: Lazy<Mutex<HashMap<String, (u64, CancellationToken)>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));
/// Ids cancelled before their `request` registered. Bounded so a caller that
/// cancels junk ids cannot grow memory without limit.
static PRE_CANCELLED: Lazy<Mutex<Vec<String>>> = Lazy::new(|| Mutex::new(Vec::new()));
const PRE_CANCELLED_LIMIT: usize = 256;

/// Backend core version.
/// Provisions the key used to encrypt the device-pool file at rest
/// (P1-2). Dart calls this at startup, before `init`, with a 32-byte key
/// from the secure-storage key infrastructure (separate key material from
/// the Hive box key). The pool migrates a legacy plaintext file to
/// encrypted on the next save; without a provisioned key the pool keeps
/// the old plaintext behavior and logs a warning.
pub fn set_device_pool_key(key: Vec<u8>) -> Result<(), String> {
    crate::device::pool_crypto::provision_pool_key(key)
}

pub fn version() -> String {
    format!("fqapi_core {}", env!("CARGO_PKG_VERSION"))
}

/// Parses upstream chapter HTML markup off the Dart UI thread.
pub async fn parse_chapter_html_native(
    source: String,
    base_url: Option<String>,
) -> Result<ParsedChapter, String> {
    tokio::task::spawn_blocking(move || {
        crate::reader::html_parser::parse_chapter_html(&source, base_url.as_deref())
    })
    .await
    .map_err(|e| format!("parse_chapter_html task failed: {e}"))
}

/// Decodes a structured v2 chapter cache or plain chapter text off the Dart UI thread.
pub async fn parse_chapter_cache_native(cache_text: String) -> Result<ParsedChapter, String> {
    tokio::task::spawn_blocking(move || {
        crate::reader::html_parser::parse_chapter_cache_text(&cache_text)
    })
    .await
    .map_err(|e| format!("parse_chapter_cache task failed: {e}"))?
}

/// Decodes cached chapter text and runs replacement, optional AI snapshot, and optional dialogue scan.
pub async fn prepare_chapter_native(
    cache_text: String,
    chapter_title: String,
    replacement_enabled: bool,
    replacement_rules: Vec<ReplacementRuleInput>,
    compute_ai_snapshot: bool,
    compute_dialogue_ranges: bool,
) -> Result<PreparedChapterResult, String> {
    tokio::task::spawn_blocking(move || {
        crate::reader::prepare_chapter(
            &cache_text,
            &chapter_title,
            replacement_enabled,
            &replacement_rules,
            compute_ai_snapshot,
            compute_dialogue_ranges,
        )
    })
    .await
    .map_err(|e| format!("prepare_chapter task failed: {e}"))?
}

/// Validates replacement rules (structure, regex compilation, template group bounds).
pub async fn validate_replacement_rules_native(
    rules: Vec<ReplacementRuleInput>,
) -> Result<RuleValidationOutcome, String> {
    tokio::task::spawn_blocking(move || {
        crate::reader::replacement::validate_replacement_rules(&rules)
    })
    .await
    .map_err(|e| format!("validate_replacement_rules task failed: {e}"))
}

/// Resolves the runtime root (contains web/, filters/).
#[cfg(target_os = "android")]
fn resolve_runtime_dir(config_path: &str, explicit: &str) -> PathBuf {
    if !explicit.is_empty() {
        return std::fs::canonicalize(explicit).unwrap_or_else(|_| PathBuf::from(explicit));
    }
    let abs = std::fs::canonicalize(config_path).unwrap_or_else(|_| PathBuf::from(config_path));
    let parent = abs.parent().map(|p| p.to_path_buf()).unwrap_or_default();
    if parent
        .file_name()
        .map(|n| n.eq_ignore_ascii_case("config"))
        .unwrap_or(false)
    {
        return parent.parent().map(|p| p.to_path_buf()).unwrap_or(parent);
    }
    parent
}

/// Idempotent initialization. A second call while running returns `"running"`.
pub async fn init(
    config_path: String,
    pool_path: String,
    filter_path: String,
    runtime_dir: String,
    port: u16,
    lan_share: bool,
    _mock_upstream_origin: String,
) -> Result<String, String> {
    // The shipping core has no console, and an Android app cannot read its own
    // logcat (READ_LOGS is a system permission), so logs go to a rotating file
    // beside the runtime files *and* to logcat. Desktop/test builds never
    // install a logger, where the `log` macros compile to no-ops.
    #[cfg(target_os = "android")]
    {
        crate::core_log::install(&resolve_runtime_dir(&config_path, &runtime_dir));
        log::info!("core init: port={port} lan_share={lan_share} config={config_path}");
    }
    #[cfg(not(target_os = "android"))]
    let _ = &runtime_dir;
    let mode = if lan_share {
        crate::server::ListenMode::Lan
    } else {
        crate::server::ListenMode::Loopback
    };
    init_core(config_path, pool_path, filter_path, port, mode).await
}

pub(crate) async fn init_core(
    config_path: String,
    pool_path: String,
    filter_path: String,
    port: u16,
    mode: crate::server::ListenMode,
) -> Result<String, String> {
    let _guard = INIT_LOCK.lock().await;
    {
        let guard = CORE.read().await;
        if guard.is_some() {
            return Ok("running".to_string());
        }
    }

    let cfg = Arc::new(Config::load(&config_path)?);
    crate::network::apply(&cfg.network_proxy)?;
    // Device registration reads the upstream identity (app version, UA) from the
    // same config file. That file ships inside the APK, so an edit still means a
    // rebuild and an app restart - but no code change, and no re-review of the
    // signing logic. An absent section keeps the previously hard-coded values.
    // Publishing on every init (not just the first) is what lets a stop/start
    // pair in the same process pick up the reloaded config.
    //
    // A malformed identity never reaches this point: `Config::load` rejects an
    // upstream section that is not an object, that names an unknown field, or
    // that names only one of the two spellings of the version.
    crate::device::register::set_upstream_identity(cfg.upstream.clone());

    let pool = DevicePool::for_runtime(&pool_path).await?;
    let signer = Manager::new();
    let up = Arc::new(UpstreamClient::new(pool.clone(), signer)?);
    let filters = Arc::new(FilterManager::load_with_base(&filter_path)?);

    let ctx = Arc::new(Ctx {
        up,
        pool,
        cfg: cfg.clone(),
        filters,
    });
    let server = Arc::new(Server::new(ctx));

    let (actual_port, token, task) = match crate::server::serve(server.clone(), port, mode).await {
        Ok(handle) => (handle.port, handle.token, Some(handle.task)),
        Err(e) => return Err(e),
    };

    // The generation is read after the resource is fully built, so a stale
    // shutdown (which takes the same lock and bumps the counter) can never
    // retire this core.
    let generation = GENERATION.fetch_add(1, Ordering::SeqCst) + 1;
    let mut guard = CORE.write().await;
    *guard = Some(Arc::new(Core {
        generation,
        server,
        port: actual_port,
        token,
        task,
    }));
    Ok("running".to_string())
}

/// Stops the loopback adapter and drops the core.
///
/// Waits for an in-flight initialization first, so a shutdown issued during
/// `init` tears down the core that `init` just created rather than leaving it
/// running. Safe to call repeatedly.
pub async fn shutdown() -> Result<(), String> {
    let _guard = INIT_LOCK.lock().await;
    GENERATION.fetch_add(1, Ordering::SeqCst);
    let core = { CORE.write().await.take() };
    if let Some(core) = core {
        core.server.lifetime.cancel();
        if let Some(task) = &core.task {
            task.abort();
        }
        // Ownership hand-off. Awaiting this is what makes the guarantee hold: a
        // commit that already started finishes its rename first, and every later
        // one is refused, so shutdown cannot return while an old write is still
        // able to land.
        core.server.ctx.pool.retire().await;
    }
    // Cancel every in-flight call so a late result cannot be published.
    let tokens: Vec<CancellationToken> = match INFLIGHT.lock() {
        Ok(mut m) => m.drain().map(|(_, (_, t))| t).collect(),
        Err(_) => Vec::new(),
    };
    for token in tokens {
        token.cancel();
    }
    Ok(())
}

/// `"running"` or `"starting"`.
///
/// The three-value `failed: <message>` shape this used to advertise (inherited
/// from the Kotlin/JNI bridge) was never reachable: a failed start travels back
/// through `init_android`'s `Result`, so `status()` only ever observes a live
/// core or none at all.
pub async fn status() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(_) => "running".to_string(),
        None => "starting".to_string(),
    }
}

/// Base URL of the loopback adapter, for resource URLs (`absoluteUrl`).
pub async fn base_url() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(core) if core.port != 0 => format!("http://127.0.0.1:{}", core.port),
        _ => String::new(),
    }
}
/// Per-launch capability of the loopback adapter.
///
/// Every request the adapter accepts must carry it: as a `/_session/<cap>`
/// path prefix, an `Authorization: Bearer` header, or the session cookie the
/// entry URL sets. `base_url()` deliberately stays capability-free - the same
/// value is the FFI path root, and FFI calls never cross the socket. URLs
/// handed to HTTP clients instead (`/src/...`) must carry the prefix.
pub async fn session_capability() -> String {
    let guard = CORE.read().await;
    match guard.as_ref() {
        Some(core) => core.token.clone(),
        None => String::new(),
    }
}

/// The single entry point for every backend call from Flutter.
///
/// `timeout_ms <= 0` means "no deadline". Cancellation and timeout cover both
/// dispatch and response materialization (including asynchronous file reads).
pub async fn request(
    request_id: String,
    method: String,
    path: String,
    query: String,
    body: Vec<u8>,
    timeout_ms: i64,
) -> Result<BridgeResponse, String> {
    let (server, generation) = {
        let guard = CORE.read().await;
        match guard.as_ref() {
            Some(core) => (core.server.clone(), core.generation),
            None => return Err("backend not initialized".to_string()),
        }
    };

    // A cancel that arrived before this call registered is honoured here.
    if !request_id.is_empty() && take_pre_cancelled(&request_id) {
        return Ok(cancelled_response());
    }

    let token = server.lifetime.child_token();
    if !request_id.is_empty() {
        if let Ok(mut m) = INFLIGHT.lock() {
            m.insert(request_id.clone(), (generation, token.clone()));
        }
        // Re-check: a cancel racing the insert must not be lost.
        if take_pre_cancelled(&request_id) {
            token.cancel();
        }
    }
    // Dart side is released by Drop, so an unwinding panic cannot strand it.
    let _inflight = InflightRegistration::new(&request_id, generation);

    let req = crate::dispatch::Request {
        method: if method.is_empty() {
            "GET".to_string()
        } else {
            method
        },
        path,
        query,
        body,
    };

    let deadline = if timeout_ms > 0 {
        Some(Duration::from_millis(timeout_ms as u64))
    } else {
        None
    };
    let outcome = race_dispatch(&token, deadline, async {
        let response = crate::dispatch::dispatch(&server, &req).await;
        Ok::<BridgeResponse, String>(BridgeResponse {
            status: response.status,
            content_type: response.content_type,
            body: response.body,
        })
    })
    .await;

    if !request_id.is_empty() {
        release_inflight(&request_id, generation);
    }

    match outcome {
        RaceOutcome::Cancelled => Ok(cancelled_response()),
        RaceOutcome::TimedOut => Ok(timeout_response()),
        RaceOutcome::Done(response) => response,
    }
}

/// Cancels an in-flight `request`. Returns true when a call was registered.
///
/// An unknown id is remembered as pre-cancelled so a cancel that beats the
/// request's own registration still takes effect.
pub fn cancel(request_id: String) -> bool {
    if request_id.is_empty() {
        return false;
    }
    // Cancelling is generation-agnostic: a caller that holds an id wants that
    // call stopped regardless of which core owns it now.
    let existing = match INFLIGHT.lock() {
        Ok(mut m) => m.remove(&request_id),
        Err(_) => None,
    };
    match existing {
        Some((_, token)) => {
            token.cancel();
            true
        }
        None => {
            if let Ok(mut pre) = PRE_CANCELLED.lock() {
                if !pre.contains(&request_id) {
                    if pre.len() >= PRE_CANCELLED_LIMIT {
                        pre.remove(0);
                    }
                    pre.push(request_id);
                }
            }
            false
        }
    }
}

/// Removes the in-flight entry only when it still belongs to `generation`.
///
/// After a shutdown/re-init cycle an old request's cleanup must not touch the
/// registration made by the new core.
/// Removes its `INFLIGHT` entry when dropped, however the call leaves.
///
/// Releasing was an explicit call after the dispatch returned, so a panic
/// inside a handler (which flutter_rust_bridge catches and turns into an error)
/// left the registration behind forever - and `cancel()` would then report a
/// dead entry as live.
struct InflightRegistration {
    request_id: String,
    generation: u64,
}

impl InflightRegistration {
    fn new(request_id: &str, generation: u64) -> Self {
        Self {
            request_id: request_id.to_string(),
            generation,
        }
    }
}

impl Drop for InflightRegistration {
    fn drop(&mut self) {
        if !self.request_id.is_empty() {
            release_inflight(&self.request_id, self.generation);
        }
    }
}

fn release_inflight(request_id: &str, generation: u64) {
    if let Ok(mut m) = INFLIGHT.lock() {
        let mine = m
            .get(request_id)
            .map(|(owner, _)| *owner == generation)
            .unwrap_or(false);
        if mine {
            m.remove(request_id);
        }
    }
}

fn take_pre_cancelled(request_id: &str) -> bool {
    match PRE_CANCELLED.lock() {
        Ok(mut pre) => match pre.iter().position(|id| id == request_id) {
            Some(idx) => {
                pre.remove(idx);
                true
            }
            None => false,
        },
        Err(_) => false,
    }
}

fn cancelled_response() -> BridgeResponse {
    BridgeResponse {
        status: 499,
        content_type: "application/json; charset=utf-8".to_string(),
        body: br#"{"success":false,"error":"cancelled"}"#.to_vec(),
    }
}

fn timeout_response() -> BridgeResponse {
    BridgeResponse {
        status: 504,
        content_type: "application/json; charset=utf-8".to_string(),
        body: br#"{"success":false,"error":"timeout"}"#.to_vec(),
    }
}

/// Result of racing one dispatch against its cancellation token and deadline.
#[derive(Debug)]
pub(crate) enum RaceOutcome<T = Response> {
    Done(T),
    Cancelled,
    TimedOut,
}

/// Races a dispatch future against cancellation and the total deadline.
///
/// Dropping the work future is what makes cancellation real: the awaiting
/// reqwest request, the retry backoff and any not-yet-submitted write are all
/// abandoned with it.
pub(crate) async fn race_dispatch<F>(
    token: &CancellationToken,
    deadline: Option<Duration>,
    work: F,
) -> RaceOutcome<F::Output>
where
    F: Future,
{
    tokio::pin!(work);
    let outcome = match deadline {
        Some(limit) => tokio::select! {
            biased;
            _ = token.cancelled() => RaceOutcome::Cancelled,
            r = crate::upstream::budget::within(limit, &mut work) => match r {
                Ok(resp) => RaceOutcome::Done(resp),
                Err(_) => RaceOutcome::TimedOut,
            },
        },
        None => tokio::select! {
            biased;
            _ = token.cancelled() => RaceOutcome::Cancelled,
            resp = &mut work => RaceOutcome::Done(resp),
        },
    };
    // A synchronous result may finish after shutdown without yielding again.
    if token.is_cancelled() {
        RaceOutcome::Cancelled
    } else {
        outcome
    }
}
