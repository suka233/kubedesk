use std::{fs::File, io::Write, path::Path};

use kd_sdk::{Result, VideoFrame};

// RGB8 PNG with filter None and stored DEFLATE blocks. No compression library
// is needed; independent PNG decoders validate the output in the integration test.
pub(crate) fn save(path: &Path, frame: &VideoFrame) -> Result<()> {
    let bgra = kd_sdk::frame_bgra(frame)?;
    let mut rows = Vec::with_capacity(bgra.len());
    for row in bgra.chunks_exact(frame.width as usize * 4) {
        rows.push(0);
        for pixel in row.chunks_exact(4) {
            rows.extend_from_slice(&[pixel[2], pixel[1], pixel[0]]);
        }
    }
    let mut zlib = vec![0x78, 0x01];
    let mut adler_a = 1u32;
    let mut adler_b = 0u32;
    let blocks = rows.chunks(65_535);
    let count = blocks.len();
    for (index, block) in blocks.enumerate() {
        zlib.push(u8::from(index + 1 == count));
        let len = block.len() as u16;
        zlib.extend_from_slice(&len.to_le_bytes());
        zlib.extend_from_slice(&(!len).to_le_bytes());
        zlib.extend_from_slice(block);
        for &byte in block {
            adler_a = (adler_a + u32::from(byte)) % 65_521;
            adler_b = (adler_b + adler_a) % 65_521;
        }
    }
    zlib.extend_from_slice(&((adler_b << 16) | adler_a).to_be_bytes());
    let mut file = File::create(path)?;
    file.write_all(b"\x89PNG\r\n\x1a\n")?;
    let mut header = Vec::from(frame.width.to_be_bytes());
    header.extend_from_slice(&frame.height.to_be_bytes());
    header.extend_from_slice(&[8, 2, 0, 0, 0]);
    chunk(&mut file, b"IHDR", &header)?;
    chunk(&mut file, b"IDAT", &zlib)?;
    chunk(&mut file, b"IEND", &[])?;
    Ok(())
}

fn chunk(file: &mut File, kind: &[u8; 4], bytes: &[u8]) -> std::io::Result<()> {
    file.write_all(&(bytes.len() as u32).to_be_bytes())?;
    file.write_all(kind)?;
    file.write_all(bytes)?;
    let mut crc = !0u32;
    for &byte in kind.iter().chain(bytes) {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            crc = (crc >> 1) ^ (0xedb8_8320 & (0u32.wrapping_sub(crc & 1)));
        }
    }
    file.write_all(&(!crc).to_be_bytes())
}
