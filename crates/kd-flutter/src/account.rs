use kd_sdk::{
    Error, KubeDesk,
    account::{AccountClient, CaptchaAnswer, DeviceClaimResult, EntryInput, EntryUpdate},
};
use serde::Deserialize;
use serde_json::{Value, json};
use zeroize::Zeroizing;

use crate::api::BridgeError;

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct AccountRequest {
    pub kind: String,
    pub server: String,
    pub username: String,
    pub user_id: String,
    pub password: String,
    pub totp: Option<String>,
    pub captcha_id: Option<String>,
    pub captcha_answer: Option<String>,
    pub limit: Option<u32>,
    pub code: String,
    pub name: String,
    pub book_id: String,
    pub entry_id: String,
    pub device_id: String,
    pub alias: Option<String>,
    pub tags: Option<Vec<String>>,
    pub note: Option<String>,
    pub approve: bool,
    pub authenticated: bool,
    pub scopes: Vec<String>,
    pub ttl_seconds: u64,
}
pub(crate) fn request(payload: &str) -> Result<AccountRequest, BridgeError> {
    if payload.len() > 16384 {
        return Err(BridgeError::new(
            "invalid_argument",
            "Account request too large",
        ));
    }
    serde_json::from_str(payload)
        .map_err(|_| BridgeError::new("invalid_argument", "Invalid account request"))
}
pub(crate) async fn call(
    account: AccountClient,
    request: AccountRequest,
    claim: ClaimTarget,
) -> Result<String, BridgeError> {
    let value = match request.kind.as_str() {
        "restore" => json!(account.restore().await?),
        "sign_in" => json!(
            account
                .sign_in_with_captcha(
                    &request.username,
                    &request.password,
                    request.totp.as_deref(),
                    request
                        .captcha_id
                        .as_deref()
                        .zip(request.captcha_answer.as_deref())
                        .map(|(id, answer)| CaptchaAnswer { id, answer })
                )
                .await?
        ),
        "qr_sign_in_start" => json!(account.start_qr_sign_in().await?),
        "qr_sign_in_poll" => json!(account.poll_qr_sign_in(&request.entry_id).await?),
        "login_captcha" => json!(account.login_captcha().await?),
        "recent_logins" => json!(account.recent_logins(request.limit).await?),
        "totp_setup" => json!(account.totp_setup().await?),
        "totp_enable" => json!(account.totp_enable(&Zeroizing::new(request.code)).await?),
        "totp_disable" => json!(account.totp_disable(&Zeroizing::new(request.code)).await?),
        "sign_out" => {
            account.sign_out().await?;
            Value::Null
        }
        "me" => json!(account.me().await?),
        "devices" => Value::Array(
            account
                .devices()
                .await?
                .into_iter()
                .map(|device| {
                    let local = claim.id.as_deref() == Some(device.id.as_str());
                    let mut item = json!(device);
                    item["is_local"] = json!(local);
                    item
                })
                .collect(),
        ),
        "claim_this_device" => json!(claim.run(&account, &request.user_id, false).await?),
        "device_release" => {
            let local = claim.id.as_deref() == Some(request.device_id.as_str());
            account.release_device(&request.device_id, local).await?;
            Value::Null
        }
        "books" => json!(account.address_books().await?),
        "book_create" => json!(account.create_address_book(&request.name).await?),
        "book_delete" => {
            account.delete_address_book(&request.book_id).await?;
            Value::Null
        }
        "entries" => json!(account.entries(&request.book_id).await?),
        "entry_add" => json!(
            account
                .add_entry(
                    &request.book_id,
                    EntryInput {
                        device_id: request.device_id,
                        alias: request.alias.unwrap_or_default(),
                        tags: request.tags.unwrap_or_default(),
                        note: request.note.unwrap_or_default(),
                    }
                )
                .await?
        ),
        "entry_update" => json!(
            account
                .update_entry(
                    &request.book_id,
                    &request.entry_id,
                    EntryUpdate {
                        alias: request.alias,
                        tags: request.tags,
                        note: request.note,
                        ..Default::default()
                    }
                )
                .await?
        ),
        "entry_remove" => {
            account
                .remove_entry(&request.book_id, &request.entry_id)
                .await?;
            Value::Null
        }
        "qr_share" => json!(
            account
                .create_guest_link(&request.device_id, request.scopes, request.ttl_seconds)
                .await?
        ),
        "web_login_status" if request.authenticated => {
            json!(account.web_login_details(&request.entry_id).await?)
        }
        "web_login_status" => {
            json!({"status":if account.web_login_pending(&request.entry_id).await? {"pending"} else {"expired"}})
        }
        "web_login" => {
            account
                .answer_web_login(&request.entry_id, request.approve)
                .await?;
            Value::Null
        }
        _ => {
            return Err(BridgeError::new(
                "invalid_argument",
                "Unknown account operation",
            ));
        }
    };
    Ok(value.to_string())
}

pub(crate) enum ClaimPublisher {
    App(KubeDesk),
    Service(kd_agent::control_client::Client),
}

pub(crate) struct ClaimTarget {
    pub id: Option<String>,
    pub online: bool,
    pub publisher: Result<ClaimPublisher, DeviceClaimResult>,
}

impl ClaimTarget {
    pub fn unavailable(result: DeviceClaimResult) -> Self {
        Self {
            id: None,
            online: false,
            publisher: Err(result),
        }
    }

    pub fn online_id(&self) -> Option<&str> {
        (self.online && self.publisher.is_ok())
            .then_some(self.id.as_deref())
            .flatten()
    }

    pub async fn run(
        &self,
        account: &AccountClient,
        user_id: &str,
        pending_only: bool,
    ) -> Result<Option<DeviceClaimResult>, BridgeError> {
        let publisher = match &self.publisher {
            Ok(publisher) => publisher,
            Err(result) => {
                if account.current_user().is_none_or(|user| user.id != user_id) {
                    return Err(Error::NotSignedIn.into());
                }
                return Ok(Some(*result));
            }
        };
        let id = self.online_id();
        let result = account
            .claim_device(user_id, id, pending_only, || {
                publisher.publish(id.expect("registered claim target"))
            })
            .await;
        match result {
            Err(Error::Unsupported(_)) => Ok(Some(DeviceClaimResult::Unsupported)),
            Err(Error::Settings {
                code: "service_unavailable",
                ..
            }) => Ok(Some(DeviceClaimResult::ServiceUnavailable)),
            result => Ok(result?),
        }
    }
}

impl ClaimPublisher {
    async fn publish(&self, id: &str) -> Result<Zeroizing<String>, Error> {
        match self {
            Self::App(desk) => Ok(desk.core_node().publish_device_claim_code(id).await?),
            Self::Service(client) => {
                use kd_agent::control_protocol::Command;
                let response = client
                    .call(Command::PublishClaimCode {
                        device_id: id.into(),
                    })
                    .await
                    .map_err(|error| match error.code.as_str() {
                        "unsupported" => Error::Unsupported("service device claim"),
                        "server_unavailable" => Error::ServerUnavailable,
                        "offline" | "timeout" => Error::Settings {
                            code: "service_unavailable",
                            message: error.message,
                        },
                        _ => Error::Connection("The service could not publish a claim code".into()),
                    })?;
                match response {
                    Value::String(code) => Ok(Zeroizing::new(code)),
                    _ => Err(Error::Connection(
                        "Invalid claim code response from service".into(),
                    )),
                }
            }
        }
    }
}
