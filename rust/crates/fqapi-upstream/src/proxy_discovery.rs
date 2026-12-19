//! Loopback HTTP/SOCKS5 local proxy discovery (ported from `local_proxy_discovery.dart`).

use std::collections::{BTreeMap, BTreeSet};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use rand::RngCore;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::Semaphore;

const MAX_REPLY_BYTES: usize = 16 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalProxyCandidate {
    pub url: String,
    pub label: String,
}

fn normalize_loopback(host: &str, port: u16) -> Option<SocketAddr> {
    if port == 0 {
        return None;
    }
    let trimmed = host.trim_start_matches('[').trim_end_matches(']');
    let ip: IpAddr = match trimmed {
        "0.0.0.0" => IpAddr::V4(Ipv4Addr::LOCALHOST),
        "::" => IpAddr::V6(Ipv6Addr::LOCALHOST),
        other => other.parse().ok()?,
    };
    if !ip.is_loopback() {
        return None;
    }
    Some(SocketAddr::new(ip, port))
}

fn format_endpoint_authority(addr: SocketAddr) -> String {
    match addr.ip() {
        IpAddr::V4(ip) => format!("{ip}:{}", addr.port()),
        IpAddr::V6(ip) => format!("[{ip}]:{}", addr.port()),
    }
}

fn make_candidate(scheme: &str, addr: SocketAddr) -> LocalProxyCandidate {
    let authority = format_endpoint_authority(addr);
    let protocol = if scheme == "http" { "HTTP" } else { "SOCKS5" };
    LocalProxyCandidate {
        url: format!("{scheme}://{authority}"),
        label: format!("{protocol} · {authority}"),
    }
}

/// Parses `netstat -ano -p tcp` output on Windows, mapping wildcard binds to loopback.
pub fn parse_windows_netstat(output: &str) -> Vec<SocketAddr> {
    let mut endpoints = BTreeMap::new();
    for line in output.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 4
            || !fields[0].eq_ignore_ascii_case("TCP")
            || !fields[3].eq_ignore_ascii_case("LISTENING")
        {
            continue;
        }
        let Some(colon) = fields[1].rfind(':') else {
            continue;
        };
        let Ok(port) = fields[1][colon + 1..].parse::<u16>() else {
            continue;
        };
        if let Some(addr) = normalize_loopback(&fields[1][..colon], port) {
            endpoints.insert(format_endpoint_authority(addr), addr);
        }
    }
    endpoints.into_values().collect()
}

#[cfg(target_os = "windows")]
async fn system_listeners() -> Vec<SocketAddr> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let out = tokio::task::spawn_blocking(|| {
        std::process::Command::new("netstat")
            .args(["-ano", "-p", "tcp"])
            .creation_flags(CREATE_NO_WINDOW)
            .output()
    })
    .await;
    match out {
        Ok(Ok(output)) if output.status.success() => {
            parse_windows_netstat(&String::from_utf8_lossy(&output.stdout))
        }
        _ => Vec::new(),
    }
}

#[cfg(not(target_os = "windows"))]
async fn system_listeners() -> Vec<SocketAddr> {
    Vec::new()
}

struct ProbeOrigin {
    addr: SocketAddr,
    task: tokio::task::JoinHandle<()>,
}

impl ProbeOrigin {
    async fn start(ipv6: bool, token: Arc<Vec<u8>>, timeout: Duration) -> Option<Self> {
        let bind_addr = if ipv6 {
            SocketAddr::new(IpAddr::V6(Ipv6Addr::LOCALHOST), 0)
        } else {
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0)
        };
        let listener = TcpListener::bind(bind_addr).await.ok()?;
        let addr = listener.local_addr().ok()?;
        let task = tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let tok = token.clone();
                tokio::spawn(async move {
                    let _ = tokio::time::timeout(timeout, stream.write_all(&tok)).await;
                    let _ = stream.shutdown().await;
                });
            }
        });
        Some(Self { addr, task })
    }
}

