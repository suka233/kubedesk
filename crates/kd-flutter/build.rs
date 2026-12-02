fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        // The NDK's static libc++ leaves its C++ ABI runtime in a separate archive.
        println!("cargo:rustc-link-arg=-lc++abi");
    }
}
