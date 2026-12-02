mod common;

use common::sessions;
use kd_crypto::{
    ChannelType, DatagramOpener, DatagramSealer, Direction, Error, MAX_PLAINTEXT_LEN, SessionRole,
    StreamIdGuard, StreamOpener, StreamPreamble, StreamSealer, finish_records, take_record,
};

fn stream_pair() -> (StreamSealer, StreamOpener) {
    let (mut a, mut b) = sessions();
    let preamble = StreamPreamble::new(0, ChannelType::Control);
    let sealer = StreamSealer::new(&mut a, Direction::ControllerToDevice, preamble).unwrap();
    let opener = StreamOpener::new(&mut b, Direction::ControllerToDevice, preamble).unwrap();
    (sealer, opener)
}

fn datagram_pair() -> (DatagramSealer, DatagramOpener) {
    let (mut a, mut b) = sessions();
    let sealer = DatagramSealer::new(&mut a, Direction::ControllerToDevice).unwrap();
    let opener = DatagramOpener::new(&mut b, Direction::ControllerToDevice).unwrap();
    (sealer, opener)
}

#[test]
fn stream_round_trip_empty_maximum_and_size_limits() {
    let (mut sealer, mut opener) = stream_pair();
    assert!(matches!(
        sealer.seal(&vec![0; MAX_PLAINTEXT_LEN + 1]),
        Err(Error::MessageTooLarge)
    ));
    for plaintext in [vec![], b"payload".to_vec(), vec![3; MAX_PLAINTEXT_LEN]] {
        let record = sealer.seal(&plaintext).unwrap();
        assert_eq!(
            u32::from_be_bytes(record[..4].try_into().unwrap()) as usize,
            plaintext.len() + 16
        );
        assert_eq!(record.len(), plaintext.len() + 20);
        assert_eq!(opener.open(&record).unwrap(), plaintext);
    }
}

#[test]
fn stream_replay_reordering_tampering_and_truncation_abort_the_opener() {
    for attack in 0..8 {
        let (mut sealer, mut opener) = stream_pair();
        let mut first = sealer.seal(b"first").unwrap();
        let second = sealer.seal(b"second").unwrap();
        match attack {
            0 => {
                opener.open(&first).unwrap();
            }
            1 => {
                first = second;
            }
            2 => {
                first[4] ^= 1;
            }
            3 => {
                let last = first.len() - 1;
                first[last] ^= 1;
            }
            4 => {
                first[3] ^= 1;
            }
            5 => {
                first.pop();
            }
            6 => {
                first.push(0);
            }
            _ => {
                first.truncate(3);
            }
        }
        assert!(opener.open(&first).is_err());
        assert!(matches!(opener.open(&first), Err(Error::InvalidState)));
    }
}

#[test]
fn cross_stream_cross_channel_cross_direction_and_cross_session_replays_fail() {
    let (mut a, mut b) = sessions();
    let p0 = StreamPreamble::new(0, ChannelType::Control);
    let p2 = StreamPreamble::new(2, ChannelType::Control);
    let mut sealer = StreamSealer::new(&mut a, Direction::ControllerToDevice, p0).unwrap();
    let mut opener = StreamOpener::new(&mut b, Direction::ControllerToDevice, p2).unwrap();
    let record = sealer.seal(b"secret").unwrap();
    assert!(matches!(opener.open(&record), Err(Error::DecryptionFailed)));

    let (mut a, mut b) = sessions();
    let mut sealer = StreamSealer::new(&mut a, Direction::ControllerToDevice, p0).unwrap();
    let mut opener = StreamOpener::new(
        &mut b,
        Direction::ControllerToDevice,
        StreamPreamble::new(0, ChannelType::Video),
    )
    .unwrap();
    assert!(matches!(
        opener.open(&sealer.seal(b"secret").unwrap()),
        Err(Error::DecryptionFailed)
    ));

    let (mut a, _) = sessions();
    let (mut sealer, mut opener) = a.open_stream(p0).unwrap();
    assert!(matches!(
        opener.open(&sealer.seal(b"secret").unwrap()),
        Err(Error::DecryptionFailed)
    ));

    let (_, mut different_session) = sessions();
    let mut opener =
        StreamOpener::new(&mut different_session, Direction::ControllerToDevice, p0).unwrap();
    assert!(matches!(opener.open(&record), Err(Error::DecryptionFailed)));
}

#[test]
fn both_halves_of_locally_and_remotely_opened_bidirectional_streams_work() {
    let (mut a, mut b) = sessions();
    for id in [0, 1, 2, 3] {
        let preamble = StreamPreamble::new(id, ChannelType::Control);
        let ((mut a_send, mut a_receive), (mut b_send, mut b_receive)) = if id % 2 == 0 {
            (
                a.open_stream(preamble).unwrap(),
                b.accept_stream(preamble).unwrap(),
            )
        } else {
            (
                a.accept_stream(preamble).unwrap(),
                b.open_stream(preamble).unwrap(),
            )
        };
        assert_eq!(
            b_receive.open(&a_send.seal(b"request").unwrap()).unwrap(),
            b"request"
        );
        assert_eq!(
            a_receive.open(&b_send.seal(b"response").unwrap()).unwrap(),
            b"response"
        );
    }
}

