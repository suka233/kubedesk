use std::{
    io,
    net::{Ipv4Addr, SocketAddr, UdpSocket},
};

use socket2::{Domain, Protocol, Socket, Type};

mod monitored;
pub(crate) use monitored::MonitoredSocket;

fn socket(addr: SocketAddr) -> io::Result<Socket> {
    let socket = Socket::new(Domain::for_address(addr), Type::DGRAM, Some(Protocol::UDP))?;
    if addr.is_ipv6() {
        socket.set_only_v6(false)?;
    }
    Ok(socket)
}

/// Binds the shared QUIC socket, enabling IPv4 on IPv6 before binding.
/// Only an unspecified IPv6 bind may fall back to an IPv4 wildcard.
pub(crate) fn bind_socket(addr: SocketAddr) -> io::Result<UdpSocket> {
    let wildcard_v6 = addr.is_ipv6() && addr.ip().is_unspecified();
    let fallback = SocketAddr::new(Ipv4Addr::UNSPECIFIED.into(), addr.port());
    let socket = match socket(addr) {
        Ok(socket) => socket,
        Err(error) if wildcard_v6 => {
            tracing::debug!(%error, "dual-stack UDP unavailable, binding IPv4");
            return bind_socket(fallback);
        }
        Err(error) => return Err(error),
    };
    if let Err(error) = socket.bind(&addr.into()) {
        if wildcard_v6
            && matches!(
                error.kind(),
                io::ErrorKind::AddrNotAvailable | io::ErrorKind::Unsupported
            )
        {
            tracing::debug!(%error, "IPv6 UDP unavailable, binding IPv4");
            return bind_socket(fallback);
        }
        return Err(error);
    }
    socket.set_nonblocking(true)?;
    Ok(socket.into())
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;

    #[tokio::test]
    async fn dual_stack_socket_exchanges_packets_with_ipv4() {
        let socket = bind_socket("[::]:0".parse().unwrap()).unwrap();
        let address = socket.local_addr().unwrap();
        if address.is_ipv6() {
            assert!(!socket2::SockRef::from(&socket).only_v6().unwrap());
        }
        let client = tokio::net::UdpSocket::from_std(socket).unwrap();
        let server = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let destination = server.local_addr().unwrap();
        let destination = if address.is_ipv6() {
            SocketAddr::new(
                Ipv4Addr::LOCALHOST.to_ipv6_mapped().into(),
                destination.port(),
            )
        } else {
            destination
        };
        tokio::time::timeout(Duration::from_secs(3), async {
            client.send_to(b"request", destination).await.unwrap();
            let mut bytes = [0; 32];
            let (count, peer) = server.recv_from(&mut bytes).await.unwrap();
            assert_eq!(&bytes[..count], b"request");
            assert_eq!(peer.ip(), Ipv4Addr::LOCALHOST);
            assert_eq!(peer.port(), address.port());
            server.send_to(b"reply", peer).await.unwrap();
            let (count, _) = client.recv_from(&mut bytes).await.unwrap();
            assert_eq!(&bytes[..count], b"reply");
        })
        .await
        .unwrap();
        println!("UDP IPv4 round trip from {address}; IPV6_V6ONLY=false when IPv6 is available");
    }

    #[test]
    fn occupied_port_does_not_fall_back_to_another_address_family() {
        let socket = bind_socket("[::]:0".parse().unwrap()).unwrap();
        let error = bind_socket(socket.local_addr().unwrap()).unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::AddrInUse);
    }
}
