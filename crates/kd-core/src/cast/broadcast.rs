//! Preparation shared by the iOS app and the broadcast upload extension.

#[cfg(target_os = "ios")]
use std::net::UdpSocket;

use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

use super::{Route, Source};

#[cfg(any(feature = "broadcast", test))]
mod ffi;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Setup {
    route: Route,
    source: Source,
    code: Option<String>,
    generation: Vec<u8>,
    device_name: String,
    server: Option<String>,
    server_key: Option<[u8; 32]>,
    proxy: Option<String>,
}

impl Drop for Setup {
    fn drop(&mut self) {
        self.code.zeroize();
        self.proxy.zeroize();
    }
}

/// Builds a single-use request for the broadcast upload extension.
///
/// The returned JSON contains credentials. Store it only in the protected
/// shared container and remove it before starting the sender.
#[cfg(target_os = "ios")]
pub fn prepare(
    node: &crate::Node,
    route: Route,
    source: Source,
    code: Option<zeroize::Zeroizing<String>>,
    generation: Vec<u8>,
    proxy: Option<zeroize::Zeroizing<String>>,
) -> crate::Result<String> {
    use super::{SourceKind, Status, check_sender_policy, failure, valid_code};

    check_sender_policy(node)?;
    if source.kind != SourceKind::Display {
        return Err(failure(Status::Unsupported));
    }
    if code.as_ref().is_some_and(|code| !valid_code(code)) {
        return Err(failure(Status::CodeWrong));
    }
    let proxy_config = proxy
        .as_ref()
        .map(|value| value.parse::<crate::ProxyConfig>())
        .transpose()
        .map_err(|_| failure(Status::Unreachable))?;
    if proxy_config.as_ref() != node.proxy() {
        return Err(failure(Status::Unreachable));
    }
    let addresses = match &route {
        Route::Lan { addresses, .. } | Route::Auto { addresses, .. } => addresses.as_slice(),
        Route::Server(_) => &[],
    };
    if (addresses.is_empty() || proxy.is_some()) && node.server_address().is_none() {
        return Err(failure(Status::Unreachable));
    }
    if proxy.is_none() {
        // Connecting a UDP socket in the foreground can bring up the local
        // network consent prompt without transmitting data to the receiver.
        for address in addresses.iter().take(8) {
            let wildcard = if address.is_ipv4() {
                "0.0.0.0:0"
            } else {
                "[::]:0"
            };
            if let Ok(socket) = UdpSocket::bind(wildcard) {
                let _ = socket.connect(address);
            }
        }
    }
    serde_json::to_string(&Setup {
        route,
        source,
        code: code.as_deref().cloned(),
        generation,
        device_name: node.name(),
        server: node.server_address().map(str::to_owned),
        server_key: node.server_public_key()?,
        proxy: proxy.as_deref().cloned(),
    })
    .map_err(|error| crate::Error::Configuration(error.to_string()))
}