#[test]
fn preambles_and_stream_guards_accept_reordering_and_reject_reuse_or_wrong_parity() {
    let preamble = StreamPreamble::new(0x0102030405060708, ChannelType::Agent);
    assert_eq!(preamble.to_bytes(), [1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 10]);
    assert_eq!(preamble.channel().unwrap(), ChannelType::Agent);
    assert_eq!(
        StreamPreamble::from_bytes(preamble.to_bytes()).unwrap(),
        preamble
    );
    let mut unknown = preamble.to_bytes();
    unknown[8..].copy_from_slice(&u32::MAX.to_be_bytes());
    assert!(matches!(
        StreamPreamble::from_bytes(unknown),
        Err(Error::UnsupportedChannel(u32::MAX))
    ));
    for role in [SessionRole::Controller, SessionRole::Device] {
        let mut guard = StreamIdGuard::new(role);
        let start = if role == SessionRole::Controller {
            0
        } else {
            1
        };
        assert!(matches!(
            guard.accept(start ^ 1),
            Err(Error::InvalidStreamId)
        ));
        guard.accept(start).unwrap();
        assert!(matches!(guard.accept(start), Err(Error::InvalidStreamId)));
        guard.accept(start + 4).unwrap();
        guard.accept(start + 2).unwrap();
        let last = if start == 0 { u64::MAX - 1 } else { u64::MAX };
        guard.accept(last).unwrap();
        guard.accept(start + 6).unwrap();
        assert!(matches!(guard.accept(last), Err(Error::InvalidStreamId)));
        assert!(matches!(
            guard.accept(start + 2),
            Err(Error::InvalidStreamId)
        ));
    }
}

#[test]
fn bidirectional_streams_decrypt_when_accepted_in_reverse_order() {
    for device_opens in [false, true] {
        let (mut local, mut peer) = sessions();
        if device_opens {
            std::mem::swap(&mut local, &mut peer);
        }
        let start = u64::from(device_opens);
        let first = StreamPreamble::new(start, ChannelType::Video);
        let second = StreamPreamble::new(start + 2, ChannelType::Cursor);
        let (mut first_send, mut first_recv) = local.open_stream(first).unwrap();
        let (mut second_send, mut second_recv) = local.open_stream(second).unwrap();
        for (preamble, send, recv) in [
            (second, &mut second_send, &mut second_recv),
            (first, &mut first_send, &mut first_recv),
        ] {
            let (mut reply, mut incoming) = peer.accept_stream(preamble).unwrap();
            assert_eq!(
                incoming.open(&send.seal(b"request").unwrap()).unwrap(),
                b"request"
            );
            assert_eq!(
                recv.open(&reply.seal(b"response").unwrap()).unwrap(),
                b"response"
            );
            assert!(matches!(
                peer.accept_stream(preamble),
                Err(Error::InvalidStreamId)
            ));
        }
    }
}

#[test]
fn sessions_prevent_duplicate_contexts_and_wrong_directions() {
    let (mut a, mut b) = sessions();
    let p0 = StreamPreamble::new(0, ChannelType::Control);
    let p1 = StreamPreamble::new(1, ChannelType::Control);
    assert!(matches!(
        StreamSealer::new(&mut a, Direction::DeviceToController, p0),
        Err(Error::InvalidState)
    ));
    assert!(matches!(a.open_stream(p1), Err(Error::InvalidStreamId)));
    assert!(matches!(b.accept_stream(p1), Err(Error::InvalidStreamId)));
    a.open_stream(p0).unwrap();
    b.accept_stream(p0).unwrap();
    assert!(matches!(a.open_stream(p0), Err(Error::InvalidStreamId)));
    assert!(matches!(b.accept_stream(p0), Err(Error::InvalidStreamId)));
    assert!(matches!(
        StreamSealer::new(&mut a, Direction::ControllerToDevice, p0),
        Err(Error::InvalidStreamId)
    ));
    assert!(matches!(
        StreamOpener::new(&mut b, Direction::ControllerToDevice, p0),
        Err(Error::InvalidStreamId)
    ));
    assert!(matches!(
        DatagramSealer::new(&mut a, Direction::DeviceToController),
        Err(Error::InvalidState)
    ));
    DatagramSealer::new(&mut a, Direction::ControllerToDevice).unwrap();
    DatagramOpener::new(&mut b, Direction::ControllerToDevice).unwrap();
    assert!(matches!(
        DatagramSealer::new(&mut a, Direction::ControllerToDevice),
        Err(Error::InvalidState)
    ));
    assert!(matches!(
        DatagramOpener::new(&mut b, Direction::ControllerToDevice),
        Err(Error::InvalidState)
    ));
}

