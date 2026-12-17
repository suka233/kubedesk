use kd_input::capture::Point;
use kd_proto::v1::{KvmEdge as Edge, KvmGroup, KvmMember, KvmPosition, KvmScreen};

pub(super) const MAX_MEMBERS: usize = 4;
const MAX_SCREENS: usize = 16;
const ALIGNMENT: f64 = 8.0;

pub(super) type Key = [u8; 32];

pub(super) fn screen_id(value: &str) -> Option<u64> {
    let id = value.parse::<u64>().ok()?;
    (id.to_string() == value).then_some(id)
}

pub(super) fn member_valid(member: &KvmMember) -> bool {
    !member.device_id.is_empty()
        && member.device_id.len() <= 128
        && !member.device_id.chars().any(char::is_control)
        && !member.name.is_empty()
        && member.name.len() <= 128
        && !member.name.chars().any(char::is_control)
        && member
            .public_key
            .as_slice()
            .try_into()
            .ok()
            .and_then(|bytes| kd_crypto::PublicIdentity::from_bytes(bytes).ok())
            .is_some()
        && !member.screens.is_empty()
        && member.screens.len() <= MAX_SCREENS
        && member.screens.iter().enumerate().all(|(i, screen)| {
            valid_screen(screen)
                && member.screens[..i]
                    .iter()
                    .all(|other| other.display_id != screen.display_id)
        })
}

pub(super) fn valid_screen(screen: &KvmScreen) -> bool {
    (1..=65536).contains(&screen.width)
        && (1..=65536).contains(&screen.height)
        && screen.x.abs() <= 1_000_000.0
        && screen.y.abs() <= 1_000_000.0
}

pub(super) fn group_valid(group: &KvmGroup) -> bool {
    group.id.len() == 16
        && group.revision != 0
        && group.revision != u64::MAX
        && group.editor_key.len() == 32
        && group.members.len() <= MAX_MEMBERS
        && group.removed_keys.len() <= 256
        && group.removed_keys.iter().all(|key| key.len() == 32)
        && group.members.iter().enumerate().all(|(i, member)| {
            member_valid(member)
                && !group.removed_keys.contains(&member.public_key)
                && group.members[..i].iter().all(|other| {
                    other.public_key != member.public_key && other.device_id != member.device_id
                })
        })
}

pub(super) fn member<'a>(group: &'a KvmGroup, key: &[u8]) -> Option<&'a KvmMember> {
    group.members.iter().find(|member| member.public_key == key)
}

pub(super) fn position(screen: &KvmScreen, edge: Edge, point: Point) -> KvmPosition {
    let (coordinate, start, length) = match edge {
        Edge::Left | Edge::Right => (point.y, screen.y, f64::from(screen.height)),
        _ => (point.x, screen.x, f64::from(screen.width)),
    };
    KvmPosition {
        display_id: screen.display_id,
        edge: edge as i32,
        fraction: ((coordinate - start) / length).clamp(0.0, 1.0),
    }
}

pub(super) fn point_at(screens: &[KvmScreen], pos: &KvmPosition, inset: f64) -> Option<Located> {
    let screen = screens
        .iter()
        .find(|screen| screen.display_id == pos.display_id)?;
    if !(0.0..=1.0).contains(&pos.fraction) {
        return None;
    }
    let x_max = f64::from(screen.width - 1);
    let y_max = f64::from(screen.height - 1);
    let x = (pos.fraction * f64::from(screen.width)).min(x_max);
    let y = (pos.fraction * f64::from(screen.height)).min(y_max);
    let (x, y) = match pos.edge() {
        Edge::Left => (inset.min(x_max), y),
        Edge::Right => ((x_max - inset).max(0.0), y),
        Edge::Top => (x, inset.min(y_max)),
        Edge::Bottom => (x, (y_max - inset).max(0.0)),
        Edge::Unspecified => return None,
    };
    Some(Located {
        display: pos.display_id,
        point: Point {
            x: screen.x + x,
            y: screen.y + y,
        },
    })
}

