//! Single-account HTTP client with rotating, user-private refresh credentials.

use std::{
    path::Path,
    sync::Arc,
    time::{Duration, Instant},
};

use reqwest::Method;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};
use tokio::sync::{Mutex, watch};
use zeroize::Zeroizing;

use crate::{
    Error, Result,
    http_api::{Api, segment},
    token_store::{Credentials, TokenStore},
};

mod device_claim;
pub use device_claim::DeviceClaimResult;

/// Current account identity; no credentials are included.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
pub struct AccountUser {
    /// Server-issued user identifier.
    pub id: String,
    /// Login name.
    pub username: String,
    /// Printable account name.
    pub display_name: String,
    /// Server role, `admin` or `user`.
    pub role: String,
    /// Whether two-step verification is enabled.
    #[serde(default)]
    pub totp_enabled: bool,
    /// Whether the server trusts the current account session for administrator QR decisions.
    #[serde(default)]
    pub admin_trusted: bool,
}

/// Credentials for enrolling an authenticator for the current account.
#[derive(Deserialize, Serialize)]
pub struct AccountTotpSetup {
    /// Base32 key to enter manually in the authenticator.
    pub secret: String,
    /// Provisioning URI to present as a QR code.
    pub otpauth_url: String,
    /// Additional fields supplied by the server.
    #[serde(flatten)]
    pub extra: serde_json::Map<String, Value>,
}

/// One-time image verification challenge for password sign-in.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AccountCaptcha {
    /// Identifier to submit with the answer.
    pub captcha_id: String,
    /// Image bytes encoded as standard base64.
    pub image_base64: String,
    /// MIME type of the decoded image.
    pub content_type: String,
    /// Challenge deadline in RFC 3339.
    pub expires_at: String,
}

/// Answer to an image verification challenge.
pub struct CaptchaAnswer<'a> {
    /// Challenge identifier.
    pub id: &'a str,
    /// Characters read from the image.
    pub answer: &'a str,
}

/// A recent sign-in event for the current account.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AccountLoginRecord {
    /// Event identifier.
    pub id: String,
    /// Event time in RFC 3339.
    pub at: String,
    /// Login name associated with the event.
    pub username: Option<String>,
    /// Effective source address, when available.
    pub ip: Option<String>,
    /// Original client User-Agent, when available.
    pub user_agent: Option<String>,
    /// Authentication method, such as `password`, `totp`, `qr`, `refresh` or `external`.
    pub method: String,
    /// Stable event result.
    pub result: String,
    /// Stable reason code, when supplied.
    pub reason: Option<String>,
}

/// Account-authenticated status and requester details for an administrator QR login.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct WebLoginDetails {
    /// Current request status.
    pub status: String,
    /// Whether the server identified a pending administrator request.
    #[serde(default)]
    pub admin: bool,
    /// Requester's IP address, when available.
    pub client_ip: Option<String>,
    /// Requester's browser User-Agent, when available.
    pub user_agent: Option<String>,
    /// Request deadline in RFC 3339, when available.
    pub expires_at: Option<String>,
}

/// A short-lived QR challenge issued to this account client for sign-in.
#[derive(Deserialize, Serialize)]
pub struct AccountQrChallenge {
    /// Identifier to poll from the client that created the challenge.
    pub qr_id: String,
    /// Payload for the interface to encode in a QR image.
    pub qr_payload: String,
    /// Expiration in RFC 3339.
    pub expires_at: String,
}

/// A device visible under the server's ownership policy.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AccountDevice {
    /// Registered device identifier.
    pub id: String,
    /// Device-supplied name.
    pub name: String,
    /// Account's optional display alias.
    pub alias: Option<String>,
    /// Operating system name.
    pub platform: String,
    /// Current server presence.
    pub online: bool,
    /// Last observed time in RFC 3339.
    pub last_seen_at: Option<String>,
    /// Account-assigned labels.
    pub tags: Vec<String>,
    /// Account that owns this device, if assigned.
    pub owner: Option<AccountDeviceOwner>,
}

