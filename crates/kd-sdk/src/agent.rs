use crate::{ConnectOptions, Error, KubeDesk, Permission, RemoteSession, Result};
use reqwest::{Method, Url};
use serde_json::{Value, json};
use zeroize::Zeroizing;

/// Account-scoped discovery and token-authorized connections for automation.
/// Bearer secrets are sent only to the configured API and never to the device.
pub struct AgentClient {
    desk: KubeDesk,
    api: crate::http_api::Api,
    token: Zeroizing<String>,
}
impl AgentClient {
    /// Uses HTTPS with system or server identity trust, or HTTP with all-local addresses.
    pub fn new(desk: KubeDesk, server: &str, token: String) -> Result<Self> {
        if token.is_empty() {
            return Err(Error::Connection("Empty agent token".into()));
        }
        Ok(Self {
            api: crate::http_api::Api::for_desk(server, &desk)?,
            desk,
            token: Zeroizing::new(token),
        })
    }
    async fn request(&self, path: &str, body: Option<Value>) -> Result<Value> {
        self.api
            .send(
                if body.is_some() {
                    Method::POST
                } else {
                    Method::GET
                },
                path,
                Some(self.token.as_str()),
                body.as_ref(),
            )
            .await
    }
    /// Lists all visible device pages, preserving the API's device objects.
    pub async fn list_devices(&self) -> Result<Value> {
        let mut items = Vec::new();
        let mut cursor = None::<String>;
        loop {
            let mut path = Url::parse("https://example.com/devices").expect("static URL");
            if let Some(cursor) = &cursor {
                path.query_pairs_mut().append_pair("cursor", cursor);
            }
            let relative = format!(
                "devices{}",
                path.query().map_or(String::new(), |q| format!("?{q}"))
            );
            let page = self.request(&relative, None).await?;
            items.extend(
                page["items"]
                    .as_array()
                    .ok_or_else(|| Error::Connection("invalid device page".into()))?
                    .iter()
                    .cloned(),
            );
            if items.len() > 10000 {
                return Err(Error::Connection("device inventory exceeds limit".into()));
            }
            let next = page["next_cursor"].as_str().map(String::from);
            if next.is_none() {
                break;
            }
            if next == cursor {
                return Err(Error::Connection(
                    "device pagination did not advance".into(),
                ));
            }
            cursor = next;
        }
        Ok(json!({"items":items,"next_cursor":null}))
    }
    /// Creates a short-lived single-use connection code, then uses the normal SDK session.
    pub async fn connect(&self, id: &str, password: Option<String>) -> Result<RemoteSession> {
        let authorization = self.request("integrations/sessions",Some(json!({"device_id":id,"scopes":["agent","view","input","file","tunnel","terminal"],"ttl_seconds":60}))).await?;
        let code = authorization["connect_code"]
            .as_str()
            .ok_or_else(|| Error::Connection("missing connection code".into()))?;
        self.desk
            .connect(
                id,
                ConnectOptions {
                    password,
                    connect_code: code.into(),
                    permissions: vec![
                        Permission::Agent,
                        Permission::View,
                        Permission::Input,
                        Permission::FileRead,
                        Permission::FileWrite,
                        Permission::Tunnel,
                        Permission::Terminal,
                    ]
                    .into_iter()
                    .filter(|permission| crate::available_permissions().contains(permission))
                    .collect(),
                    ..Default::default()
                },
            )
            .await
    }
}
