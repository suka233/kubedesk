use kd_codec::{DecodedFrame, EncodedPacket};

pub fn packets() -> Vec<EncodedPacket> {
    let bytes = include_bytes!("../fixtures/screen-av1.ivf");
    assert_eq!(&bytes[..4], b"DKIF");
    let mut offset = 32;
    let mut packets = Vec::new();
    while offset < bytes.len() {
        let length =
            u32::from_le_bytes(bytes[offset..offset + 4].try_into().expect("IVF size")) as usize;
        let index = packets.len();
        offset += 12;
        packets.push(EncodedPacket {
            data: bytes[offset..offset + length].to_vec(),
            keyframe: index == 0,
            pts: index as i64 * 1_000_000 / 30,
        });
        offset += length;
    }
    assert_eq!(packets.len(), 4);
    packets
}

#[allow(dead_code)]
pub fn frame(index: u32) -> DecodedFrame {
    let mut frame =
        DecodedFrame::new(64, 64, i64::from(index) * 1_000_000 / 30).expect("fixture dimensions");
    for y in 0..64 {
        for x in 0..64 {
            frame.planes[0][y * 64 + x] = 32 + ((x / 8 + y / 8 + index as usize) % 4) as u8 * 48;
        }
    }
    frame.planes[1].fill(96 + index as u8 * 4);
    frame.planes[2].fill(160 - index as u8 * 4);
    frame
}