/// Owner of an account device.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AccountDeviceOwner {
    /// Server-issued account identifier.
    pub id: String,
}
/// An owned or shared address book.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AddressBook {
    /// Server identifier.
    pub id: String,
    /// Printable name.
    pub name: String,
    /// Users allowed to read this book.
    pub shared_with: Vec<String>,
}
/// Address-book metadata. Passwords are never accepted or retained.
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct AddressBookEntry {
    /// Server identifier.
    pub id: String,
    /// Connection target.
    pub device_id: String,
    /// Printable alias.
    pub alias: String,
    /// Entry labels.
    pub tags: Vec<String>,
    /// Optional user notes, represented as an empty string when absent.
    pub note: String,
    /// Server presence for a visible device, or absent when no status is available.
    #[serde(default)]
    pub online: Option<bool>,
    /// Operating system of a visible device, when recognized.
    #[serde(default)]
    pub platform: Option<String>,
    /// Reported name of a visible device, when available.
    #[serde(default)]
    pub device_name: Option<String>,
}
/// Editable entry metadata, without passwords.
#[derive(Default, Serialize)]
pub struct EntryInput {
    /// Target device identifier.
    pub device_id: String,
    /// Printable alias.
    pub alias: String,
    /// Entry labels.
    pub tags: Vec<String>,
    /// User notes.
    pub note: String,
}
/// Only supplied fields change; an empty string clears alias or note.
#[derive(Default, Serialize)]
pub struct EntryUpdate {
    /// Optional replacement target.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub device_id: Option<String>,
    /// Optional replacement alias.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub alias: Option<String>,
    /// Optional replacement labels.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tags: Option<Vec<String>>,
    /// Optional replacement notes.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
}
struct Tokens {
    access: Zeroizing<String>,
    refresh: Zeroizing<String>,
    expires: Instant,
}
struct State {
    access: Zeroizing<String>,
    refresh: Option<Zeroizing<String>>,
    expires: Instant,
    pending_claim: Option<String>,
    qr_id: Option<Zeroizing<String>>,
}
struct Inner {
    api: Api,
    store: TokenStore,
    state: Mutex<State>,
    user: watch::Sender<Option<AccountUser>>,
}
/// One account on one configured server. Clones share refresh serialization.
/// Access tokens and QR challenges stay in memory.
#[derive(Clone)]
pub struct AccountClient(Arc<Inner>);
impl AccountClient {
    /// Opens credentials bound to this server; call `restore` to validate them.
    pub fn new(server: &str, data_dir: impl AsRef<Path>) -> Result<Self> {
        Self::with_proxy(server, data_dir, None)
    }

    /// Opens this server's credentials with an explicit proxy for API requests.
    pub fn with_proxy(
        server: &str,
        data_dir: impl AsRef<Path>,
        proxy: Option<&crate::ProxyConfig>,
    ) -> Result<Self> {
        Self::open(Api::new(server, proxy)?, data_dir)
    }

    /// Opens this server's credentials using the client's proxy and existing server pin.
    pub fn for_desk(
        server: &str,
        data_dir: impl AsRef<Path>,
        desk: &crate::KubeDesk,
    ) -> Result<Self> {
        Self::open(Api::for_desk(server, desk)?, data_dir)
    }

    fn open(api: Api, data_dir: impl AsRef<Path>) -> Result<Self> {
        let store = TokenStore::new(data_dir.as_ref());
        let (refresh, pending_claim) = match store.read(api.endpoint.as_str())? {
            Some(Credentials {
                refresh,
                pending_claim,
            }) => (Some(refresh), pending_claim),
            None => (None, None),
        };
        Ok(Self(Arc::new(Inner {
            api,
            store,
            state: Mutex::new(State {
                access: Zeroizing::new(String::new()),
                refresh,
                expires: Instant::now(),
                pending_claim,
                qr_id: None,
            }),
            user: watch::channel(None).0,
        })))
    }
    /// Returns the configured API endpoint, for context comparisons.
    pub fn endpoint(&self) -> &str {
        self.0.api.endpoint.as_str()
    }
    /// Last server-validated account identity.
    pub fn current_user(&self) -> Option<AccountUser> {
        self.0.user.borrow().clone()
    }
    /// Account changes, including invalidated credentials and logout.
    pub fn user_changes(&self) -> watch::Receiver<Option<AccountUser>> {
        self.0.user.subscribe()
    }
    /// Restores the previous account, or returns None for missing/revoked credentials.
    /// Transient transport errors retain the refresh token for a later retry.
    pub async fn restore(&self) -> Result<Option<AccountUser>> {
        match self.me().await {
            Ok(user) => Ok(Some(user)),
            Err(Error::NotSignedIn) => Ok(None),
            Err(error) => Err(error),
        }
    }
    /// Signs in using a password and optional TOTP code.
    pub async fn sign_in(
        &self,
        username: &str,
        password: &str,
        totp: Option<&str>,
    ) -> Result<AccountUser> {
        self.sign_in_with_captcha(username, password, totp, None)
            .await
    }

