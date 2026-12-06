//! Upstream request signing.
//!
//! The original request-signing primitives are byte-exact against
//! `rust/testdata/vectors.json`, produced by an independent reference
//! implementation. The v5 playback signer documents its own separate source
//! contract in `v5.rs`; that legacy fixture does not cover v5.

pub mod abogus;
pub mod argus;
pub mod gorgon;
pub mod ladon;
pub mod protobuf;
pub mod simon;
pub mod sm3;

use md5::{Digest, Md5};
use rand::Rng;

pub use argus::ArgusParams;

/// Effective headers for the novel app (aid=1967): x-ss-req-ticket, x-khronos,
/// x-argus, x-ladon and (POST only) x-ss-stub. x-gorgon is legacy/dead for the
/// current upstream and is off by default.
#[derive(Debug, Clone)]
pub struct Manager {
    pub aid: i64,
    pub license_id: i64,
    pub enable_gorgon: bool,
}

impl Default for Manager {
    fn default() -> Self {
        Self::new()
    }
}

impl Manager {
    pub fn new() -> Self {
        Manager {
            aid: 1967,
            license_id: 1_611_921_764,
            enable_gorgon: false,
        }
    }

    fn aid_from_query(&self, query_string: &str) -> i64 {
        if !query_string.is_empty() {
            if let Some(v) = query_param(query_string, "aid") {
                if let Ok(n) = v.parse::<i64>() {
                    return n;
                }
            }
        }
        self.aid
    }

    pub fn generate_headers(
        &self,
        query_string: &str,
        post_data: Option<&[u8]>,
    ) -> Vec<(String, String)> {
        let ts = crate::timeutil::now_secs();
        let ladon_random = rand::thread_rng().gen::<[u8; 4]>();
        let aid = self.aid_from_query(query_string);

        let mut stub_hex = String::new();
        if let Some(src) = post_data {
            if !src.is_empty() {
                let mut hasher = Md5::new();
                hasher.update(src);
                stub_hex = hex::encode(hasher.finalize());
            }
        }

        let mut headers: Vec<(String, String)> = Vec::new();
        headers.push(("x-ss-req-ticket".into(), (ts * 1000).to_string()));
        headers.push(("x-khronos".into(), ts.to_string()));
        headers.push((
            "x-ladon".into(),
            ladon::ladon_encrypt(ts, self.license_id, aid, &ladon_random),
        ));
        let rand_field = rand::thread_rng().gen::<i32>();
        headers.push((
            "x-argus".into(),
            argus::argus_get_sign(&ArgusParams {
                query_string: query_string.to_string(),
                stub_hex: stub_hex.clone(),
                timestamp: ts,
                aid,
                license_id: self.license_id,
                device_id: query_param(query_string, "device_id").unwrap_or_default(),
                install_id: String::new(),
                rand_field,
            }),
        ));
        if !stub_hex.is_empty() {
            headers.push(("x-ss-stub".into(), stub_hex));
        }
        if self.enable_gorgon {
            headers.push(("x-gorgon".into(), gorgon::generate_x_gorgon(query_string)));
        }
        headers
    }
}

/// Go's `url.Values.Get` on a raw query string.
pub fn query_param(query_string: &str, name: &str) -> Option<String> {
    for (k, v) in url::form_urlencoded::parse(query_string.as_bytes()) {
        if k == name {
            return Some(v.into_owned());
        }
    }
    None
}
