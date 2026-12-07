use crate::{Error, Node, Result};
use kd_transport::tls;
use reqwest::Url;
use serde::{Deserialize, Serialize};
use std::time::Duration;

/// A one-use scoped link. Treat the URL/code as a credential until expiry.
#[derive(Clone, Serialize, Deserialize)]
pub struct GuestLink {
    /// Device selected by the issuer.
    pub device_id: String,
    /// Server authorization credential; host authentication/approval still applies.
    pub connect_code: String,
    /// Expiration timestamp returned by the server.
    pub expires_at: String,
    /// Scopes permitted by this code.
    pub scopes: Vec<String>,
    /// Share URL advertised by the server.
    pub guest_link: String,
}
/// Parsed guest connection parameters. This type deliberately has no Debug implementation.
pub struct GuestTarget {
    /// Server discovery URL.
    pub server: String,
    /// Target device.
    pub device_id: String,
    /// One-use code.
    pub connect_code: String,
}
impl GuestTarget {
    /// Parses a legacy client link without making a network request or consuming its credential.
    pub fn parse(link: &str) -> Result<Self> {
        let url =
            Url::parse(link).map_err(|_| Error::Configuration("invalid guest link".into()))?;
        Self::parse_url(url)
    }

    fn parse_url(url: Url) -> Result<Self> {
        if url.scheme() != "kubedesk" || url.host_str() != Some("guest") || url.fragment().is_some()
        {
            return Err(Error::Configuration("invalid guest link".into()));
        }
        let mut server = None;
        let mut id = None;
        let mut code = None;
        for (key, value) in url.query_pairs() {
            let target = match key.as_ref() {
                "server" => &mut server,
                "id" => &mut id,
                "code" => &mut code,
                _ => return Err(Error::Configuration("unknown guest link field".into())),
            };
            if target.replace(value.into_owned()).is_some() {
                return Err(Error::Configuration("duplicate guest link field".into()));
            }
        }
        let required = |value: Option<String>| {
            value
                .filter(|v| !v.is_empty())
                .ok_or_else(|| Error::Configuration("incomplete guest link".into()))
        };
        let target = Self {
            server: required(server)?,
            device_id: required(id)?,
            connect_code: required(code)?,
        };
        let server = Url::parse(&target.server)
            .map_err(|_| Error::Configuration("invalid guest server".into()))?;
        if !matches!(server.scheme(), "http" | "https")
            || server.host_str().is_none()
            || !server.username().is_empty()
            || server.password().is_some()
            || target.connect_code.len() > 128
        {
            return Err(Error::Configuration("invalid guest server or code".into()));
        }
        kd_proto::validate_device_id(&target.device_id)
            .map_err(|e| Error::Configuration(e.to_string()))?;
        Ok(target)
    }
}

/// A guest link before any network lookup. Both forms contain credentials.
pub enum GuestLinkTarget {
    /// An app link that includes the target device ID.
    Legacy(GuestTarget),
    /// A web link whose target device ID must be looked up on its server.
    Short {
        /// Server origin, including any non-default port.
        server: String,
        /// One-use code from the URL path.
        connect_code: String,
    },
}

impl GuestLinkTarget {
    /// Parses either guest link form without contacting its server.
    pub fn parse(link: &str) -> Result<Self> {
        let invalid = || Error::Configuration("invalid guest link".into());
        let url = Url::parse(link).map_err(|_| invalid())?;
        if url.scheme() == "kubedesk" {
            return GuestTarget::parse_url(url).map(Self::Legacy);
        }
        if !matches!(url.scheme(), "http" | "https")
            || url.host_str().is_none()
            || url.port() == Some(0)
            || !url.username().is_empty()
            || url.password().is_some()
            || url.query().is_some()
            || url.fragment().is_some()
        {
            return Err(invalid());
        }
        let code = url.path().strip_prefix("/g/").ok_or_else(invalid)?;
        if code.is_empty()
            || code.len() > 128
            || !code
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        {
            return Err(invalid());
        }
        Ok(Self::Short {
            server: url.origin().ascii_serialization(),
            connect_code: code.into(),
        })
    }

    /// Checks the link against the already configured discovery address.
    pub fn matches_server(&self, configured: &str) -> bool {
        let configured = configured.trim_end_matches('/');
        match self {
            Self::Legacy(target) => configured == target.server.trim_end_matches('/'),
            Self::Short { server, .. } => Url::parse(configured).is_ok_and(|url| {
                url.path() == "/"
                    && url.username().is_empty()
                    && url.password().is_none()
                    && url.query().is_none()
                    && url.fragment().is_none()
                    && url.origin().ascii_serialization() == *server
            }),
        }
    }
}

