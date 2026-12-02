use super::{LOCAL_ID, local_participant, unix_ms};
use crate::{Error, Result};
use kd_proto::{
    MAX_CHAT_TEXT_BYTES,
    v1::{GroupChatJoined, GroupChatMessage, Participant},
};
use std::{
    collections::{BTreeMap, VecDeque},
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    sync::{broadcast, watch},
    time::Instant,
};

const ROOM_QUEUE: usize = 32;
const PER_SECOND: usize = 5;

/// One chat message as observed by the host application.
#[derive(Clone, Debug)]
pub struct HostGroupChatMessage {
    /// Zero for the standalone desktop, or a Windows login key.
    pub desktop_id: u64,
    /// Host-attributed message and timestamp.
    pub message: Arc<GroupChatMessage>,
}

/// Local sending and live observation for the group on each hosted desktop.
#[derive(Clone)]
pub struct HostGroupChat {
    rooms: Arc<Mutex<BTreeMap<u64, Room>>>,
    messages: broadcast::Sender<HostGroupChatMessage>,
}

impl HostGroupChat {
    pub(super) fn new() -> Self {
        Self {
            rooms: Arc::default(),
            messages: broadcast::channel(ROOM_QUEUE).0,
        }
    }

    /// Subscribes to newly sent messages, including the host's own messages.
    pub fn messages(&self) -> broadcast::Receiver<HostGroupChatMessage> {
        self.messages.subscribe()
    }

    /// Sends a message from the local participant to this desktop's chat group.
    pub fn send(&self, desktop: u64, text: impl Into<String>) -> Result<()> {
        let text = text.into();
        validate_text(&text)?;
        let mut rooms = self.rooms.lock().expect("chat rooms poisoned");
        let room = rooms.get_mut(&desktop).ok_or(Error::Unavailable)?;
        room.local_rate.take()?;
        self.publish(room, desktop, local_participant(), text);
        Ok(())
    }

    pub(super) fn attach(
        &self,
        desktop: u64,
        participant: Participant,
        inbox: Inbox,
        granted: bool,
    ) {
        let mut rooms = self.rooms.lock().expect("chat rooms poisoned");
        let room = rooms.entry(desktop).or_default();
        inbox.set_joined(granted.then(|| join(participant.id, room.sequence)));
        room.members
            .insert(participant.id, Member { participant, inbox });
    }

    pub(super) fn detach(&self, desktop: u64, participant: u64) {
        let mut rooms = self.rooms.lock().expect("chat rooms poisoned");
        if let Some(room) = rooms.get_mut(&desktop) {
            if let Some(member) = room.members.remove(&participant) {
                member.inbox.set_joined(None);
            }
            if room.members.is_empty() {
                rooms.remove(&desktop);
            }
        }
    }

    pub(super) fn permissions(&self, desktop: u64, participant: u64, granted: bool) {
        let rooms = self.rooms.lock().expect("chat rooms poisoned");
        if let Some(room) = rooms.get(&desktop)
            && let Some(member) = room.members.get(&participant)
            && member.inbox.state.borrow().joined.is_some() != granted
        {
            member
                .inbox
                .set_joined(granted.then(|| join(participant, room.sequence)));
        }
    }

    pub(super) fn post(
        &self,
        participant: u64,
        generation: Option<u64>,
        text: String,
    ) -> Result<()> {
        validate_text(&text)?;
        let mut rooms = self.rooms.lock().expect("chat rooms poisoned");
        let (&desktop, room) = rooms
            .iter_mut()
            .find(|(_, room)| room.members.contains_key(&participant))
            .ok_or(Error::Unavailable)?;
        let member = &room.members[&participant];
        let binding = *member.inbox.state.borrow();
        if binding.joined.is_none() {
            return Err(Error::PermissionDenied);
        }
        if generation.is_some_and(|generation| generation != binding.revision) {
            return Err(Error::Unavailable);
        }
        member
            .inbox
            .rate
            .lock()
            .expect("chat rate poisoned")
            .take()?;
        let sender = member.participant.clone();
        self.publish(room, desktop, sender, text);
        Ok(())
    }

    fn publish(&self, room: &mut Room, desktop_id: u64, sender: Participant, text: String) {
        room.sequence += 1;
        let message = Arc::new(GroupChatMessage {
            sequence: room.sequence,
            sender: Some(sender),
            sent_at_ms: unix_ms(),
            text,
        });
        for member in room.members.values() {
            let binding = *member.inbox.state.borrow();
            if binding.joined.is_some() {
                let _ = member.inbox.messages.send(Delivery {
                    revision: binding.revision,
                    message: message.clone(),
                });
            }
        }
        let _ = self.messages.send(HostGroupChatMessage {
            desktop_id,
            message,
        });
    }
}

fn join(id: u64, after_sequence: u64) -> GroupChatJoined {
    GroupChatJoined {
        self_id: id,
        after_sequence,
        at_ms: unix_ms(),
        generation: 0,
    }
}

#[derive(Default)]
struct Room {
    sequence: u64,
    local_rate: Rate,
    members: BTreeMap<u64, Member>,
}

struct Member {
    participant: Participant,
    inbox: Inbox,
}

#[derive(Default)]
struct Rate(VecDeque<Instant>);

