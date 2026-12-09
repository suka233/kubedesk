use std::{
    io,
    sync::{Arc, OnceLock},
};

use jni::{
    Env, JavaVM, jni_sig, jni_str,
    objects::{Global, JByteArray, JClass, JObjectArray, JString, JValue},
};
use kd_sdk::unstable_internal::internal::kd_transport::tls;
use rustls::{
    CertificateError, OtherError,
    pki_types::{CertificateDer, UnixTime},
};

struct TrustManager {
    vm: JavaVM,
    class: Global<JClass<'static>>,
}

static TRUST_MANAGER: OnceLock<TrustManager> = OnceLock::new();

pub(super) fn initialize(env: &mut Env<'_>) -> jni::errors::Result<()> {
    if TRUST_MANAGER.get().is_none() {
        let class = env.find_class(jni_str!("com/usekube/kubedesk/ServerCertificateTrust"))?;
        let _ = TRUST_MANAGER.set(TrustManager {
            vm: env.get_java_vm()?,
            class: env.new_global_ref(class)?,
        });
    }
    tls::set_android_chain_verifier(verify);
    Ok(())
}

fn verify(
    leaf: &CertificateDer<'_>,
    intermediates: &[CertificateDer<'_>],
    hostname: &str,
    now: UnixTime,
) -> Result<(), rustls::Error> {
    let now_ms = i64::try_from(now.as_secs().saturating_mul(1000))
        .map_err(|_| rustls::Error::FailedToGetCurrentTime)?;
    let trust = TRUST_MANAGER
        .get()
        .expect("Android trust manager initialized");
    let rejection = trust
        .vm
        .attach_current_thread_for_scope(|env| {
            let chain =
                JObjectArray::<JByteArray>::new(env, intermediates.len() + 1, &JByteArray::null())?;
            for (index, cert) in std::iter::once(leaf).chain(intermediates).enumerate() {
                let der = env.byte_array_from_slice(cert.as_ref())?;
                chain.set_element(env, index, der)?;
            }
            let host = env.new_string(hostname)?;
            let rejection = env
                .call_static_method(
                    &*trust.class,
                    jni_str!("verify"),
                    jni_sig!((byte[][], JString, jlong) -> JString),
                    &[
                        JValue::from(&*chain),
                        JValue::from(&host),
                        JValue::Long(now_ms),
                    ],
                )?
                .l()?;
            if rejection.is_null() {
                return Ok::<_, jni::errors::Error>(None);
            }
            let rejection = env.cast_local::<JString>(rejection)?.try_to_string(env)?;
            Ok(Some(rejection))
        })
        .map_err(|error| rustls::Error::General(format!("Android trust manager: {error:?}")))?;
    match rejection {
        Some(error) => {
            Err(CertificateError::Other(OtherError(Arc::new(io::Error::other(error)))).into())
        }
        None => Ok(()),
    }
}
