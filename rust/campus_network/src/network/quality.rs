//! 网络质量测量（阶段 3 新增）：Portal 延迟、DNS 解析、HTTPS 可达性与下载测速。
//!
//! 设计要点：
//! - 全部探针并发执行，单个探针 5s 超时（Portal 检测自带客户端超时，这里 8s 兜底）；
//! - DNS 解析是阻塞调用，放进 spawn_blocking 并用 std::net::ToSocketAddrs 计时；
//! - HTTPS 探针优先复用 network::client::create_safe_http_client（同一套 TLS/连接池策略），
//!   计时到响应头即可，不读取响应体；主客户端 `min_tls_version(TLS_1_3)` 对只支持
//!   TLS 1.2 的站点会握手失败（实测 www.baidu.com 返回 fatal alert: ProtocolVersion），
//!   传输层失败时降级到默认 TLS 版本的客户端重试一次，避免把"可达"误报为"不可达"；
//! - 测速流式读取，最多 max_bytes 字节后主动停止，避免大文件拖垮调用方。
//!
//! JSON 形状由 serde camelCase 决定：
//! QualityReport { portalLatencyMs, portalReachable, portalMessage, dns[], https[], timestampMs }
//! SpeedReport   { url, bytes, ms, kbps }

use std::net::ToSocketAddrs;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::network::client::create_safe_http_client;

/// 单个探针（DNS / HTTPS）超时
pub const PROBE_TIMEOUT: Duration = Duration::from_secs(5);
/// Portal 探测兜底超时（check_portal_full 内部已有 3~4s 客户端超时）
pub const PORTAL_TIMEOUT: Duration = Duration::from_secs(8);
/// 单类探针数量上限，避免宿主传入超长列表拖慢测量
pub const MAX_PROBES: usize = 8;
/// 测速默认上限（512KB）
pub const DEFAULT_MAX_BYTES: usize = 512 * 1024;
/// 测速硬上限（4MB）
pub const HARD_MAX_BYTES: usize = 4 * 1024 * 1024;

/// 默认探测主机（与 Dart 侧冻结契约一致）
pub fn default_hosts() -> Vec<String> {
    vec!["www.baidu.com".to_string(), "www.qq.com".to_string()]
}

/// 默认 HTTPS 探测地址（与 Dart 侧冻结契约一致）
pub fn default_https_urls() -> Vec<String> {
    vec![
        "https://www.baidu.com/".to_string(),
        "https://www.qq.com/".to_string(),
    ]
}

/// 单次质量测量结果
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QualityReport {
    /// Portal 探测耗时（毫秒）；探测失败/超时为 None
    pub portal_latency_ms: Option<u64>,
    /// Portal 是否可达
    pub portal_reachable: bool,
    /// Portal 探测的一句人类可读结论
    pub portal_message: String,
    pub dns: Vec<DnsProbe>,
    pub https: Vec<HttpsProbe>,
    pub gateway: Option<GatewayProbe>,
    pub doh: DnsProbe,
    pub congestion_confirmed: Option<bool>,
    /// 测量完成时间（Unix 毫秒）
    pub timestamp_ms: i64,
}

#[derive(Debug, Clone, Serialize)]
pub struct GatewayProbe {
    pub ok: bool,
    pub ms: Option<u64>,
}

async fn probe_gateway(gateway: Option<std::net::Ipv4Addr>, handle: Option<u64>) -> Option<GatewayProbe> {
    let (ip, handle) = (gateway?, handle?);
    if !ip.is_private() { return None; }
    let endpoint = std::net::SocketAddr::from((ip, 80));
    let start = Instant::now();
    #[cfg(target_os = "android")]
    let connect = crate::network::bound_socket::connect(handle, endpoint);
    #[cfg(not(target_os = "android"))]
    let connect = {
        let _ = handle;
        tokio::net::TcpStream::connect(endpoint)
    };
    // A TCP refusal also confirms the gateway answered.
    let ok = match tokio::time::timeout(Duration::from_secs(2), connect).await {
        Ok(Ok(_)) => true,
        Ok(Err(error)) => error.kind() == std::io::ErrorKind::ConnectionRefused,
        Err(_) => false,
    };
    Some(GatewayProbe { ok, ms: ok.then(|| ms_since(start)) })
}

const DOH_ENDPOINT: &str = "https://cloudflare-dns.com/dns-query";
const DOH_SAMPLE: &str = "example.com";

