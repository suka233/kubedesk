//! Read-only discovery of local mesh-network addresses.

use std::net::{IpAddr, SocketAddr};

use serde::Deserialize;

/// An interface address and its subnet, injectable without querying the operating system.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InterfaceAddress {
    pub name: String,
    pub address: IpAddr,
    /// CIDR prefix length in the address's original IP family.
    pub prefix_len: u8,
}

/// Address provenance, ordered from most to least preferred.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum CandidateSource {
    Lan,
    Overlay,
    Public,
}

/// A reachable UDP address with its native discovery provenance.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Candidate {
    pub address: SocketAddr,
    pub source: CandidateSource,
}

/// A provider observes existing interfaces and never changes network membership.
pub trait OverlayProvider: Send + Sync {
    /// Stable provider name for diagnostics.
    fn name(&self) -> &'static str;
    /// Selects existing local addresses from an interface snapshot.
    fn addresses(&self, interfaces: &[InterfaceAddress]) -> Vec<IpAddr>;
}

/// Detects the documented IPv4 and IPv6 address ranges, without requiring a CLI.
#[derive(Clone, Copy, Debug, Default)]
pub struct TailscaleProvider;

impl OverlayProvider for TailscaleProvider {
    fn name(&self) -> &'static str {
        "tailscale"
    }

    fn addresses(&self, interfaces: &[InterfaceAddress]) -> Vec<IpAddr> {
        unique(
            interfaces
                .iter()
                .map(|entry| entry.address)
                .filter(is_tailscale),
        )
    }
}

/// Optional metadata decoded from read-only `tailscale status --json` output.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TailscaleMetadata {
    pub tailnet_name: Option<String>,
    pub magic_dns_suffix: Option<String>,
}

impl TailscaleMetadata {
    /// Parses supplied status output; this function never executes a command.
    pub fn from_status_json(bytes: &[u8]) -> serde_json::Result<Self> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Status {
            current_tailnet: Option<Tailnet>,
            #[serde(rename = "MagicDNSSuffix")]
            magic_dns_suffix: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Tailnet {
            name: Option<String>,
            #[serde(rename = "MagicDNSSuffix")]
            magic_dns_suffix: Option<String>,
        }
        let status: Status = serde_json::from_slice(bytes)?;
        Ok(Self {
            tailnet_name: status
                .current_tailnet
                .as_ref()
                .and_then(|tailnet| tailnet.name.clone()),
            magic_dns_suffix: status.magic_dns_suffix.or_else(|| {
                status
                    .current_tailnet
                    .and_then(|tailnet| tailnet.magic_dns_suffix)
            }),
        })
    }
}

/// Detects named ZeroTier interfaces; arbitrary configured address ranges are supported.
#[derive(Clone, Copy, Debug, Default)]
pub struct ZeroTierProvider;

impl OverlayProvider for ZeroTierProvider {
    fn name(&self) -> &'static str {
        "zerotier"
    }

    fn addresses(&self, interfaces: &[InterfaceAddress]) -> Vec<IpAddr> {
        unique(
            interfaces
                .iter()
                .filter(|entry| is_zerotier(&entry.name))
                .map(|entry| entry.address)
                .filter(usable),
        )
    }
}

/// Contributes no addresses, for hosts without an overlay network.
#[derive(Clone, Copy, Debug, Default)]
pub struct NoOverlay;

impl OverlayProvider for NoOverlay {
    fn name(&self) -> &'static str {
        "none"
    }
    fn addresses(&self, _interfaces: &[InterfaceAddress]) -> Vec<IpAddr> {
        Vec::new()
    }
}

/// Reads interface addresses through the operating system, without running a CLI.
pub fn interfaces() -> std::io::Result<Vec<InterfaceAddress>> {
    Ok(if_addrs::get_if_addrs()?
        .into_iter()
        .map(|entry| InterfaceAddress {
            address: entry.ip(),
            name: entry.name,
            prefix_len: match entry.addr {
                if_addrs::IfAddr::V4(address) => address.prefixlen,
                if_addrs::IfAddr::V6(address) => address.prefixlen,
            },
        })
        .collect())
}

/// Collects all usable addresses, marking overlay interfaces before LAN classification.
pub fn candidates(
    interfaces: &[InterfaceAddress],
    port: u16,
    providers: &[&dyn OverlayProvider],
) -> Vec<Candidate> {
    let overlays = unique(
        providers
            .iter()
            .flat_map(|provider| provider.addresses(interfaces)),
    );
    let mut candidates = unique(interfaces.iter().map(|entry| entry.address).filter(usable))
        .into_iter()
        .map(|ip| Candidate {
            address: SocketAddr::new(ip, port),
            source: if overlays.contains(&ip) {
                CandidateSource::Overlay
            } else {
                classify(ip)
            },
        })
        .collect::<Vec<_>>();
    candidates.sort_by_key(|candidate| (candidate.source, candidate.address));
    candidates
}

