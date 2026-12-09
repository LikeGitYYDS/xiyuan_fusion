use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{json, Value};

const RECONNECT_PAUSE: Duration = Duration::from_secs(5 * 60);
static AUTH_GATE: AuthGate = AuthGate::new();

struct AuthGate {
    paused_until: Mutex<Option<Instant>>,
}

impl AuthGate {
    const fn new() -> Self {
        Self {
            paused_until: Mutex::new(None),
        }
    }

    fn run(&self, command: &str, automatic: bool, execute: impl FnOnce() -> String) -> String {
        let mut paused_until = self
            .paused_until
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        if matches!(command, "login" | "switchOperator")
            && automatic && paused_until.is_some_and(|t| t > Instant::now()) {
            return super::ok_json(json!({
                "success": false,
                "code": "reconnect_paused",
                "message": "已暂停自动登录，手动登录可立即恢复"
            }));
        }

        let result = execute();
        if command == "logout" && result != super::invalid_arg() {
            // A timed out logout may already have succeeded at the gateway.
            *paused_until = Some(Instant::now() + RECONNECT_PAUSE);
        } else if command == "login" && !automatic {
            let response = serde_json::from_str::<Value>(&result).unwrap_or(Value::Null);
            if response["ok"] == true && response["data"]["success"] == true {
                *paused_until = None;
            }
        }
        result
    }
}

pub(super) fn dispatch(command: &str, args: &Value, execute: impl FnOnce() -> String) -> String {
    if !matches!(command, "login" | "logout" | "detect" | "setPortalUrl" | "switchOperator") {
        return execute();
    }
    let automatic = match args.get("automatic") {
        None => false,
        Some(Value::Bool(value)) => *value,
        Some(_) => return super::invalid_arg(),
    };
    if command == "switchOperator" && !automatic {
        return super::invalid_arg();
    }
    AUTH_GATE.run(command, automatic, execute)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{mpsc, Arc};

    fn success() -> String {
        super::super::ok_json(json!({"success": true}))
    }

    #[test]
    fn dispatch_rejects_invalid_automatic_marker() {
        let result = dispatch("login", &json!({"automatic": "true"}), || unreachable!());
        assert_eq!(result, super::super::invalid_arg());
    }

    #[test]
    fn logout_blocks_automatic_login_but_allows_explicit_login() {
        let gate = AuthGate::new();
        gate.run("logout", false, success);
        let response = gate.run("login", true, || panic!("must not contact the portal"));
        let response: Value = serde_json::from_str(&response).unwrap();
        assert_eq!(response["data"]["code"], "reconnect_paused");
        assert_eq!(gate.run("login", false, success), success());
        assert_eq!(gate.run("login", true, success), success());
    }

    #[test]
    fn queued_logout_completes_after_inflight_login() {
        let gate = Arc::new(AuthGate::new());
        let (started, in_login) = mpsc::channel();
        let (release, wait) = mpsc::channel();
        let first = Arc::clone(&gate);
        let login = std::thread::spawn(move || {
            first.run("login", true, || {
                started.send(()).unwrap();
                wait.recv().unwrap();
                success()
            })
        });
        in_login.recv().unwrap();
        assert!(gate.paused_until.try_lock().is_err());
        let second = Arc::clone(&gate);
        let logout = std::thread::spawn(move || second.run("logout", false, success));
        release.send(()).unwrap();
        assert_eq!(login.join().unwrap(), success());
        assert_eq!(logout.join().unwrap(), success());
        assert!(gate
            .run("login", true, || unreachable!())
            .contains("reconnect_paused"));
    }
}