fn doh_answers(value: &serde_json::Value) -> Vec<String> {
    if value["Status"] != 0 { return Vec::new(); }
    value["Answer"].as_array().into_iter().flatten()
        .filter(|item| item["type"] == 1)
        .filter_map(|item| item["data"].as_str()?.parse::<std::net::Ipv4Addr>().ok())
        .map(|ip| ip.to_string())
        .collect()
}

async fn fetch_doh() -> Option<Vec<String>> {
    let client = reqwest::Client::builder().timeout(PROBE_TIMEOUT)
        .redirect(reqwest::redirect::Policy::none()).build().ok()?;
    let mut response = client.get(DOH_ENDPOINT)
        .query(&[("name", DOH_SAMPLE), ("type", "A")])
        .header(reqwest::header::ACCEPT, "application/dns-json")
        .send().await.ok()?.error_for_status().ok()?;
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.ok()? {
        if body.len() + chunk.len() > 32 * 1024 { return None; }
        body.extend_from_slice(&chunk);
    }
    Some(doh_answers(&serde_json::from_slice(&body).ok()?))
}

async fn probe_doh() -> DnsProbe {
    let start = Instant::now();
    let addrs = fetch_doh().await.unwrap_or_default();
    let ok = !addrs.is_empty();
    DnsProbe {
        host: "Cloudflare DoH".into(),
        ok,
        ms: ok.then(|| ms_since(start)),
        addrs,
        error: (!ok).then(|| "DoH 探测未得到有效应答".into()),
    }
}

const SLOW_HTTPS_MS: u64 = 800;

async fn recheck_congestion(samples: &[HttpsProbe]) -> Option<bool> {
    let slow = samples.iter().filter(|p| p.ok && p.ms.is_some_and(|ms| ms >= SLOW_HTTPS_MS));
    let url = slow.min_by_key(|probe| probe.ms)?.url.clone();
    let client = permissive_client(PROBE_TIMEOUT).ok()?;
    let result = probe_https_with_fallback(client, None, url).await;
    result.ms.filter(|_| result.ok).map(|ms| ms >= SLOW_HTTPS_MS)
}

/// DNS 探针结果
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DnsProbe {
    pub host: String,
    pub ok: bool,
    pub ms: Option<u64>,
    pub addrs: Vec<String>,
    pub error: Option<String>,
}

/// HTTPS 探针结果
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HttpsProbe {
    pub url: String,
    pub ok: bool,
    pub ms: Option<u64>,
    /// HTTP 状态码（拿到响应头才有）
    pub status: Option<u16>,
    pub error: Option<String>,
}

/// 下载测速结果
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedReport {
    pub url: String,
    /// 实际读取字节数（<= max_bytes）
    pub bytes: u64,
    /// 从发起请求到读取结束的耗时（毫秒）
    pub ms: u64,
    /// 折算速率（千比特每秒，bytes*8/ms）
    pub kbps: u64,
}

/// 规范化主机列表：去空白、跳过空串与疑似 URL、去重、截断到 MAX_PROBES。
pub fn normalize_hosts(hosts: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for raw in hosts {
        let host = raw.trim().trim_end_matches('.').to_string();
        if host.is_empty() {
            continue;
        }
        // 主机名里不应出现协议前缀或路径分隔符；容错处理成"取主机部分"
        if host.starts_with("http://") || host.starts_with("https://") {
            continue;
        }
        if host.contains('/') || host.contains(' ') || host.contains('\t') {
            continue;
        }
        if !out.iter().any(|x| x.eq_ignore_ascii_case(&host)) {
            out.push(host);
        }
        if out.len() >= MAX_PROBES {
            break;
        }
    }
    out
}

/// 规范化 HTTPS 探测地址：去空白、缺协议时补 https://、只接受 http(s)、去重、截断。
pub fn normalize_https_urls(urls: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for raw in urls {
        let u = raw.trim();
        if u.is_empty() {
            continue;
        }
        let u = if u.starts_with("http://") || u.starts_with("https://") {
            u.to_string()
        } else if u.contains("://") {
            // 其它协议（ftp:// 等）不属于 HTTPS 探针
            continue;
        } else {
            format!("https://{u}")
        };
        // 必须有非空主机部分
        let rest = u
            .trim_start_matches("https://")
            .trim_start_matches("http://");
        if rest.is_empty() || rest.starts_with('/') {
            continue;
        }
        if !out.iter().any(|x| x == &u) {
            out.push(u);
        }
        if out.len() >= MAX_PROBES {
            break;
        }
    }
    out
}