impl Node {
    /// Opens or reuses the authenticated control connection before a guest link lookup.
    pub async fn verify_guest_server(&self) -> Result<()> {
        self.server_control().await?;
        Ok(())
    }

    /// Issues a guest link using an authenticated owner/admin API token.
    pub async fn create_guest_link(
        &self,
        device_id: &str,
        token: &str,
        scopes: Vec<String>,
        ttl_seconds: u64,
    ) -> Result<GuestLink> {
        let server = self
            .server
            .as_ref()
            .ok_or_else(|| Error::Configuration("guest links need a configured server".into()))?;
        let proxy = self.proxy().cloned();
        let bound_api = if Url::parse(server).is_ok_and(|url| url.scheme() == "https")
            && let Some(key) = self.server_public_key()?
        {
            kd_rendezvous::discover_bound_api(server, proxy.as_ref(), key).await?
        } else {
            None
        };
        let (url, spki) = match bound_api {
            Some((mut api, spki)) => {
                api.set_path(&format!(
                    "{}/v1/integrations/sessions",
                    api.path().trim_end_matches('/')
                ));
                (api.to_string(), Some(spki))
            }
            None => (
                format!(
                    "{}/api/v1/integrations/sessions",
                    server.trim_end_matches('/')
                ),
                None,
            ),
        };
        let tls = tls::client_config(spki)?;
        let timeout = Duration::from_secs(10);
        let request = reqwest::Client::builder()
            .use_preconfigured_tls(tls.clone())
            .timeout(timeout)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| Error::Connection(e.to_string()))?
            .post(url)
            .bearer_auth(token)
            .json(&serde_json::json!({
                "device_id": device_id,
                "scopes": scopes,
                "ttl_seconds": ttl_seconds
            }));
        let mut task = tokio::task::JoinSet::new();
        task.spawn(async move {
            let response = if let Some(proxy) = proxy {
                let request = request
                    .build()
                    .map_err(|_| Error::Connection("invalid guest link request".into()))?;
                proxy
                    .send_http_with_tls(request, timeout, timeout, &[], Some(&tls))
                    .await?
            } else {
                request
                    .send()
                    .await
                    .map_err(|_| Error::Connection("guest link API request failed".into()))?
            };
            if !response.status().is_success() {
                return Err(Error::Connection(format!(
                    "guest link API status {}",
                    response.status()
                )));
            }
            response
                .json()
                .await
                .map_err(|_| Error::Connection("invalid guest link response".into()))
        });
        task.join_next()
            .await
            .expect("one guest link request task")
            .map_err(|_| Error::Connection("guest link request task failed".into()))?
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses_scoped_client_links_without_exposing_codes_in_debug() {
        let target = GuestTarget::parse(
            "kubedesk://guest?server=https%3A%2F%2Fexample.com&id=device-one&code=one-use",
        )
        .unwrap();
        assert_eq!(target.device_id, "device-one");
        assert_eq!(target.server, "https://example.com");
        assert!(
            GuestTarget::parse(
                "kubedesk://guest?server=file%3A%2F%2Fexample.com&id=device-one&code=x"
            )
            .is_err()
        );
        assert!(
            GuestTarget::parse(
                "kubedesk://guest?server=https%3A%2F%2Fexample.com&id=device-one&code=x&code=y"
            )
            .is_err()
        );
    }

    #[test]
    fn parses_short_links_with_their_origin_and_case_sensitive_code() {
        let link = GuestLinkTarget::parse("https://Example.com:8443/g/Ab-c_01").unwrap();
        assert!(link.matches_server("https://example.com:8443/"));
        assert!(!link.matches_server("http://example.com:8443"));
        assert!(!link.matches_server("https://example.com"));
        assert!(!link.matches_server("https://example.com:8443/other"));
        assert!(
            matches!(link, GuestLinkTarget::Short { server, connect_code }
            if server == "https://example.com:8443" && connect_code == "Ab-c_01")
        );
        let link = GuestLinkTarget::parse("https://[::1]/g/abc").unwrap();
        assert!(link.matches_server("https://[::1]:443"));
    }

    #[test]
    fn rejects_malformed_short_links() {
        for link in [
            "https://example.com/g/",
            "https://example.com/g/abc/more",
            "https://example.com/g/a%2Fb",
            "https://example.com/g/abc?extra=value",
            "https://example.com/g/abc#fragment",
            "https://user@example.com/g/abc",
            "https://example.com:0/g/abc",
            "ftp://example.com/g/abc",
        ] {
            assert!(GuestLinkTarget::parse(link).is_err(), "{link}");
        }
    }
}
