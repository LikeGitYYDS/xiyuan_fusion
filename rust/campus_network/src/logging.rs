//! 极简 stderr 日志。
//!
//! 原仓库 infra/logger.rs 包含日志落盘、轮转、异步 flush、前端事件推送等能力，
//! 抽取"校园网核心"时全部不需要：核心库只要能把带模块标签的日志打到 stderr。
//! 级别前缀保持 TRACE/DEBUG/INFO/WARN/ERROR，便于宿主程序自行筛选。

/// 日志级别
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Trace,
    Debug,
    Info,
    Warn,
    Error,
}

impl Level {
    pub fn as_str(self) -> &'static str {
        match self {
            Level::Trace => "TRACE",
            Level::Debug => "DEBUG",
            Level::Info => "INFO",
            Level::Warn => "WARN",
            Level::Error => "ERROR",
        }
    }
}

fn redact(value: &str) -> String {
    use lazy_static::lazy_static;
    use regex::Regex;
    lazy_static! {
        static ref URL: Regex = Regex::new(r#"(?i)(https?://[^\s"'<>?]+)\?[^\s"'<>]*"#).unwrap();
        static ref USERINFO: Regex = Regex::new(r#"(?i)(https?://)[^/\s"'<>]+@"#).unwrap();
        static ref HEADER: Regex = Regex::new(
            r#"(?im)((?:^|\s)(?:proxy-authorization|authorization|set-cookie|cookie)\s*:)[^\r\n]*"#
        ).unwrap();
        static ref SECRET: Regex = Regex::new(
            r#"(?i)((?:user_password|user_account|password|ticket|token|tgt|passwd|osessionid|jsessionid)["']?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;}&#]+)"#
        ).unwrap();
    }
    let line = URL.replace_all(value, "${1}?[redacted]");
    let line = USERINFO.replace_all(&line, "${1}[redacted]@");
    let line = HEADER.replace_all(&line, "${1} [redacted]");
    SECRET.replace_all(&line, "${1}[redacted]").into_owned()
}

/// Emit a single structured line suitable for host log collection.
pub fn emit(level: Level, tag: &str, args: std::fmt::Arguments<'_>) {
    eprintln!(
        "{}",
        serde_json::json!({
            "level": level.as_str(),
            "category": tag,
            "message": redact(&args.to_string())
        })
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn masks_urls_headers_and_payload_credentials() {
        let line = redact("http://user:private@host/api?x=%E5%AF%86&user_password=plain\nAuthorization: Bearer abc\n{\"ticket\":\"ST-abc\",\"password\":\"xyz\"}");
        assert!(line.contains("host/api"));
        for secret in [
            "private@",
            "%E5%AF%86",
            "plain",
            "Bearer abc",
            "ST-abc",
            "xyz",
        ] {
            assert!(!line.contains(secret));
        }
    }
}