    /// Signs in with an optional CAPTCHA answer. `captcha_required` means fetch a new challenge.
    pub async fn sign_in_with_captcha(
        &self,
        username: &str,
        password: &str,
        totp: Option<&str>,
        captcha: Option<CaptchaAnswer<'_>>,
    ) -> Result<AccountUser> {
        let mut state = self.0.state.lock().await;
        let mut body = json!({"username":username,"password":password});
        if let Some(totp) = totp {
            body["totp"] = json!(totp);
        }
        if let Some(captcha) = captcha {
            body["captcha_id"] = json!(captcha.id);
            body["captcha_answer"] = json!(captcha.answer);
        }
        let response = self
            .0
            .api
            .send(Method::POST, "auth/login", None, Some(&body))
            .await;
        wipe(&mut body, "password");
        wipe(&mut body, "totp");
        wipe(&mut body, "captcha_answer");
        let tokens = tokens(&mut response?)?;
        self.finish_sign_in(&mut state, tokens).await
    }

    /// Creates a standard QR sign-in challenge for this client.
    pub async fn start_qr_sign_in(&self) -> Result<AccountQrChallenge> {
        let mut state = self.0.state.lock().await;
        let challenge: AccountQrChallenge = decode(
            self.0
                .api
                .send(Method::POST, "auth/qr/start", None, None)
                .await?,
        )?;
        state.qr_id = Some(Zeroizing::new(challenge.qr_id.clone()));
        Ok(challenge)
    }

    /// Completes the current QR sign-in when approved, or returns None while it is pending.
    pub async fn poll_qr_sign_in(&self, id: &str) -> Result<Option<AccountUser>> {
        let mut state = self.0.state.lock().await;
        if state.qr_id.as_deref().is_none_or(|active| active != id) {
            return Err(qr_expired());
        }
        let path = format!("auth/qr/{}", segment(id)?);
        let mut response = self.0.api.send(Method::GET, &path, None, None).await?;
        match response["status"].as_str() {
            Some("pending") => Ok(None),
            Some("expired") => {
                state.qr_id = None;
                Err(qr_expired())
            }
            Some("approved") => {
                state.qr_id = None;
                let tokens = tokens(&mut response["tokens"])?;
                self.finish_sign_in(&mut state, tokens).await.map(Some)
            }
            _ => Err(invalid_response()),
        }
    }

    async fn finish_sign_in(&self, state: &mut State, tokens: Tokens) -> Result<AccountUser> {
        // The identity endpoint reports the trust of the newly issued session.
        let user: AccountUser = match self
            .0
            .api
            .send(Method::GET, "auth/me", Some(&tokens.access), None)
            .await
            .and_then(decode)
        {
            Ok(user) => user,
            Err(error) => {
                let _ = self.revoke_refresh(&tokens.access, &tokens.refresh).await;
                return Err(error);
            }
        };
        // Replacing the one account also revokes its previous refresh credential.
        if let Some(refresh) = &state.refresh {
            let _ = self.revoke_refresh(&state.access, refresh).await;
        }
        state.pending_claim = None;
        state.qr_id = None;
        self.install(state, tokens)?;
        self.0.user.send_replace(Some(user.clone()));
        Ok(user)
    }

    /// Fetches a fresh challenge for password sign-in without requiring a session.
    pub async fn login_captcha(&self) -> Result<AccountCaptcha> {
        decode(
            self.0
                .api
                .send(Method::GET, "auth/captcha", None, None)
                .await?,
        )
    }