impl Drop for ProbeOrigin {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn read_http_header(stream: &mut TcpStream) -> Option<Vec<u8>> {
    let mut buf = Vec::with_capacity(256);
    let mut chunk = [0u8; 256];
    loop {
        let n = stream.read(&mut chunk).await.ok()?;
        if n == 0 {
            return None;
        }
        buf.extend_from_slice(&chunk[..n]);
        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            let rest = buf[pos + 4..].to_vec();
            return Some(if rest.is_empty() {
                buf[..pos].to_vec()
            } else {
                // Keep caller simple by checking header prefix + remainder separately.
                buf
            });
        }
        if buf.len() > MAX_REPLY_BYTES {
            return None;
        }
    }
}

fn is_http_200_header(header: &[u8]) -> bool {
    let text = String::from_utf8_lossy(header);
    let first_line = text.lines().next().unwrap_or("");
    first_line == "HTTP/1.1 200"
        || first_line == "HTTP/1.0 200"
        || first_line.starts_with("HTTP/1.1 200 ")
        || first_line.starts_with("HTTP/1.0 200 ")
}

async fn probe_socks(
    endpoint: SocketAddr,
    origin: SocketAddr,
    token: &[u8],
    timeout: Duration,
) -> bool {
    let res = tokio::time::timeout(timeout, async {
        let mut stream = TcpStream::connect(endpoint).await.ok()?;
        stream.write_all(&[5, 1, 0]).await.ok()?;
        let mut method = [0u8; 2];
        stream.read_exact(&mut method).await.ok()?;
        if method != [5, 0] {
            return None;
        }

        let mut req = vec![5u8, 1, 0];
        match origin.ip() {
            IpAddr::V4(ip) => {
                req.push(1);
                req.extend_from_slice(&ip.octets());
            }
            IpAddr::V6(ip) => {
                req.push(4);
                req.extend_from_slice(&ip.octets());
            }
        }
        req.extend_from_slice(&origin.port().to_be_bytes());
        stream.write_all(&req).await.ok()?;

        let mut reply = [0u8; 4];
        stream.read_exact(&mut reply).await.ok()?;
        if reply[0] != 5 || reply[1] != 0 || reply[2] != 0 {
            return None;
        }
        let bound_len = match reply[3] {
            1 => 4usize,
            4 => 16usize,
            3 => {
                let mut len = [0u8; 1];
                stream.read_exact(&mut len).await.ok()?;
                if len[0] == 0 {
                    return None;
                }
                len[0] as usize
            }
            _ => return None,
        };
        let mut skip = vec![0u8; bound_len + 2];
        stream.read_exact(&mut skip).await.ok()?;

        let mut forwarded = vec![0u8; token.len()];
        stream.read_exact(&mut forwarded).await.ok()?;
        Some(forwarded == token)
    })
    .await;
    matches!(res, Ok(Some(true)))
}

async fn probe_http(
    endpoint: SocketAddr,
    origin: SocketAddr,
    token: &[u8],
    timeout: Duration,
) -> bool {
    let res = tokio::time::timeout(timeout, async {
        let mut stream = TcpStream::connect(endpoint).await.ok()?;
        let authority = format_endpoint_authority(origin);
        let req = format!(
            "CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\nConnection: close\r\n\r\n"
        );
        stream.write_all(req.as_bytes()).await.ok()?;
        let buf = read_http_header(&mut stream).await?;
        let (header, tail) = match buf.windows(4).position(|w| w == b"\r\n\r\n") {
            Some(pos) => (&buf[..pos], &buf[pos + 4..]),
            None => (buf.as_slice(), &[][..]),
        };
        if !is_http_200_header(header) {
            return None;
        }
        let mut forwarded = Vec::with_capacity(token.len());
        let take = tail.len().min(token.len());
        forwarded.extend_from_slice(&tail[..take]);
        if forwarded.len() < token.len() {
            let need = token.len() - forwarded.len();
            let mut rem = vec![0u8; need];
            stream.read_exact(&mut rem).await.ok()?;
            forwarded.extend_from_slice(&rem);
        }
        Some(forwarded == token)
    })
    .await;
    matches!(res, Ok(Some(true)))
}

