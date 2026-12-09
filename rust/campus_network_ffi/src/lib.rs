//! campus_network 的 C ABI 封装（cdylib -> campus_network_ffi.dll）。
//!
//! 三个导出符号：
//!   - cn_version() -> char*          纯版本字符串 "0.1.0"（调用方负责 cn_free_string）
//!   - cn_call(const char*) -> char*  UTF-8 JSON 入参 / JSON 出参（同上释放）
//!   - cn_free_string(char*)          释放上面两个函数返回的字符串
//!
//! cn_call 入参契约（camelCase）：
//!   {"cmd":"version"}
//!   {"cmd":"detect","adapterIp":null,"adapterName":null}
//!   {"cmd":"login","username":"2023xxxx","password":"***","operator":"","adapterIp":null,"maxRetries":2}
//!   {"cmd":"logout","username":"2023xxxx","adapterIp":null,"maxRetries":2}
//!   {"cmd":"setPortalUrl","url":"http://10.1.99.100"}
//!   {"cmd":"quality","hosts":["www.baidu.com"],"httpsUrls":["https://www.baidu.com/"]}
//!   {"cmd":"speedtest","url":"https://example.com/file","maxBytes":524288,"timeoutMs":15000}
//!   {"cmd":"vpnLogin","vpnUser":"2023xxxx","vpnPassword":"***"}
//!   {"cmd":"vpnStatus"}
//!   {"cmd":"vpnLogout"}
//!   {"cmd":"vpnWrapUrl","url":"http://10.1.80.200:8080/Self"}
//! 出参：成功 {"ok":true,"data":<...>}；失败 {"ok":false,"error":"...","code":"可选"}；
//! 非法入参固定为 {"ok":false,"error":"invalid argument","code":"invalid_argument"}。
//!
//! 所有导出函数都套 catch_unwind，panic 不会跨越 C ABI 边界。

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

use serde_json::{json, Value};

#[cfg(any(target_os = "android", test))]
mod android_auth_gate;

#[cfg(target_os = "android")]
mod android_monitor {
    use std::ffi::c_void;

    extern "C" {
        fn campus_monitor_command(env: *mut c_void, args: *mut c_void) -> *mut c_void;
    }

    #[no_mangle]
    unsafe extern "system" fn Java_icu_wxxydouge_wxxy_1pocket_campusnet_NativeCampusMonitor_command(
        env: *mut c_void,
        _instance: *mut c_void,
        args: *mut c_void,
    ) -> *mut c_void {
        campus_monitor_command(env, args)
    }
}

/// 与 campus_network 版本号保持一致
const VERSION: &str = "0.1.0";

fn ok_json(data: Value) -> String {
    json!({ "ok": true, "data": data }).to_string()
}

fn err_json(error: impl Into<String>) -> String {
    json!({ "ok": false, "error": error.into() }).to_string()
}

fn invalid_arg() -> String {
    json!({ "ok": false, "error": "invalid argument", "code": "invalid_argument" }).to_string()
}

/// String -> 堆上的 C 字符串（由 cn_free_string 释放）。
/// 输出 JSON 不含 NUL，理论不会失败；万一失败返回固定错误串而不是 panic。
fn to_c_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => CString::new("{\"ok\":false,\"error\":\"internal error: NUL in output\"}")
            .expect("static json has no NUL")
            .into_raw(),
    }
}

/// 取可选字符串字段：缺失 / null -> None；字符串 -> Some；其它类型 -> Err。
fn opt_str_field<'a>(v: &'a Value, key: &str) -> Result<Option<&'a str>, ()> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) => Ok(Some(s.as_str())),
        Some(_) => Err(()),
    }
}

/// 取 maxRetries（可选，默认 2，上限 10；0 视为非法）
fn opt_retries(v: &Value) -> Result<u32, ()> {
    match v.get("maxRetries") {
        None | Some(Value::Null) => Ok(2),
        Some(x) => match x.as_u64() {
            Some(n) if n >= 1 => Ok((n.min(10)) as u32),
            _ => Err(()),
        },
    }
}

