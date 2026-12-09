//! 对外唯一入口：全部为同步阻塞函数。
//!
//! 内部用 OnceLock<tokio::runtime::Runtime> 持有专用多线程 runtime，并通过
//! tokio::task::spawn_blocking 把同步核心搬到阻塞线程执行（核心内部的 HTTP
//! 请求由 infra::async_util::block_on_sync 在该阻塞线程上用 Handle::block_on
//! 驱动），从而保证 C ABI 调用方（任意线程、无 async 上下文）可以直接调用。
//!
//! 约定：只做参数转发与 JSON 序列化，不含业务逻辑；业务错误以 Err(String)
//! 返回，调用方（FFI 层）统一包装成 {"ok":false,"error":...}。

use std::sync::atomic::AtomicBool;
use std::sync::OnceLock;
use tokio::runtime::Runtime;

/// 登录/注销共用的"正在退出"标志。
/// 核心库没有应用生命周期概念，恒为 false（进程退出由宿主负责）。
static NOT_QUITTING: AtomicBool = AtomicBool::new(false);

/// 核心库版本号
pub const VERSION: &str = "0.1.0";

fn runtime() -> &'static Runtime {
    static RT: OnceLock<Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(2)
            .thread_name("campus-net")
            .build()
            .expect("campus_network: 创建 tokio runtime 失败")
    })
}

/// 在阻塞上下文驱动 async future：当前线程已有 runtime → Handle::block_on，
/// 否则用本模块自持 runtime。
fn block_on<F: std::future::Future>(future: F) -> F::Output {
    match tokio::runtime::Handle::try_current() {
        Ok(handle) => handle.block_on(future),
        Err(_) => runtime().block_on(future),
    }
}

/// 把同步核心函数交给阻塞线程池执行，避免占用 async worker。
/// 外层 Err 仅表示任务 panic/取消；业务错误在内层 Result 中原样透传。
fn run_blocking<T, F>(f: F) -> Result<T, String>
where
    T: Send + 'static,
    F: FnOnce() -> T + Send + 'static,
{
    block_on(async move {
        tokio::task::spawn_blocking(f)
            .await
            .map_err(|e| format!("内部任务执行失败: {e}"))
    })
}

/// 检测 Portal 状态。
///
/// 返回 PortalStatus 的 JSON（serde camelCase 字段）：
/// reachable / loginAvailable / online / message / uid? / errorKind?
pub fn detect(adapter_ip: &str, adapter_name: Option<&str>) -> Result<serde_json::Value, String> {
    detect_routed(adapter_ip, adapter_name, None)
}

pub fn detect_routed(adapter_ip: &str, adapter_name: Option<&str>, network: Option<u64>) -> Result<serde_json::Value, String> {
    let ip = adapter_ip.to_string();
    let name = adapter_name.map(str::to_string);
    run_blocking(move || crate::network::bound_socket::with_network(network, || {
        let status = crate::auth::portal::check_portal_full(&ip, name.as_deref())?;
        #[cfg(target_os = "android")]
        let verified = crate::network::bound_socket::bypass_proxy_addr().is_some()
            && status.reachable && (status.online || status.login_available);
        #[cfg(not(target_os = "android"))]
        let verified = false;
        let mut data = serde_json::to_value(status).map_err(|e| format!("序列化 PortalStatus 失败: {e}"))?;
        data["wifiPortalVerified"] = serde_json::Value::Bool(verified);
        Ok(data)
    }))?
}

/// 登录（带重试）。
///
/// 返回 do_login_with_retry 的 JSON：code / message / success / retryable。
pub fn login(
    user: &str,
    password: &str,
    operator: &str,
    adapter_ip: Option<&str>,
    max_retries: u32,
) -> Result<serde_json::Value, String> {
    login_routed(user, password, operator, adapter_ip, max_retries, None)
}

pub fn login_routed(
    user: &str, password: &str, operator: &str, adapter_ip: Option<&str>, max_retries: u32, network: Option<u64>,
) -> Result<serde_json::Value, String> {
    let user = user.to_string();
    let password = password.to_string();
    let operator = operator.to_string();
    let adapter_ip = adapter_ip.map(str::to_string);
    let retries = max_retries.max(1);
    run_blocking(move || crate::network::bound_socket::with_network(network, || {
        crate::auth::protocol::do_login_with_retry(
            &user,
            &password,
            &operator,
            adapter_ip.as_deref(),
            retries,
            &NOT_QUITTING,
        )
    }))?
}