/// Probes explicit loopback endpoints (or system listeners when empty) for working
/// local SOCKS5 / HTTP CONNECT proxies.
pub async fn discover_local_proxies(
    explicit_endpoints: Option<Vec<String>>,
    max_concurrent: usize,
    timeout_ms: u64,
) -> Vec<LocalProxyCandidate> {
    let timeout = Duration::from_millis(timeout_ms.max(50));
    let concurrency = max_concurrent.clamp(1, 32);

    let listeners: Vec<SocketAddr> = match explicit_endpoints {
        Some(raw) => {
            let mut set = BTreeMap::new();
            for entry in raw {
                if let Ok(addr) = entry.parse::<SocketAddr>() {
                    if let Some(norm) = normalize_loopback(&addr.ip().to_string(), addr.port()) {
                        set.insert(format_endpoint_authority(norm), norm);
                    }
                }
            }
            set.into_values().collect()
        }
        None => system_listeners().await,
    };
    if listeners.is_empty() {
        return Vec::new();
    }

    let mut random_bytes = [0u8; 24];
    rand::thread_rng().fill_bytes(&mut random_bytes);
    let token =
        Arc::new(format!("fqapp-proxy-{}\n", URL_SAFE_NO_PAD.encode(random_bytes)).into_bytes());

    let families: BTreeSet<bool> = listeners.iter().map(|a| a.is_ipv6()).collect();
    let origin_v4 = if families.contains(&false) {
        ProbeOrigin::start(false, token.clone(), timeout).await
    } else {
        None
    };
    let origin_v6 = if families.contains(&true) {
        ProbeOrigin::start(true, token.clone(), timeout).await
    } else {
        None
    };
    let origin_v4_addr = origin_v4.as_ref().map(|o| o.addr);
    let origin_v6_addr = origin_v6.as_ref().map(|o| o.addr);

    let sem = Arc::new(Semaphore::new(concurrency));
    let mut set = tokio::task::JoinSet::new();
    for endpoint in listeners {
        let origin_addr = if endpoint.is_ipv6() {
            origin_v6_addr
        } else {
            origin_v4_addr
        };
        let Some(origin) = origin_addr else {
            continue;
        };
        let sem = sem.clone();
        let tok = token.clone();
        set.spawn(async move {
            let _permit = sem.acquire_owned().await.ok()?;
            let mut found = Vec::new();
            if probe_socks(endpoint, origin, &tok, timeout).await {
                found.push(make_candidate("socks5", endpoint));
            }
            if probe_http(endpoint, origin, &tok, timeout).await {
                found.push(make_candidate("http", endpoint));
            }
            Some(found)
        });
    }

    let mut results = Vec::new();
    while let Some(joined) = set.join_next().await {
        if let Ok(Some(items)) = joined {
            results.extend(items);
        }
    }
    drop(origin_v4);
    drop(origin_v6);
    results.sort_by(|a, b| a.url.cmp(&b.url));
    results
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_windows_netstat_and_maps_wildcards() {
        let sample = "\
  TCP    0.0.0.0:7890           0.0.0.0:0              LISTENING       1234
  TCP    [::]:7891              [::]:0                 LISTENING       1234
  TCP    192.168.1.5:9000       0.0.0.0:0              LISTENING       1234
  UDP    0.0.0.0:53             *:*                                    1234
";
        let addrs = parse_windows_netstat(sample);
        assert_eq!(addrs.len(), 2);
        assert_eq!(format_endpoint_authority(addrs[0]), "127.0.0.1:7890");
        assert_eq!(format_endpoint_authority(addrs[1]), "[::1]:7891");
    }

    #[tokio::test]
    async fn discovers_local_http_connect_proxy() {
        let proxy = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let proxy_addr = proxy.local_addr().unwrap();
        tokio::spawn(async move {
            while let Ok((mut client, _)) = proxy.accept().await {
                tokio::spawn(async move {
                    let mut buf = [0u8; 512];
                    let n = match client.read(&mut buf).await {
                        Ok(n) if n > 0 => n,
                        _ => return,
                    };
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let Some(target) = req.lines().next().and_then(|l| l.split_whitespace().nth(1))
                    else {
                        return;
                    };
                    let Ok(mut upstream) = TcpStream::connect(target).await else {
                        return;
                    };
                    let _ = client
                        .write_all(b"HTTP/1.1 200 Connection established\r\n\r\n")
                        .await;
                    let _ = tokio::io::copy_bidirectional(&mut client, &mut upstream).await;
                });
            }
        });

        let found = discover_local_proxies(Some(vec![proxy_addr.to_string()]), 4, 750).await;
        assert!(found
            .iter()
            .any(|c| c.url == format!("http://{}", proxy_addr)));
    }
}