/// 速率换算：bytes*8/ms 即 kbps（ms=0 时返回 0）。用 u128 中间量避免溢出。
pub fn kbps(bytes: u64, ms: u64) -> u64 {
    if ms == 0 {
        return 0;
    }
    let bits = (bytes as u128) * 8;
    let v = bits / (ms as u128);
    v.min(u64::MAX as u128) as u64
}

/// 把宿主传入的 maxBytes 夹到 [1KB, 4MB]
pub fn clamp_max_bytes(v: u64) -> usize {
    let v = v.max(1024);
    v.min(HARD_MAX_BYTES as u64) as usize
}

fn ms_since(t0: Instant) -> u64 {
    t0.elapsed().as_millis().min(u64::MAX as u128) as u64
}

/// 宽松 TLS 版本（默认 1.2+）的探测客户端：作为 create_safe_http_client 的兜底。
fn permissive_client(timeout: Duration) -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .timeout(timeout)
        .connect_timeout(Duration::from_secs(3))
        .redirect(reqwest::redirect::Policy::limited(5))
        .pool_max_idle_per_host(4)
        .build()
        .map_err(|e| format!("创建探测HTTP客户端失败: {e}"))
}

/// Portal 探测：计时 + 结论。check_portal_full 本身是同步阻塞函数，放到阻塞线程池。
async fn probe_portal(network: Option<u64>, ip: String) -> (Option<u64>, bool, String) {
    let task = tokio::task::spawn_blocking(move || {
        let t0 = Instant::now();
        let result = crate::network::bound_socket::with_network(network, ||
            crate::auth::portal::check_portal_full(&ip, None));
        (ms_since(t0), result)
    });
    match tokio::time::timeout(PORTAL_TIMEOUT, task).await {
        Ok(Ok((ms, Ok(status)))) => (Some(ms), status.reachable, status.message),
        Ok(Ok((ms, Err(e)))) => (Some(ms), false, format!("Portal 检测失败: {e}")),
        Ok(Err(e)) => (None, false, format!("Portal 检测任务失败: {e}")),
        Err(_) => (
            None,
            false,
            format!(
                "Portal 检测超时（{}s）",
                PORTAL_TIMEOUT.as_secs()
            ),
        ),
    }
}

/// DNS 探测：spawn_blocking + ToSocketAddrs，5s 超时。
async fn probe_dns(host: String) -> DnsProbe {
    let h = host.clone();
    let task = tokio::task::spawn_blocking(move || {
        let t0 = Instant::now();
        let result = (h.as_str(), 0u16).to_socket_addrs();
        (ms_since(t0), result)
    });
    match tokio::time::timeout(PROBE_TIMEOUT, task).await {
        Ok(Ok((ms, Ok(iter)))) => {
            let mut addrs: Vec<String> = Vec::new();
            for a in iter {
                let ip = a.ip().to_string();
                if !addrs.contains(&ip) {
                    addrs.push(ip);
                }
            }
            if addrs.is_empty() {
                DnsProbe {
                    host,
                    ok: false,
                    ms: Some(ms),
                    addrs,
                    error: Some("未解析到任何地址".to_string()),
                }
            } else {
                DnsProbe {
                    host,
                    ok: true,
                    ms: Some(ms),
                    addrs,
                    error: None,
                }
            }
        }
        Ok(Ok((ms, Err(e)))) => DnsProbe {
            host,
            ok: false,
            ms: Some(ms),
            addrs: Vec::new(),
            error: Some(format!("解析失败: {e}")),
        },
        Ok(Err(e)) => DnsProbe {
            host,
            ok: false,
            ms: None,
            addrs: Vec::new(),
            error: Some(format!("解析任务失败: {e}")),
        },
        Err(_) => DnsProbe {
            host,
            ok: false,
            ms: None,
            addrs: Vec::new(),
            error: Some(format!("解析超时（{}s）", PROBE_TIMEOUT.as_secs())),
        },
    }
}