/// 注销（带重试）。
///
/// 返回 do_logout_with_retry 的 JSON：code / message / success / retryable
/// （外加 radiusOk / unbindOk 两个子步骤原始结果）。
pub fn logout(user: &str, adapter_ip: Option<&str>, max_retries: u32) -> Result<serde_json::Value, String> {
    logout_routed(user, adapter_ip, max_retries, None)
}

pub fn logout_routed(user: &str, adapter_ip: Option<&str>, max_retries: u32, network: Option<u64>) -> Result<serde_json::Value, String> {
    let user = user.to_string();
    let adapter_ip = adapter_ip.map(str::to_string);
    let retries = max_retries.max(1);
    run_blocking(move || crate::network::bound_socket::with_network(network, || {
        crate::auth::protocol::do_logout_with_retry(&user, adapter_ip.as_deref(), retries, &NOT_QUITTING)
    }))?
}

/// 网络质量测量（Portal 延迟 + DNS + HTTPS 探针），同步阻塞。
///
/// 返回 QualityReport 的 JSON（camelCase）：
/// portalLatencyMs / portalReachable / portalMessage / dns[] / https[] / timestampMs
pub fn quality(hosts: &[String], https_urls: &[String]) -> Result<serde_json::Value, String> {
    let report = block_on(crate::network::quality::measure_quality(hosts, https_urls));
    serde_json::to_value(report).map_err(|e| format!("序列化 QualityReport 失败: {e}"))
}

pub fn quality_routed(hosts: &[String], https_urls: &[String], gateway: Option<&str>, network: Option<u64>, ip: &str) -> Result<serde_json::Value, String> {
    let gateway = gateway.and_then(|value| value.parse().ok());
    let report = block_on(crate::network::quality::measure_quality_routed(hosts, https_urls, gateway, network, ip));
    serde_json::to_value(report).map_err(|_| "序列化网络质量测量失败".into())
}

/// 下载测速：流式读取至多 max_bytes 字节，返回 {url,bytes,ms,kbps}。
pub fn speedtest(url: &str, max_bytes: usize, timeout_ms: u64) -> Result<serde_json::Value, String> {
    let url = url.to_string();
    let max_bytes = crate::network::quality::clamp_max_bytes(max_bytes as u64);
    let timeout = std::time::Duration::from_millis(timeout_ms.max(1));
    let report = block_on(async move {
        crate::network::quality::measure_speed(&url, max_bytes, timeout).await
    })?;
    serde_json::to_value(report).map_err(|e| format!("序列化 SpeedReport 失败: {e}"))
}

/// 修改 Portal 地址（空串忽略）。影响后续 detect / login / logout。
/// 校园网自助服务：运营商绑定状态（selfBind）。
pub fn self_bind(account: &str, password: &str) -> Result<serde_json::Value, String> {
    block_on(crate::self_service::query_operators(account, password))
}

/// 校园网自助服务：在线设备（selfOnline）。
pub fn self_online(account: &str, password: &str) -> Result<serde_json::Value, String> {
    block_on(crate::self_service::query_online(account, password))
}

/// 校园网自助服务：上网记录（selfHistory）。
pub fn self_history(account: &str, password: &str) -> Result<serde_json::Value, String> {
    block_on(crate::self_service::query_history(account, password))
}

/// 校园网自助服务：踢指定会话下线（selfOffline）。
pub fn self_offline(
    account: &str,
    password: &str,
    session_id: &str,
) -> Result<serde_json::Value, String> {
    block_on(crate::self_service::query_offline_session(
        account, password, session_id,
    ))
}

/// 校园网自助服务：账单明细（selfBill），日期 YYYY-MM-DD。
pub fn self_bill(
    account: &str,
    password: &str,
    start_date: &str,
    end_date: &str,
) -> Result<serde_json::Value, String> {
    block_on(crate::self_service::query_bill(
        account, password, start_date, end_date,
    ))
}


static VPN_AUTH: parking_lot::Mutex<()> = parking_lot::const_mutex(());
static VPN_GENERATION: parking_lot::Mutex<u64> = parking_lot::const_mutex(0);

const WALLET_ORIGIN: &str = "http://10.3.100.110/";
const WALLET_SERVICE: &str = "http://10.3.100.110/berserker-auth/cas/login/lyCas?targetUrl=http%3A%2F%2F10.3.100.110%2Fplat%2F%3Fname%3DloginTransit";

