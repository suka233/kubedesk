use std::{
    collections::BTreeMap,
    net::IpAddr,
    sync::Mutex,
    time::{Duration, Instant},
};

use axum::http::HeaderMap;
use ipnet::IpNet;

use crate::Config;

#[derive(Clone, Copy)]
pub(crate) enum ControlAddress {
    Quic,
    WebSocket(Option<IpAddr>),
}

impl ControlAddress {
    pub fn ip(self, link: &dyn kd_transport::Link) -> Option<IpAddr> {
        match self {
            Self::Quic => link
                .metrics()
                .peer_addr
                .map(|addr| addr.ip().to_canonical()),
            Self::WebSocket(ip) => ip,
        }
    }
}

#[derive(Clone, Copy, Default)]
pub(crate) struct ClientAddress {
    pub ip: Option<IpAddr>,
    pub admin_network: bool,
}

impl ClientAddress {
    pub fn resolve(peer: Option<IpAddr>, headers: &HeaderMap, config: &Config) -> Self {
        let Some(peer) = peer else {
            return Self::default();
        };
        let peer = peer.to_canonical();
        let trusted = contains(&config.trusted_proxies, peer);
        let forwarded = ["x-forwarded-for", "forwarded", "x-real-ip"]
            .into_iter()
            .any(|name| headers.contains_key(name));
        // A proxy sits in front, but the client address cannot be read: the peer is
        // not trusted, or a trusted proxy reported it in a header we do not parse.
        if forwarded && !(trusted && headers.contains_key("x-forwarded-for")) {
            if !trusted {
                warn_untrusted_proxy(peer);
            }
            return Self {
                ip: Some(peer),
                admin_network: false,
            };
        }
        let ip = if trusted {
            trusted_client_ip(peer, headers, &config.trusted_proxies)
        } else {
            Some(peer)
        };
        Self {
            ip,
            admin_network: ip.is_some_and(|ip| contains(&config.admin_allowlist, ip)),
        }
    }

    pub fn rate_key(self, operation: &str) -> String {
        match self.ip {
            Some(ip) => format!("{operation}:{ip}"),
            None => format!("{operation}:unknown"),
        }
    }
}

fn contains(networks: &[IpNet], ip: IpAddr) -> bool {
    networks.iter().any(|net| {
        net.contains(&ip)
            || matches!((net, ip), (IpNet::V6(net), IpAddr::V4(ip))
                if net.prefix_len() >= 96 && net.contains(&ip.to_ipv6_mapped()))
    })
}

fn trusted_client_ip(peer: IpAddr, headers: &HeaderMap, trusted: &[IpNet]) -> Option<IpAddr> {
    // Only inspect the suffix added by trusted hops. A malformed address there
    // leaves the client unknown, even when the proxy itself is on the allowlist.
    for value in headers.get_all("x-forwarded-for").iter().rev() {
        for raw in value.as_bytes().rsplit(|&byte| byte == b',') {
            let ip = std::str::from_utf8(raw.trim_ascii())
                .ok()?
                .parse::<IpAddr>()
                .ok()?
                .to_canonical();
            if !contains(trusted, ip) {
                return Some(ip);
            }
        }
    }
    Some(peer)
}

const PROXY_WARN_INTERVAL: Duration = Duration::from_secs(10 * 60);

#[derive(Default)]
struct ProxyWarnings {
    last_warning: BTreeMap<IpAddr, Instant>,
    last_cleanup: Option<Instant>,
}

impl ProxyWarnings {
    fn should_warn(&mut self, peer: IpAddr, now: Instant) -> bool {
        if self
            .last_cleanup
            .is_none_or(|last| now.duration_since(last) >= PROXY_WARN_INTERVAL)
        {
            self.last_warning
                .retain(|_, last| now.duration_since(*last) < PROXY_WARN_INTERVAL);
            self.last_cleanup = Some(now);
        }
        if self
            .last_warning
            .get(&peer)
            .is_some_and(|&last| now.duration_since(last) < PROXY_WARN_INTERVAL)
        {
            return false;
        }
        self.last_warning.insert(peer, now);
        true
    }
}

