//! Wake-on-LAN packet construction and explicit local UDP delivery.
use crate::{Error, Result};
use std::net::SocketAddr;

/// Checks a unicast hardware address before storing or waking it.
pub fn validate_mac(mac: [u8; 6]) -> Result<[u8; 6]> {
    if mac == [0; 6] || mac[0] & 1 != 0 {
        return Err(Error::Invalid("unicast MAC address"));
    }
    Ok(mac)
}
/// Parses a colon- or hyphen-separated MAC address.
pub fn parse_mac(value: &str) -> Result<[u8; 6]> {
    let parts: Vec<_> = value.split([':', '-']).collect();
    if parts.len() != 6 || parts.iter().any(|p| p.len() != 2) {
        return Err(Error::Invalid("MAC address"));
    }
    let mut mac = [0; 6];
    for (out, part) in mac.iter_mut().zip(parts) {
        *out = u8::from_str_radix(part, 16).map_err(|_| Error::Invalid("MAC address"))?;
    }
    validate_mac(mac)
}
/// Builds six synchronization bytes followed by sixteen copies of the MAC.
pub fn magic_packet(mac: [u8; 6]) -> Result<[u8; 102]> {
    validate_mac(mac)?;
    let mut packet = [0xff; 102];
    for chunk in packet[6..].chunks_exact_mut(6) {
        chunk.copy_from_slice(&mac);
    }
    Ok(packet)
}
/// Sends a magic packet from the local machine. Delivery does not prove the device woke.
pub async fn wake(mac: [u8; 6], destination: SocketAddr) -> Result<()> {
    if !destination.is_ipv4() {
        return Err(Error::Invalid("WOL requires an IPv4 destination"));
    }
    let packet = magic_packet(mac)?;
    let socket = tokio::net::UdpSocket::bind("0.0.0.0:0").await?;
    socket.set_broadcast(true)?;
    socket.send_to(&packet, destination).await?;
    Ok(())
}
/// Reports one available physical adapter. iOS does not expose adapter addresses.
#[cfg(not(target_os = "ios"))]
pub fn local_macs() -> Result<Vec<[u8; 6]>> {
    Ok(mac_address::get_mac_address()
        .map_err(|e| Error::Platform(e.to_string()))?
        .map(|mac| mac.bytes())
        .filter(|mac| validate_mac(*mac).is_ok())
        .into_iter()
        .collect())
}

/// iOS does not expose adapter addresses.
#[cfg(target_os = "ios")]
pub fn local_macs() -> Result<Vec<[u8; 6]>> {
    Ok(Vec::new())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn packet_is_exact_and_sent_locally() {
        let mac = parse_mac("02:00:5e:10:00:01").unwrap();
        let socket = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        wake(mac, socket.local_addr().unwrap()).await.unwrap();
        let mut bytes = [0; 200];
        let (length, _) = socket.recv_from(&mut bytes).await.unwrap();
        assert_eq!(length, 102);
        assert_eq!(&bytes[..6], &[255; 6]);
        for chunk in bytes[6..102].chunks_exact(6) {
            assert_eq!(chunk, mac);
        }
        assert!(parse_mac("ff:ff:ff:ff:ff:ff").is_err());
        assert!(parse_mac("00:00:00:00:00:00").is_err());
    }
}