/// 取可选字符串数组字段：缺失 / null -> None；全为字符串 -> Some；含非字符串 -> Err。
fn opt_str_vec(v: &Value, key: &str) -> Result<Option<Vec<String>>, ()> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Array(items)) => {
            let mut out = Vec::with_capacity(items.len());
            for item in items {
                match item.as_str() {
                    Some(s) => out.push(s.to_string()),
                    None => return Err(()),
                }
            }
            Ok(Some(out))
        }
        Some(_) => Err(()),
    }
}

/// 取可选整数并夹紧到上限：缺失 / null -> default；< min 或非整数 -> Err；> max 夹到 max。
fn opt_bounded_u64(v: &Value, key: &str, default: u64, min: u64, max: u64) -> Result<u64, ()> {
    match v.get(key) {
        None | Some(Value::Null) => Ok(default),
        Some(x) => match x.as_u64() {
            Some(n) if n >= min => Ok(n.min(max)),
            _ => Err(()),
        },
    }
}

/// 命令分发：返回最终 JSON 字符串（不 panic 的纯逻辑）
/// 必填非空字符串字段。
fn req_str<'a>(v: &'a serde_json::Value, key: &str) -> Option<&'a str> {
    match v.get(key).and_then(|x| x.as_str()) {
        Some(s) if !s.trim().is_empty() => Some(s),
        _ => None,
    }
}

/// YYYY-MM-DD 形状校验（真实区间合法性交给服务端）。
fn is_date(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() == 10
        && b[4] == b'-'
        && b[7] == b'-'
        && b[..4].iter().all(|c| c.is_ascii_digit())
        && b[5..7].iter().all(|c| c.is_ascii_digit())
        && b[8..].iter().all(|c| c.is_ascii_digit())
}

