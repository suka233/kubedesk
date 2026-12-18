use crate::{CaptureError, Point, Result};

pub const SLOT_COUNT: u32 = 4;
pub const VERSION: u32 = 1;

/// A requested virtual display mode in physical pixels and whole Hertz.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Mode {
    /// Horizontal pixels.
    pub width: u32,
    /// Vertical pixels.
    pub height: u32,
    /// Refresh rate in Hertz.
    pub hz: u32,
}

impl Mode {
    /// Checks the driver and encoder limits before changing the display.
    pub fn validate(self) -> Result<()> {
        if (320..=3840).contains(&self.width)
            && (320..=3840).contains(&self.height)
            && self.width.min(self.height) <= 2400
            && self.width.is_multiple_of(2)
            && self.height.is_multiple_of(2)
            && matches!(self.hz, 60 | 120 | 144)
        {
            Ok(())
        } else {
            Err(CaptureError::InvalidInput(
                "expected even dimensions within 3840×2400 (either orientation), at least 320 pixels per side, and 60, 120 or 144 Hz".into(),
            ))
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Record {
    pub slot: u32,
    pub mode: Mode,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Target {
    pub adapter_low: u32,
    pub adapter_high: i32,
    pub id: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Endpoint {
    pub display: Record,
    pub target: Target,
}

pub(super) const fn ioctl(operation: u32) -> u32 {
    (0x22 << 16) | (3 << 14) | (operation << 2)
}

pub(super) fn encode<const WORDS: usize, const BYTES: usize>(words: [u32; WORDS]) -> [u8; BYTES] {
    assert_eq!(WORDS * 4, BYTES);
    let mut bytes = [0; BYTES];
    for (word, chunk) in words.into_iter().zip(bytes.chunks_exact_mut(4)) {
        chunk.copy_from_slice(&word.to_le_bytes());
    }
    bytes
}

pub(super) fn decode<const BYTES: usize, const WORDS: usize>(bytes: [u8; BYTES]) -> [u32; WORDS] {
    assert_eq!(WORDS * 4, BYTES);
    let mut words = [0; WORDS];
    for (chunk, word) in bytes.chunks_exact(4).zip(&mut words) {
        *word = u32::from_le_bytes([chunk[0], chunk[1], chunk[2], chunk[3]]);
    }
    words
}

fn bad_response() -> CaptureError {
    CaptureError::Platform("invalid virtual display driver response".into())
}

impl Record {
    pub(super) fn request(self) -> [u8; 20] {
        encode([
            VERSION,
            self.slot,
            self.mode.width,
            self.mode.height,
            self.mode.hz,
        ])
    }

    fn from_words(slot: u32, width: u32, height: u32, hz: u32) -> Result<Self> {
        let mode = Mode { width, height, hz };
        if !(1..=SLOT_COUNT).contains(&slot) || mode.validate().is_err() {
            return Err(bad_response());
        }
        Ok(Self { slot, mode })
    }
}

impl Endpoint {
    pub(super) fn from_response(bytes: [u8; 32]) -> Result<Self> {
        let [version, slot, width, height, hz, low, high, id] = decode(bytes);
        if version != VERSION {
            return Err(bad_response());
        }
        Ok(Self {
            display: Record::from_words(slot, width, height, hz)?,
            target: Target {
                adapter_low: low,
                adapter_high: high as i32,
                id,
            },
        })
    }
}

pub(super) fn inventory(bytes: [u8; 68]) -> Result<Vec<Record>> {
    let [version, records @ ..]: [u32; 17] = decode(bytes);
    if version != VERSION {
        return Err(bad_response());
    }
    let mut displays = Vec::new();
    for (index, record) in records.chunks_exact(4).enumerate() {
        match record {
            [0, 0, 0, 0] => {}
            &[slot, width, height, hz] if slot == index as u32 + 1 => {
                displays.push(Record::from_words(slot, width, height, hz)?);
            }
            _ => return Err(bad_response()),
        }
    }
    Ok(displays)
}

pub use crate::DisplaySide as Placement;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct LayoutItem<K> {
    pub id: K,
    pub origin: Point,
    pub width: u32,
    pub height: u32,
}

pub(super) fn place<K>(items: &[LayoutItem<K>], placement: Placement, size: (u32, u32)) -> Point {
    let Some(primary) = items.iter().find(|item| item.origin == Point::default()) else {
        return Point::default();
    };
    let bounds = |item: &LayoutItem<K>| crate::Rect {
        x: item.origin.x,
        y: item.origin.y,
        width: item.width,
        height: item.height,
    };
    placement.origin(bounds(primary), items.iter().map(bounds), size)
}

pub(super) fn relative_to(origin: Point, primary: Point) -> Point {
    Point {
        x: origin.x.saturating_sub(primary.x),
        y: origin.y.saturating_sub(primary.y),
    }
}

/// Positions recorded before making the virtual display primary.
#[derive(Clone, Debug)]
pub(super) struct Arrangement<K>(Vec<LayoutItem<K>>);

impl<K: Copy + Eq> Arrangement<K> {
    pub(super) fn record(items: Vec<LayoutItem<K>>) -> Self {
        Self(items)
    }

    pub(super) fn restore(&self, current: &mut [LayoutItem<K>]) -> bool {
        let Some(primary) = self.0.iter().find(|item| item.origin == Point::default()) else {
            return false;
        };
        let Some(live_primary) = current.iter().find(|item| item.id == primary.id) else {
            return false;
        };
        let live_origin = live_primary.origin;
        for item in current {
            item.origin = self.0.iter().find(|saved| saved.id == item.id).map_or_else(
                || relative_to(item.origin, live_origin),
                |saved| saved.origin,
            );
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MODE: Mode = Mode {
        width: 3840,
        height: 2400,
        hz: 144,
    };

    #[test]
    fn driver_request_response_and_inventory() {
        assert_eq!(ioctl(0x800), 0x22e000);
        assert_eq!(ioctl(0x803), 0x22e00c);
        assert_eq!(
            Record {
                slot: 3,
                mode: MODE
            }
            .request(),
            [
                1, 0, 0, 0, 3, 0, 0, 0, 0, 15, 0, 0, 96, 9, 0, 0, 144, 0, 0, 0
            ]
        );
        let response = encode([1, 3, 3840, 2400, 144, 7, u32::MAX, 42]);
        let endpoint = Endpoint::from_response(response).unwrap();
        assert_eq!(
            endpoint.display,
            Record {
                slot: 3,
                mode: MODE
            }
        );
        assert_eq!(
            endpoint.target,
            Target {
                adapter_low: 7,
                adapter_high: -1,
                id: 42
            }
        );
        let mut list = [0; 17];
        list[0] = VERSION;
        list[9..13].copy_from_slice(&[3, 3840, 2400, 144]);
        assert_eq!(inventory(encode(list)).unwrap(), [endpoint.display]);
        list[9] = 1;
        assert!(matches!(
            inventory(encode(list)),
            Err(CaptureError::Platform(_))
        ));
        assert!(Endpoint::from_response(encode([2, 3, 3840, 2400, 144, 7, 0, 42])).is_err());
    }

    #[test]
    fn mode_limits() {
        assert!(MODE.validate().is_ok());
        assert!(
            Mode {
                width: 2400,
                height: 3840,
                hz: 120
            }
            .validate()
            .is_ok()
        );
        assert!(
            Mode {
                width: 2402,
                height: 3840,
                ..MODE
            }
            .validate()
            .is_err()
        );
        assert!(
            Mode {
                height: 2416,
                ..MODE
            }
            .validate()
            .is_err()
        );
        assert!(
            Mode {
                width: 1919,
                ..MODE
            }
            .validate()
            .is_err()
        );
        assert!(Mode { hz: 59, ..MODE }.validate().is_err());
    }

    #[test]
    fn driver_edid_has_stable_identity_and_extended_timing() {
        // Generated by mode_test --edid-3840x2400-144.
        let fixture =
            include_str!("../../../../../native/windows/virtual-display/mode-3840x2400-144.hex")
                .trim();
        let data: Vec<_> = (0..fixture.len())
            .step_by(2)
            .map(|i| u8::from_str_radix(&fixture[i..i + 2], 16).unwrap())
            .collect();
        assert_eq!(data.len(), 256);
        for block in data.chunks_exact(128) {
            assert_eq!(block.iter().copied().fold(0, u8::wrapping_add), 0);
        }
        assert_eq!(&data[8..16], &[0x2c, 0x98, 1, 0, 1, 0, 0, 0]);
        assert_eq!(data[126], 1);
        let t = &data[136..156];
        let size = |i| u32::from(u16::from_le_bytes([t[i], t[i + 1]])) + 1;
        let clock = (u32::from_le_bytes([t[0], t[1], t[2], 0]) + 1) * 10000;
        assert_eq!((size(4), size(12)), (MODE.width, MODE.height));
        assert_eq!(clock, (size(4) + size(6)) * (size(12) + size(14)) * MODE.hz);
    }

    fn item(id: u32, x: i32, y: i32) -> LayoutItem<u32> {
        LayoutItem {
            id,
            origin: Point { x, y },
            width: 1920,
            height: 1080,
        }
    }

    #[test]
    fn places_right_without_overlapping_displays_on_that_row() {
        let items = [
            item(1, 0, 0),
            item(2, 1920, -200),
            item(3, 3840, 0),
            item(4, 0, 1080),
        ];
        assert_eq!(
            place(&items, Placement::Right, (1600, 1440)),
            Point { x: 5760, y: 0 }
        );
        assert_eq!(Placement::default(), Placement::Right);
    }

    #[test]
    fn places_right_beyond_a_portrait_display_offset_from_the_primary() {
        let items = [
            LayoutItem {
                width: 3840,
                height: 2160,
                ..item(1, 0, 0)
            },
            LayoutItem {
                width: 2160,
                height: 3840,
                ..item(2, 5760, -341)
            },
            LayoutItem {
                width: 3840,
                height: 1620,
                ..item(3, 1085, 3240)
            },
        ];
        assert_eq!(
            place(&items, Placement::Right, (2400, 3840)),
            Point { x: 7920, y: 0 }
        );
    }

    #[test]
    fn restores_positions_with_display_changes() {
        let recorded =
            Arrangement::record(vec![item(1, 0, 0), item(2, -1920, 0), item(3, 0, -1080)]);
        let mut current = [item(1, -1920, 0), item(2, -3840, 0), item(4, 0, 1080)];
        assert!(recorded.restore(&mut current));
        assert_eq!(
            current,
            [item(1, 0, 0), item(2, -1920, 0), item(4, 1920, 1080)]
        );
        assert!(!recorded.restore(&mut current[1..]));
    }
}
