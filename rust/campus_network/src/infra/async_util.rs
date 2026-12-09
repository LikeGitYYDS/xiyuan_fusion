//! 同步上下文驱动 async future 的公共工具
//!
//! 原文件：Wxxy-CampusLogin/tauri-app/src-tauri/src/infra/async_util.rs（53 行）。
//! 与源实现的唯一差异：Err 分支不再调用 `crate::infra::logger::flush_quick()`
//! （核心库没有文件日志与 flush 概念，stderr 本身无缓冲），其余逻辑与注释保留。
//!
//! 优先使用当前 Tokio runtime handle（Handle::block_on 会设置 reactor guard，
//! 使 reqwest 等 future 能正常注册 IO 事件）。
//!
//! ⚠️ Err 分支（当前线程完全无 runtime 上下文，如 std::thread::scope 裸子线程）：
//! 必须用自持的兜底 Runtime 的 `Runtime::block_on` 驱动。不能退回
//! `Handle::block_on`——其驱动的 future 访问不到 runtime 的 timer/IO 资源：
//! reqwest 在 send 首次 poll 时构造超时计时器（`tokio::time::sleep`
//! → `Handle::current()`）会直接 panic "there is no reactor running"。

use std::sync::OnceLock;
use tokio::runtime::Runtime;

/// 无 runtime 上下文线程上的兜底驱动器（多线程 Runtime，enable_all）。
/// 构造失败不 panic（panic 展开会丢失现场）：落日志后以非零码退出，保证可诊断。
fn fallback_runtime() -> &'static Runtime {
    static FALLBACK: OnceLock<Runtime> = OnceLock::new();
    FALLBACK.get_or_init(|| {
        match tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
        {
            Ok(rt) => rt,
            Err(e) => {
                crate::log_error!("async", "创建兜底 Tokio runtime 失败: {e}");
                std::process::exit(1);
            }
        }
    })
}

/// 在同步函数中运行一个 async future。
///
/// 注意：Ok 分支（当前线程持有 runtime context，如 Tokio worker / spawn_blocking
/// 线程）使用 `Handle::block_on`，该上下文内不能发生真正的阻塞等待嵌套；
/// 所有调用者必须通过 spawn_blocking 或在同步线程中调用。
pub fn block_on_sync<F: std::future::Future>(future: F) -> F::Output {
    match tokio::runtime::Handle::try_current() {
        Ok(handle) => handle.block_on(future),
        Err(_) => fallback_runtime().block_on(future),
    }
}