fn dispatch(v: &Value) -> String {
    let cmd = match v.get("cmd").and_then(|c| c.as_str()) {
        Some(c) => c,
        None => return invalid_arg(),
    };

    let network = v["wifiNetworkHandle"].as_u64().filter(|handle| *handle != 0);
    match cmd {
        "version" => ok_json(json!({ "version": VERSION })),

        "monitorRules" => match campus_network::monitor_rules::evaluate(v) {
            Ok(data) => ok_json(data),
            Err(error) => err_json(error),
        },

        "switchOperator" => match (
            req_str(v, "username"), req_str(v, "password"),
            v["from"].as_str(), v["operator"].as_str(),
            req_str(v, "adapterIp"), network,
        ) {
            (Some(user), Some(password), Some(from), Some(to), Some(ip), Some(handle)) => {
                match campus_network::api::switch_operator(user, password, from, to, ip, handle) {
                    Ok(data) => ok_json(data),
                    Err(error) => err_json(error),
                }
            }
            _ => invalid_arg(),
        },

        "monitorWindow" => {
            let weekday = v["weekday"].as_u64().and_then(|n| u8::try_from(n).ok());
            let minute = v["minute"].as_u64().and_then(|n| u16::try_from(n).ok());
            let groups = serde_json::from_value::<Vec<campus_network::check_window::CheckWindow>>(
                v["groups"].clone(),
            );
            match (weekday, minute, groups) {
                (Some(day), Some(time), Ok(groups)) => {
                    match campus_network::check_window::allows_check(&groups, day, time) {
                        Some(allowed) => ok_json(json!({"allowed": allowed})),
                        None => invalid_arg(),
                    }
                }
                _ => invalid_arg(),
            }
        }

        "detect" => {
            let ip = match opt_str_field(v, "adapterIp") {
                Ok(s) => s,
                Err(_) => return invalid_arg(),
            };
            let name = match opt_str_field(v, "adapterName") {
                Ok(s) => s,
                Err(_) => return invalid_arg(),
            };
            match campus_network::api::detect_routed(ip.unwrap_or(""), name, network) {
                Ok(data) => ok_json(data),
                Err(e) => err_json(e),
            }
        }

        "login" => {
            // username 为主字段；兼容 user 别名
            let user = match opt_str_field(v, "username") {
                Ok(Some(s)) if !s.is_empty() => s,
                Ok(_) => match opt_str_field(v, "user") {
                    Ok(Some(s)) if !s.is_empty() => s,
                    _ => return invalid_arg(),
                },
                Err(_) => return invalid_arg(),
            };
            let password = match opt_str_field(v, "password") {
                Ok(Some(s)) => s,
                _ => return invalid_arg(),
            };
            let operator = match opt_str_field(v, "operator") {
                Ok(s) => s.unwrap_or(""),
                Err(_) => return invalid_arg(),
            };
            let adapter_ip = match opt_str_field(v, "adapterIp") {
                Ok(s) => s,
                Err(_) => return invalid_arg(),
            };
            let retries = match opt_retries(v) {
                Ok(n) => n,
                Err(_) => return invalid_arg(),
            };
            if v["onlyIfCaptive"] == true {
                let status = match campus_network::api::detect_routed(adapter_ip.unwrap_or(""), None, network) {
                    Ok(data) => data,
                    Err(_) => return err_json("校园网检测失败"),
                };
                if cfg!(target_os = "android") && v["automatic"] == true && status["wifiPortalVerified"] != true {
                    return ok_json(json!({"success": false, "code": "not_captive"}));
                }
                if status["online"] == true {
                    return ok_json(json!({"success": true, "code": "already_online"}));
                }
                if status["login_available"] != true && status["loginAvailable"] != true {
                    return ok_json(json!({"success": false, "code": "not_captive"}));
                }
            }
            match campus_network::api::login_routed(user, password, operator, adapter_ip, retries, network) {
                Ok(data) => ok_json(data),
                Err(e) => err_json(e),
            }
        }

        "logout" => {
            // 契约允许省略 username（源实现注销链路只用占位账号 drcom，
            // 真实用户名仅用于 MAC 解绑的 user_account 参数），缺省回退 drcom。
            let user = match opt_str_field(v, "username") {
                Ok(Some(s)) if !s.is_empty() => s,
                Ok(_) => match opt_str_field(v, "user") {
                    Ok(Some(s)) if !s.is_empty() => s,
                    _ => "drcom",
                },
                Err(_) => return invalid_arg(),
            };
            let adapter_ip = match opt_str_field(v, "adapterIp") {
                Ok(s) => s,
                Err(_) => return invalid_arg(),
            };
            let retries = match opt_retries(v) {
                Ok(n) => n,
                Err(_) => return invalid_arg(),
            };
            match campus_network::api::logout_routed(user, adapter_ip, retries, network) {
                Ok(data) => ok_json(data),
                Err(e) => err_json(e),
            }
        }

        "setPortalUrl" => match opt_str_field(v, "url") {
            Ok(Some(u)) if !u.is_empty() => {
                campus_network::api::set_portal_url(u);
                ok_json(json!({ "portalUrl": u }))
            }
            _ => invalid_arg(),
        },

        "quality" => {
            let hosts = match opt_str_vec(v, "hosts") {
                Ok(Some(h)) => h,
                Ok(None) => campus_network::network::quality::default_hosts(),
                Err(_) => return invalid_arg(),
            };
            let urls = match opt_str_vec(v, "httpsUrls") {
                Ok(Some(u)) => u,
                Ok(None) => campus_network::network::quality::default_https_urls(),
                Err(_) => return invalid_arg(),
            };
            match campus_network::api::quality_routed(&hosts, &urls,
                v["gateway"].as_str(), network, v["adapterIp"].as_str().unwrap_or_default()) {
                Ok(data) => ok_json(data),
                Err(e) => err_json(e),
            }
        }

        "speedtest" => {
            let url = match opt_str_field(v, "url") {
                Ok(Some(u)) if !u.is_empty() => u,
                _ => return invalid_arg(),
            };
            let max_bytes = match opt_bounded_u64(v, "maxBytes", 524_288, 1, 4 * 1024 * 1024) {
                Ok(n) => n as usize,
                Err(_) => return invalid_arg(),
            };
            let timeout_ms = match opt_bounded_u64(v, "timeoutMs", 15_000, 1, 60_000) {
                Ok(n) => n,
                Err(_) => return invalid_arg(),
            };
            match campus_network::api::speedtest(url, max_bytes, timeout_ms) {
                Ok(data) => ok_json(data),
                Err(e) => err_json(e),
            }
        }

        "selfBind" => match (req_str(v, "account"), req_str(v, "password")) {
            (Some(acc), Some(pw)) => match campus_network::api::self_bind(acc, pw) {
                Ok(d) => ok_json(d),
                Err(e) => err_json(e),
            },
            _ => invalid_arg(),
        },
        "selfOnline" => match (req_str(v, "account"), req_str(v, "password")) {
            (Some(acc), Some(pw)) => match campus_network::api::self_online(acc, pw) {
                Ok(d) => ok_json(d),
                Err(e) => err_json(e),
            },
            _ => invalid_arg(),
        },
        "selfHistory" => match (req_str(v, "account"), req_str(v, "password")) {
            (Some(acc), Some(pw)) => match campus_network::api::self_history(acc, pw) {
                Ok(d) => ok_json(d),
                Err(e) => err_json(e),
            },
            _ => invalid_arg(),
        },
        "selfOffline" => match (
            req_str(v, "account"),
            req_str(v, "password"),
            req_str(v, "sessionId"),
        ) {
            (Some(acc), Some(pw), Some(sid)) => {
                match campus_network::api::self_offline(acc, pw, sid) {
                    Ok(d) => ok_json(d),
                    Err(e) => err_json(e),
                }
            }
            _ => invalid_arg(),
        },
        "selfBill" => match (
            req_str(v, "account"),
            req_str(v, "password"),
            req_str(v, "startDate"),
            req_str(v, "endDate"),
        ) {
            (Some(acc), Some(pw), Some(s), Some(e)) if is_date(s) && is_date(e) => {
                match campus_network::api::self_bill(acc, pw, s, e) {
                    Ok(d) => ok_json(d),
                    Err(err) => err_json(err),
                }
            }
            _ => invalid_arg(),
        },
        "cloudPrint" => match campus_network::api::cloud_print(v) {
            Ok(data) => ok_json(data),
            Err(error) => err_json(error),
        },
        "vpnLogin" => match (req_str(v, "vpnUser"), req_str(v, "vpnPassword")) {
            (Some(user), Some(pw)) => match campus_network::api::vpn_login(user, pw) {
                Ok(d) => ok_json(d),
                Err(e) => err_json(e),
            },
            _ => invalid_arg(),
        },
        "vpnStatus" => match campus_network::api::vpn_status() {
            Ok(d) => ok_json(d),
            Err(e) => err_json(e),
        },
        "vpnEnsure" => match campus_network::api::vpn_ensure(
            req_str(v, "vpnUser"), req_str(v, "vpnPassword")
        ) {
            Ok(data) => ok_json(data),
            Err(error) => err_json(error),
        },
        "vpnClearAcademic" => match campus_network::api::vpn_clear_academic() {
            Ok(data) => ok_json(data),
            Err(error) => err_json(error),
        },
        "vpnWalletAccess" => match req_str(v, "vpnUser") {
            Some(user) => match campus_network::api::vpn_wallet_access(user, v["serviceTicket"] == true) {
                Ok(data) => ok_json(data),
                Err(error) => err_json(error),
            },
            None => invalid_arg(),
        },
        "vpnLogout" => match campus_network::api::vpn_logout() {
            Ok(d) => ok_json(d),
            Err(e) => err_json(e),
        },
        "vpnWrapUrl" => match req_str(v, "url") {
            Some(u) => match campus_network::api::vpn_wrap_url(u) {
                Ok(d) => ok_json(d),
                Err(e) => err_json(e),
            },
            None => invalid_arg(),
        },
        _ => invalid_arg(),
    }
}

