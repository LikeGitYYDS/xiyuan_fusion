pub mod bound_socket;
pub mod client;
pub mod quality;

// 从源模块直接 re-export（与原 network/mod.rs 的 update_portal_url 出口一致）
pub use client::update_portal_url;