fn warn_untrusted_proxy(peer: IpAddr) {
    static WARNINGS: Mutex<ProxyWarnings> = Mutex::new(ProxyWarnings {
        last_warning: BTreeMap::new(),
        last_cleanup: None,
    });
    let should_warn = WARNINGS
        .lock()
        .expect("proxy warning lock poisoned")
        .should_warn(peer, Instant::now());
    if should_warn {
        tracing::warn!(
            %peer,
            "Received forwarding headers from an untrusted peer. Add this peer to --trusted-proxies if you operate the reverse proxy."
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::HeaderValue;

    #[test]
    fn default_networks_allow_local_clients_and_only_trust_loopback() {
        let config = Config::default();
        let headers = HeaderMap::new();
        let allowlist = config
            .admin_allowlist
            .iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>();
        assert_eq!(
            allowlist,
            [
                "127.0.0.0/8",
                "::1/128",
                "10.0.0.0/8",
                "172.16.0.0/12",
                "192.168.0.0/16",
                "100.64.0.0/10",
                "fc00::/7",
                "fe80::/10",
            ]
        );
        assert_eq!(
            config.trusted_proxies,
            ["127.0.0.0/8".parse().unwrap(), "::1/128".parse().unwrap()]
        );
        for net in &config.admin_allowlist {
            assert!(ClientAddress::resolve(Some(net.addr()), &headers, &config).admin_network);
        }
        assert!(
            !ClientAddress::resolve(Some("192.0.2.1".parse().unwrap()), &headers, &config)
                .admin_network
        );
    }

    #[test]
    fn forwarding_headers_require_a_trusted_peer_for_admin_network() {
        let config = Config {
            trusted_proxies: vec!["::1/128".parse().unwrap()],
            ..Config::default()
        };
        let untrusted_peer = Some("127.0.0.1".parse().unwrap());
        let trusted_peer = Some("::1".parse().unwrap());
        let mut headers = HeaderMap::new();
        let direct = ClientAddress::resolve(untrusted_peer, &headers, &config);
        assert_eq!(direct.ip, untrusted_peer);
        assert!(direct.admin_network);

        // Only X-Forwarded-For from a trusted proxy yields a known client. The other
        // headers name a client we do not parse, so it is never the admin network.
        for (name, value, trusted_ip, trusted_admin) in [
            ("x-forwarded-for", "127.0.0.2", "127.0.0.2", true),
            ("forwarded", "for=127.0.0.2", "::1", false),
            ("x-real-ip", "127.0.0.2", "::1", false),
        ] {
            headers.insert(name, HeaderValue::from_static(value));
            let client = ClientAddress::resolve(untrusted_peer, &headers, &config);
            assert_eq!(client.ip, untrusted_peer, "{name}");
            assert!(!client.admin_network, "{name}");

            let client = ClientAddress::resolve(trusted_peer, &headers, &config);
            assert_eq!(client.ip, Some(trusted_ip.parse().unwrap()), "{name}");
            assert_eq!(client.admin_network, trusted_admin, "{name}");
            headers.clear();
        }
    }

    #[test]
    fn proxy_warnings_are_limited_per_peer_for_ten_minutes() {
        let mut warnings = ProxyWarnings::default();
        let first = "192.0.2.1".parse().unwrap();
        let second = "192.0.2.2".parse().unwrap();
        let now = Instant::now();
        let next_warning = now + Duration::from_secs(600);

        assert!(warnings.should_warn(first, now));
        assert!(warnings.should_warn(second, now + Duration::from_secs(1)));
        assert!(!warnings.should_warn(first, next_warning - Duration::from_millis(1)));
        assert!(warnings.should_warn(first, next_warning));
        assert!(!warnings.should_warn(second, next_warning));
        assert!(warnings.should_warn(second, next_warning + Duration::from_secs(1)));
    }

    #[test]
    fn reads_the_trusted_suffix_across_header_lines() {
        let config = Config {
            trusted_proxies: vec![
                "127.0.0.0/8".parse().unwrap(),
                "192.0.2.24/29".parse().unwrap(),
            ],
            ..Config::default()
        };
        let peer = Some("::ffff:127.0.0.1".parse().unwrap());
        let mut headers = HeaderMap::new();
        headers.append(
            "x-forwarded-for",
            HeaderValue::from_static("127.0.0.1, ::ffff:192.0.2.20"),
        );
        headers.append(
            "x-forwarded-for",
            HeaderValue::from_static(" 192.0.2.25 , 127.0.0.3 "),
        );
        let client = ClientAddress::resolve(peer, &headers, &config);
        assert_eq!(client.ip, Some("192.0.2.20".parse().unwrap()));
        assert!(!client.admin_network);
        headers.insert(
            "x-forwarded-for",
            HeaderValue::from_static("invalid, 192.0.2.20, 127.0.0.2"),
        );
        assert_eq!(
            ClientAddress::resolve(peer, &headers, &config).ip,
            client.ip
        );
        headers.insert(
            "x-forwarded-for",
            HeaderValue::from_static("127.0.0.1, invalid, 127.0.0.2"),
        );
        let malformed = ClientAddress::resolve(peer, &headers, &config);
        assert_eq!(malformed.ip, None);
        assert!(!malformed.admin_network);
    }

    #[test]
    fn ignores_forwarded_headers_without_a_trusted_tcp_peer() {
        let config = Config::default();
        let mut headers = HeaderMap::new();
        headers.insert("x-forwarded-for", HeaderValue::from_static("127.0.0.1"));
        headers.insert("x-real-ip", HeaderValue::from_static("127.0.0.1"));
        let peer = "192.0.2.1".parse().unwrap();
        assert_eq!(
            ClientAddress::resolve(Some(peer), &headers, &config).ip,
            Some(peer)
        );
        assert_eq!(ClientAddress::resolve(None, &headers, &config).ip, None);

        let loopback = "::1".parse().unwrap();
        assert_eq!(
            ClientAddress::resolve(Some(loopback), &headers, &config).ip,
            Some(loopback)
        );
    }
}
