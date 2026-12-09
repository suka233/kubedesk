use std::{collections::HashMap, error::Error as StdError, io, sync::Mutex};

use kd_transport::{Error as TransportError, proxy::Error as ProxyError};

use crate::Error;

/// Logs changing failure reasons for one server connection and its retries.
#[derive(Default)]
pub struct ConnectionFailures(Mutex<HashMap<&'static str, String>>);

impl ConnectionFailures {
    /// Reports a failed discovery request or certificate check.
    pub fn discovery(&self, error: &Error) {
        let certificate = match error {
            Error::Certificate(_) => true,
            Error::Transport(TransportError::Proxy(ProxyError::TlsHandshake(error))) => error
                .get_ref()
                .and_then(|cause| cause.downcast_ref::<rustls::Error>())
                .is_some_and(|error| matches!(error, rustls::Error::InvalidCertificate(_))),
            _ => false,
        };
        self.report(
            if certificate {
                "certificate"
            } else {
                "discovery"
            },
            error,
        );
    }

    /// Records the first occurrence of a failure or a changed reason at that stage.
    pub fn report(&self, stage: &'static str, error: &(dyn StdError + 'static)) {
        let mut reason = error.to_string();
        let mut cause = error;
        while let Some(source) = cause
            .downcast_ref::<io::Error>()
            .and_then(io::Error::get_ref)
            .map(|error| error as &dyn StdError)
            .or_else(|| cause.source())
        {
            let message = source.to_string();
            if !reason.ends_with(&message) {
                reason.push_str(": ");
                reason.push_str(&message);
            }
            cause = source;
        }
        let mut failures = self.0.lock().expect("connection failure log poisoned");
        if failures.get(stage) != Some(&reason) {
            tracing::info!(stage, %reason, "server connection attempt failed");
            failures.insert(stage, reason);
        }
    }

    /// Allows the same failure to be reported again after a successful registration.
    pub fn clear(&self) {
        self.0
            .lock()
            .expect("connection failure log poisoned")
            .clear();
    }
}
