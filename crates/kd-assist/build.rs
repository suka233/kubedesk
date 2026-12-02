#[cfg(not(feature = "audio"))]
fn main() {}

#[cfg(feature = "audio")]
fn main() {
    println!("cargo:rerun-if-env-changed=KD_OPUS_LIB_DIR");
    if matches!(
        std::env::var("CARGO_CFG_TARGET_OS").as_deref(),
        Ok("macos" | "ios")
    ) {
        println!("cargo:rerun-if-changed=src/voice/voice_apple.m");
        cc::Build::new()
            .file("src/voice/voice_apple.m")
            .flag("-fobjc-arc")
            .compile("kd_voice_apple");
        println!("cargo:rustc-link-lib=framework=AVFoundation");
        println!("cargo:rustc-link-lib=framework=Foundation");
    }
    let msvc = std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc");
    let filename = if msvc { "opus.lib" } else { "libopus.a" };
    let source = if let Some(directory) =
        std::env::var_os("KD_OPUS_LIB_DIR").filter(|value| !value.is_empty())
    {
        Some(std::path::Path::new(&directory).join(filename))
    } else if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        let library = pkg_config::Config::new()
            .cargo_metadata(false)
            .statik(true)
            .probe("opus")
            .expect("install a static libopus with pkg-config metadata, or set KD_OPUS_LIB_DIR");
        Some(
            library
                .link_paths
                .into_iter()
                .map(|path| path.join(filename))
                .find(|path| path.is_file())
                .expect("static libopus archive"),
        )
    } else {
        None
    };
    if let Some(source) = source {
        println!("cargo:rerun-if-changed={}", source.display());
        let output =
            std::path::PathBuf::from(std::env::var_os("OUT_DIR").expect("Cargo output directory"));
        // A unique archive name keeps the selected installation independent of
        // the transitive binding's fallback library search path.
        let archive = output.join(if msvc { "kd_opus.lib" } else { "libkd_opus.a" });
        // The copy keeps the source's read-only mode, so a rerun must replace it.
        let _ = std::fs::remove_file(&archive);
        std::fs::copy(source, archive).expect("copy selected static libopus");
        println!("cargo:rustc-link-search=native={}", output.display());
        println!("cargo:rustc-link-lib=static=kd_opus");
    }
}
