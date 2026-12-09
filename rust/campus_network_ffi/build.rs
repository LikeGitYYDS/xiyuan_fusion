fn main() {
    println!("cargo:rerun-if-changed=src/android_monitor_jni.c");
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        cc::Build::new()
            .file("src/android_monitor_jni.c")
            .compile("campus_monitor_jni");
    }
}
