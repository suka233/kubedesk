use std::future::Future;

use super::{
    AccountClient, Error, Method, Result, Serialize, State, Value, Zeroizing, json, segment, wipe,
};

/// Outcome of claiming the device that hosts this client.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum DeviceClaimResult {
    /// Ownership was added to the current account.
    Added,
    /// The device already belongs to the current account.
    AlreadyOwned,
    /// The device has a different owner.
    OwnedByAnotherAccount,
    /// The claim is saved for the next connection.
    Pending,
    /// The hosting service cannot publish a claim code.
    Unsupported,
    /// The hosting service is inaccessible from this App session.
    ServiceUnavailable,
    /// The account and host use different servers.
    DifferentServer,
    /// A permanent registration error prevents claiming the host.
    Failed,
}

impl AccountClient {
    /// Checks for a saved claim when no other account operation is running.
    pub fn has_pending_device_claim(&self, user_id: &str) -> bool {
        self.0
            .state
            .try_lock()
            .is_ok_and(|state| state.pending_claim.as_deref() == Some(user_id))
    }

    /// Claims the active host through an authenticated, caller-supplied publisher.
    /// Use no device ID while host registration is offline. A retry only runs for
    /// a persisted claim matching the validated account and returns None otherwise.
    pub async fn claim_device<F, P>(
        &self,
        user_id: &str,
        device_id: Option<&str>,
        pending_only: bool,
        publish: F,
    ) -> Result<Option<DeviceClaimResult>>
    where
        F: FnMut() -> P,
        P: Future<Output = Result<Zeroizing<String>>>,
    {
        let mut state = self.0.state.lock().await;
        if self.current_user().is_none_or(|user| user.id != user_id) {
            return Err(Error::NotSignedIn);
        }
        if pending_only && state.pending_claim.as_deref() != Some(user_id) {
            return Ok(None);
        }
        let result = match device_id {
            Some(id) => {
                self.claim_registered_device(&mut state, user_id, id, publish)
                    .await
            }
            None => Ok(DeviceClaimResult::Pending),
        };
        let result = match result {
            Err(error) if retryable(&error) => Ok(DeviceClaimResult::Pending),
            result => result,
        };
        let pending = matches!(result, Ok(DeviceClaimResult::Pending)).then_some(user_id);
        self.update_pending_claim(&mut state, pending)?;
        result.map(Some)
    }

    /// Releases an owned device. Releasing the local host also cancels its pending claim.
    pub async fn release_device(&self, device_id: &str, local: bool) -> Result<()> {
        let mut state = self.0.state.lock().await;
        let path = format!("devices/{}/release", segment(device_id)?);
        self.request_locked(&mut state, Method::POST, &path, None)
            .await?;
        if local {
            self.update_pending_claim(&mut state, None)?;
        }
        Ok(())
    }

    fn update_pending_claim(&self, state: &mut State, user_id: Option<&str>) -> Result<()> {
        if state.pending_claim.as_deref() != user_id {
            let refresh = state.refresh.as_ref().ok_or(Error::NotSignedIn)?;
            self.0.store.write(self.endpoint(), refresh, user_id)?;
            state.pending_claim = user_id.map(str::to_owned);
        }
        Ok(())
    }

    async fn claim_registered_device<F, P>(
        &self,
        state: &mut State,
        user_id: &str,
        device_id: &str,
        mut publish: F,
    ) -> Result<DeviceClaimResult>
    where
        F: FnMut() -> P,
        P: Future<Output = Result<Zeroizing<String>>>,
    {
        let device = format!("devices/{}", segment(device_id)?);
        let claim = format!("{device}/claim");
        let result = self
            .claim_once(state, user_id, &device, &claim, &mut publish)
            .await;
        if matches!(&result, Err(Error::Api { status: 400, code, .. }) if code == "invalid_request")
        {
            // The server uses the same error for expired and replaced codes.
            return self
                .claim_once(state, user_id, &device, &claim, &mut publish)
                .await;
        }
        result
    }

    async fn claim_once<F, P>(
        &self,
        state: &mut State,
        user_id: &str,
        device: &str,
        claim: &str,
        publish: &mut F,
    ) -> Result<DeviceClaimResult>
    where
        F: FnMut() -> P,
        P: Future<Output = Result<Zeroizing<String>>>,
    {
        match self.request_locked(state, Method::GET, device, None).await {
            Ok(value) if value["owner"]["id"].is_string() => return Ok(ownership(&value, user_id)),
            Ok(_) | Err(Error::Api { status: 404, .. }) => {}
            Err(error) => return Err(error),
        }

        let code = publish().await?;
        match self.submit_claim(state, claim, &code).await {
            Ok(_) => Ok(DeviceClaimResult::Added),
            Err(Error::Api { status: 409, .. }) => {
                self.claim_conflict(state, device, user_id).await
            }
            Err(error) => Err(error),
        }
    }

    async fn submit_claim(&self, state: &mut State, path: &str, code: &str) -> Result<Value> {
        let mut body = json!({ "code": code });
        let result = self
            .request_locked(state, Method::POST, path, Some(&body))
            .await;
        wipe(&mut body, "code");
        result
    }

    async fn claim_conflict(
        &self,
        state: &mut State,
        path: &str,
        user_id: &str,
    ) -> Result<DeviceClaimResult> {
        match self.request_locked(state, Method::GET, path, None).await {
            Ok(value) => Ok(ownership(&value, user_id)),
            Err(Error::Api { status: 404, .. }) => Ok(DeviceClaimResult::OwnedByAnotherAccount),
            Err(error) => Err(error),
        }
    }
}

fn ownership(device: &Value, user_id: &str) -> DeviceClaimResult {
    if device["owner"]["id"].as_str() == Some(user_id) {
        DeviceClaimResult::AlreadyOwned
    } else {
        DeviceClaimResult::OwnedByAnotherAccount
    }
}

fn retryable(error: &Error) -> bool {
    crate::http_api::is_transport_error(error)
        || matches!(
            error,
            Error::Timeout
                | Error::ServerUnavailable
                | Error::Api {
                    status: 502..=504,
                    ..
                }
        )
}