/// Switch the authenticated campus account without taking over another account's session.
pub fn switch_operator(
    user: &str, password: &str, from: &str, to: &str, ip: &str, network: u64,
) -> Result<serde_json::Value, String> {
    use serde_json::json;
    crate::config::validate_username(user)?;
    crate::config::validate_password(password)?;
    crate::config::validate_operator(from)?;
    crate::config::validate_operator(to)?;
    if from == to || (!from.is_empty() && !to.is_empty())
        || !crate::network::bound_socket::default_portal_matches(&crate::network::client::PORTAL_URL.load()) {
        return Err("当前校园网配置无法自动切换运营商".into());
    }
    let before = detect_routed(ip, None, Some(network))?;
    if before["wifiPortalVerified"] != true {
        return Ok(json!({"success": false, "code": "not_captive"}));
    }
    let expected = format!("{user}{from}");
    let desired = format!("{user}{to}");
    if before["online"] == true {
        if before["uid"].as_str() == Some(&desired) {
            return Ok(json!({"success": true, "code": "already_online"}));
        }
        if before["uid"].as_str() != Some(&expected) {
            return Ok(json!({"success": false, "code": "account_mismatch"}));
        }
        let logout = logout_routed(user, Some(ip), 1, Some(network))?;
        if logout["success"] != true && logout["unbindOk"] != true {
            return Ok(json!({"success": false, "code": "logout_failed"}));
        }
    } else if !captive(&before) {
        return Ok(json!({"success": false, "code": "not_captive"}));
    }
    let attempt = login_routed(user, password, to, Some(ip), 1, Some(network));
    let after = detect_routed(ip, None, Some(network))?;
    if after["online"] == true && after["uid"].as_str() == Some(&desired) {
        return Ok(json!({"success": true, "code": "switched"}));
    }
    if attempt.is_ok_and(|result| result["success"] == true) {
        return Ok(json!({"success": false, "code": "await_confirmation"}));
    }
    if captive(&after) {
        let _ = login_routed(user, password, from, Some(ip), 1, Some(network));
    }
    Ok(json!({"success": false, "code": "switch_failed"}))
}

fn captive(status: &serde_json::Value) -> bool {
    status["online"] != true
        && (status["login_available"] == true || status["loginAvailable"] == true)
}

pub fn cloud_print(input: &serde_json::Value) -> Result<serde_json::Value, String> {
    block_on(crate::cloud_print::dispatch(input))
}

/// WebVPN 登录：CAS（kaptcha 自动解题）→ TGT 换 ST → 网关静默登录 → 探活。
///
/// 成功返回 {loggedIn:true, message}；失败 Err(String)（中文原因）。
pub fn vpn_login(username: &str, password: &str) -> Result<serde_json::Value, String> {
    let _auth = VPN_AUTH.lock();
    let generation = *VPN_GENERATION.lock();
    vpn_login_locked(username, password, generation, false)
}

fn vpn_login_locked(username: &str, password: &str, generation: u64, academic: bool) -> Result<serde_json::Value, String> {
    let user = username.trim().to_string();
    if user.is_empty() {
        return Err("请输入学号".to_string());
    }
    if password.is_empty() {
        return Err("请输入统一身份认证密码".to_string());
    }
    let password = password.to_string();
    let mut session = block_on(async move {
        crate::vpn::cache::login_new_session(&user, &password).await
    })?;
    let current = VPN_GENERATION.lock();
    if *current != generation {
        return Err("WebVPN 会话已变更，请重试".into());
    }
    session.academic = academic;
    crate::vpn::cache::store(session);
    Ok(serde_json::json!({ "loggedIn": true, "message": "WebVPN 登录成功" }))
}

pub fn vpn_ensure(user: Option<&str>, password: Option<&str>) -> Result<serde_json::Value, String> {
    let _auth = VPN_AUTH.lock();
    let generation = *VPN_GENERATION.lock();
    let user = user.filter(|name| !name.is_empty());
    if let Some(session) = crate::vpn::cache::cached() {
        if user.is_some() && session.account.as_deref() != user {
            return Err("请在校园网工具中切换到当前教务账号的 WebVPN 会话".into());
        }
        let alive = session.gateway_ticket().is_some() && block_on(session.is_alive());
        let current = VPN_GENERATION.lock();
        if *current != generation {
            return Err("WebVPN 会话已变更，请重试".into());
        }
        if alive {
            return Ok(serde_json::json!({"loggedIn": true}));
        }
        crate::vpn::cache::reset();
    }
    match (user, password.filter(|secret| !secret.is_empty())) {
        (Some(name), Some(secret)) => vpn_login_locked(name, secret, generation, true),
        _ => Err("请先在校园网工具登录 WebVPN".into()),
    }
}