impl Rate {
    fn take(&mut self) -> Result<()> {
        let now = Instant::now();
        while self
            .0
            .front()
            .is_some_and(|at| now.duration_since(*at) >= Duration::from_secs(1))
        {
            self.0.pop_front();
        }
        if self.0.len() == PER_SECOND {
            return Err(Error::RateLimited);
        }
        self.0.push_back(now);
        Ok(())
    }
}

#[derive(Clone, Copy, Default, PartialEq)]
pub(in crate::runtime) struct Binding {
    pub revision: u64,
    pub joined: Option<GroupChatJoined>,
}

#[derive(Clone)]
pub(in crate::runtime) struct Delivery {
    pub revision: u64,
    pub message: Arc<GroupChatMessage>,
}

#[derive(Clone)]
pub(in crate::runtime) struct Inbox {
    state: watch::Sender<Binding>,
    messages: broadcast::Sender<Delivery>,
    rate: Arc<Mutex<Rate>>,
}

impl Inbox {
    pub(super) fn new() -> Self {
        Self {
            state: watch::channel(Binding::default()).0,
            messages: broadcast::channel(ROOM_QUEUE).0,
            rate: Arc::default(),
        }
    }

    fn set_joined(&self, mut joined: Option<GroupChatJoined>) {
        self.state.send_modify(|binding| {
            binding.revision += 1;
            if let Some(joined) = &mut joined {
                joined.generation = binding.revision;
            }
            binding.joined = joined;
        });
    }

    pub(in crate::runtime) fn subscribe(
        &self,
    ) -> (watch::Receiver<Binding>, broadcast::Receiver<Delivery>) {
        (self.state.subscribe(), self.messages.subscribe())
    }
}

pub(in crate::runtime) fn validate_text(text: &str) -> Result<()> {
    if text.len() > MAX_CHAT_TEXT_BYTES {
        return Err(Error::Protocol("chat message exceeds limit"));
    }
    Ok(())
}

pub(in crate::runtime) fn legacy_text(message: &GroupChatMessage) -> String {
    let (name, id) = message.sender.as_ref().map_or(("", LOCAL_ID), |sender| {
        (sender.display_name.as_str(), sender.id)
    });
    let mut prefix = if name.is_empty() {
        format!("{id}：")
    } else {
        format!("{name}：")
    };
    let mut end = message.text.len().min(MAX_CHAT_TEXT_BYTES - prefix.len());
    while !message.text.is_char_boundary(end) {
        end -= 1;
    }
    prefix.push_str(&message.text[..end]);
    prefix
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::sync::broadcast::error::TryRecvError;

    #[test]
    fn desktop_and_grant_changes_create_new_live_delivery_boundaries() {
        let host = HostGroupChat::new();
        let a = Inbox::new();
        let b = Inbox::new();
        let (a_state, mut a_messages) = a.subscribe();
        let (b_state, mut b_messages) = b.subscribe();
        let participant = |id| Participant {
            id,
            display_name: format!("Viewer {id}"),
            ..Default::default()
        };
        host.attach(1, participant(1), a.clone(), true);
        host.attach(2, participant(2), b, true);
        host.send(1, "queued on the first desktop").unwrap();
        let first_binding = *a_state.borrow();
        assert!(matches!(b_messages.try_recv(), Err(TryRecvError::Empty)));

        host.send(2, "before the new viewer joins").unwrap();
        assert_eq!(b_messages.try_recv().unwrap().message.sequence, 1);
        host.detach(1, 1);
        host.attach(2, participant(1), a, true);
        let current = *a_state.borrow();
        assert_ne!(current.revision, first_binding.revision);
        assert_eq!(current.joined.unwrap().after_sequence, 1);
        assert_ne!(a_messages.try_recv().unwrap().revision, current.revision);
        assert!(matches!(a_messages.try_recv(), Err(TryRecvError::Empty)));

        assert!(matches!(
            host.post(1, Some(first_binding.revision), "stale draft".into()),
            Err(Error::Unavailable)
        ));
        assert!(matches!(b_messages.try_recv(), Err(TryRecvError::Empty)));
        host.permissions(2, 1, false);
        assert!(a_state.borrow().joined.is_none());
        assert!(matches!(
            host.post(1, None, "denied".into()),
            Err(Error::PermissionDenied)
        ));
        host.post(2, None, "while the grant is off".into()).unwrap();
        assert!(matches!(a_messages.try_recv(), Err(TryRecvError::Empty)));
        host.permissions(2, 1, true);
        assert_eq!(a_state.borrow().joined.unwrap().after_sequence, 2);
        host.post(2, None, "after the grant returns".into())
            .unwrap();
        let message = a_messages.try_recv().unwrap();
        assert_eq!(message.revision, a_state.borrow().revision);
        assert_eq!(message.message.sequence, 3);
        assert_eq!(b_state.borrow().joined.unwrap().after_sequence, 0);
    }

    #[test]
    fn legacy_prefix_preserves_utf8_and_the_byte_limit() {
        let message = GroupChatMessage {
            sender: Some(Participant {
                display_name: "Viewer".into(),
                ..Default::default()
            }),
            text: "😊".repeat(MAX_CHAT_TEXT_BYTES / 4),
            ..Default::default()
        };
        let text = legacy_text(&message);
        assert!(text.starts_with("Viewer："));
        assert!(text.ends_with("😊"));
        assert!(text.len() <= MAX_CHAT_TEXT_BYTES && text.len() > MAX_CHAT_TEXT_BYTES - 4);
    }
}
