fn main() {
    // Windows reserves 1 MiB for the main thread. The async entry point of an
    // unoptimized build needs more than that, so give the binaries the same
    // 8 MiB that Linux and macOS provide.
    let windows = std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows");
    if windows && std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        println!("cargo:rustc-link-arg-bins=/STACK:8388608");
    }
}
