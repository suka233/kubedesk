#[cfg(feature = "libvpx")]
fn build_vpx() {
    use std::{env, path::PathBuf};

    for name in ["KD_VPX_LIB_DIR", "KD_VPX_INCLUDE_DIR", "KD_VPX_STATIC"] {
        println!("cargo:rerun-if-env-changed={name}");
    }
    println!("cargo:rerun-if-changed=src/vpx/bridge.c");
    println!("cargo:rerun-if-changed=src/vpx/bridge.h");

    let library_dir = env::var_os("KD_VPX_LIB_DIR").map(PathBuf::from);
    let include_dir = env::var_os("KD_VPX_INCLUDE_DIR").map(PathBuf::from);
    let link_static = env::var("KD_VPX_STATIC").is_ok_and(|value| value == "1");
    let mut build = cc::Build::new();
    build.file("src/vpx/bridge.c").warnings_into_errors(true);
    if env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        build.static_crt(false);
    }

    match (library_dir, include_dir) {
        (Some(library_dir), Some(include_dir)) => {
            println!(
                "cargo:rerun-if-changed={}",
                include_dir.join("vpx").display()
            );
            build.include(include_dir).compile("kd_vpx_bridge");
            println!("cargo:rustc-link-search=native={}", library_dir.display());
            let kind = if link_static { "static" } else { "dylib" };
            println!("cargo:rustc-link-lib={kind}=vpx");
            if env::var("CARGO_CFG_TARGET_FAMILY").as_deref() == Ok("unix") {
                println!("cargo:rustc-link-lib=m");
            }
        }
        (None, None) => {
            let mut config = pkg_config::Config::new();
            config.atleast_version("1.12").statik(link_static);
            let library = config.cargo_metadata(false).probe("vpx").expect(
                "Install libvpx and pkg-config, or set KD_VPX_LIB_DIR and KD_VPX_INCLUDE_DIR",
            );
            for include in &library.include_paths {
                println!("cargo:rerun-if-changed={}", include.join("vpx").display());
            }
            build
                .includes(library.include_paths)
                .compile("kd_vpx_bridge");
            // Emit the native library after the bridge for static link order.
            config
                .cargo_metadata(true)
                .probe("vpx")
                .expect("libvpx metadata");
        }
        _ => panic!("Set KD_VPX_LIB_DIR and KD_VPX_INCLUDE_DIR together"),
    }
}

fn main() {
    println!("cargo:rustc-check-cfg=cfg(kd_dav1d)");
    println!("cargo:rustc-check-cfg=cfg(kd_vpx)");
    #[cfg(any(feature = "platform", feature = "libvpx", feature = "dav1d"))]
    let target_os = std::env::var("CARGO_CFG_TARGET_OS");
    #[cfg(feature = "platform")]
    if target_os.as_deref() == Ok("android") {
        println!("cargo:rerun-if-changed=src/android/bridge.c");
        println!("cargo:rerun-if-changed=src/android/encoder.c");
        cc::Build::new()
            .file("src/android/bridge.c")
            .file("src/android/encoder.c")
            .define("__ANDROID_UNAVAILABLE_SYMBOLS_ARE_WEAK__", None)
            .warnings_into_errors(true)
            .compile("kd_android_codec");
        println!("cargo:rustc-link-lib=mediandk");
        println!("cargo:rustc-link-lib=log");
    }
    #[cfg(any(feature = "libvpx", feature = "dav1d"))]
    let mobile = matches!(target_os.as_deref(), Ok("android" | "ios"));
    #[cfg(feature = "libvpx")]
    if !mobile {
        build_vpx();
        println!("cargo:rustc-cfg=kd_vpx");
    } else if target_os.as_deref() == Ok("ios")
        && std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("aarch64")
        && build_ios_vpx()
    {
        println!("cargo:rustc-cfg=kd_vpx");
    }
    #[cfg(feature = "dav1d")]
    if !mobile {
        build_dav1d();
    }
}

