//! 校园网（Dr.COM / ePortal Portal）核心库
//!
//! 从掌上锡院 Wxxy-CampusLogin 的 tauri 后端抽取的纯 Rust 核心：
//! 不依赖 tauri，可跨平台编译；对外唯一入口是同步阻塞的 [`api`] 门面。
//! 模块结构尽量与原仓库同名（network / auth / config / infra / platform），
//! 便于日后与原实现对照同步。

pub mod api;
pub mod auth;
pub mod check_window;
mod cloud_print;
pub mod config;
pub mod infra;
pub mod logging;
pub mod monitor_rules;
pub mod network;
pub mod platform;
pub mod self_service;
pub mod vpn;

// ===== 日志宏 =====
// 原仓库的日志宏由 infra/logger.rs 提供（落盘 + 文件轮转 + 异步 flush）。
// 核心库只需要"输出到 stderr 并带模块标签"，因此这里做成极简实现，
// 调用形式（crate::log_debug!("tag", "...{x}")）与原实现保持一致，
// 便于照搬源文件时零改动。

#[macro_export]
macro_rules! log_debug {
    ($tag:expr, $($arg:tt)*) => {
        $crate::logging::emit($crate::logging::Level::Debug, $tag, format_args!($($arg)*))
    };
}

#[macro_export]
macro_rules! log_info {
    ($tag:expr, $($arg:tt)*) => {
        $crate::logging::emit($crate::logging::Level::Info, $tag, format_args!($($arg)*))
    };
}

#[macro_export]
macro_rules! log_warn {
    ($tag:expr, $($arg:tt)*) => {
        $crate::logging::emit($crate::logging::Level::Warn, $tag, format_args!($($arg)*))
    };
}

#[macro_export]
macro_rules! log_error {
    ($tag:expr, $($arg:tt)*) => {
        $crate::logging::emit($crate::logging::Level::Error, $tag, format_args!($($arg)*))
    };
}
