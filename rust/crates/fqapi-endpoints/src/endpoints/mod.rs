//! Endpoint registry and request context.
//!
//! One `Server` owns the route table; the FFI bridge and the loopback HTTP
//! adapter both dispatch through it. Endpoint names and path matching are
//! identical across both dispatch paths.

mod account;
pub mod account_comment;
pub mod account_history;
pub mod account_library;
pub mod account_login;
pub mod account_profile;
pub mod audio;
pub mod audio_text;
pub mod author;
pub mod base;
pub mod book;
pub mod comments;
pub mod content;
pub mod content_util;
pub mod dhcontent;
pub mod discovery;
pub mod font;
pub mod full;
pub mod home;
pub mod router;
pub mod search;
pub mod session;
pub mod shuqi;
mod speech_text;
pub mod toutiao;
pub mod util;
pub mod video;
pub mod wkcontent;

use std::collections::HashMap;
use std::sync::Arc;

use futures::future::BoxFuture;
use serde_json::Value;

use crate::filter::FilterManager;
use fqapi_upstream::config::Config;
use fqapi_upstream::device::DevicePool;
use fqapi_upstream::error::ApiResult;
use fqapi_upstream::upstream::UpstreamClient;

pub const INTERNAL_DEVICE_PIN_KEY: &str = "_pinned_device";

/// Query/param bag mirroring Go's `url.Values` for the operations the
/// endpoints use (Get returns the first value, Set replaces all).
#[derive(Debug, Clone, Default)]
pub struct Params {
    items: Vec<(String, String)>,
}

impl Params {
    pub fn new() -> Self {
        Params::default()
    }

    pub fn from_pairs(items: Vec<(String, String)>) -> Self {
        Params { items }
    }

    /// Parses a raw query string the way Go's `r.URL.Query()` does.
    pub fn parse(query: &str) -> Self {
        let mut items = Vec::new();
        for (k, v) in url::form_urlencoded::parse(query.as_bytes()) {
            items.push((k.into_owned(), v.into_owned()));
        }
        Params { items }
    }

    pub fn get(&self, key: &str) -> Option<&str> {
        self.items
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_str())
    }

    pub fn get_str(&self, key: &str) -> String {
        self.get(key).unwrap_or("").to_string()
    }

    /// Go's `url.Values.Set`: replaces every existing value.
    pub fn set(&mut self, key: &str, value: impl Into<String>) {
        let value = value.into();
        self.items.retain(|(k, _)| k != key);
        self.items.push((key.to_string(), value));
    }

    pub fn to_pairs(&self) -> Vec<(String, String)> {
        self.items.clone()
    }
}

/// Shared state every endpoint needs.
pub struct Ctx {
    pub up: Arc<UpstreamClient>,
    pub pool: Arc<DevicePool>,
    pub cfg: Arc<Config>,
    pub filters: Arc<FilterManager>,
}

impl Ctx {
    pub fn cache(&self) -> &fqapi_upstream::cache::CacheStore {
        &self.up.cache
    }
}

pub type Handler = for<'a> fn(&'a Ctx, &'a Params) -> BoxFuture<'a, ApiResult<Value>>;

/// Response body returned by zero-copy/raw routes that skip DOM allocation when filters are idle.
pub enum EndpointBody {
    SharedJson(Arc<Vec<u8>>),
    RawJson(Vec<u8>),
    Json(Value),
}

pub type RawHandler = for<'a> fn(&'a Ctx, &'a Params) -> BoxFuture<'a, ApiResult<EndpointBody>>;

pub struct Server {
    pub ctx: Arc<Ctx>,
    pub lifetime: crate::CancelToken,
    routes: HashMap<&'static str, Handler>,
    raw_routes: HashMap<&'static str, RawHandler>,
}

impl Server {
    pub fn new(ctx: Arc<Ctx>) -> Self {
        let mut s = Server {
            ctx,
            lifetime: crate::CancelToken::new(),
            routes: HashMap::new(),
            raw_routes: HashMap::new(),
        };
        server::register_all(&mut s);
        s
    }

    pub fn add_route(&mut self, name: &'static str, handler: Handler) {
        self.routes.insert(name, handler);
    }

    pub fn add_raw_route(&mut self, name: &'static str, handler: RawHandler) {
        self.raw_routes.insert(name, handler);
    }

    pub fn handler(&self, name: &str) -> Option<Handler> {
        self.routes.get(name).copied()
    }

    pub fn raw_handler(&self, name: &str) -> Option<RawHandler> {
        self.raw_routes.get(name).copied()
    }
}

/// The single place that wires every endpoint module into the route table.
pub mod server {
    use super::*;

    pub fn register_all(s: &mut Server) {
        search::register(s);
        shuqi::register(s);
        home::register(s);
        book::register(s);
        content::register(s);
        full::register(s);
        toutiao::register(s);
        wkcontent::register(s);
        comments::register(s);
        author::register(s);
        audio::register(s);
        font::register(s);
        discovery::register(s);
    }
}