    /// Returns the current account's newest sign-in events, up to the requested limit.
    pub async fn recent_logins(&self, limit: Option<u32>) -> Result<Vec<AccountLoginRecord>> {
        #[derive(Deserialize)]
        struct History {
            items: Vec<AccountLoginRecord>,
        }
        let path = limit.map_or_else(
            || "auth/login-history".to_owned(),
            |limit| format!("auth/login-history?limit={limit}"),
        );
        let history: History = self.request(Method::GET, &path, None).await?;
        Ok(history.items)
    }

    /// Starts two-step enrollment for the signed-in account.
    pub async fn totp_setup(&self) -> Result<AccountTotpSetup> {
        self.request(Method::POST, "auth/totp/setup", None).await
    }

    /// Confirms enrollment and publishes the updated account identity.
    /// An untrusted session needs a fresh sign-in with TOTP to become trusted.
    pub async fn totp_enable(&self, code: &str) -> Result<AccountUser> {
        self.set_totp(code, true).await
    }

    /// Disables two-step verification with a fresh code from the enrolled authenticator.
    pub async fn totp_disable(&self, code: &str) -> Result<AccountUser> {
        self.set_totp(code, false).await
    }

    async fn set_totp(&self, code: &str, enabled: bool) -> Result<AccountUser> {
        let path = if enabled {
            "auth/totp/enable"
        } else {
            "auth/totp/disable"
        };
        let mut state = self.0.state.lock().await;
        let mut body = json!({"code":code});
        let response = self
            .request_locked(&mut state, Method::POST, path, Some(&body))
            .await;
        wipe(&mut body, "code");
        response?;
        let mut user = self.current_user().ok_or(Error::NotSignedIn)?;
        user.totp_enabled = enabled;
        self.0.user.send_replace(Some(user.clone()));
        Ok(user)
    }

