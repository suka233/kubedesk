fn main() {
    #[cfg(feature = "pipewire")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        let includes = std::env::var_os("DEP_LIBSPA_0.2_INCLUDE")
            .expect("libspa-sys did not provide the PipeWire header paths");
        println!("cargo:rerun-if-changed=src/pipewire_loader.c");
        cc::Build::new()
            .file("src/pipewire_loader.c")
            .includes(std::env::split_paths(&includes))
            .compile("kd_pipewire_loader");
        println!("cargo:rustc-link-lib=dl");
    }

    #[cfg(feature = "camera")]
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        println!("cargo:rerun-if-changed=src/camera/apple.m");
        cc::Build::new()
            .file("src/camera/apple.m")
            .flag("-fobjc-arc")
            .compile("kd_camera_apple");
        for framework in ["AVFoundation", "Foundation", "CoreMedia", "CoreVideo"] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    }
}
