use super::*;
use kd_agent::windows::{control, elevation as native};
use kd_sdk::{
    ElevationProgress, Permission,
    unstable_internal::internal::kd_session::runtime::{
        HostElevation, HostElevationRequest, PortableElevation,
    },
};

const CONSENT_TIMEOUT: Duration = Duration::from_secs(30);

#[derive(Default)]
pub(super) struct Host {
    launcher: Option<native::PortableLauncher>,
    requests: Option<mpsc::Receiver<HostElevationRequest>>,
    next_request: u64,
    state: State,
    pub(super) proxy_url: Option<String>,
    pub(super) listen: Option<std::net::SocketAddr>,
}

struct Prompt {
    id: String,
    request: HostElevationRequest,
    expires: Instant,
}

type PrepareTask = tokio::task::JoinHandle<Result<native::Lease, &'static str>>;

#[derive(Default)]
enum State {
    #[default]
    Idle,
    Prompt(Prompt),
    Preparing {
        request: HostElevationRequest,
        grants: Vec<Permission>,
        task: PrepareTask,
    },
    Active(Box<native::Lease>),
}

impl Drop for Host {
    fn drop(&mut self) {
        if let State::Preparing { task, .. } = &self.state {
            task.abort();
        }
    }
}

impl Host {
    pub(super) fn backend(&mut self, enabled: bool) -> Option<HostElevation> {
        self.launcher = if enabled && !control::service_available() {
            native::portable_launcher()
        } else {
            None
        };
        self.requests = None;
        self.launcher.as_ref()?;
        let (host, requests) = PortableElevation::channel();
        self.requests = Some(requests);
        Some(HostElevation::Portable(host))
    }

    pub(super) fn busy(&self) -> bool {
        !matches!(self.state, State::Idle)
    }

    fn supported(&self) -> bool {
        self.launcher.is_some()
    }

    fn status(&self) -> serde_json::Value {
        use serde_json::json;
        match &self.state {
            State::Prompt(prompt) => json!({
                "phase": "waiting_approval",
                "request_id": prompt.id,
                "peer_id": prompt.request.peer().peer.id,
                "peer_name": prompt.request.peer().peer.name,
                "fingerprint": prompt.request.peer().peer_identity.fingerprint(),
                "remaining_seconds": prompt.expires.saturating_duration_since(Instant::now()).as_secs(),
            }),
            State::Preparing { .. } => json!({"phase": "elevating"}),
            State::Active(_) => json!({"phase": "administrator"}),
            State::Idle => {
                json!({"phase": if self.supported() { "available" } else { "unavailable" }})
            }
        }
    }

    pub(super) fn emit(&self) {
        emit(NativeEvent {
            kind: "host_elevation".into(),
            text: self.status().to_string(),
            ..Default::default()
        });
    }
}

async fn fail(request: &HostElevationRequest, reason: &str) {
    tracing::info!(reason, "portable administrator mode request failed");
    if let Err(error) = request
        .report(ElevationProgress::Failed {
            reason: reason.into(),
        })
        .await
    {
        tracing::info!(%error, "could not send administrator mode failure to controller");
    }
}

impl Root {
    fn elevation_available(&self) -> bool {
        self.host.is_some()
            && self.service.is_none()
            && !control::service_available()
            && !self.windows_handoff
            && !self.agent_enabled
            && !self.host_permissions.contains(&Permission::Terminal)
            && self.sessions.borrow().is_empty()
            && self.attempts.borrow().is_empty()
    }

    pub(super) async fn elevation_call(
        &mut self,
        call: &assistance::AssistanceRequest,
    ) -> Result<String, BridgeError> {
        match call.kind.as_str() {
            "host_elevation_state" => return Ok(self.elevation.status().to_string()),
            "host_elevation_answer" => self.answer_elevation(&call.id, call.allow).await?,
            "host_elevation_end" => self.end_elevation(true).await?,
            _ => return Err(BridgeError::unsupported("administrator mode")),
        }
        Ok("null".into())
    }