pub(super) fn opposite(edge: Edge) -> Edge {
    match edge {
        Edge::Left => Edge::Right,
        Edge::Right => Edge::Left,
        Edge::Top => Edge::Bottom,
        Edge::Bottom => Edge::Top,
        Edge::Unspecified => Edge::Unspecified,
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Located {
    pub display: u64,
    pub point: Point,
}

#[derive(Clone, Debug)]
pub(super) struct Travel {
    pub peer: Key,
    pub source: KvmPosition,
    pub destination: KvmPosition,
}

impl Travel {
    pub fn same_edge(&self, other: &Self) -> bool {
        self.peer == other.peer
            && self.source.edge == other.source.edge
            && self.source.display_id == other.source.display_id
            && self.destination.display_id == other.destination.display_id
    }
}

fn bounds(screen: &KvmScreen) -> (f64, f64) {
    (
        screen.x + f64::from(screen.width),
        screen.y + f64::from(screen.height),
    )
}

pub(super) fn contains(screen: &KvmScreen, point: Point) -> bool {
    let (right, bottom) = bounds(screen);
    point.x >= screen.x && point.x < right && point.y >= screen.y && point.y < bottom
}

pub(super) fn at_edge(screen: &KvmScreen, point: Point, edge: Edge) -> bool {
    let (right, bottom) = bounds(screen);
    match edge {
        Edge::Left => point.x <= screen.x,
        Edge::Right => point.x >= right - 1.0,
        Edge::Top => point.y <= screen.y,
        Edge::Bottom => point.y >= bottom - 1.0,
        Edge::Unspecified => false,
    }
}

pub(super) fn pushed_past(screen: &KvmScreen, point: Point, edge: Edge) -> bool {
    let (right, bottom) = bounds(screen);
    match edge {
        Edge::Left => point.x < screen.x,
        Edge::Right => point.x > right - 1.0,
        Edge::Top => point.y < screen.y,
        Edge::Bottom => point.y > bottom - 1.0,
        Edge::Unspecified => false,
    }
}

fn adjacent(source: &KvmScreen, target: &KvmScreen, point: Point, edge: Edge) -> Option<f64> {
    let (right, bottom) = bounds(source);
    let (tr, tb) = bounds(target);
    let (gap, along, span_start, span_end) = match edge {
        Edge::Left => (source.x - tr, point.y, target.y, tb),
        Edge::Right => (target.x - right, point.y, target.y, tb),
        Edge::Top => (source.y - tb, point.x, target.x, tr),
        Edge::Bottom => (target.y - bottom, point.x, target.x, tr),
        Edge::Unspecified => return None,
    };
    ((0.0..=ALIGNMENT).contains(&gap) && along >= span_start && along < span_end).then_some(gap)
}

pub(super) fn crossing(
    group: &KvmGroup,
    local: Key,
    pointer: Located,
    allowed: impl Fn(Key) -> bool,
) -> Option<Travel> {
    let own = member(group, &local)?;
    let source = own
        .screens
        .iter()
        .find(|screen| screen.display_id == pointer.display)?;
    let mut nearest: Option<(f64, Travel)> = None;
    for edge in [Edge::Left, Edge::Right, Edge::Top, Edge::Bottom] {
        if !at_edge(source, pointer.point, edge)
            || own.screens.iter().any(|target| {
                target.display_id != source.display_id
                    && adjacent(source, target, pointer.point, edge).is_some()
            })
        {
            continue;
        }
        for target in &group.members {
            let Ok(peer) = Key::try_from(target.public_key.as_slice()) else {
                continue;
            };
            if peer == local || !allowed(peer) {
                continue;
            }
            for screen in &target.screens {
                if let Some(gap) = adjacent(source, screen, pointer.point, edge)
                    && nearest.as_ref().is_none_or(|(previous, _)| gap < *previous)
                {
                    nearest = Some((
                        gap,
                        Travel {
                            peer,
                            source: position(source, edge, pointer.point),
                            destination: position(screen, opposite(edge), pointer.point),
                        },
                    ));
                }
            }
        }
    }
    nearest.map(|(_, travel)| travel)
}

pub(super) fn move_pointer(
    screens: &[KvmScreen],
    current: Located,
    dx: i32,
    dy: i32,
) -> Option<(Located, Point)> {
    let next = Point {
        x: current.point.x + f64::from(dx),
        y: current.point.y + f64::from(dy),
    };
    if let Some(screen) = screens.iter().find(|screen| contains(screen, next)) {
        return Some((
            Located {
                display: screen.display_id,
                point: next,
            },
            next,
        ));
    }
    let screen = screens
        .iter()
        .find(|screen| screen.display_id == current.display)?;
    let (right, bottom) = bounds(screen);
    let point = Point {
        x: next.x.clamp(screen.x, right - 1.0),
        y: next.y.clamp(screen.y, bottom - 1.0),
    };
    Some((
        Located {
            display: current.display,
            point,
        },
        next,
    ))
}

pub(super) fn place_new(group: &KvmGroup, member: &mut KvmMember) {
    let right = group
        .members
        .iter()
        .flat_map(|member| &member.screens)
        .map(|screen| bounds(screen).0)
        .fold(0.0, f64::max);
    let left = member
        .screens
        .iter()
        .map(|screen| screen.x)
        .fold(f64::INFINITY, f64::min);
    for screen in &mut member.screens {
        screen.x += right - left;
    }
}