/// Classifies an address by range for local candidate discovery.
pub fn classify(ip: IpAddr) -> CandidateSource {
    let ip = ip.to_canonical();
    if is_tailscale(&ip) {
        return CandidateSource::Overlay;
    }
    let local = match ip {
        IpAddr::V4(ip) => ip.is_private() || ip.is_loopback() || ip.is_link_local(),
        IpAddr::V6(ip) => ip.is_unique_local() || ip.is_loopback() || ip.is_unicast_link_local(),
    };
    if local {
        CandidateSource::Lan
    } else {
        CandidateSource::Public
    }
}

/// Classifies a peer using the local interface snapshot. With an empty snapshot,
/// loopback is LAN and other private or link-local addresses are overlay.
pub fn classify_remote(ip: IpAddr, interfaces: &[InterfaceAddress]) -> CandidateSource {
    let ip = ip.to_canonical();
    match classify(ip) {
        CandidateSource::Lan
            if !ip.is_loopback()
                && !interfaces.iter().any(|entry| {
                    subnet_contains(entry, ip)
                        && !is_tailscale(&entry.address)
                        && !is_zerotier(&entry.name)
                }) =>
        {
            CandidateSource::Overlay
        }
        source => source,
    }
}

fn subnet_contains(interface: &InterfaceAddress, peer: IpAddr) -> bool {
    let address = interface.address.to_canonical();
    let prefix_len = if address.is_ipv4() && interface.address.is_ipv6() {
        // Mapped addresses share the first 96 bits; the remaining bits are IPv4.
        interface.prefix_len.saturating_sub(96)
    } else {
        interface.prefix_len
    };
    let shared_bits = match (address, peer) {
        (IpAddr::V4(local), IpAddr::V4(peer)) => (local.to_bits() ^ peer.to_bits()).leading_zeros(),
        (IpAddr::V6(local), IpAddr::V6(peer)) => (local.to_bits() ^ peer.to_bits()).leading_zeros(),
        _ => return false,
    };
    shared_bits >= u32::from(prefix_len)
}

/// Checks the provider's published address ranges, including mapped IPv4 literals.
pub fn is_tailscale(ip: &IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => u32::from(*ip) & 0xffc0_0000 == 0x6440_0000,
        IpAddr::V6(ip) => {
            ip.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0]
                || ip
                    .to_ipv4_mapped()
                    .is_some_and(|ip| is_tailscale(&ip.into()))
        }
    }
}

fn is_zerotier(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    name.contains("zerotier") || (name.starts_with("zt") && name.len() > 2)
}