#[cfg(feature = "libvpx")]
fn build_ios_vpx() -> bool {
    use std::{env, fs, path::PathBuf, process::Command};

    for name in [
        "KD_VPX_SOURCE_DIR",
        "DEVELOPER_DIR",
        "IPHONEOS_DEPLOYMENT_TARGET",
    ] {
        println!("cargo:rerun-if-env-changed={name}");
    }
    println!("cargo:rerun-if-changed=src/vpx/bridge.c");
    println!("cargo:rerun-if-changed=src/vpx/bridge.h");
    let Some(source) = env::var_os("KD_VPX_SOURCE_DIR") else {
        println!(
            "cargo:warning=KD_VPX_SOURCE_DIR is not set, so this iOS build cannot decode VP8 or VP9"
        );
        return false;
    };
    let source = PathBuf::from(source)
        .canonicalize()
        .expect("libvpx source directory");
    println!("cargo:rerun-if-changed={}", source.display());

    let output = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo output directory")).join("vpx");
    if output.exists() {
        fs::remove_dir_all(&output).expect("remove stale libvpx build output");
    }
    fs::create_dir_all(&output).expect("create libvpx build output");

    let mut configure = Command::new("sh");
    configure.current_dir(&output).arg(source.join("configure"));
    let deployment = env::var("IPHONEOS_DEPLOYMENT_TARGET");
    let flags = if env::var("TARGET").as_deref() == Ok("aarch64-apple-ios-sim") {
        // libvpx's simulator target list lacks arm64. Use its ARM configuration
        // with the simulator SDK and explicitly select the simulator platform.
        let deployment = deployment.as_deref().unwrap_or("14.0");
        let target =
            format!("-target arm64-apple-ios{deployment}-simulator -Wno-overriding-option");
        configure
            .arg("--force-target=arm64-iphonesimulator-gcc")
            .env("CC", "xcrun --sdk iphonesimulator clang")
            .env("CXX", "xcrun --sdk iphonesimulator clang++")
            .env("LD", "xcrun --sdk iphonesimulator clang")
            .env("LDFLAGS", &target);
        target
    } else {
        configure.arg("--target=arm64-darwin-gcc");
        // Match Rust's deployment target when building outside Xcode.
        let deployment = deployment.as_deref().unwrap_or("10.0");
        format!("-miphoneos-version-min={deployment}")
    };
    let configured = configure
        .arg(format!("--extra-cflags={flags}"))
        .arg(format!("--extra-cxxflags={flags}"))
        .args([
            "--enable-pic",
            "--disable-shared",
            "--disable-vp8-encoder",
            "--disable-vp9-encoder",
            "--disable-vp9-highbitdepth",
            "--disable-examples",
            "--disable-tools",
            "--disable-docs",
            "--disable-unit-tests",
            "--disable-webm-io",
            "--disable-libyuv",
        ])
        .status()
        .expect("run libvpx configure");
    assert!(
        configured.success(),
        "libvpx configure failed; see {}",
        output.join("config.log").display()
    );
    let built = Command::new("make")
        .current_dir(&output)
        // Xcode sets BUILD_ROOT to its product directory. libvpx uses it to
        // locate the headers generated in the current build directory.
        .arg("BUILD_ROOT=.")
        .arg("-j")
        .arg(env::var("NUM_JOBS").expect("Cargo job count"))
        .arg("libvpx.a")
        .status()
        .expect("run make for libvpx");
    assert!(built.success(), "libvpx build failed");

    cc::Build::new()
        .include(source)
        .file("src/vpx/bridge.c")
        .define("KD_VPX_DECODE_ONLY", None)
        .warnings_into_errors(true)
        .compile("kd_vpx_bridge");
    println!("cargo:rustc-link-search=native={}", output.display());
    println!("cargo:rustc-link-lib=static=vpx");
    true
}

#[cfg(feature = "dav1d")]
fn build_dav1d() {
    use std::{env, path::PathBuf};

    for name in [
        "KD_DAV1D_LIB_DIR",
        "KD_DAV1D_INCLUDE_DIR",
        "KD_DAV1D_STATIC",
    ] {
        println!("cargo:rerun-if-env-changed={name}");
    }
    println!("cargo:rerun-if-changed=src/dav1d/bridge.c");
    let library_dir = env::var_os("KD_DAV1D_LIB_DIR").map(PathBuf::from);
    let include_dir = env::var_os("KD_DAV1D_INCLUDE_DIR").map(PathBuf::from);
    let link_static = env::var("KD_DAV1D_STATIC").is_ok_and(|value| value == "1");
    let mut build = cc::Build::new();
    build.file("src/dav1d/bridge.c").warnings_into_errors(true);
    if env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        build.static_crt(false);
    }
    match (library_dir, include_dir) {
        (Some(library_dir), Some(include_dir)) => {
            println!(
                "cargo:rerun-if-changed={}",
                include_dir.join("dav1d").display()
            );
            build.include(include_dir).compile("kd_dav1d_bridge");
            println!("cargo:rustc-link-search=native={}", library_dir.display());
            let kind = if link_static { "static" } else { "dylib" };
            println!("cargo:rustc-link-lib={kind}=dav1d");
        }
        (None, None) => {
            // A Windows build must never discover the host's Unix library.
            if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
                println!(
                    "cargo:warning=dav1d disabled: set KD_DAV1D_LIB_DIR and KD_DAV1D_INCLUDE_DIR for a target library"
                );
                return;
            }
            let mut config = pkg_config::Config::new();
            config.atleast_version("1.0").statik(link_static);
            let library = config.cargo_metadata(false).probe("dav1d")
                .expect("Install dav1d, set KD_DAV1D_LIB_DIR and KD_DAV1D_INCLUDE_DIR, or disable the dav1d feature");
            for include in &library.include_paths {
                println!("cargo:rerun-if-changed={}", include.join("dav1d").display());
            }
            build
                .includes(library.include_paths)
                .compile("kd_dav1d_bridge");
            config
                .cargo_metadata(true)
                .probe("dav1d")
                .expect("dav1d metadata");
        }
        _ => panic!("Set KD_DAV1D_LIB_DIR and KD_DAV1D_INCLUDE_DIR together"),
    }
    println!("cargo:rustc-cfg=kd_dav1d");
}
