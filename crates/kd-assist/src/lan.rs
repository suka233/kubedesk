//! mDNS metadata is an untrusted hint; connections still authenticate with Noise and TOFU.
use crate::{Error, Result};
use mdns_sd::{ResolvedService, ServiceDaemon, ServiceEvent, ServiceInfo};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, net::SocketAddr, time::Duration};

/// Local service type. TXT contains only device ID, display name and fingerprint.
pub const SERVICE_TYPE: &str = "_kubedesk._udp.local.";
/// A discovered device with unverified identity metadata.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct LanDevice {
    /// Device identifier advertised by its owner.
    pub id: String,
    /// Display name advertised by its owner.
    pub name: String,
    /// Compare this hint with the authenticated session fingerprint.
    pub fingerprint: String,
    /// Direct UDP endpoints; transport scope is retained for IPv6.
    pub addresses: Vec<SocketAddr>,
}
/// A local advertisement. Drop withdraws it and shuts down the mDNS worker.
pub struct Advertisement(ServiceDaemon);
impl Drop for Advertisement {
    fn drop(&mut self) {
        let _ = self.0.shutdown();
    }
}
fn mdns_error(error: mdns_sd::Error) -> Error {
    Error::Platform(error.to_string())
}
/// Advertises a device without credentials. The caller can disable discovery by dropping it.
pub fn advertise(id: &str, name: &str, fingerprint: &str, port: u16) -> Result<Advertisement> {
    if id.is_empty()
        || id.len() > 64
        || name.is_empty()
        || name.len() > 128
        || fingerprint.len() > 128
        || port == 0
    {
        return Err(Error::Invalid("LAN advertisement"));
    }
    let daemon = ServiceDaemon::new().map_err(mdns_error)?;
    let properties = [("id", id), ("name", name), ("fingerprint", fingerprint)];
    let info = ServiceInfo::new(
        SERVICE_TYPE,
        id,
        &format!("device-{}.local.", port),
        "",
        port,
        &properties[..],
    )
    .map_err(mdns_error)?
    .enable_addr_auto();
    daemon.register(info).map_err(mdns_error)?;
    Ok(Advertisement(daemon))
}
fn resolved(info: &ResolvedService) -> Result<LanDevice> {
    let property = |name| {
        info.get_property_val_str(name)
            .filter(|v| !v.is_empty() && v.len() <= 128 && !v.chars().any(char::is_control))
            .ok_or(Error::Invalid("mDNS property"))
    };
    Ok(LanDevice {
        id: property("id")?.into(),
        name: property("name")?.into(),
        fingerprint: property("fingerprint")?.into(),
        addresses: info
            .get_addresses()
            .iter()
            .filter_map(|ip| match ip {
                mdns_sd::ScopedIp::V4(v4) => {
                    Some(SocketAddr::new((*v4.addr()).into(), info.get_port()))
                }
                mdns_sd::ScopedIp::V6(v6) => Some(
                    std::net::SocketAddrV6::new(
                        *v6.addr(),
                        info.get_port(),
                        0,
                        v6.scope_id().index,
                    )
                    .into(),
                ),
                _ => None,
            })
            .collect(),
    })
}
/// Collects LAN hints for a bounded duration and then closes the multicast socket.
pub async fn discover(duration: Duration) -> Result<Vec<LanDevice>> {
    let (_daemon, events) = tokio::task::spawn_blocking(|| {
        let daemon = Advertisement(ServiceDaemon::new().map_err(mdns_error)?);
        let events = daemon.0.browse(SERVICE_TYPE).map_err(mdns_error)?;
        Ok::<_, Error>((daemon, events))
    })
    .await
    .map_err(|error| Error::Platform(error.to_string()))??;
    let deadline = tokio::time::sleep(duration.min(Duration::from_secs(60)));
    tokio::pin!(deadline);
    let mut found = BTreeMap::new();
    loop {
        tokio::select! {
            _ = &mut deadline => break,
            event = events.recv_async() => match event {
                Ok(ServiceEvent::ServiceResolved(info)) => if let Ok(device) = resolved(&info) { found.insert(info.get_fullname().to_owned(), device); },
                Ok(ServiceEvent::ServiceRemoved(_, name)) => { found.remove(&name); },
                Err(_) => break,
                _ => {},
            }
        }
    }
    Ok(found.into_values().collect())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn metadata_contains_only_public_hints() {
        let info = ServiceInfo::new(
            SERVICE_TYPE,
            "device-test",
            "device-test.local.",
            "192.0.2.1",
            5000,
            &[
                ("id", "device-test"),
                ("name", "Example"),
                ("fingerprint", "abc"),
            ][..],
        )
        .unwrap();
        assert_eq!(info.get_properties().len(), 3);
        let device = resolved(&info.as_resolved_service()).unwrap();
        assert_eq!(device.id, "device-test");
        assert_eq!(device.addresses[0].port(), 5000);
        let info = ServiceInfo::new(
            SERVICE_TYPE,
            "missing",
            "missing.local.",
            "192.0.2.1",
            5000,
            None::<std::collections::HashMap<String, String>>,
        )
        .unwrap();
        assert!(resolved(&info.as_resolved_service()).is_err());
    }
    #[tokio::test]
    #[ignore = "requires local multicast sockets"]
    async fn native_multicast_advertisement_is_discovered_and_withdrawn() {
        let ad = advertise("lan-smoke", "Example device", "example-fingerprint", 5000).unwrap();
        ad.0.set_multicast_loop_v4(true).unwrap();
        let devices = discover(Duration::from_secs(3)).await.unwrap();
        assert!(devices.iter().any(|device| device.id == "lan-smoke"));
        println!("mDNS: local advertisement resolved; no credentials in TXT");
        drop(ad);
    }
}
