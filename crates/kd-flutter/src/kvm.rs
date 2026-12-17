//! App lifecycle and account discovery for keyboard and mouse sharing.

use std::time::Duration;

use kd_sdk::{KubeDesk, account::AccountClient, unstable_internal::internal::kvm};
use tokio::task::JoinHandle;

use crate::{
    api::{BridgeError, NativeEvent},
    runtime::emit,
};

pub(crate) struct Bridge {
    service: kvm::Service,
    events: JoinHandle<()>,
    discovery: Option<JoinHandle<()>>,
}

impl Bridge {
    pub(crate) fn attach(
        desk: &KubeDesk,
        account: Option<AccountClient>,
    ) -> Result<Self, BridgeError> {
        let service = desk.core_node().kvm().map_err(Self::error)?;
        service.set_policy_allowed(true);
        let mut snapshots = service.subscribe();
        let events = tokio::task::spawn_local(async move {
            loop {
                let text = snapshots.borrow_and_update().clone();
                if !text.is_empty() {
                    emit(NativeEvent {
                        kind: "kvm".into(),
                        text,
                        ..Default::default()
                    });
                }
                if snapshots.changed().await.is_err() {
                    break;
                }
            }
        });
        let mut bridge = Self {
            service,
            events,
            discovery: None,
        };
        bridge.account(account);
        Ok(bridge)
    }

    pub(crate) fn service(&self) -> kvm::Service {
        self.service.clone()
    }

    pub(crate) fn error(error: kvm::Error) -> BridgeError {
        BridgeError::new(error.code(), error.to_string())
    }

    pub(crate) fn account(&mut self, account: Option<AccountClient>) {
        if let Some(discovery) = self.discovery.take() {
            discovery.abort();
        }
        let service = self.service.clone();
        self.discovery = Some(tokio::task::spawn_local(async move {
            service.set_account_devices(Vec::new()).await;
            let Some(account) = account else { return };
            loop {
                if let Some(user) = account.current_user() {
                    let devices = account
                        .devices()
                        .await
                        .unwrap_or_default()
                        .into_iter()
                        .filter(|device| {
                            device
                                .owner
                                .as_ref()
                                .is_some_and(|owner| owner.id == user.id)
                        })
                        .map(|device| kvm::AccountCandidate {
                            id: device.id,
                            name: device.alias.unwrap_or(device.name),
                            platform: device.platform,
                            online: device.online,
                        })
                        .collect();
                    // A sign-out or account change during the HTTP request revokes these hints.
                    if account
                        .current_user()
                        .is_some_and(|current| current.id == user.id)
                    {
                        service.set_account_devices(devices).await;
                    }
                }
                tokio::time::sleep(Duration::from_secs(20)).await;
            }
        }));
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        self.service.set_policy_allowed(false);
        self.events.abort();
        if let Some(discovery) = self.discovery.take() {
            discovery.abort();
        }
        emit(NativeEvent {
            kind: "kvm_reset".into(),
            ..Default::default()
        });
    }
}