/// 返回核心库版本号（纯字符串 "0.1.0"，非 JSON）。
#[no_mangle]
pub extern "C" fn cn_version() -> *mut c_char {
    let s = catch_unwind(|| VERSION.to_string())
        .unwrap_or_else(|_| String::new());
    to_c_string(s)
}

/// 统一 JSON 命令入口。入参为 UTF-8 JSON 对象的 C 字符串指针，返回 JSON 字符串指针。
/// 调用方必须在用完后调用 cn_free_string 释放。
#[no_mangle]
pub extern "C" fn cn_call(cmd_json: *const c_char) -> *mut c_char {
    let payload = catch_unwind(AssertUnwindSafe(|| {
        if cmd_json.is_null() {
            return invalid_arg();
        }
        // SAFETY: 调用方保证传入以 NUL 结尾的合法 C 字符串
        let text = match unsafe { CStr::from_ptr(cmd_json) }.to_str() {
            Ok(s) => s,
            Err(_) => return invalid_arg(),
        };
        let value: Value = match serde_json::from_str(text) {
            Ok(v) => v,
            Err(_) => return invalid_arg(),
        };
        if !value.is_object() {
            return invalid_arg();
        }
        #[cfg(target_os = "android")]
        if let Some(command) = value["cmd"].as_str() {
            return android_auth_gate::dispatch(command, &value, || dispatch(&value));
        }
        dispatch(&value)
    }));
    match payload {
        Ok(p) => to_c_string(p),
        Err(_) => to_c_string(err_json("internal panic")),
    }
}

