use kd_agent::{control_client::Client, control_protocol::Command};
use kd_sdk::{
    KubeDesk, RemoteSession,
    unstable_internal::{
        LocalSwitchIssuer, SwitchDestination, SwitchEndpoint, SwitchError, SwitchEvent,
        SwitchIssuer, SwitchResponder,
    },
};

use crate::{
    api::{BridgeError, NativeEvent, SessionInfo},
    runtime::emit,
};

pub(crate) const DESKTOP: bool = cfg!(any(target_os = "macos", windows, target_os = "linux"));

#[derive(Clone)]
pub(crate) enum Backend {
    App {
        issuer: LocalSwitchIssuer,
        responder: SwitchResponder,
    },
    Service(Client),
}

impl Backend {
    pub(crate) async fn check(&self, direct: bool) -> Result<(), SwitchError> {
        match self {
            Self::App { issuer, .. } => issuer.check(direct).map(|_| ()),
            Self::Service(client) => call(client, Command::SwitchCheck { direct })
                .await
                .map(|_| ()),
        }
    }

    pub(crate) async fn answer(
        &self,
        session_id: String,
        request_id: u64,
        allow: bool,
    ) -> Result<(), SwitchError> {
        match self {
            Self::App { responder, .. } => responder.answer(&session_id, request_id, allow),
            Self::Service(client) => call(
                client,
                Command::SwitchAnswer {
                    session_id,
                    request_id,
                    allow,
                },
            )
            .await
            .map(|_| ()),
        }
    }

    pub(crate) async fn connect(
        &self,
        desk: &KubeDesk,
        session_id: &str,
        request_id: u64,
    ) -> Result<RemoteSession, SwitchError> {
        match self {
            Self::App { responder, .. } => {
                desk.connect_switch(responder.take_target(session_id, request_id)?)
                    .await
            }
            Self::Service(client) => {
                let endpoint = SwitchEndpoint::new().map_err(|_| SwitchError::ConnectionFailed)?;
                let desktop = endpoint
                    .address()
                    .map_err(|_| SwitchError::ConnectionFailed)?;
                let address = call(
                    client,
                    Command::SwitchConnect {
                        session_id: session_id.into(),
                        request_id,
                        desktop,
                    },
                )
                .await?;
                let address =
                    serde_json::from_value(address).map_err(|_| SwitchError::ConnectionFailed)?;
                desk.adopt_switch(endpoint, address).await
            }
        }
    }

    pub(crate) async fn connected(
        &self,
        session_id: &str,
        request_id: u64,
        result: Result<String, SwitchError>,
    ) -> Result<(), SwitchError> {
        match self {
            Self::App { responder, .. } => responder.connected(session_id, request_id, result),
            Self::Service(client) => call(
                client,
                Command::SwitchConnected {
                    session_id: session_id.into(),
                    request_id,
                    result,
                },
            )
            .await
            .map(|_| ()),
        }
    }
}

impl SwitchIssuer for Backend {
    async fn issue(
        &self,
        digest: [u8; 32],
        peer: [u8; 32],
        direct: bool,
    ) -> Result<SwitchDestination, SwitchError> {
        match self {
            Self::App { issuer, .. } => issuer.issue(digest, peer, direct).await,
            Self::Service(client) => {
                let destination = call(
                    client,
                    Command::SwitchIssue {
                        digest,
                        peer,
                        direct,
                    },
                )
                .await?;
                serde_json::from_value(destination).map_err(|_| SwitchError::HostUnavailable)
            }
        }
    }
    async fn commit(&self, digest: [u8; 32], session_id: &str) -> Result<(), SwitchError> {
        match self {
            Self::App { issuer, .. } => issuer.commit(digest, session_id).await,
            Self::Service(client) => call(
                client,
                Command::SwitchCommit {
                    digest,
                    session_id: session_id.into(),
                },
            )
            .await
            .map(|_| ()),
        }
    }
    async fn revoke(&self, digest: [u8; 32]) {
        match self {
            Self::App { issuer, .. } => issuer.revoke(digest).await,
            Self::Service(client) => {
                let _ = call(client, Command::SwitchRevoke { digest }).await;
            }
        }
    }
}

async fn call(client: &Client, command: Command) -> Result<serde_json::Value, SwitchError> {
    client
        .call(command)
        .await
        .map_err(|error| match error.code.as_str() {
            "busy" => SwitchError::Busy,
            "timeout" => SwitchError::TimedOut,
            "credential_expired" => SwitchError::CredentialExpired,
            "credential_rejected" => SwitchError::CredentialRejected,
            "host_unavailable" => SwitchError::HostUnavailable,
            "connection_failed" => SwitchError::ConnectionFailed,
            _ => SwitchError::Unavailable,
        })
}

pub(crate) fn failure(error: SwitchError) -> BridgeError {
    BridgeError::new(error.code(), error.to_string())
}

pub(crate) fn emit_switch(status: &SwitchEvent, session: Option<SessionInfo>) {
    emit(NativeEvent {
        kind: "control_switch".into(),
        session_id: status.session_id.clone(),
        text: serde_json::to_string(status).expect("serializable switch status"),
        session,
        ..Default::default()
    });
}
