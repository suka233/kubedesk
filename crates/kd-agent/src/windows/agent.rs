use crate::{
    protocol::{Command, Packet, Request, Response},
    proxy::Rpc,
};
use kd_core::{AgentBackend, AgentReply, AgentStatus};
use serde_json::{Value, json};
use std::sync::Arc;

pub struct Backend {
    rpc: Arc<dyn Rpc>,
    slot: u64,
    allow_no_user: bool,
    owned: bool,
    activity_generation: u64,
}
impl Backend {
    pub fn new(rpc: Arc<dyn Rpc>, slot: u64, allow_no_user: bool) -> kd_core::Result<Self> {
        let response = rpc.call(Packet::new(Request {
            slot,
            command: Command::AgentOpen,
        }))?;
        if let Response::Error(error) = response.message {
            return Err(kd_core::Error::Connection(error));
        }
        Ok(Self {
            rpc,
            slot,
            allow_no_user,
            owned: true,
            activity_generation: 0,
        })
    }
    fn desktop(&self, method: &str, params: Value) -> AgentReply {
        let response = self.rpc.call(Packet::new(Request {
            slot: self.slot,
            command: Command::Agent {
                method: method.into(),
                params,
            },
        }));
        match response {
            Ok(response) => match response.message {
                Response::Agent { status, error } => AgentReply {
                    status: AgentStatus::try_from(status).unwrap_or(AgentStatus::Failed),
                    result: serde_json::from_slice(&response.blob).unwrap_or(Value::Null),
                    error,
                },
                Response::Error(error) => AgentReply::error(AgentStatus::Failed, error),
                _ => AgentReply::error(AgentStatus::Failed, "unexpected desktop agent response"),
            },
            Err(error) => AgentReply::error(AgentStatus::Failed, error.to_string()),
        }
    }
}
#[async_trait::async_trait(?Send)]
impl AgentBackend for Backend {
    fn requires_privileged_consent(&self) -> bool {
        let elevated_foreground = || -> std::io::Result<bool> {
            let token = super::process::Token::current()?;
            Ok(!token.is_system()? && token.elevated()?)
        };
        elevated_foreground().unwrap_or(true)
    }
    fn activity_generation(&self) -> u64 {
        self.activity_generation
    }
    async fn call(&mut self, method: &str, params: Value) -> AgentReply {
        if method == "exec" {
            let options = match serde_json::from_value(params) {
                Ok(options) => options,
                Err(error) => return AgentReply::error(AgentStatus::Failed, error.to_string()),
            };
            return match super::exec::execute(options, self.allow_no_user).await {
                Ok(result) => AgentReply::ok(json!(result)),
                Err(error) => AgentReply::error(AgentStatus::Denied, error.to_string()),
            };
        }
        let backend = Self {
            rpc: self.rpc.clone(),
            slot: self.slot,
            allow_no_user: self.allow_no_user,
            owned: false,
            activity_generation: self.activity_generation,
        };
        let method = method.to_owned();
        match tokio::task::spawn_blocking(move || backend.desktop(&method, params)).await {
            Ok(reply) => reply,
            Err(error) => AgentReply::error(AgentStatus::Failed, error.to_string()),
        }
    }
    async fn coordinate_call(
        &mut self,
        method: &str,
        params: Value,
        permit: kd_core::internal::kd_session::runtime::AgentInputPermit,
    ) -> AgentReply {
        let backend = Self {
            rpc: self.rpc.clone(),
            slot: self.slot,
            allow_no_user: self.allow_no_user,
            owned: false,
            activity_generation: self.activity_generation,
        };
        let method = method.to_owned();
        match tokio::task::spawn_blocking(move || {
            let _permit = permit;
            backend.desktop(&method, params)
        })
        .await
        {
            Ok(reply) => reply,
            Err(error) => AgentReply::error(AgentStatus::Failed, error.to_string()),
        }
    }
    fn paused(&mut self) -> bool {
        let reply = self.desktop("__paused", json!({}));
        if let Some(generation) = reply.result["activity_generation"].as_u64() {
            self.activity_generation = generation;
        }
        reply.result["paused"].as_bool().unwrap_or(true)
    }
    fn resume(&mut self) -> bool {
        self.desktop("__resume", json!({})).result["resumed"]
            .as_bool()
            .unwrap_or(false)
    }
}
impl Drop for Backend {
    fn drop(&mut self) {
        if self.owned {
            self.rpc.notify(Packet::new(Request {
                slot: self.slot,
                command: Command::AgentClose,
            }));
        }
    }
}