    /// Rotates the refresh token explicitly and revalidates the account identity.
    pub async fn refresh(&self) -> Result<AccountUser> {
        let mut state = self.0.state.lock().await;
        self.refresh_locked(&mut state).await?;
        self.me_locked(&mut state).await
    }
    /// Revokes the current refresh credential and always forgets local credentials.
    /// A network failure is reported even though the local account is cleared.
    pub async fn sign_out(&self) -> Result<()> {
        let mut state = self.0.state.lock().await;
        let result = async {
            if state.refresh.is_none() {
                return Ok(());
            }
            self.ensure_access(&mut state).await?;
            let mut retried = false;
            loop {
                let refresh = state.refresh.as_ref().ok_or(Error::NotSignedIn)?;
                let result = self.revoke_refresh(&state.access, refresh).await;
                if matches!(result, Err(Error::Api { status: 401, .. })) && !retried {
                    retried = true;
                    self.refresh_locked(&mut state).await?;
                    continue;
                }
                break result;
            }
        }
        .await;
        let clear = self.clear(&mut state);
        clear?;
        match result {
            Err(Error::NotSignedIn) => Ok(()),
            value => value,
        }
    }
    async fn revoke_refresh(&self, access: &str, refresh: &str) -> Result<()> {
        let mut body = json!({"refresh_token":refresh});
        let result = self
            .0
            .api
            .send(Method::POST, "auth/logout", Some(access), Some(&body))
            .await;
        wipe(&mut body, "refresh_token");
        result.map(|_| ())
    }
    /// Fetches the current server identity, refreshing access when necessary.
    pub async fn me(&self) -> Result<AccountUser> {
        let mut state = self.0.state.lock().await;
        self.me_locked(&mut state).await
    }
    async fn me_locked(&self, state: &mut State) -> Result<AccountUser> {
        let user: AccountUser = decode(
            self.request_locked(state, Method::GET, "auth/me", None)
                .await?,
        )?;
        self.0.user.send_replace(Some(user.clone()));
        Ok(user)
    }
    fn install(&self, state: &mut State, tokens: Tokens) -> Result<()> {
        if let Err(error) = self.0.store.write(
            self.endpoint(),
            &tokens.refresh,
            state.pending_claim.as_deref(),
        ) {
            let _ = self.clear(state);
            return Err(error);
        }
        state.access = tokens.access;
        state.refresh = Some(tokens.refresh);
        state.expires = tokens.expires;
        Ok(())
    }
    fn clear(&self, state: &mut State) -> Result<()> {
        state.access = Zeroizing::new(String::new());
        state.refresh = None;
        state.pending_claim = None;
        state.qr_id = None;
        self.0.user.send_replace(None);
        self.0.store.clear(self.endpoint())
    }
    async fn refresh_locked(&self, state: &mut State) -> Result<()> {
        let refresh = state.refresh.as_ref().ok_or(Error::NotSignedIn)?;
        let mut body = json!({"refresh_token":refresh.as_str()});
        let result = self
            .0
            .api
            .send(Method::POST, "auth/refresh", None, Some(&body))
            .await;
        wipe(&mut body, "refresh_token");
        match result {
            Ok(mut value) => self.install(state, tokens(&mut value)?),
            Err(Error::Api { status: 401, .. }) => {
                self.clear(state)?;
                Err(Error::NotSignedIn)
            }
            Err(error) => Err(error),
        }
    }
    async fn ensure_access(&self, state: &mut State) -> Result<()> {
        if state.access.is_empty() || state.expires <= Instant::now() + Duration::from_secs(30) {
            self.refresh_locked(state).await?;
        }
        if self.current_user().is_none() {
            let response = self
                .0
                .api
                .send(Method::GET, "auth/me", Some(&state.access), None)
                .await;
            let user = match response {
                Ok(value) => decode(value)?,
                Err(Error::Api { status: 401, .. }) => {
                    self.clear(state)?;
                    return Err(Error::NotSignedIn);
                }
                Err(error) => return Err(error),
            };
            self.0.user.send_replace(Some(user));
        }
        Ok(())
    }
    async fn request_locked(
        &self,
        state: &mut State,
        method: Method,
        path: &str,
        body: Option<&Value>,
    ) -> Result<Value> {
        self.ensure_access(state).await?;
        let result = self
            .0
            .api
            .send(method.clone(), path, Some(&state.access), body)
            .await;
        if !access_rejected(&result) {
            return result;
        }
        self.refresh_locked(state).await?;
        let result = self
            .0
            .api
            .send(method, path, Some(&state.access), body)
            .await;
        if access_rejected(&result) {
            self.clear(state)?;
            return Err(Error::NotSignedIn);
        }
        result
    }
    async fn request<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<Value>,
    ) -> Result<T> {
        let mut state = self.0.state.lock().await;
        decode(
            self.request_locked(&mut state, method, path, body.as_ref())
                .await?,
        )
    }
    async fn list<T: DeserializeOwned>(&self, path: &str) -> Result<Vec<T>> {
        let mut state = self.0.state.lock().await;
        let mut items = Vec::new();
        let mut cursor = None::<String>;
        let mut seen = std::collections::HashSet::new();
        loop {
            let mut url = self
                .0
                .api
                .endpoint
                .join(path)
                .map_err(|_| invalid_response())?;
            url.query_pairs_mut().append_pair("limit", "100");
            if let Some(cursor) = &cursor {
                url.query_pairs_mut().append_pair("cursor", cursor);
            }
            let relative = format!("{path}?{}", url.query().expect("limit query"));
            let mut value = self
                .request_locked(&mut state, Method::GET, &relative, None)
                .await?;
            let page: Vec<T> = decode(value.get_mut("items").ok_or_else(invalid_response)?.take())?;
            items.extend(page);
            if items.len() > 10000 {
                return Err(invalid_response());
            }
            cursor = value["next_cursor"].as_str().map(String::from);
            let Some(next) = &cursor else {
                return Ok(items);
            };
            if !seen.insert(next.clone()) || seen.len() > 10000 {
                return Err(invalid_response());
            }
        }
    }
    /// Lists all device pages visible to this account; server ownership rules apply.
    pub async fn devices(&self) -> Result<Vec<AccountDevice>> {
        self.list("devices").await
    }
    /// Lists owned and shared address books.
    pub async fn address_books(&self) -> Result<Vec<AddressBook>> {
        self.list("address-books").await
    }
    /// Reads one visible address book (the API exposes lookup through its list).
    pub async fn address_book(&self, id: &str) -> Result<AddressBook> {
        self.address_books()
            .await?
            .into_iter()
            .find(|book| book.id == id)
            .ok_or(Error::NotFound)
    }
    /// Creates a private address book.
    pub async fn create_address_book(&self, name: &str) -> Result<AddressBook> {
        self.request(Method::POST, "address-books", Some(json!({"name":name})))
            .await
    }
    /// Renames an address book without changing shares.
    pub async fn update_address_book(&self, id: &str, name: &str) -> Result<AddressBook> {
        self.request(
            Method::PATCH,
            &format!("address-books/{}", segment(id)?),
            Some(json!({"name":name})),
        )
        .await
    }
    /// Deletes an owned address book and its entries.
    pub async fn delete_address_book(&self, id: &str) -> Result<()> {
        self.request(
            Method::DELETE,
            &format!("address-books/{}", segment(id)?),
            None,
        )
        .await
    }
    /// Lists all entries of a visible book.
    pub async fn entries(&self, book: &str) -> Result<Vec<AddressBookEntry>> {
        self.list(&format!("address-books/{}/entries", segment(book)?))
            .await
    }
    /// Reads one entry from the book's visible list.
    pub async fn entry(&self, book: &str, id: &str) -> Result<AddressBookEntry> {
        self.entries(book)
            .await?
            .into_iter()
            .find(|entry| entry.id == id)
            .ok_or(Error::NotFound)
    }
    /// Adds password-free connection metadata.
    pub async fn add_entry(&self, book: &str, entry: EntryInput) -> Result<AddressBookEntry> {
        self.request(
            Method::POST,
            &format!("address-books/{}/entries", segment(book)?),
            Some(json!(entry)),
        )
        .await
    }
    /// Changes only the supplied entry fields.
    pub async fn update_entry(
        &self,
        book: &str,
        id: &str,
        entry: EntryUpdate,
    ) -> Result<AddressBookEntry> {
        self.request(
            Method::PATCH,
            &format!("address-books/{}/entries/{}", segment(book)?, segment(id)?),
            Some(json!(entry)),
        )
        .await
    }
    /// Removes one entry from an owned book.
    pub async fn remove_entry(&self, book: &str, id: &str) -> Result<()> {
        self.request(
            Method::DELETE,
            &format!("address-books/{}/entries/{}", segment(book)?, segment(id)?),
            None,
        )
        .await
    }
    /// Checks a QR login without forwarding any issued tokens to the caller.
    pub async fn web_login_pending(&self, id: &str) -> Result<bool> {
        let value = self.web_login_status(id, false).await?;
        Ok(value["status"] == "pending")
    }
    /// Reads an administrator QR request with the current rotating account session.
    pub async fn web_login_details(&self, id: &str) -> Result<WebLoginDetails> {
        decode(self.web_login_status(id, true).await?)
    }
    async fn web_login_status(&self, id: &str, authenticated: bool) -> Result<Value> {
        let path = format!("auth/qr/{}", segment(id)?);
        let mut value = if authenticated {
            let mut state = self.0.state.lock().await;
            self.request_locked(&mut state, Method::GET, &path, None)
                .await?
        } else {
            self.0.api.send(Method::GET, &path, None, None).await?
        };
        if let Some(tokens) = value.get_mut("tokens") {
            wipe(tokens, "access_token");
            wipe(tokens, "refresh_token");
        }
        Ok(value)
    }
    /// Approves or rejects one web login with the current rotating account session.
    pub async fn answer_web_login(&self, id: &str, approve: bool) -> Result<()> {
        self.request(
            Method::POST,
            &format!("auth/qr/{}/approve", segment(id)?),
            Some(json!({"approve":approve})),
        )
        .await
    }
    /// Issues a guest link with this account's current access token.
    #[cfg(feature = "assist")]
    pub async fn create_guest_link(
        &self,
        device_id: &str,
        scopes: Vec<String>,
        ttl_seconds: u64,
    ) -> Result<crate::GuestLink> {
        self.request(
            Method::POST,
            "integrations/sessions",
            Some(json!({"device_id":device_id,"scopes":scopes,"ttl_seconds":ttl_seconds})),
        )
        .await
    }
}
fn qr_expired() -> Error {
    Error::Api {
        status: 410,
        code: "qr_expired".into(),
        retry_after: None,
    }
}
fn access_rejected(result: &Result<Value>) -> bool {
    matches!(
        result,
        Err(Error::Api { status: 401, code, .. })
            if matches!(code.as_str(), "unauthenticated" | "http_error")
    )
}
fn decode<T: DeserializeOwned>(value: Value) -> Result<T> {
    serde_json::from_value(value).map_err(|_| invalid_response())
}
fn invalid_response() -> Error {
    Error::Connection("Invalid account API response".into())
}
fn wipe(value: &mut Value, key: &str) {
    if let Some(Value::String(secret)) = value.get_mut(key) {
        zeroize::Zeroize::zeroize(secret);
    }
}
fn tokens(value: &mut Value) -> Result<Tokens> {
    let take = |value: &mut Value, key: &str| -> Result<Zeroizing<String>> {
        match value.get_mut(key).ok_or_else(invalid_response)?.take() {
            Value::String(secret) if !secret.is_empty() && secret.len() <= 16384 => {
                Ok(Zeroizing::new(secret))
            }
            _ => Err(invalid_response()),
        }
    };
    let access = take(value, "access_token")?;
    let refresh = take(value, "refresh_token")?;
    let seconds = value["expires_in"]
        .as_u64()
        .filter(|seconds| (1..=86400).contains(seconds))
        .ok_or_else(invalid_response)?;
    Ok(Tokens {
        access,
        refresh,
        expires: Instant::now() + Duration::from_secs(seconds),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_identity_without_session_trust_defaults_to_untrusted() {
        let user: AccountUser = decode(json!({
            "id":"example-user",
            "username":"admin",
            "display_name":"Administrator",
            "role":"admin",
            "totp_enabled":false
        }))
        .unwrap();
        assert!(!user.admin_trusted);
    }

    #[test]
    fn totp_setup_preserves_additional_server_fields() {
        let response = json!({
            "secret":"JBSWY3DPEHPK3PXP",
            "otpauth_url":"otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP",
            "expires_in":600
        });
        let setup: AccountTotpSetup = decode(response.clone()).unwrap();
        assert_eq!(setup.extra["expires_in"], 600);
        assert_eq!(json!(setup), response);
    }

    #[test]
    fn malformed_token_documents_return_errors_without_panicking() {
        for mut value in [
            json!([]),
            json!(false),
            Value::Null,
            json!({"access_token":42}),
            json!({"access_token":"example","refresh_token":[]}),
        ] {
            assert!(tokens(&mut value).is_err());
        }
    }

    #[tokio::test]
    async fn expired_access_refreshes_for_concurrent_calls_and_offline_logout_forgets_secrets() {
        let root = tempfile::tempdir().unwrap();
        let config = kd_server::Config {
            data_dir: root.path().join("server"),
            http_listen: "127.0.0.1:0".parse().unwrap(),
            quic_listen: Some("127.0.0.1:0".parse().unwrap()),
            public_url: "http://127.0.0.1:0".into(),
            ..Default::default()
        };
        kd_server::create_admin(&config, "admin".into(), "account-test-password".into())
            .await
            .unwrap();
        let server = kd_server::start(config).await.unwrap();
        // Resolving localhost exercises the real DNS validation and address pinning.
        let account = AccountClient::new(
            &format!("http://localhost:{}", server.http_addr.port()),
            root.path().join("client"),
        )
        .unwrap();
        account
            .sign_in("admin", "account-test-password", None)
            .await
            .unwrap();
        let before = {
            let mut state = account.0.state.lock().await;
            state.expires = Instant::now();
            state.refresh.as_ref().unwrap().clone()
        };
        let (first, devices, second) = tokio::join!(account.me(), account.devices(), account.me());
        assert_eq!(first.unwrap(), second.unwrap());
        assert!(devices.unwrap().is_empty());
        assert!(
            account
                .0
                .state
                .lock()
                .await
                .refresh
                .as_ref()
                .unwrap()
                .as_str()
                != before.as_str()
        );
        account.0.state.lock().await.access = Zeroizing::new("invalid-access".into());
        account.sign_out().await.unwrap();
        assert!(account.current_user().is_none());
        account
            .sign_in("admin", "account-test-password", None)
            .await
            .unwrap();
        server.shutdown().await.unwrap();
        assert!(account.sign_out().await.is_err());
        assert!(account.current_user().is_none());
        assert!(!root.path().join("client/account.json").exists());
    }
}
