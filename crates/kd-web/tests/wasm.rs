#![cfg(target_arch = "wasm32")]

use kd_crypto::{DeviceIdentity, PakeClient, PasswordParams, ServerHandshake, SessionHandshake};
use kd_proto::v1::{self as wire, session_message::Payload};
use kd_session::core::Channels;
use serde_json::{Value, json};
use wasm_bindgen::prelude::*;
use wasm_bindgen_futures::JsFuture;
use wasm_bindgen_test::wasm_bindgen_test;

#[wasm_bindgen(module = "/tests/native-bridge.js")]
extern "C" {
    #[wasm_bindgen(js_name = nativeStep)]
    fn native_step(request: &str) -> js_sys::Promise;
    #[wasm_bindgen(js_name = nativeStop)]
    fn native_stop() -> js_sys::Promise;
}

fn bytes(value: &Value) -> Vec<u8> {
    serde_json::from_value(value.clone()).unwrap()
}
async fn step(op: &str, input: &[u8]) -> Value {
    let result = JsFuture::from(native_step(&json!({"op":op,"bytes":input}).to_string()))
        .await
        .unwrap();
    serde_json::from_str(&result.as_string().unwrap()).unwrap()
}

#[wasm_bindgen_test]
async fn native_noise_pake_and_encrypted_records_interoperate() {
    let vector: Value = serde_json::from_str(include_str!("fixtures/native.json")).unwrap();
    let identity = DeviceIdentity::from_seed([11; 32]);
    let host = DeviceIdentity::from_seed([22; 32]).public_identity();
    assert_eq!(
        identity.public_identity().to_bytes().as_slice(),
        bytes(&vector["clientKey"])
    );
    assert_eq!(host.fingerprint(), vector["fingerprint"].as_str().unwrap());
    let mut known_message =
        SessionHandshake::responder(&DeviceIdentity::from_seed([22; 32])).unwrap();
    assert!(
        known_message
            .read_message(&bytes(&vector["firstNoiseMessage"]))
            .unwrap()
            .is_empty()
    );

    let mut xx = SessionHandshake::initiator(&identity, Some(host)).unwrap();
    let first = xx.write_message(&[]).unwrap();
    let reply = step("xx-start", &first).await;
    assert_eq!(
        xx.read_message(&bytes(&reply["bytes"])).unwrap(),
        b"native responder"
    );
    let final_message = xx.write_message(b"wasm controller").unwrap();
    let native = step("xx-finish", &final_message).await;
    let established = xx.finish().unwrap();
    assert_eq!(
        established.handshake_hash().as_slice(),
        bytes(&native["hash"])
    );
    assert_eq!(established.sas(), native["sas"].as_str().unwrap());
    let salt = bytes(&vector["salt"]).try_into().unwrap();
    let (pake, outbound) = PakeClient::start(
        b"vector password",
        &salt,
        PasswordParams::new(64, 1, 1).unwrap(),
        identity.public_identity(),
        host,
        established.handshake_hash(),
    )
    .unwrap();
    let native = step("pake-start", &outbound).await;
    let (confirm, proof) = pake.receive_message(&bytes(&native["bytes"])).unwrap();
    confirm.finish(&bytes(&native["proof"])).unwrap();
    assert_eq!(step("pake-confirm", &proof).await["authenticated"], true);
    let (_, mut encoder, mut decoder) = Channels::new(established).unwrap();
    let record = encoder
        .encode(&wire::SessionMessage {
            payload: Some(Payload::Ping(wire::Ping {
                timestamp_us: 42,
                ..Default::default()
            })),
        })
        .unwrap()
        .concat();
    let native = step("record", &record).await;
    for chunk in bytes(&native["bytes"]).chunks(7) {
        decoder.feed(chunk).unwrap();
    }
    assert!(matches!(
        decoder.next_message().unwrap().unwrap().payload,
        Some(Payload::Pong(wire::Pong { timestamp_us: 42 }))
    ));
    assert!(decoder.next_message().unwrap().is_none());
    // Replaying a valid native record must poison the stream decoder.
    assert!(decoder.feed(&bytes(&native["bytes"])).is_err());

    let mut ik = ServerHandshake::initiator(&identity, host).unwrap();
    let native = step("ik", &ik.write_message(&[]).unwrap()).await;
    ik.read_message(&bytes(&native["bytes"])).unwrap();
    let mut server = ik.finish().unwrap();
    let native = step(
        "ik-record",
        &server.write_message(b"wasm control record").unwrap(),
    )
    .await;
    assert_eq!(
        server.read_message(&bytes(&native["bytes"])).unwrap(),
        b"native control record"
    );
    JsFuture::from(native_stop()).await.unwrap();
}

#[wasm_bindgen_test]
fn bindings_share_native_frame_codec_and_hid_mappings() {
    assert_eq!(kd_web::key_usage("KeyA"), 0x070004);
    assert_eq!(kd_web::key_usage("IntlYen"), 0x070089);
    assert_eq!(kd_web::key_usage("AudioVolumeUp"), 0x0c00e9);
    assert_eq!(kd_web::key_usage("Unidentified"), 0);
    let frame = kd_web::encode_mux(1, 1, &[]).unwrap();
    assert_eq!(frame, [1, 0, 0, 0, 1, 0, 0, 0, 0]);
    assert!(kd_web::decode_mux(&frame).unwrap().contains("streamId"));
    assert!(kd_web::encode_mux(6, 1, &[0; 4]).is_err());
    assert!(kd_web::decode_mux(&[255; 9]).is_err());
}
