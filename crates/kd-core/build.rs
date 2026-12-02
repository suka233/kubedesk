use std::{env, fs, path::PathBuf};

use base64::{Engine, prelude::BASE64_STANDARD};
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Brand {
    product_name: String,
    application_id: String,
    default_server: String,
    server_public_key: String,
    update_channel_url: String,
    #[serde(default)]
    update_public_key: String,
}

fn main() {
    println!("cargo:rerun-if-env-changed=KD_BRAND_FILE");
    let root = PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").expect("manifest directory"));
    let path = env::var_os("KD_BRAND_FILE")
        .map(PathBuf::from)
        .unwrap_or_else(|| root.join("../../config/brand.example.toml"));
    println!("cargo:rerun-if-changed={}", path.display());
    let brand: Brand =
        toml::from_str(&fs::read_to_string(&path).expect("read brand configuration"))
            .expect("parse brand configuration");
    assert!(!brand.product_name.trim().is_empty(), "empty product name");
    assert!(
        !brand
            .product_name
            .contains(['<', '>', ':', '"', '/', '\\', '|', '?', '*'])
            && !brand.product_name.ends_with(['.', ' '])
            && brand.product_name.chars().all(|ch| !ch.is_control()),
        "product name must be a safe directory name"
    );
    assert!(
        !brand.application_id.is_empty()
            && brand
                .application_id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_')),
        "application identifier must be a safe path component"
    );
    for key in [&brand.server_public_key, &brand.update_public_key] {
        if !key.is_empty() {
            assert_eq!(
                BASE64_STANDARD
                    .decode(key)
                    .expect("base64 public key")
                    .len(),
                32
            );
        }
    }
    let generated = format!(
        "pub const BUILD_CONFIG: BuildConfig = BuildConfig {{ product_name: {:?}, application_id: {:?}, default_server: {:?}, server_public_key: {:?}, update_channel_url: {:?}, update_public_key: {:?} }};\n",
        brand.product_name,
        brand.application_id,
        brand.default_server,
        brand.server_public_key,
        brand.update_channel_url,
        brand.update_public_key
    );
    fs::write(
        PathBuf::from(env::var_os("OUT_DIR").expect("output directory")).join("brand.rs"),
        generated,
    )
    .expect("write brand constants");
}