    async fn answer_elevation(&mut self, id: &str, allow: bool) -> Result<(), BridgeError> {
        let State::Prompt(prompt) = &self.elevation.state else {
            return Err(BridgeError::new(
                "closed",
                "Administrator mode request has ended",
            ));
        };
        if prompt.id != id || prompt.expires <= Instant::now() || !prompt.request.is_pending() {
            return Err(BridgeError::new(
                "closed",
                "Administrator mode request has ended",
            ));
        }
        let State::Prompt(prompt) = std::mem::take(&mut self.elevation.state) else {
            unreachable!()
        };
        tracing::info!(
            request_id = id,
            allowed = allow,
            "local administrator mode decision"
        );
        if !allow {
            let _ = prompt.request.report(ElevationProgress::Rejected).await;
            self.elevation.emit();
            return Ok(());
        }
        if !self.elevation_available() {
            fail(&prompt.request, "busy").await;
            self.elevation.emit();
            return Err(BridgeError::new(
                "busy",
                "End active operations before starting administrator mode",
            ));
        }
        let Some(launcher) = self.elevation.launcher.clone() else {
            fail(&prompt.request, "launcher_missing").await;
            self.elevation.emit();
            return Err(BridgeError::unsupported("portable administrator mode"));
        };
        let grants = prompt.request.permissions();
        if let Err(error) = prompt.request.report(ElevationProgress::Elevating).await {
            tracing::info!(%error, "administrator mode request ended before launching UAC");
            self.elevation.emit();
            return Err(BridgeError::new("closed", error.to_string()));
        }
        if !prompt.request.is_pending() || prompt.request.permissions() != grants {
            fail(&prompt.request, "host_state_changed").await;
            self.elevation.emit();
            return Ok(());
        }
        let desk = self.desk.as_ref().expect("portable host owns a client");
        let directory = self.app_directory.clone();
        let options = native::HostOptions {
            server: self.app_server.clone(),
            pin: self.app_pin,
            proxy: self.elevation.proxy_url.clone(),
            listen: desk.local_addr().ok(),
            lan_discovery: self.lan_discovery,
            permissions: self
                .host_permissions
                .iter()
                .map(|permission| *permission as i32)
                .collect(),
            controller_key: prompt.request.peer().peer_identity.to_bytes(),
            controller_grants: grants.iter().map(|permission| *permission as i32).collect(),
        };
        self.elevation.listen = options.listen;
        let task =
            tokio::spawn(async move { native::prepare(launcher, &directory, options).await });
        self.elevation.state = State::Preparing {
            request: prompt.request,
            grants,
            task,
        };
        self.elevation.emit();
        Ok(())
    }

    pub(super) async fn check_elevation(&mut self) {
        let state = std::mem::take(&mut self.elevation.state);
        match state {
            State::Idle => {
                let Some(request) = self
                    .elevation
                    .requests
                    .as_mut()
                    .and_then(|requests| requests.try_recv().ok())
                else {
                    return;
                };
                if !request.is_pending() {
                    tracing::info!("administrator mode request closed before local consent");
                    return;
                }
                if !self.elevation_available() {
                    fail(&request, "busy").await;
                    return;
                }
                self.elevation.next_request += 1;
                tracing::info!(
                    request_id = self.elevation.next_request,
                    "waiting for local administrator mode consent"
                );
                self.elevation.state = State::Prompt(Prompt {
                    id: self.elevation.next_request.to_string(),
                    request,
                    expires: Instant::now() + CONSENT_TIMEOUT,
                });
            }
            State::Prompt(prompt)
                if !prompt.request.is_pending() || prompt.expires <= Instant::now() =>
            {
                if prompt.request.is_pending() {
                    fail(&prompt.request, "consent_timeout").await;
                } else {
                    tracing::info!(
                        request_id = prompt.id,
                        "administrator mode request closed during local consent"
                    );
                }
            }
            State::Preparing { request, task, .. } if !request.is_pending() => {
                task.abort();
                // Wait until the preparation future releases its local pipe.
                // A helper started after this point cannot receive host state.
                let _ = task.await;
                tracing::info!(
                    "administrator mode request closed before handoff; portable host retained"
                );
            }
            State::Preparing {
                request,
                grants,
                task,
            } if task.is_finished() => match task.await {
                Ok(Ok(lease)) => {
                    if !self.elevation_available() || request.permissions() != grants {
                        drop(lease);
                        fail(&request, "host_state_changed").await;
                    } else if let Err(error) = self.activate_elevation(request, lease).await {
                        emit(NativeEvent {
                            kind: "host_error".into(),
                            text: error.to_string(),
                            ..Default::default()
                        });
                    }
                }
                Ok(Err(reason)) => fail(&request, reason).await,
                Err(error) => {
                    tracing::info!(%error, "administrator mode preparation task failed");
                    fail(&request, "service_start_failed").await;
                }
            },
            State::Active(mut lease) => {
                let finished = lease.finished();
                self.elevation.state = State::Active(lease);
                if finished && let Err(error) = self.end_elevation(true).await {
                    emit(NativeEvent {
                        kind: "host_error".into(),
                        text: error.to_string(),
                        ..Default::default()
                    });
                }
                return;
            }
            state => {
                self.elevation.state = state;
                return;
            }
        }
        self.elevation.emit();
    }