fn unique(addresses: impl Iterator<Item = IpAddr>) -> Vec<IpAddr> {
    let mut addresses: Vec<_> = addresses.collect();
    addresses.sort();
    addresses.dedup();
    addresses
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

    fn interface(name: &str, ip: &str, prefix_len: u8) -> InterfaceAddress {
        InterfaceAddress {
            name: name.into(),
            address: ip.parse().unwrap(),
            prefix_len,
        }
    }

    #[test]
    fn tailscale_ranges_do_not_need_interface_names_or_cli() {
        let included = [
            "100.64.0.0",
            "100.127.255.255",
            "fd7a:115c:a1e0::1",
            "::ffff:100.96.0.1",
        ];
        let excluded = [
            "100.63.255.255",
            "100.128.0.0",
            "fd7a:115c:a1e1::1",
            "192.0.2.1",
        ];
        let snapshot = included
            .iter()
            .chain(&excluded)
            .map(|ip| interface("tunnel", ip, 32))
            .collect::<Vec<_>>();
        assert_eq!(TailscaleProvider.addresses(&snapshot).len(), included.len());
        for ip in included {
            assert!(is_tailscale(&ip.parse().unwrap()));
        }
        for ip in excluded {
            assert!(!is_tailscale(&ip.parse().unwrap()));
        }
    }

    #[test]
    fn providers_deduplicate_filter_and_order_addresses() {
        let snapshot = vec![
            interface("ztabcdef", "192.0.2.2", 24),
            interface("ZeroTier One", "2001:db8::2", 64),
            interface("ethernet", "192.0.2.1", 24),
            interface("tunnel", "100.96.0.1", 32),
            interface("tunnel", "100.96.0.1", 32),
            interface("loopback", "127.0.0.1", 8),
            interface("ztabcdef", "fe80::1", 64),
        ];
        assert_eq!(ZeroTierProvider.addresses(&snapshot).len(), 2);
        assert!(NoOverlay.addresses(&snapshot).is_empty());
        let result = candidates(&snapshot, 443, &[&TailscaleProvider, &ZeroTierProvider]);
        assert_eq!(result.len(), 4);
        assert!(
            result[..3]
                .iter()
                .all(|candidate| candidate.source == CandidateSource::Overlay)
        );
        assert_eq!(result[3].source, CandidateSource::Public);
        assert_eq!(
            classify("fd7a:115c:a1e0::1".parse().unwrap()),
            CandidateSource::Overlay
        );
        assert_eq!(classify("127.0.0.1".parse().unwrap()), CandidateSource::Lan);
    }

    #[test]
    fn remote_private_addresses_require_a_matching_subnet() {
        let snapshot = [
            interface("tunnel", "198.18.0.1", 30),
            interface("ethernet", "10.1.0.5", 25),
            interface("ethernet", "10.2.0.5", 32),
        ];
        for (ip, expected) in [
            ("10.1.0.127", CandidateSource::Lan),
            ("10.1.0.128", CandidateSource::Overlay),
            ("10.2.0.5", CandidateSource::Lan),
            ("10.2.0.9", CandidateSource::Overlay),
        ] {
            assert_eq!(classify_remote(ip.parse().unwrap(), &snapshot), expected);
        }
    }

    #[test]
    fn overlay_interface_subnets_do_not_count_as_lan() {
        // A broad ULA prefix makes the ordinary ULA peer match the Tailscale
        // interface's subnet while staying outside the Tailscale address range.
        let snapshot = [
            interface("tunnel", "fd7a:115c:a1e0::1", 7),
            interface("ZeroTier One", "10.1.0.5", 24),
            interface("ztabcdef", "10.2.0.5", 24),
            interface("ethernet", "10.2.0.6", 24),
        ];
        for (ip, expected) in [
            ("fd00:1::9", CandidateSource::Overlay),
            ("10.1.0.9", CandidateSource::Overlay),
            ("10.2.0.9", CandidateSource::Lan),
        ] {
            assert_eq!(classify_remote(ip.parse().unwrap(), &snapshot), expected);
        }
        assert_eq!(
            classify_remote("10.2.0.9".parse().unwrap(), &snapshot[..3]),
            CandidateSource::Overlay
        );
    }

    #[test]
    fn loopback_public_and_tailscale_keep_their_class_with_no_snapshot() {
        for (ip, expected) in [
            ("127.0.0.1", CandidateSource::Lan),
            ("::1", CandidateSource::Lan),
            ("::ffff:127.0.0.1", CandidateSource::Lan),
            ("192.0.2.1", CandidateSource::Public),
            ("2001:db8::1", CandidateSource::Public),
            ("100.96.0.1", CandidateSource::Overlay),
            ("fd7a:115c:a1e0::9", CandidateSource::Overlay),
            ("10.1.0.9", CandidateSource::Overlay),
            ("fd00:1::9", CandidateSource::Overlay),
            ("fe80::9", CandidateSource::Overlay),
        ] {
            assert_eq!(classify_remote(ip.parse().unwrap(), &[]), expected);
        }
    }

    #[test]
    fn ipv6_and_mapped_ipv4_use_the_corresponding_prefix() {
        let snapshot = [
            interface("ethernet", "fd00:1::5", 64),
            interface("ethernet", "fe80::5", 64),
            interface("ethernet", "10.1.0.5", 24),
            interface("ethernet", "::ffff:10.2.0.5", 120),
        ];
        for (ip, expected) in [
            ("fd00:1::9", CandidateSource::Lan),
            ("fd00:2::9", CandidateSource::Overlay),
            ("fe80::9", CandidateSource::Lan),
            ("::ffff:10.1.0.9", CandidateSource::Lan),
            ("10.2.0.9", CandidateSource::Lan),
            ("::ffff:10.2.0.9", CandidateSource::Lan),
            ("::ffff:10.2.1.9", CandidateSource::Overlay),
            ("::ffff:100.96.0.1", CandidateSource::Overlay),
            ("::ffff:192.0.2.1", CandidateSource::Public),
        ] {
            assert_eq!(classify_remote(ip.parse().unwrap(), &snapshot), expected);
        }
    }

    #[test]
    fn optional_status_metadata_handles_missing_fields() {
        let metadata = TailscaleMetadata::from_status_json(
            br#"{"CurrentTailnet":{"Name":"example.com","MagicDNSSuffix":"example.com"}}"#,
        )
        .unwrap();
        assert_eq!(metadata.tailnet_name.as_deref(), Some("example.com"));
        assert_eq!(metadata.magic_dns_suffix.as_deref(), Some("example.com"));
        assert_eq!(
            TailscaleMetadata::from_status_json(b"{}").unwrap(),
            TailscaleMetadata::default()
        );
        assert!(TailscaleMetadata::from_status_json(b"invalid").is_err());
    }
}
