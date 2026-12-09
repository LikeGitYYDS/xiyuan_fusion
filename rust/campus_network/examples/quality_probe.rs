//! 手动执行一次真实网络质量测量（会访问外网）：
//!
//!     cargo run --release -p campus_network --example quality_probe
//!
//! 输出 QualityReport 的 JSON，供核对 FFI cn_call({"cmd":"quality"}) 的数据形状。

fn main() {
    let hosts = campus_network::network::quality::default_hosts();
    let urls = campus_network::network::quality::default_https_urls();
    match campus_network::api::quality(&hosts, &urls) {
        Ok(v) => match serde_json::to_string_pretty(&v) {
            Ok(s) => println!("{s}"),
            Err(e) => {
                eprintln!("serialize failed: {e}");
                std::process::exit(1);
            }
        },
        Err(e) => {
            eprintln!("quality failed: {e}");
            std::process::exit(1);
        }
    }
}