/// HTTPS 探测：发 GET，计时到响应头，丢弃响应体。
/// 返回 Err 仅在传输层失败（调用方据此决定是否用宽容客户端重试）。
async fn probe_https_once(client: &reqwest::Client, url: &str) -> Result<HttpsProbe, String> {
    let t0 = Instant::now();
    let request = client.get(url).timeout(PROBE_TIMEOUT).send();
    match tokio::time::timeout(PROBE_TIMEOUT, request).await {
        Ok(Ok(resp)) => {
            let ms = ms_since(t0);
            let status = resp.status().as_u16();
            let ok = status < 400;
            drop(resp);
            Ok(HttpsProbe {
                url: url.to_string(),
                ok,
                ms: Some(ms),
                status: Some(status),
                error: if ok {
                    None
                } else {
                    Some(format!("HTTP {status}"))
                },
            })
        }
        Ok(Err(e)) => Err(format!("请求失败: {e}")),
        Err(_) => Err(format!("请求超时（{}s）", PROBE_TIMEOUT.as_secs())),
    }
}

/// HTTPS 探测（主客户端传输层失败后降级到宽松 TLS 客户端重试一次）。
async fn probe_https_with_fallback(
    primary: reqwest::Client,
    fallback: Option<reqwest::Client>,
    url: String,
) -> HttpsProbe {
    match probe_https_once(&primary, &url).await {
        Ok(probe) => probe,
        Err(first) => match fallback {
            Some(client) => match probe_https_once(&client, &url).await {
                Ok(probe) => probe,
                Err(second) => HttpsProbe {
                    url,
                    ok: false,
                    ms: None,
                    status: None,
                    error: Some(format!("{first}；降级重试仍失败: {second}")),
                },
            },
            None => HttpsProbe {
                url,
                ok: false,
                ms: None,
                status: None,
                error: Some(first),
            },
        },
    }
}

/// 一次完整质量测量：Portal / DNS / HTTPS 三类探针并发。
pub async fn measure_quality(hosts: &[String], https_urls: &[String]) -> QualityReport {
    measure_quality_routed(hosts, https_urls, None, None, "").await
}

pub async fn measure_quality_routed(
    hosts: &[String], https_urls: &[String], gateway: Option<std::net::Ipv4Addr>, network: Option<u64>, ip: &str,
) -> QualityReport {
    let hosts = normalize_hosts(hosts);
    let urls = normalize_https_urls(https_urls);

    let portal_fut = probe_portal(network, ip.to_owned());

    let dns_fut = async move {
        let mut handles = Vec::with_capacity(hosts.len());
        for h in hosts {
            handles.push(tokio::spawn(probe_dns(h)));
        }
        let mut out = Vec::with_capacity(handles.len());
        for task in handles {
            match task.await {
                Ok(probe) => out.push(probe),
                Err(e) => crate::log_warn!("quality", "DNS 探针任务 panic: {e}"),
            }
        }
        out
    };

    let https_fut = async move {
        if urls.is_empty() {
            return Vec::new();
        }
        let fallback = permissive_client(Duration::from_secs(6)).ok();
        let primary = match create_safe_http_client(Duration::from_secs(6), None) {
            Ok(c) => c,
            Err(e) => match fallback.clone() {
                Some(c) => {
                    crate::log_warn!("quality", "HTTPS 主客户端创建失败，仅用宽松客户端: {e}");
                    c
                }
                None => {
                    crate::log_warn!("quality", "HTTPS 探针客户端创建失败: {e}");
                    return urls
                        .into_iter()
                        .map(|url| HttpsProbe {
                            url,
                            ok: false,
                            ms: None,
                            status: None,
                            error: Some(format!("客户端创建失败: {e}")),
                        })
                        .collect();
                }
            },
        };
        let mut handles = Vec::with_capacity(urls.len());
        for u in urls {
            handles.push(tokio::spawn(probe_https_with_fallback(
                primary.clone(),
                fallback.clone(),
                u,
            )));
        }
        let mut out = Vec::with_capacity(handles.len());
        for task in handles {
            match task.await {
                Ok(probe) => out.push(probe),
                Err(e) => crate::log_warn!("quality", "HTTPS 探针任务 panic: {e}"),
            }
        }
        out
    };

    let (portal, dns, https, gateway, doh) = tokio::join!(
        portal_fut, dns_fut, https_fut, probe_gateway(gateway, network), probe_doh()
    );
    let (portal_latency_ms, portal_reachable, portal_message) = portal;
    let congestion_confirmed = recheck_congestion(&https).await;

    QualityReport {
        portal_latency_ms,
        portal_reachable,
        portal_message,
        dns,
        https,
        gateway,
        doh,
        congestion_confirmed,
        timestamp_ms: chrono::Utc::now().timestamp_millis(),
    }
}

