//! Loopback proxy fixture that only forwards to its nominated test origin.

use std::{
    io,
    net::{Ipv4Addr, SocketAddr},
    sync::{Arc, Mutex},
};

use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{TcpListener, TcpStream},
    task::{JoinHandle, JoinSet},
};

/// Proxy handshakes supported by the fixture.
#[derive(Clone, Copy, Debug)]
pub enum Protocol {
    Socks5,
    Http,
}

/// Records origin request lines after a successful proxy handshake.
pub struct TestProxy {
    address: SocketAddr,
    protocol: Protocol,
    requests: Arc<Mutex<Vec<String>>>,
    task: JoinHandle<()>,
}

impl TestProxy {
    /// Runs a proxy for a local HTTP origin, with optional `user:pass` authentication.
    pub async fn start(protocol: Protocol, origin: SocketAddr, authenticated: bool) -> Self {
        assert!(origin.ip().is_loopback());
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
        let address = listener.local_addr().unwrap();
        let requests = Arc::new(Mutex::new(Vec::new()));
        let pending = requests.clone();
        let task = tokio::spawn(async move {
            let mut connections = JoinSet::new();
            loop {
                tokio::select! {
                    accepted = listener.accept() => {
                        let Ok((client, _)) = accepted else { break; };
                        connections.spawn(forward(client, protocol, origin, authenticated, pending.clone()));
                    }
                    completed = connections.join_next(), if !connections.is_empty() => {
                        assert!(completed.unwrap().is_ok());
                    }
                }
            }
        });
        Self {
            address,
            protocol,
            requests,
            task,
        }
    }

    /// URL with optional credentials supplied by a test client.
    pub fn url(&self, credentials: Option<&str>) -> String {
        let scheme = match self.protocol {
            Protocol::Socks5 => "socks5",
            Protocol::Http => "http",
        };
        let auth = credentials.map_or_else(String::new, |credentials| format!("{credentials}@"));
        format!("{scheme}://{auth}{}", self.address)
    }

    /// Requests the fixture forwarded through the tunnel.
    pub fn requests(&self) -> Vec<String> {
        self.requests.lock().unwrap().clone()
    }
}

impl Drop for TestProxy {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn forward(
    client: TcpStream,
    protocol: Protocol,
    origin: SocketAddr,
    authenticated: bool,
    requests: Arc<Mutex<Vec<String>>>,
) -> io::Result<()> {
    let mut client = BufReader::new(client);
    let accepted = match protocol {
        Protocol::Socks5 => socks5(&mut client, origin, authenticated).await?,
        Protocol::Http => http(&mut client, origin, authenticated).await?,
    };
    if accepted {
        let mut upstream = TcpStream::connect(origin).await?;
        let mut request = String::new();
        client.read_line(&mut request).await?;
        if !request.is_empty() {
            requests.lock().unwrap().push(request.trim_end().to_owned());
            upstream.write_all(request.as_bytes()).await?;
            tokio::io::copy_bidirectional(&mut client, &mut upstream).await?;
        }
    }
    Ok(())
}

async fn socks5(
    client: &mut BufReader<TcpStream>,
    origin: SocketAddr,
    auth: bool,
) -> io::Result<bool> {
    assert_eq!(client.read_u8().await?, 5);
    let methods = client.read_u8().await?;
    let mut offered = vec![0; usize::from(methods)];
    client.read_exact(&mut offered).await?;
    let method = if auth { 2 } else { 0 };
    if !offered.contains(&method) {
        client.write_all(&[5, 255]).await?;
        return Ok(false);
    }
    client.write_all(&[5, method]).await?;
    if auth {
        assert_eq!(client.read_u8().await?, 1);
        let mut user = vec![0; usize::from(client.read_u8().await?)];
        client.read_exact(&mut user).await?;
        let mut password = vec![0; usize::from(client.read_u8().await?)];
        client.read_exact(&mut password).await?;
        let allowed = user == b"user" && password == b"pass";
        client.write_all(&[1, u8::from(!allowed)]).await?;
        if !allowed {
            return Ok(false);
        }
    }
    let mut command = [0; 8];
    client.read_exact(&mut command).await?;
    assert_eq!(command[..4], [5, 1, 0, 1]);
    let destination = SocketAddr::from((
        Ipv4Addr::new(command[4], command[5], command[6], command[7]),
        client.read_u16().await?,
    ));
    assert_eq!(destination, origin);
    client.write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 0]).await?;
    Ok(true)
}

async fn http(
    client: &mut BufReader<TcpStream>,
    origin: SocketAddr,
    auth: bool,
) -> io::Result<bool> {
    let mut line = String::new();
    client.read_line(&mut line).await?;
    assert_eq!(line.trim_end(), format!("CONNECT {origin} HTTP/1.1"));
    let mut allowed = !auth;
    loop {
        line.clear();
        if client.read_line(&mut line).await? == 0 {
            return Ok(false);
        }
        if line == "\r\n" {
            break;
        }
        if let Some((name, value)) = line.trim_end().split_once(':') {
            allowed |= name.eq_ignore_ascii_case("Proxy-Authorization")
                && value.trim() == "Basic dXNlcjpwYXNz";
        }
    }
    let response = if allowed {
        b"HTTP/1.1 200 Connection Established\r\n\r\n".as_slice()
    } else {
        b"HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n".as_slice()
    };
    client.write_all(response).await?;
    Ok(allowed)
}
