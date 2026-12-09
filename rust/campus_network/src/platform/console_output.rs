//! 控制台程序输出 / HTTP 响应体解码。
//!
//! 原实现（platform/console_output.rs）依赖 windows crate 的 Win32 API
//! （GetOEMCP + MultiByteToWideChar）。抽取核心库时改为纯 `encoding_rs` 实现，
//! 去掉 Windows 专有依赖，行为对齐：
//!   - `decode_charset_bytes(bytes, charset)`：Content-Type 声明 gb*/936/csgb2312
//!     时强制按 GBK(cp936) 解码；否则 UTF-8 优先、失败用 GBK 兜底。
//!   - `decode_console_bytes(bytes)`：控制台输出同策略（UTF-8 严格优先 → GBK 兜底）。
//!
//! 校园网 Portal（老 Dr.COM）常返回 GBK 编码，登录/注销的中文关键词成败判定
//! 依赖正确解码；控制台输出（netsh/ipconfig 等）在中文系统同样可能是 936。

/// 按 GBK（cp936）解码；非法字节序列以 U+FFFD 替换，不 panic。
fn decode_gbk(bytes: &[u8]) -> String {
    let (cow, _, _) = encoding_rs::GBK.decode(bytes);
    cow.into_owned()
}

/// 是否为 GBK 族 charset 声明
fn is_gbk_charset(charset: &str) -> bool {
    let cs = charset.trim().to_ascii_lowercase();
    cs.starts_with("gb") || cs.contains("936") || cs == "csgb2312"
}

/// HTTP 响应体解码：Content-Type 显式声明 GBK 族时按 936 解码，否则
/// UTF-8 优先 → GBK 回退。
pub fn decode_charset_bytes(bytes: &[u8], charset: Option<&str>) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    if let Some(cs) = charset {
        if is_gbk_charset(cs) {
            return decode_gbk(bytes);
        }
    }
    decode_console_bytes(bytes)
}

/// 控制台输出解码：严格 UTF-8 成功即原样返回，失败按 GBK 解码。
pub fn decode_console_bytes(bytes: &[u8]) -> String {
    if bytes.is_empty() {
        return String::new();
    }
    match std::str::from_utf8(bytes) {
        Ok(s) => s.to_string(),
        Err(_) => decode_gbk(bytes),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// GBK（cp936）编码的"配置文件"四个字：C5 E4 D6 C3 CE C4 BC FE
    #[test]
    fn charset_gbk_decodes_expected_keyword() {
        let gbk = [0xC5u8, 0xE4, 0xD6, 0xC3, 0xCE, 0xC4, 0xBC, 0xFE];
        assert_eq!(decode_charset_bytes(&gbk, Some("gbk")), "配置文件");
        assert_eq!(decode_charset_bytes(&gbk, Some("GB2312")), "配置文件");
        assert_eq!(decode_charset_bytes(&gbk, Some("gb18030")), "配置文件");
    }

    #[test]
    fn utf8_bytes_pass_through() {
        assert_eq!(decode_console_bytes("配置文件".as_bytes()), "配置文件");
        assert_eq!(decode_console_bytes(b"plain ascii"), "plain ascii");
        assert!(decode_console_bytes(&[]).is_empty());
        assert!(decode_charset_bytes(&[], Some("gbk")).is_empty());
    }

    #[test]
    fn unknown_charset_falls_back_to_console_decode() {
        let gbk = [0xC5u8, 0xE4, 0xD6, 0xC3, 0xCE, 0xC4, 0xBC, 0xFE];
        // 未声明 GBK 且非法 UTF-8 → GBK 兜底仍能还原
        assert_eq!(decode_charset_bytes(&gbk, Some("utf-8")), "配置文件");
    }
}
