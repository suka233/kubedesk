use kd_sdk::unstable_internal::internal::{kd_capture, kd_input};
use std::sync::atomic::{AtomicU16, Ordering};
mod tls;
mod voice;
pub(crate) use voice::Voice;
static LISTEN_PORT: AtomicU16 = AtomicU16::new(0);
pub(crate) fn set_listen_port(port: u16) {
    LISTEN_PORT.store(port, Ordering::Relaxed);
}

/// Initializes system certificate verification before the core handles commands.
///
/// # Safety
/// The environment and application context must belong to the current JNI call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_flutter_android_initialize<'local>(
    mut env: jni::EnvUnowned<'local>,
    context: jni::objects::JObject<'local>,
) -> bool {
    match env
        .with_env(|env| {
            let debuggable = app_debuggable(env, &context).unwrap_or_else(|_| {
                env.exception_clear();
                false
            });
            crate::logging::set_android_debuggable(debuggable);
            if let Err(error) = voice::initialize(env, &context) {
                // Optional audio support must not prevent other features from loading.
                env.exception_clear();
                tracing::warn!(%error, "Android voice initialization failed");
            }
            tls::initialize(env)?;
            rustls_platform_verifier::android::init_with_env(env, context)
        })
        .into_outcome()
    {
        jni::Outcome::Ok(()) => true,
        jni::Outcome::Err(error) => {
            tracing::error!(%error, "Android certificate verifier initialization failed");
            false
        }
        jni::Outcome::Panic(_) => false,
    }
}

fn app_debuggable(
    env: &mut jni::Env<'_>,
    context: &jni::objects::JObject<'_>,
) -> jni::errors::Result<bool> {
    use jni::{jni_sig, jni_str};

    const FLAG_DEBUGGABLE: i32 = 1 << 1;
    let info = env
        .call_method(
            context,
            jni_str!("getApplicationInfo"),
            jni_sig!("()Landroid/content/pm/ApplicationInfo;"),
            &[],
        )?
        .l()?;
    let flags = env
        .get_field(&info, jni_str!("flags"), jni_sig!("I"))?
        .i()?;
    Ok(flags & FLAG_DEBUGGABLE != 0)
}

/// Local endpoint port for simulator diagnostics; does not alter the bind address.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_android_listen_port() -> u16 {
    LISTEN_PORT.load(Ordering::Relaxed)
}

/// Updates the state of the app-owned system projection.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_android_projection(width: u32, height: u32, active: bool) {
    kd_capture::android::set_projection(active.then_some((width, height)));
    if !active {
        crate::runtime::projection_stopped();
    }
}

/// Copies one application-owned ImageReader plane.
///
/// # Safety
/// `bytes` must point to `length` readable bytes for this synchronous call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kd_flutter_android_frame(
    bytes: *const u8,
    length: usize,
    width: u32,
    height: u32,
    stride: usize,
) -> bool {
    if bytes.is_null() || length > 256 * 1024 * 1024 {
        return false;
    }
    // SAFETY: the platform bridge keeps its direct ByteBuffer alive until return.
    let bytes = unsafe { std::slice::from_raw_parts(bytes, length) };
    kd_capture::android::submit_rgba(bytes, width, height, stride).is_ok()
}

/// Installs or removes the currently connected accessibility service adapter.
#[unsafe(no_mangle)]
pub extern "C" fn kd_flutter_android_accessibility(
    callback: Option<kd_input::android::AccessibilityCallback>,
) {
    kd_input::android::set_callback(callback);
}
