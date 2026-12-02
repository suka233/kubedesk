//! Browser-facing protocol and cryptography with no I/O or runtime.

#![forbid(unsafe_code)]

mod collaboration;
mod engine;
mod error;
mod mux;
mod peer;
mod wire;

pub use engine::Engine;
pub use error::{Error, Result};

use wasm_bindgen::prelude::*;

/// One semantic event. Binary media is kept separate from JSON metadata.
#[wasm_bindgen]
pub struct Event {
    pub(crate) meta: serde_json::Value,
    pub(crate) data: Vec<u8>,
}

impl Event {
    fn json(meta: serde_json::Value) -> Self {
        Self {
            meta,
            data: Vec::new(),
        }
    }
}

#[wasm_bindgen]
impl Event {
    /// Returns event metadata as JSON. Identifiers are decimal strings.
    pub fn metadata(&self) -> String {
        self.meta.to_string()
    }
    /// Copies this event's encoded video or cursor pixels into JS-owned memory.
    pub fn data(&self) -> Vec<u8> {
        self.data.clone()
    }
}

fn js_error(error: Error) -> JsValue {
    JsValue::from_str(&error.to_string())
}

/// Thin WASM binding for the shared byte-driven Rust engine.
#[wasm_bindgen]
pub struct BrowserCore {
    inner: Engine,
}

#[wasm_bindgen]
impl BrowserCore {
    /// Imports the host-persisted 32-byte identity seed and pinned server key.
    #[wasm_bindgen(constructor)]
    pub fn new(seed: Vec<u8>, server_key: &[u8]) -> std::result::Result<BrowserCore, JsValue> {
        let seed = zeroize::Zeroizing::new(seed);
        Engine::new(&seed, server_key)
            .map(|inner| Self { inner })
            .map_err(js_error)
    }
    /// Starts one opened socket's authenticated bootstrap.
    pub fn socket_open(&mut self, socket: u8) -> std::result::Result<(), JsValue> {
        self.inner.socket_open(socket).map_err(js_error)
    }
    /// Requests a peer, optionally with a one-use code. An empty password selects local approval if available.
    pub fn connect(
        &mut self,
        peer_id: &str,
        password: Vec<u8>,
        codecs: &[u32],
        password_kind: u32,
        connect_code: Option<String>,
        account_display_name: Option<String>,
    ) -> std::result::Result<(), JsValue> {
        self.inner
            .connect_named(
                peer_id,
                (!password.is_empty()).then_some(password),
                codecs,
                password_kind,
                connect_code.unwrap_or_default(),
                account_display_name.unwrap_or_default(),
            )
            .map_err(js_error)
    }
    /// Supplies exactly one WebSocket binary message.
    pub fn feed(&mut self, socket: u8, bytes: &[u8]) -> std::result::Result<(), JsValue> {
        self.inner.feed(socket, bytes).map_err(js_error)
    }
    /// Removes one pending WebSocket binary message.
    pub fn take_output(&mut self, socket: u8) -> Option<Vec<u8>> {
        self.inner.take_output(socket)
    }
    /// Removes one semantic event; the caller must free the returned object.
    pub fn next_event(&mut self) -> Option<Event> {
        self.inner.next_event()
    }
    /// Continues only after the application has handled peer trust and SAS.
    pub fn approve_peer(&mut self, approved: bool) -> std::result::Result<(), JsValue> {
        self.inner.approve_peer(approved).map_err(js_error)
    }
    /// Supplies a typed input action encoded as JSON.
    pub fn input(&mut self, json: &str) -> std::result::Result<(), JsValue> {
        self.inner.input(json).map_err(js_error)
    }
    /// Supplies a typed control action encoded as JSON.
    pub fn command(&mut self, json: &str) -> std::result::Result<(), JsValue> {
        self.inner.command(json).map_err(js_error)
    }
    /// Advances timers using a nonnegative, monotonic, integer microsecond timestamp.
    pub fn tick(&mut self, now_us: f64) -> std::result::Result<(), JsValue> {
        if !now_us.is_finite()
            || !(0.0..=9_007_199_254_740_991.0).contains(&now_us)
            || now_us.fract() != 0.0
        {
            return Err(js_error(Error::Protocol("invalid clock")));
        }
        self.inner.tick(now_us as u64).map_err(js_error)
    }
    /// Starts authenticated Close/echo.
    pub fn close(&mut self) -> std::result::Result<(), JsValue> {
        self.inner.close().map_err(js_error)
    }
    /// Releases the completed relay session before another connection.
    pub fn reset_peer(&mut self) {
        self.inner.reset_peer();
    }
}

/// Maps a W3C physical key code to the shared page-qualified HID table; zero is unassigned.
#[wasm_bindgen]
pub fn key_usage(code: &str) -> u32 {
    kd_input::mapping::code_to_hid(code).map_or(0, |hid| hid.0)
}

/// Validates one transport frame and returns its fields for diagnostic tools.
#[wasm_bindgen]
pub fn decode_mux(bytes: &[u8]) -> std::result::Result<String, JsValue> {
    let frame = kd_transport::mux_codec::decode(bytes)
        .map_err(Error::from)
        .map_err(js_error)?;
    Ok(serde_json::json!({"kind":frame.kind as u8,"streamId":frame.stream_id,"payload":frame.payload.to_vec()}).to_string())
}

/// Encodes one transport frame using the native transport's shared codec.
#[wasm_bindgen]
pub fn encode_mux(
    kind: u8,
    stream_id: u32,
    payload: &[u8],
) -> std::result::Result<Vec<u8>, JsValue> {
    let mut bytes = vec![kind];
    bytes.extend_from_slice(&stream_id.to_be_bytes());
    bytes.extend_from_slice(&(payload.len() as u32).to_be_bytes());
    bytes.extend_from_slice(payload);
    let frame = kd_transport::mux_codec::decode(&bytes)
        .map_err(Error::from)
        .map_err(js_error)?;
    kd_transport::mux_codec::encode(&frame)
        .map(|bytes| bytes.to_vec())
        .map_err(Error::from)
        .map_err(js_error)
}