/// 释放 cn_version / cn_call 返回的字符串。传入 NULL 安全（no-op）。
#[no_mangle]
pub unsafe extern "C" fn cn_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

    #[test]
    fn dispatch_self_commands_require_fields() {
        for cmd in ["selfBind", "selfOnline", "selfHistory"] {
            let out = dispatch(&serde_json::json!({ "cmd": cmd }));
            let v: Value = serde_json::from_str(&out).unwrap();
            assert_eq!(v["ok"], false);
            assert_eq!(v["error"], "invalid argument");
            assert_eq!(v["code"], "invalid_argument");
        }
        let out = dispatch(&serde_json::json!({ "cmd": "selfOffline", "account": "a", "password": "b" }));
        let v: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["error"], "invalid argument");
    }

    #[test]
    fn dispatch_self_bill_rejects_bad_date() {
        let out = dispatch(&serde_json::json!({
            "cmd": "selfBill", "account": "a", "password": "b",
            "startDate": "2026/11/01", "endDate": "2026-11-19"
        }));
        let v: Value = serde_json::from_str(&out).unwrap();
        assert_eq!(v["ok"], false);
        assert_eq!(v["error"], "invalid argument");
    }

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(s: String) -> Value {
        serde_json::from_str(&s).expect("dispatch 输出必须是合法 JSON")
    }

    #[test]
    fn dispatch_version_ok() {
        let v = parse(dispatch(&json!({ "cmd": "version" })));
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["version"], "0.1.0");
    }

    #[test]
    fn dispatch_invalid_input() {
        for bad in [
            json!({}),
            json!({ "cmd": 1 }),
            json!({ "cmd": "unknown" }),
            json!({ "cmd": "detect", "adapterIp": 5 }),
            json!({ "cmd": "login", "username": "" }),
            json!({ "cmd": "login", "username": "u", "password": "p", "maxRetries": 0 }),
            json!({ "cmd": "setPortalUrl" }),
            json!({ "cmd": "quality", "hosts": 5 }),
            json!({ "cmd": "quality", "hosts": ["ok", 1] }),
            json!({ "cmd": "quality", "httpsUrls": "https://example.com/" }),
            json!({ "cmd": "speedtest" }),
            json!({ "cmd": "speedtest", "url": "" }),
            json!({ "cmd": "speedtest", "url": "https://example.com/", "maxBytes": 0 }),
            json!({ "cmd": "speedtest", "url": "https://example.com/", "timeoutMs": 0 }),
        ] {
            let v = parse(dispatch(&bad));
            assert_eq!(v["ok"], false, "case={bad}");
            assert_eq!(v["error"], "invalid argument", "case={bad}");
        }
    }

    #[test]
    fn dispatch_speedtest_rejects_non_http_scheme_without_network() {
        // 非 http(s) 在发请求前返回业务错误（不是 invalid argument）
        let v = parse(dispatch(&json!({ "cmd": "speedtest", "url": "ftp://example.com/a" })));
        assert_eq!(v["ok"], false);
        assert!(v["error"].is_string(), "应带中文错误原因: {v}");
    }

    #[test]
    fn dispatch_vpn_wrap_url_wraps_campus_target() {
        let v = parse(dispatch(&json!({ "cmd": "vpnWrapUrl", "url": "http://10.1.80.200:8080/Self" })));
        assert_eq!(v["ok"], true);
        let wrapped = v["data"]["wrappedUrl"].as_str().expect("wrappedUrl 必须是字符串").to_string();
        assert!(wrapped.starts_with("https://webvpn.cwxu.edu.cn/http-8080/"), "实际: {wrapped}");
        // 幂等：已是网关域的 URL 原样返回
        let again = parse(dispatch(&json!({ "cmd": "vpnWrapUrl", "url": wrapped })));
        assert_eq!(again["data"]["wrappedUrl"].as_str().unwrap(), wrapped);
    }

    #[test]
    fn dispatch_vpn_status_logout_without_session() {
        let st = parse(dispatch(&json!({ "cmd": "vpnStatus" })));
        assert_eq!(st["ok"], true);
        assert_eq!(st["data"]["loggedIn"], false);
        assert_eq!(st["data"]["gateway"], "https://webvpn.cwxu.edu.cn");
        let lo = parse(dispatch(&json!({ "cmd": "vpnLogout" })));
        assert_eq!(lo["ok"], true);
        assert_eq!(lo["data"]["loggedIn"], false);
        // 缺字段 → invalid argument
        let bad = parse(dispatch(&json!({ "cmd": "vpnLogin", "vpnUser": "u" })));
        assert_eq!(bad["error"], "invalid argument");
        let bad2 = parse(dispatch(&json!({ "cmd": "vpnWrapUrl" })));
        assert_eq!(bad2["error"], "invalid argument");
    }

    #[test]
    fn set_portal_url_ok() {
        let v = parse(dispatch(&json!({ "cmd": "setPortalUrl", "url": "http://10.1.99.100" })));
        assert_eq!(v["ok"], true);
        assert_eq!(v["data"]["portalUrl"], "http://10.1.99.100");
    }

    #[test]
    fn c_abi_roundtrip_and_free() {
        unsafe {
            let p = cn_call(std::ptr::null());
            assert!(!p.is_null());
            let s = CStr::from_ptr(p).to_str().unwrap().to_string();
            cn_free_string(p);
            let v: Value = serde_json::from_str(&s).unwrap();
            assert_eq!(v["error"], "invalid argument");

            let vp = cn_version();
            assert_eq!(CStr::from_ptr(vp).to_str().unwrap(), "0.1.0");
            cn_free_string(vp);

            let req = CString::new(r#"{"cmd":"version"}"#).unwrap();
            let rp = cn_call(req.as_ptr());
            let body = CStr::from_ptr(rp).to_str().unwrap().to_string();
            cn_free_string(rp);
            assert_eq!(serde_json::from_str::<Value>(&body).unwrap()["ok"], true);
        }
    }
}
