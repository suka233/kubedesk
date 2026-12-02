use std::ops::Range;

use crate::{Error, Result};

fn start_code(data: &[u8], from: usize) -> Option<(usize, usize)> {
    let prefix = from
        + data[from..]
            .windows(3)
            .position(|bytes| bytes == [0, 0, 1])?;
    if prefix > from && data[prefix - 1] == 0 {
        Some((prefix - 1, prefix + 3))
    } else {
        Some((prefix, prefix + 3))
    }
}

/// NAL payload ranges, excluding start codes and trailing_zero_8bits.
pub(crate) fn nal_ranges(data: &[u8]) -> Result<impl Iterator<Item = Range<usize>> + '_> {
    let (first, offset) =
        start_code(data, 0).ok_or(Error::InvalidPacket("expected Annex B start code"))?;
    if data[..first].iter().any(|&byte| byte != 0) {
        return Err(Error::InvalidPacket("data precedes Annex B start code"));
    }
    let mut offset = Some(offset);
    Ok(std::iter::from_fn(move || {
        let start = offset?;
        let next = start_code(data, start);
        let end = next.map_or(data.len(), |(prefix, _)| prefix);
        offset = next.map(|(_, payload)| payload);
        let len = data[start..end]
            .iter()
            .rposition(|&byte| byte != 0)
            .map_or(0, |last| last + 1);
        Some(start..start + len)
    }))
}
