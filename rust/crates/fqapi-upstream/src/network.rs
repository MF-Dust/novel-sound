//! Explicit desktop proxies override default routing without a direct fallback.
//! Linux defaults retain OS/environment routing; Windows defaults force direct.
//! Desktop client caches rotate with each core initialization.
use std::sync::{Mutex, RwLock};

use crate::config::NetworkProxy;

#[derive(Clone, Default)]
pub struct Policy {
    generation: u64,
    #[cfg(any(target_os = "windows", target_os = "linux"))]
    proxy: Option<reqwest::Proxy>,
}
static POLICY: RwLock<Policy> = RwLock::new(Policy {
    generation: 0,
    #[cfg(any(target_os = "windows", target_os = "linux"))]
    proxy: None,
});

#[cfg(any(target_os = "windows", target_os = "linux"))]
impl NetworkProxy {
    pub(crate) fn validate(&self) -> Result<Option<reqwest::Proxy>, String> {
        if !self.enabled {
            return Ok(None);
        }
        let invalid = || {
            "network_proxy.url must be http/https/socks5/socks5h://host:port without credentials, path, query or fragment".to_string()
        };
        let url = url::Url::parse(&self.url).map_err(|_| invalid())?;
        let authority = self
            .url
            .split_once("://")
            .ok_or_else(invalid)?
            .1
            .split(['/', '?', '#'])
            .next()
            .ok_or_else(invalid)?;
        let port = authority
            .rsplit_once(':')
            .and_then(|(_, port)| port.parse::<u16>().ok());
        if self.url.chars().any(char::is_whitespace)
            || !matches!(url.scheme(), "http" | "https" | "socks5" | "socks5h")
            || url.host_str().is_none()
            || !port.is_some_and(|port| port != 0)
            || authority.contains('@')
            || authority.contains('%')
            || !matches!(url.path(), "" | "/")
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return Err(invalid());
        }
        reqwest::Proxy::all(url.as_str())
            .map(Some)
            .map_err(|_| invalid())
    }
}

#[cfg(not(any(target_os = "windows", target_os = "linux")))]
pub fn apply(_config: &NetworkProxy) -> Result<(), String> {
    Ok(())
}

#[cfg(any(target_os = "windows", target_os = "linux"))]
pub fn apply(config: &NetworkProxy) -> Result<(), String> {
    let proxy = config.validate()?;
    let mut policy = POLICY.write().map_err(|_| "network policy lock poisoned")?;
    policy.generation = policy.generation.wrapping_add(1);
    policy.proxy = proxy;
    Ok(())
}

pub fn policy() -> Policy {
    POLICY.read().expect("network policy lock").clone()
}

impl Policy {
    #[cfg(not(any(target_os = "windows", target_os = "linux")))]
    pub fn configure(&self, builder: reqwest::ClientBuilder) -> reqwest::ClientBuilder {
        builder
    }

    #[cfg(any(target_os = "windows", target_os = "linux"))]
    pub fn configure(&self, builder: reqwest::ClientBuilder) -> reqwest::ClientBuilder {
        match &self.proxy {
            Some(proxy) => builder.no_proxy().proxy(proxy.clone()),
            None => {
                #[cfg(target_os = "windows")]
                let builder = builder.no_proxy();
                builder
            }
        }
    }
}

pub struct ClientCache<T>(Mutex<Option<(u64, T)>>);
impl<T: Clone> Default for ClientCache<T> {
    fn default() -> Self {
        Self::new()
    }
}

impl<T: Clone> ClientCache<T> {
    pub const fn new() -> Self {
        Self(Mutex::new(None))
    }
    pub fn get(&self, build: impl FnOnce(&Policy) -> Result<T, String>) -> Result<T, String> {
        // Keep publication and cache construction ordered across a core restart.
        let policy = POLICY.read().map_err(|_| "network policy lock poisoned")?;
        let mut cache = self
            .0
            .lock()
            .map_err(|_| "network client cache lock poisoned")?;
        if let Some((generation, client)) = cache.as_ref() {
            if *generation == policy.generation {
                return Ok(client.clone());
            }
        }
        let client = build(&policy)?;
        *cache = Some((policy.generation, client.clone()));
        Ok(client)
    }
}

/// reqwest is built with `rustls-no-provider` so exactly one TLS backend is
/// linked; install the process-wide ring provider once before building clients.
pub fn ensure_crypto_provider() {
    use std::sync::Once;
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        // Intentionally stays on `ring` to avoid pulling `aws-lc-rs` into cross-platform builds.
        #[allow(deprecated)]
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

impl Policy {
    pub fn build_http_client(
        &self,
        connect_timeout: std::time::Duration,
        pool_idle_timeout: std::time::Duration,
    ) -> Result<reqwest::Client, String> {
        ensure_crypto_provider();
        self.configure(reqwest::Client::builder())
            .connect_timeout(connect_timeout)
            .pool_idle_timeout(pool_idle_timeout)
            .build()
            .map_err(|e| format!("build http client: {e}"))
    }
}

/// Parsed `Content-Range: bytes start-end/total`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ContentRange {
    pub start: u64,
    pub end: u64,
    pub total: u64,
}

impl ContentRange {
    pub fn length(&self) -> u64 {
        self.end.saturating_sub(self.start) + 1
    }
}

fn parse_digits(text: &str) -> Option<u64> {
    if text.is_empty() || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    text.parse().ok()
}

/// Strict `Content-Range: bytes start-end/total` parser shared by audio transfers
/// and desktop media range fetches.
pub fn parse_content_range(header: &str) -> Option<ContentRange> {
    let mut split = header.trim().splitn(2, |c: char| c.is_ascii_whitespace());
    let unit = split.next()?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let span = split.next()?.trim();
    let (range, total) = span.split_once('/')?;
    let (start, end) = range.split_once('-')?;
    let start = parse_digits(start)?;
    let end = parse_digits(end)?;
    let total = parse_digits(total)?;
    if end < start || total <= end {
        return None;
    }
    Some(ContentRange { start, end, total })
}