    async fn activate_elevation(
        &mut self,
        request: HostElevationRequest,
        mut lease: native::Lease,
    ) -> Result<(), BridgeError> {
        let controller = match self.app_desk(true).await {
            Ok(controller) => controller,
            Err(error) => {
                fail(&request, "controller_unavailable").await;
                return Err(error);
            }
        };
        if let Err(error) = controller.core_node().set_controller_only(true).await {
            fail(&request, "controller_unavailable").await;
            return Err(kd_sdk::Error::from(error).into());
        }
        tracing::info!(
            "temporary service prepared; waiting for authenticated handoff acknowledgment"
        );
        if let Err(error) = request.report(ElevationProgress::Reconnecting).await {
            tracing::info!(%error, "handoff not acknowledged; portable host retained");
            return Err(BridgeError::new("closed", error.to_string()));
        }
        drop(request);
        tracing::info!("administrator mode handoff acknowledged; stopping portable host");
        let mut host = self.host.take().expect("portable host");
        let stopped = host.stop().await;
        drop(host);
        self.agent_events = None;
        self.host_peers.clear();
        emit(NativeEvent {
            kind: "host_reset".into(),
            ..Default::default()
        });
        self.desk = Some(controller);
        let activation = match stopped {
            Ok(()) => lease
                .activate()
                .await
                .map_err(|error| BridgeError::new("service_start_failed", error.to_string())),
            Err(error) => Err(error.into()),
        };
        self.elevation.state = State::Active(Box::new(lease));
        if let Err(error) = activation {
            tracing::info!(%error, "administrator mode activation failed; restoring portable host");
            self.end_elevation(true).await?;
            return Err(error);
        }
        tracing::info!("temporary service is hosting in administrator mode");
        if let Some(info) = &mut self.info {
            info.one_time_password.clear();
            emit(NativeEvent {
                kind: "client".into(),
                client: Some(info.clone()),
                ..Default::default()
            });
        }
        Ok(())
    }

    pub(super) async fn end_elevation(&mut self, restore: bool) -> Result<(), BridgeError> {
        let result = match std::mem::take(&mut self.elevation.state) {
            State::Idle => Ok(()),
            State::Prompt(prompt) => {
                let _ = prompt.request.report(ElevationProgress::Rejected).await;
                Ok(())
            }
            State::Preparing { request, task, .. } => {
                task.abort();
                let _ = task.await;
                fail(&request, "cancelled").await;
                Ok(())
            }
            State::Active(lease) => {
                tracing::info!("ending temporary administrator mode lease");
                let stopped = lease
                    .stop()
                    .await
                    .map_err(|error| BridgeError::new("cleanup_failed", error.to_string()));
                if restore {
                    self.start_app_host().await?;
                    tracing::info!("portable hosting restored");
                }
                stopped
            }
        };
        self.elevation.emit();
        result
    }
}
