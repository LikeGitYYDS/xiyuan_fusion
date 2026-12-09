//! 配置常量与输入校验。
//!
//! 源实现分散在 config/model.rs（默认值）与 config/validate.rs（校验）。
//! 核心库只保留 Portal 登录链路真正用到的部分，并收敛到本模块：
//!   - [`default_portal_url`]：源 model.rs::default_portal_url() 原值
//!   - [`validate_username`] / [`validate_password`] / [`validate_operator`]：
//!     逐条照抄源 validate.rs 的规则与错误文案（含 USERNAME_RE 正则原文）

use lazy_static::lazy_static;
use regex::Regex;

lazy_static! {
    // 源 config/validate.rs 第 6 行原文
    static ref USERNAME_RE: Regex = Regex::new(r"^[a-zA-Z0-9._-]+$").expect("USERNAME_RE compilation failed");
}

/// 默认 Portal 地址（源 config/model.rs::default_portal_url 原值）
pub fn default_portal_url() -> String {
    "http://10.1.99.100".to_string()
}

/// 校验用户名：非空、长度 ≤ 64、字符集 [a-zA-Z0-9._-]
pub fn validate_username(user: &str) -> Result<&str, String> {
    if user.is_empty() {
        return Err("用户名不能为空".to_string());
    }
    if user.len() > 64 {
        return Err("用户名过长".to_string());
    }
    if !USERNAME_RE.is_match(user) {
        return Err("用户名包含非法字符".to_string());
    }
    Ok(user)
}

/// 校验运营商后缀：空串（默认线路）/ @telecom / @unicom / @cmcc
pub fn validate_operator(op: &str) -> Result<&str, String> {
    if ["", "@telecom", "@unicom", "@cmcc"].contains(&op) {
        Ok(op)
    } else {
        Err(format!("运营商后缀无效: {op}，可选：@telecom、@unicom、@cmcc"))
    }
}

/// 校验密码：非空、长度 ≤ 128
pub fn validate_password(password: &str) -> Result<(), String> {
    if password.is_empty() {
        return Err("密码不能为空".to_string());
    }
    if password.len() > 128 {
        return Err("密码过长".to_string());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_portal_url_is_source_value() {
        assert_eq!(default_portal_url(), "http://10.1.99.100");
    }

    #[test]
    fn username_accepts_allowed_charset() {
        assert_eq!(validate_username("2023.ab-c_1"), Ok("2023.ab-c_1"));
        assert_eq!(validate_username(&"a".repeat(64)), Ok("a".repeat(64).as_str()));
    }

    #[test]
    fn username_rejects_empty_long_and_illegal() {
        assert!(validate_username("").is_err());
        assert!(validate_username(&"a".repeat(65)).is_err());
        assert!(validate_username("a@b").is_err());
        assert!(validate_username("中文").is_err());
    }

    #[test]
    fn operator_whitelist() {
        assert_eq!(validate_operator(""), Ok(""));
        assert_eq!(validate_operator("@telecom"), Ok("@telecom"));
        assert!(validate_operator("@ctcc").is_err());
    }

    #[test]
    fn password_length_rules() {
        assert!(validate_password("").is_err());
        assert!(validate_password("x").is_ok());
        assert!(validate_password(&"p".repeat(128)).is_ok());
        assert!(validate_password(&"p".repeat(129)).is_err());
    }
}
