#[cfg(feature = "camera")]
fn main() {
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

#[cfg(not(feature = "camera"))]
fn main() {}
