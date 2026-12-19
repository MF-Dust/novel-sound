//! Secret redaction for application logs (matching `lib/services/logging/log_codec.dart`).

use std::sync::LazyLock;

use fancy_regex::Regex as FancyRegex;
use regex::{Captures, Regex};

const SENSITIVE_KEYS: &str = "token|access_token|refresh_token|id_token|auth|authorization|\
password|passwd|pwd|secret|client_secret|api_key|apikey|key|key_hex|secret_key|access_key|\
capability|session|session_id|sessionid|cookie|sign|signature|credential|credentials|\
private_key|spade_a|device_token";

static AUTH_HINT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new("(?i)auth").expect("valid auth hint regex"));
static BEARER_HINT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)bearer\s").expect("valid bearer hint regex"));
static COOKIE_HINT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new("(?i)cookie").expect("valid cookie hint regex"));
static SESSION_PATH_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"/_session/[^/\s?#'"<>]+"#).expect("valid session path regex"));
static AUTHORIZATION_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"([Aa]uthorization\s*[:=]\s*["']?)(Bearer\s+)?[^\s"'\n,;]+"#)
        .expect("valid authorization regex")
});
static BARE_BEARER_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"([Bb]earer\s+)[^\s"'\n,;]+"#).expect("valid bare bearer regex"));
static COOKIE_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"([Cc]ookie\s*[:=]\s*)[^\n]*").expect("valid cookie regex"));
static SENSITIVE_QUERY_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(r#"(?i)([?&](?:{SENSITIVE_KEYS})=)[^&\s"'#]*"#))
        .expect("valid sensitive query regex")
});
static SENSITIVE_ASSIGNMENT_RE: LazyLock<FancyRegex> = LazyLock::new(|| {
    FancyRegex::new(&format!(
        r#"(?i)((?:^|[\s{{"'\(,\[])(?:{SENSITIVE_KEYS})\s*["']?\s*[:=]\s*["']?)(?!Bearer\s)[^"'\s,}}\]]+"#
    ))
    .expect("valid sensitive assignment regex")
});

#[inline]
fn matches_ascii_lower(bytes: &[u8], start: usize, lower_suffix: &[u8]) -> bool {
    if start + lower_suffix.len() > bytes.len() {
        return false;
    }
    bytes[start..start + lower_suffix.len()]
        .iter()
        .zip(lower_suffix)
        .all(|(&b, &target)| (b | 0x20) == target)
}

/// Fast zero-allocation prefilter returning `false` only when none of the six
/// redaction patterns can match `input`.
fn might_contain_secret(input: &str) -> bool {
    let bytes = input.as_bytes();
    let len = bytes.len();
    if len < 4 {
        return false;
    }
    for i in 0..len {
        let c = bytes[i];
        if c >= 0x80 {
            continue;
        }
        if c == b'/' && i + 10 <= len && bytes[i + 1..i + 10] == *b"_session/" {
            return true;
        }
        if (c == b'b' || c == b'B') && i + 7 <= len && matches_ascii_lower(bytes, i + 1, b"earer") {
            let next = bytes[i + 6];
            if next <= 0x20 || next >= 0x80 {
                return true;
            }
        }
        if c == b'=' || c == b':' {
            let mut j = i as isize - 1;
            while j >= 0 {
                let prev = bytes[j as usize];
                if matches!(prev, b' ' | b'\t' | b'\n' | b'\r' | b'"' | b'\'') {
                    j -= 1;
                    continue;
                }
                if prev >= 0x80 {
                    return true;
                }
                break;
            }
            if j < 2 {
                continue;
            }
            let ju = j as usize;
            let c1 = bytes[ju] | 0x20;
            let c2 = bytes[ju - 1] | 0x20;
            let c0 = bytes[ju - 2] | 0x20;
            if matches!(
                (c2, c1),
                (b'e', b'n')
                    | (b'o', b'n')
                    | (b't', b'h')
                    | (b'e', b't')
                    | (b'e', b'y')
                    | (b'e', b'x')
                    | (b't', b'y')
                    | (b'i', b'e')
                    | (b'g', b'n')
                    | (b'r', b'e')
                    | (b'a', b'l')
                    | (b'l', b's')
            ) || (bytes[ju - 1] == b'_' && c1 == b'a')
                || (c1 == b'd'
                    && ((c2 == b'r' && c0 == b'o')
                        || (c2 == b'w' && (c0 == b's' || c0 == b'p'))
                        || (c2 == b'i' && c0 == b'n')
                        || (ju >= 3
                            && c2 == b'i'
                            && bytes[ju - 2] == b'_'
                            && (bytes[ju - 3] | 0x20) == b'n')))
            {
                return true;
            }
        }
    }
    false
}

/// Redacts session capability paths, authorization/bearer headers, cookies,
/// and known-secret query/JSON/free-text values from one log string.
pub fn sanitize_log_text(input: &str) -> String {
    if !might_contain_secret(input) {
        return input.to_string();
    }
    let mut out = input.to_string();
    if out.contains("/_session/") {
        out = SESSION_PATH_RE
            .replace_all(&out, "/_session/<redacted>")
            .into_owned();
    }
    if AUTH_HINT.is_match(&out) {
        out = AUTHORIZATION_RE
            .replace_all(&out, |caps: &Captures<'_>| {
                if caps.get(2).is_some() {
                    format!("{}Bearer <redacted>", &caps[1])
                } else {
                    format!("{}<redacted>", &caps[1])
                }
            })
            .into_owned();
    }
    if BEARER_HINT.is_match(&out) {
        out = BARE_BEARER_RE
            .replace_all(&out, |caps: &Captures<'_>| {
                format!("{}<redacted>", &caps[1])
            })
            .into_owned();
    }
    if COOKIE_HINT.is_match(&out) {
        out = COOKIE_RE
            .replace_all(&out, |caps: &Captures<'_>| {
                format!("{}<redacted>", &caps[1])
            })
            .into_owned();
    }
    if out.contains('=') {
        out = SENSITIVE_QUERY_RE
            .replace_all(&out, |caps: &Captures<'_>| {
                format!("{}<redacted>", &caps[1])
            })
            .into_owned();
    }
    if out.contains('=') || out.contains(':') {
        out = SENSITIVE_ASSIGNMENT_RE
            .replace_all(&out, |caps: &fancy_regex::Captures<'_>| {
                format!("{}<redacted>", &caps[1])
            })
            .into_owned();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_secrets_and_preserves_ordinary_logs() {
        let plain = "GET /api/v1/books/123456 status=200 elapsed=12ms";
        assert_eq!(sanitize_log_text(plain), plain);

        assert_eq!(
            sanitize_log_text("http://127.0.0.1:8080/_session/abcDEF123/src/1"),
            "http://127.0.0.1:8080/_session/<redacted>/src/1"
        );
        assert_eq!(
            sanitize_log_text("Authorization: Bearer secret-jwt-value"),
            "Authorization: Bearer <redacted>"
        );
        assert_eq!(
            sanitize_log_text("Cookie: sessionid=xyz; sid_tt=abc"),
            "Cookie: <redacted>"
        );
        assert_eq!(
            sanitize_log_text("https://example.com?token=s3cr3t&book=123"),
            "https://example.com?token=<redacted>&book=123"
        );
        assert_eq!(
            sanitize_log_text(r#"{"api_key": "k123", "id": "42"}"#),
            r#"{"api_key": "<redacted>", "id": "42"}"#
        );
    }
}
