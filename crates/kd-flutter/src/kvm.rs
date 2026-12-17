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

    pub(crate) fn enabled(&self) -> bool {
        let snapshot = self.service.subscribe();
        serde_json::from_str::<serde_json::Value>(&snapshot.borrow())
            .ok()
            .and_then(|value| value["enabled"].as_bool())
            .unwrap_or(false)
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
                    let (devices, books) = tokio::join!(account.devices(), account.address_books());
                    let mut candidates = std::collections::BTreeMap::new();
                    for device in devices.unwrap_or_default() {
                        if device
                            .owner
                            .as_ref()
                            .is_some_and(|owner| owner.id == user.id)
                        {
                            candidates.insert(
                                device.id.clone(),
                                kvm::AccountCandidate {
                                    id: device.id,
                                    name: device.alias.unwrap_or(device.name),
                                    platform: device.platform,
                                    online: device.online,
                                    same_account: true,
                                },
                            );
                        }
                    }
                    for book in books.unwrap_or_default() {
                        for entry in account.entries(&book.id).await.unwrap_or_default() {
                            candidates
                                .entry(entry.device_id.clone())
                                .or_insert_with(|| kvm::AccountCandidate {
                                    name: if entry.alias.is_empty() {
                                        entry.device_name.unwrap_or_else(|| entry.device_id.clone())
                                    } else {
                                        entry.alias
                                    },
                                    id: entry.device_id,
                                    platform: entry.platform.unwrap_or_default(),
                                    online: entry.online.unwrap_or(false),
                                    same_account: false,
                                });
                        }
                    }
                    // A sign-out or account change during the HTTP request revokes these hints.
                    if account
                        .current_user()
                        .is_some_and(|current| current.id == user.id)
                    {
                        service
                            .set_account_devices(candidates.into_values().collect())
                            .await;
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
