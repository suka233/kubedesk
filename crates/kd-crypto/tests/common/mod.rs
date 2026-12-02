use kd_crypto::{DeviceIdentity, EstablishedSession, SessionHandshake};

pub fn identities() -> (DeviceIdentity, DeviceIdentity) {
    (
        DeviceIdentity::from_seed([1; 32]),
        DeviceIdentity::from_seed([2; 32]),
    )
}

pub fn session_between(
    controller: &DeviceIdentity,
    device: &DeviceIdentity,
) -> (EstablishedSession, EstablishedSession) {
    let mut a = SessionHandshake::initiator(controller, Some(device.public_identity())).unwrap();
    let mut b = SessionHandshake::responder(device).unwrap();
    assert_eq!(
        b.read_message(&a.write_message(b"hello").unwrap()).unwrap(),
        b"hello"
    );
    assert_eq!(
        a.read_message(&b.write_message(b"device").unwrap())
            .unwrap(),
        b"device"
    );
    assert_eq!(
        b.read_message(&a.write_message(b"controller").unwrap())
            .unwrap(),
        b"controller"
    );
    assert!(a.is_finished());
    assert!(b.is_finished());
    (a.finish().unwrap(), b.finish().unwrap())
}

pub fn sessions() -> (EstablishedSession, EstablishedSession) {
    let (a, b) = identities();
    session_between(&a, &b)
}