pub fn vpn_wallet_access(user: &str, service_ticket: bool) -> Result<serde_json::Value, String> {
    let session = crate::vpn::cache::cached().ok_or("请先在校园网工具登录 WebVPN")?;
    if session.account.as_deref() != Some(user) {
        return Err("WebVPN 与当前教务账号不一致".into());
    }
    let ticket = if service_ticket {
        Some(block_on(session.service_ticket(WALLET_SERVICE))?)
    } else {
        None
    };
    if !crate::vpn::cache::cached().is_some_and(|current| std::sync::Arc::ptr_eq(&current, &session)) {
        return Err("WebVPN 会话已变更，请重试".into());
    }
    let cookie = session.gateway_ticket().ok_or("WebVPN 会话已失效，请重新登录")?;
    let prefix = crate::vpn::wrap_url(WALLET_ORIGIN, crate::vpn::GATEWAY)
        .map_err(|_| "校园一卡通地址无效")?;
    Ok(serde_json::json!({
        "sessionId": session.id, "prefix": prefix, "cookie": cookie, "serviceTicket": ticket,
    }))
}

/// WebVPN 会话状态：{loggedIn, gateway, message}。
pub fn vpn_status() -> Result<serde_json::Value, String> {
    let session = crate::vpn::cache::cached();
    let had_session = session.is_some();
    let logged_in = match session {
        Some(s) => block_on(s.is_alive()),
        None => false,
    };
    let message = if logged_in {
        "WebVPN 会话有效"
    } else if had_session {
        "WebVPN 会话已失效，请重新登录"
    } else {
        "未登录 WebVPN"
    };
    Ok(serde_json::json!({
        "loggedIn": logged_in,
        "gateway": crate::vpn::GATEWAY,
        "message": message,
    }))
}

/// WebVPN 退出：清空进程内会话（服务端登录态随 cookie 丢弃，不做额外注销请求）。
pub fn vpn_logout() -> Result<serde_json::Value, String> {
    let mut generation = VPN_GENERATION.lock();
    *generation += 1;
    crate::vpn::cache::reset();
    Ok(serde_json::json!({ "loggedIn": false }))
}

pub fn vpn_clear_academic() -> Result<serde_json::Value, String> {
    let mut generation = VPN_GENERATION.lock();
    *generation += 1;
    if crate::vpn::cache::cached().is_some_and(|session| session.academic) {
        crate::vpn::cache::reset();
    }
    Ok(serde_json::json!({}))
}

/// 把校内 URL 包装成 WebVPN 网关 URL（幂等：已是网关域原样返回）。
pub fn vpn_wrap_url(url: &str) -> Result<serde_json::Value, String> {
    let wrapped = crate::vpn::wrap_url(url, crate::vpn::GATEWAY)
        .map_err(crate::vpn::error::map_webvpn_error)?;
    Ok(serde_json::json!({ "wrappedUrl": wrapped }))
}

pub fn set_portal_url(url: &str) {
    crate::network::client::update_portal_url(url);
}

/// 核心库版本号
pub fn version() -> &'static str {
    VERSION
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_is_0_1_0() {
        assert_eq!(version(), "0.1.0");
    }

    #[test]
    fn block_on_and_run_blocking_work_without_outer_runtime() {
        let sum = block_on(async { 1u32 + 1 });
        assert_eq!(sum, 2);
        let v = run_blocking(|| 41u32 + 1).unwrap();
        assert_eq!(v, 42);
    }

    #[test]
    fn set_portal_url_ignores_empty_and_stores_value() {
        set_portal_url("");
        set_portal_url("http://127.0.0.1:801");
        // 读回内部 ArcSwap 值（与 client::update_portal_url 同源）
        let cur = crate::network::client::PORTAL_URL.load().to_string();
        assert_eq!(cur, "http://127.0.0.1:801");
        // 还原默认，避免影响同进程其它测试
        set_portal_url(&crate::config::default_portal_url());
    }

    #[test]
    fn speedtest_rejects_bad_url_before_network() {
        assert!(speedtest("ftp://example.com/a", 1024, 1000).is_err());
        assert!(speedtest("", 1024, 1000).is_err());
    }
}
