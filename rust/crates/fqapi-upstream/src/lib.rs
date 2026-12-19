pub mod cache;
pub mod config;
pub mod device;
pub mod error;
pub mod network;
pub mod proxy_discovery;
pub mod timeutil;
pub mod upstream;

/// Go's query-component escaping with the unreserved set
/// `A-Za-z0-9-_.~` and '+' for spaces.
pub fn go_query_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}
