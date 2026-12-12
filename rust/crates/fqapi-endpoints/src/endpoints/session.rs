//! Recommendation session -> device pinning.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

use serde_json::Value;

use fqapi_upstream::device::DevicePool;

pub const DEVICE_SESSION_TTL: Duration = Duration::from_secs(10 * 60);

/// Upper bound on tracked device sessions. Sessions are short-lived (TTL
/// 10 min) and keyed by upstream-issued ids, so the map stays small in
/// practice; the cap is only a backstop against unbounded growth from ids
/// that are never looked up again.
const MAX_DEVICE_SESSIONS: usize = 10_000;

struct Entry {
    device_id: String,
    expires: Instant,
}

static DEVICE_SESSIONS: LazyLock<Mutex<HashMap<String, Entry>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Drops entries whose TTL has passed. Called opportunistically on lookup
/// and on insert, so expired entries do not linger until their own id
/// happens to be looked up.
fn evict_expired(m: &mut HashMap<String, Entry>, now: Instant) {
    m.retain(|_, e| e.expires > now);
}

/// Drops the stalest entries (earliest expiry ≈ oldest insert, since the
/// TTL is fixed) until the map fits the cap.
fn evict_oldest(m: &mut HashMap<String, Entry>) {
    while m.len() > MAX_DEVICE_SESSIONS {
        let Some(oldest) = m
            .iter()
            .min_by_key(|(_, e)| e.expires)
            .map(|(k, _)| k.clone())
        else {
            break;
        };
        m.remove(&oldest);
    }
}

/// Binds `session_id` to the device that answered the request that created it.
pub fn record_device_session(session_id: &str, device_id: &str) {
    if session_id.is_empty() || device_id.is_empty() {
        return;
    }
    if let Ok(mut m) = DEVICE_SESSIONS.lock() {
        // Make room first: expired entries go, then the stalest ones, so
        // the map stays bounded even if ids are never looked up again.
        // The just-inserted entry has the latest expiry, so the cap
        // eviction below never drops it.
        evict_expired(&mut m, Instant::now());
        m.insert(
            session_id.to_string(),
            Entry {
                device_id: device_id.to_string(),
                expires: Instant::now() + DEVICE_SESSION_TTL,
            },
        );
        evict_oldest(&mut m);
    }
}

/// Returns the pooled device a session is bound to, when still known and still
/// present in the pool.
pub async fn device_key_from_session(session_id: &str, pool: &DevicePool) -> Option<String> {
    if session_id.is_empty() {
        return None;
    }
    let entry = {
        let mut m = DEVICE_SESSIONS.lock().ok()?;
        // Opportunistic sweep: a lookup touches the map anyway, so expired
        // entries piggyback on it instead of lingering until their own id
        // is looked up.
        evict_expired(&mut m, Instant::now());
        m.get(session_id).map(|e| (e.device_id.clone(), e.expires))
    };
    let (device_id, expires) = entry?;
    if Instant::now() > expires {
        if let Ok(mut m) = DEVICE_SESSIONS.lock() {
            m.remove(session_id);
        }
        return None;
    }
    match pool.get_by_id(&device_id).await {
        Ok(_) => Some(device_id),
        Err(_) => None,
    }
}

/// Digs the upstream-created `session_id` out of a raw response.
pub fn session_id_from_response(raw: &[u8]) -> String {
    match serde_json::from_slice::<Value>(raw) {
        Ok(v) => find_session_id(&v),
        Err(_) => String::new(),
    }
}

fn find_session_id(node: &Value) -> String {
    match node {
        Value::Object(m) => {
            if let Some(Value::String(s)) = m.get("session_id") {
                if !s.is_empty() {
                    return s.clone();
                }
            }
            for child in m.values() {
                let s = find_session_id(child);
                if !s.is_empty() {
                    return s;
                }
            }
            String::new()
        }
        Value::Array(a) => {
            for child in a {
                let s = find_session_id(child);
                if !s.is_empty() {
                    return s;
                }
            }
            String::new()
        }
        _ => String::new(),
    }
}
