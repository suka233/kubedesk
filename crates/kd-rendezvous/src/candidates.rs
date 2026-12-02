use std::net::IpAddr;

use kd_proto::v1::AddressCandidate;
use kd_transport::quic::QuicEndpoint;

use crate::Result;

/// Collects non-loopback, non-link-local interface addresses at the UDP port.
pub fn local_candidates(endpoint: &QuicEndpoint) -> Result<Vec<AddressCandidate>> {
    let port = endpoint.local_addr()?.port();
    let mut addresses: Vec<IpAddr> = if_addrs::get_if_addrs()?
        .into_iter()
        .map(|interface| interface.ip())
        .filter(usable)
        .collect();
    addresses.sort();
    addresses.dedup();
    Ok(addresses
        .into_iter()
        .map(|ip| AddressCandidate {
            address: ip.to_string(),
            port: u32::from(port),
        })
        .collect())
}

fn usable(ip: &IpAddr) -> bool {
    !ip.is_loopback()
        && !ip.is_unspecified()
        && !ip.is_multicast()
        && match ip {
            IpAddr::V4(ip) => !ip.is_link_local() && !ip.is_broadcast(),
            IpAddr::V6(ip) => !ip.is_unicast_link_local(),
        }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_interface_addresses() {
        for ip in [
            "127.0.0.1",
            "::1",
            "169.254.1.1",
            "fe80::1",
            "0.0.0.0",
            "::",
            "ff02::1",
            "224.0.0.1",
        ] {
            assert!(!usable(&ip.parse().unwrap()));
        }
        for ip in ["192.0.2.1", "2001:db8::1", "2001:db8:1::1"] {
            assert!(usable(&ip.parse().unwrap()));
        }
    }
}