#[test]
fn fragmented_input_preserves_partial_records_and_detects_truncated_eof() {
    let (mut sealer, mut opener) = stream_pair();
    let messages = [b"first".as_slice(), b"second", b""];
    let records: Vec<_> = messages
        .iter()
        .map(|text| sealer.seal(text).unwrap())
        .collect();
    let joined: Vec<_> = records.iter().flatten().copied().collect();
    for chunk_size in 1..=joined.len() {
        let mut buffer = Vec::new();
        let mut extracted = Vec::new();
        for fragment in joined.chunks(chunk_size) {
            buffer.extend_from_slice(fragment);
            while let Some(record) = take_record(&mut buffer).unwrap() {
                extracted.push(record);
            }
        }
        assert_eq!(extracted, records);
        finish_records(&buffer).unwrap();
    }
    for (message, record) in messages.into_iter().zip(records.iter()) {
        assert_eq!(opener.open(record).unwrap(), message);
    }
    for cut in 1..records[0].len() {
        let mut buffer = records[0][..cut].to_vec();
        assert!(take_record(&mut buffer).unwrap().is_none());
        assert!(matches!(finish_records(&buffer), Err(Error::InvalidRecord)));
    }
    for length in [0u32, 15, MAX_PLAINTEXT_LEN as u32 + 17, u32::MAX] {
        assert!(matches!(
            take_record(&mut length.to_be_bytes().to_vec()),
            Err(Error::InvalidRecord)
        ));
    }
}

#[test]
fn datagrams_accept_reordering_reject_duplicates_and_apply_exact_window_boundaries() {
    let (mut sealer, mut opener) = datagram_pair();
    let records: Vec<_> = (0u32..2051)
        .map(|i| sealer.seal(&i.to_be_bytes()).unwrap())
        .collect();
    assert_eq!(&records[1][..8], &1u64.to_be_bytes());
    assert_eq!(opener.open(&records[2]).unwrap(), 2u32.to_be_bytes());
    assert_eq!(opener.open(&records[0]).unwrap(), 0u32.to_be_bytes());
    assert_eq!(opener.open(&records[1]).unwrap(), 1u32.to_be_bytes());
    assert!(matches!(
        opener.open(&records[1]),
        Err(Error::ReplayDetected)
    ));
    assert_eq!(opener.open(&records[2050]).unwrap(), 2050u32.to_be_bytes());
    assert_eq!(opener.open(&records[3]).unwrap(), 3u32.to_be_bytes()); // age 2047
    assert!(matches!(
        opener.open(&records[2]),
        Err(Error::ReplayDetected)
    )); // age 2048
    assert!(matches!(
        opener.open(&records[0]),
        Err(Error::ReplayDetected)
    ));
    assert!(matches!(
        opener.open(&records[3]),
        Err(Error::ReplayDetected)
    ));
}

#[test]
fn invalid_datagrams_cannot_poison_the_replay_window() {
    let (mut sealer, mut opener) = datagram_pair();
    let first = sealer.seal(b"first").unwrap();
    let mut forged_high = first.clone();
    forged_high[..8].copy_from_slice(&10000u64.to_be_bytes());
    assert!(matches!(
        opener.open(&forged_high),
        Err(Error::DecryptionFailed)
    ));
    let mut damaged = first.clone();
    damaged[8] ^= 1;
    assert!(matches!(
        opener.open(&damaged),
        Err(Error::DecryptionFailed)
    ));
    assert!(matches!(
        opener.open(&first[..10]),
        Err(Error::InvalidRecord)
    ));
    assert_eq!(opener.open(&first).unwrap(), b"first");
    let second = sealer.seal(b"second").unwrap();
    assert_eq!(opener.open(&second).unwrap(), b"second");
    assert!(matches!(opener.open(&first), Err(Error::ReplayDetected)));
}

#[test]
fn datagrams_are_separated_from_streams_opposite_direction_and_other_sessions() {
    let (mut a, mut b) = sessions();
    let mut sealer = DatagramSealer::new(&mut a, Direction::ControllerToDevice).unwrap();
    let mut reflected = DatagramOpener::new(&mut a, Direction::DeviceToController).unwrap();
    let record = sealer.seal(b"datagram").unwrap();
    assert!(matches!(
        reflected.open(&record),
        Err(Error::DecryptionFailed)
    ));
    let mut stream = StreamOpener::new(
        &mut b,
        Direction::ControllerToDevice,
        StreamPreamble::new(0, ChannelType::Control),
    )
    .unwrap();
    let mut stream_record = ((record.len() - 8) as u32).to_be_bytes().to_vec();
    stream_record.extend_from_slice(&record[8..]);
    assert!(matches!(
        stream.open(&stream_record),
        Err(Error::DecryptionFailed)
    ));
    let (_, mut other) = sessions();
    let mut other = DatagramOpener::new(&mut other, Direction::ControllerToDevice).unwrap();
    assert!(matches!(other.open(&record), Err(Error::DecryptionFailed)));
}

#[test]
fn datagram_size_limits_do_not_consume_nonces() {
    let (mut sealer, mut opener) = datagram_pair();
    assert!(matches!(
        sealer.seal(&vec![0; MAX_PLAINTEXT_LEN + 1]),
        Err(Error::MessageTooLarge)
    ));
    for message in [vec![], vec![1; MAX_PLAINTEXT_LEN]] {
        let record = sealer.seal(&message).unwrap();
        assert_eq!(opener.open(&record).unwrap(), message);
    }
}