/// 下载测速：流式读取至多 max_bytes，超过即主动停止。
///
/// 失败语义：请求发出前/首个响应头之前失败 → Err；已读到部分数据后超时/中断 →
/// 返回已测得的部分结果（记 warning），避免慢链路整次测速变成错误。
pub async fn measure_speed(
    url: &str,
    max_bytes: usize,
    timeout: Duration,
) -> Result<SpeedReport, String> {
    let url_trimmed = url.trim();
    if url_trimmed.is_empty() {
        return Err("URL 不能为空".to_string());
    }
    if !(url_trimmed.starts_with("http://") || url_trimmed.starts_with("https://")) {
        return Err("URL 必须以 http:// 或 https:// 开头".to_string());
    }
    if max_bytes == 0 {
        return Err("maxBytes 必须大于 0".to_string());
    }

    // 客户端总超时略大于读取预算，细分超时由下方 per-chunk timeout 控制
    let budget = timeout + Duration::from_secs(2);
    let client = create_safe_http_client(budget, None)?;
    let mut t0 = Instant::now();

    // 主客户端传输层失败（典型：站点只支持 TLS 1.2，而主客户端 min_tls_version=1.3
    // 握手被拒）时降级到默认 TLS 版本的客户端重试一次，并重置计时起点。
    let mut resp = match tokio::time::timeout(timeout, client.get(url_trimmed).send()).await {
        Ok(Ok(r)) => r,
        Ok(Err(e)) => {
            crate::log_warn!("quality", "测速主客户端失败，降级重试: {url_trimmed} ({e})");
            let fallback = permissive_client(budget)?;
            t0 = Instant::now();
            match tokio::time::timeout(timeout, fallback.get(url_trimmed).send()).await {
                Ok(Ok(r)) => r,
                Ok(Err(e2)) => return Err(format!("请求失败: {e2}")),
                Err(_) => return Err(format!("请求超时（{}ms）", timeout.as_millis())),
            }
        }
        Err(_) => return Err(format!("请求超时（{}ms）", timeout.as_millis())),
    };

    let mut bytes: u64 = 0;
    loop {
        if bytes >= max_bytes as u64 {
            break;
        }
        let remaining = max_bytes as u64 - bytes;
        match tokio::time::timeout(timeout, resp.chunk()).await {
            Ok(Ok(Some(chunk))) => {
                let take = (chunk.len() as u64).min(remaining);
                bytes += take;
                if take < chunk.len() as u64 {
                    break;
                }
            }
            Ok(Ok(None)) => break,
            Ok(Err(e)) => {
                if bytes > 0 {
                    crate::log_warn!("quality", "测速中断（已下载 {}B）: {}", bytes, e);
                    break;
                }
                return Err(format!("下载失败: {e}"));
            }
            Err(_) => {
                if bytes > 0 {
                    crate::log_warn!(
                        "quality",
                        "测速超时（已下载 {}B，预算 {}ms）",
                        bytes,
                        timeout.as_millis()
                    );
                    break;
                }
                return Err(format!("读取超时（{}ms）", timeout.as_millis()));
            }
        }
    }

    let ms = ms_since(t0);
    Ok(SpeedReport {
        url: url_trimmed.to_string(),
        bytes,
        ms,
        kbps: kbps(bytes, ms),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_hosts_trims_dedupes_and_filters() {
        let input = vec![
            " www.baidu.com ".to_string(),
            "".to_string(),
            "https://www.qq.com/".to_string(),
            "www.baidu.com".to_string(),
            "WWW.BAIDU.COM".to_string(),
            "a b".to_string(),
            "www.qq.com.".to_string(),
        ];
        let out = normalize_hosts(&input);
        assert_eq!(out, vec!["www.baidu.com".to_string(), "www.qq.com".to_string()]);
    }

    #[test]
    fn normalize_hosts_caps_at_max_probes() {
        let input: Vec<String> = (0..20).map(|i| format!("host{i}.example.com")).collect();
        let out = normalize_hosts(&input);
        assert_eq!(out.len(), MAX_PROBES);
        assert_eq!(out[0], "host0.example.com");
    }

    #[test]
    fn normalize_https_urls_adds_scheme_and_rejects_other_protocols() {
        let input = vec![
            "https://www.baidu.com/".to_string(),
            " www.qq.com ".to_string(),
            "ftp://example.com/x".to_string(),
            "".to_string(),
            "https://www.baidu.com/".to_string(),
        ];
        let out = normalize_https_urls(&input);
        assert_eq!(
            out,
            vec![
                "https://www.baidu.com/".to_string(),
                "https://www.qq.com".to_string()
            ]
        );
    }

    #[test]
    fn kbps_math_is_bits_per_ms_and_safe_on_zero() {
        // 131072B / 1000ms -> 1048.576 kbps -> 1048
        assert_eq!(kbps(131_072, 1_000), 1_048);
        assert_eq!(kbps(512 * 1024, 1_000), 4_194);
        assert_eq!(kbps(0, 1_000), 0);
        assert_eq!(kbps(1_000, 0), 0);
        // 极大字节数不应溢出
        assert_eq!(kbps(u64::MAX, 1), u64::MAX);
    }

    #[test]
    fn clamp_max_bytes_bounds() {
        assert_eq!(clamp_max_bytes(0), 1024);
        assert_eq!(clamp_max_bytes(524_288), 524_288);
        assert_eq!(clamp_max_bytes(64 * 1024 * 1024), HARD_MAX_BYTES);
    }

    #[test]
    fn quality_report_serializes_camel_case_with_nulls() {
        let report = QualityReport {
            portal_latency_ms: Some(12),
            portal_reachable: true,
            portal_message: "未登录".to_string(),
            dns: vec![DnsProbe {
                host: "www.baidu.com".to_string(),
                ok: true,
                ms: Some(3),
                addrs: vec!["1.2.3.4".to_string()],
                error: None,
            }],
            https: vec![HttpsProbe {
                url: "https://www.baidu.com/".to_string(),
                ok: false,
                ms: None,
                status: None,
                error: Some("请求超时（5s）".to_string()),
            }],
            gateway: None,
            doh: DnsProbe { host: "test".into(), ok: false, ms: None, addrs: vec![], error: None },
            congestion_confirmed: None,
            timestamp_ms: 1_700_000_000_000,
        };
        let v = serde_json::to_value(&report).expect("serialize");
        assert_eq!(v["portalLatencyMs"], 12);
        assert_eq!(v["portalReachable"], true);
        assert_eq!(v["portalMessage"], "未登录");
        assert_eq!(v["dns"][0]["host"], "www.baidu.com");
        assert!(v["dns"][0]["error"].is_null());
        assert_eq!(v["https"][0]["url"], "https://www.baidu.com/");
        assert!(v["https"][0]["ms"].is_null());
        assert_eq!(v["https"][0]["status"], serde_json::Value::Null);
        assert_eq!(v["timestampMs"], 1_700_000_000_000i64);
    }

    #[test]
    fn doh_only_accepts_successful_address_answers() {
        let answer = serde_json::json!({"Status": 0, "Answer": [
            {"type": 1, "data": "192.0.2.1"}, {"type": 1, "data": "invalid"},
            {"type": 5, "data": "target.example"}
        ]});
        assert_eq!(doh_answers(&answer), vec!["192.0.2.1"]);
        assert!(doh_answers(&serde_json::json!({"Status": 2, "Answer": answer["Answer"]})).is_empty());
    }

    #[test]
    fn measure_speed_rejects_bad_input_without_touching_network() {
        // 空 URL / 非 http(s) / maxBytes=0 都在发请求前返回
        assert!(measure_speed_blocking("", 1024, Duration::from_secs(1)).is_err());
        assert!(measure_speed_blocking("ftp://example.com/a", 1024, Duration::from_secs(1)).is_err());
        assert!(measure_speed_blocking("https://example.com/", 0, Duration::from_secs(1)).is_err());
    }

    #[test]
    fn permissive_client_builds() {
        assert!(permissive_client(Duration::from_secs(1)).is_ok());
    }

    fn measure_speed_blocking(url: &str, max_bytes: usize, timeout: Duration) -> Result<SpeedReport, String> {
        crate::infra::async_util::block_on_sync(measure_speed(url, max_bytes, timeout))
    }
}
