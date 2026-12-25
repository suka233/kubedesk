use super::{Context, FeatureEvent, MessageReceiver, MessageSender, message};
use crate::{
    Error, Result, Role,
    core::ChannelKind,
    runtime::{
        SecureSession,
        collaboration::{
            self, Peer,
            chat::{Binding, Delivery, legacy_text, validate_text},
        },
    },
};
use kd_proto::v1::{
    self as wire, Feature, GroupChatJoined, GroupChatMessage, GroupChatStatus as Status,
    Permission, group_chat::Update, session_message::Payload,
};
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{
    sync::{broadcast, mpsc, oneshot, watch},
    time::{Instant, timeout},
};

const SEND_LIMIT: usize = 32;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(10);

pub(super) fn negotiated(caps: &kd_proto::NegotiatedCapabilities) -> bool {
    collaboration::negotiated(caps)
        && caps.features.contains(&Feature::GroupChat)
        && caps.channels.contains(&wire::ChannelKind::Chat)
}

fn packet(update: Update) -> wire::SessionMessage {
    message(Payload::GroupChat(wire::GroupChat {
        update: Some(update),
    }))
}

fn plain(text: String) -> wire::SessionMessage {
    message(Payload::ChatMessage(wire::ChatMessage { text }))
}

/// Group membership changes and messages in the order received from the host.
#[derive(Clone, Debug)]
pub enum GroupChatUpdate {
    Joined(Option<GroupChatJoined>),
    Message(Arc<GroupChatMessage>),
}

struct Observation {
    state: watch::Sender<Option<GroupChatJoined>>,
    updates: broadcast::Sender<GroupChatUpdate>,
}

/// Controller access to live, host-attributed group messages.
#[derive(Clone)]
pub struct GroupChat {
    state: watch::Receiver<Option<GroupChatJoined>>,
    grants: watch::Receiver<Vec<Permission>>,
    messages: broadcast::Sender<Arc<GroupChatMessage>>,
    observation: Arc<Mutex<Observation>>,
    outgoing: mpsc::Sender<Post>,
}

impl GroupChat {
    /// Watches the join boundary. A missing value means chat is currently unavailable.
    pub fn state(&self) -> watch::Receiver<Option<GroupChatJoined>> {
        self.state.clone()
    }

    /// Receives live messages, including the sender's acknowledged messages.
    pub fn messages(&self) -> broadcast::Receiver<Arc<GroupChatMessage>> {
        self.messages.subscribe()
    }

    /// Reads the current join boundary and subscribes atomically to later updates.
    pub fn updates(
        &self,
    ) -> (
        Option<GroupChatJoined>,
        broadcast::Receiver<GroupChatUpdate>,
    ) {
        let observation = self.observation.lock().expect("chat observation poisoned");
        let state = *observation.state.borrow();
        (state, observation.updates.subscribe())
    }

    /// Sends text and waits for the host's acceptance or rate-limit response.
    pub async fn send(&self, text: impl Into<String>) -> Result<()> {
        let text = text.into();
        let mut state = self.state();
        let mut stale = None;
        loop {
            if !self.grants.borrow().contains(&Permission::Chat) {
                return Err(Error::PermissionDenied);
            }
            let rejoined = |joined: &Option<GroupChatJoined>| {
                joined.is_some_and(|joined| Some(joined.generation) != stale)
            };
            let generation = timeout(REQUEST_TIMEOUT, state.wait_for(rejoined))
                .await
                .map_err(|_| Error::Timeout)?
                .map_err(|_| Error::Closed)?
                .expect("joined chat")
                .generation;
            match self.send_at(generation, text.clone()).await {
                // A new grant can arrive before the join that comes with it.
                Err(Error::Unavailable) if stale.is_none() => stale = Some(generation),
                result => return result,
            }
        }
    }

    /// Sends to the named join generation, rejecting a stale draft after a desktop change.
    pub async fn send_at(&self, generation: u64, text: impl Into<String>) -> Result<()> {
        let text = text.into();
        validate_text(&text)?;
        if !self.grants.borrow().contains(&Permission::Chat) {
            return Err(Error::PermissionDenied);
        }
        if !self
            .state
            .borrow()
            .is_some_and(|joined| joined.generation == generation)
        {
            return Err(Error::Unavailable);
        }
        let (reply, result) = oneshot::channel();
        self.outgoing
            .try_send(Post {
                generation,
                text,
                reply,
            })
            .map_err(|error| match error {
                mpsc::error::TrySendError::Full(_) => Error::QueueFull,
                mpsc::error::TrySendError::Closed(_) => Error::Closed,
            })?;
        timeout(REQUEST_TIMEOUT, result)
            .await
            .map_err(|_| Error::Timeout)?
            .map_err(|_| Error::Closed)?
    }
}

struct Post {
    generation: u64,
    text: String,
    reply: oneshot::Sender<Result<()>>,
}

pub(super) struct Client {
    observation: Arc<Mutex<Observation>>,
    messages: broadcast::Sender<Arc<GroupChatMessage>>,
    outgoing: mpsc::Receiver<Post>,
}

impl Client {
    pub fn new(session: &SecureSession) -> (GroupChat, Self) {
        let (state, observed) = watch::channel(None);
        let (outgoing, incoming) = mpsc::channel(SEND_LIMIT);
        let messages = broadcast::channel(SEND_LIMIT).0;
        let observation = Arc::new(Mutex::new(Observation {
            state,
            updates: broadcast::channel(SEND_LIMIT).0,
        }));
        (
            GroupChat {
                state: observed,
                grants: session.permission_changes(),
                messages: messages.clone(),
                observation: observation.clone(),
                outgoing,
            },
            Self {
                observation,
                messages,
                outgoing: incoming,
            },
        )
    }

    pub async fn run(
        mut self,
        session: &SecureSession,
        events: &broadcast::Sender<FeatureEvent>,
    ) -> Result<()> {
        let (sender, mut receiver) = session.open_channel(ChannelKind::Chat).await?;
        let mut next_request = 0;
        let mut pending = BTreeMap::<u64, oneshot::Sender<Result<()>>>::new();
        loop {
            tokio::select! {
                incoming = receiver.recv() => {
                    match incoming?.payload {
                        Some(Payload::GroupChat(group)) => match group.update {
                            Some(Update::Joined(joined)) => self.joined(Some(joined)),
                            Some(Update::Left(_)) => self.joined(None),
                            Some(Update::Message(message)) => {
                                validate_text(&message.text)?;
                                let observation = self.observation.lock().expect("chat observation poisoned");
                                let Some(joined) = *observation.state.borrow() else { continue };
                                if message.sequence <= joined.after_sequence {
                                    continue;
                                }
                                let Some(author) = &message.sender else {
                                    return Err(Error::Protocol("missing group chat sender"));
                                };
                                if author.kind() == wire::ParticipantKind::Local {
                                    let _ = events.send(FeatureEvent::Chat(message.text.clone()));
                                }
                                let message = Arc::new(message);
                                let _ = self.messages.send(message.clone());
                                let _ = observation.updates.send(GroupChatUpdate::Message(message));
                            }
                            Some(Update::Reply(reply)) => {
                                if let Some(done) = pending.remove(&reply.request_id) {
                                    let result = match Status::try_from(reply.status) {
                                        Ok(Status::Ok) => Ok(()),
                                        Ok(Status::RateLimited) => Err(Error::RateLimited),
                                        Ok(Status::Denied) => Err(Error::PermissionDenied),
                                        Ok(Status::Invalid) => Err(Error::Protocol("invalid chat message")),
                                        _ => Err(Error::Unavailable),
                                    };
                                    let _ = done.send(result);
                                }
                            }
                            _ => {}
                        },
                        Some(Payload::ChatMessage(chat)) if session.permissions().contains(&Permission::Chat) => {
                            validate_text(&chat.text)?;
                            let _ = events.send(FeatureEvent::Chat(chat.text));
                        }
                        _ => {}
                    }
                }
                Some(post) = self.outgoing.recv() => {
                    if post.reply.is_closed() {
                        continue;
                    }
                    pending.retain(|_, reply| !reply.is_closed());
                    if pending.len() == SEND_LIMIT {
                        let _ = post.reply.send(Err(Error::QueueFull));
                        continue;
                    }
                    if !session.permissions().contains(&Permission::Chat) {
                        let _ = post.reply.send(Err(Error::PermissionDenied));
                        continue;
                    }
                    next_request += 1;
                    sender.send(packet(Update::Post(wire::GroupChatPost {
                        request_id: next_request,
                        text: post.text,
                        generation: post.generation,
                    }))).await?;
                    pending.insert(next_request, post.reply);
                }
            }
        }
    }

    fn joined(&self, joined: Option<GroupChatJoined>) {
        let observation = self.observation.lock().expect("chat observation poisoned");
        observation.state.send_replace(joined);
        let _ = observation.updates.send(GroupChatUpdate::Joined(joined));
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.joined(None);
    }
}

pub(super) struct Feed {
    state: watch::Receiver<Binding>,
    messages: broadcast::Receiver<Delivery>,
}

impl Feed {
    pub fn new(peer: &Peer) -> Self {
        let (state, messages) = peer.chat.subscribe();
        Self { state, messages }
    }

    pub async fn serve(
        mut self,
        ctx: Arc<Context>,
        sender: MessageSender,
        mut receiver: MessageReceiver,
    ) -> Result<()> {
        let mut seen = Binding::default();
        loop {
            let binding = *self.state.borrow_and_update();
            if binding != seen {
                let update = match binding.joined {
                    Some(joined) => Update::Joined(joined),
                    None => Update::Left(wire::GroupChatLeft {}),
                };
                sender
                    .send_if(packet(update), || *self.state.borrow() == binding)
                    .await?;
                seen = binding;
            }
            tokio::select! {
                biased;
                changed = self.state.changed() => changed.map_err(|_| Error::Closed)?,
                incoming = receiver.recv() => if let Some(Payload::GroupChat(group)) = incoming?.payload
                    && let Some(Update::Post(post)) = group.update
                    && post.request_id != 0
                {
                    let status = post_result(&ctx, Some(post.generation), post.text, &sender).await;
                    sender.send(packet(Update::Reply(wire::GroupChatReply {
                        request_id: post.request_id, status: status as i32,
                    }))).await?;
                },
                delivery = self.messages.recv() => match delivery {
                    Ok(delivery) => {
                        let allowed = || self.state.borrow().revision == delivery.revision;
                        sender.send_if(packet(Update::Message((*delivery.message).clone())), allowed).await?;
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(broadcast::error::RecvError::Closed) => return Ok(()),
                },
            }
        }
    }

    pub async fn deliver_legacy(mut self, ctx: Arc<Context>, own_id: u64) -> Result<()> {
        loop {
            let delivery = match self.messages.recv().await {
                Ok(delivery) => delivery,
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(broadcast::error::RecvError::Closed) => return Ok(()),
            };
            let allowed = || self.state.borrow().revision == delivery.revision;
            if delivery
                .message
                .sender
                .as_ref()
                .is_some_and(|sender| sender.id == own_id)
                || !allowed()
            {
                continue;
            }
            let sender = ctx.legacy_chat_sender().await?;
            sender
                .send_if(plain(legacy_text(&delivery.message)), allowed)
                .await?;
        }
    }
}

async fn post_result(
    ctx: &Context,
    generation: Option<u64>,
    text: String,
    sender: &MessageSender,
) -> Status {
    let result = ctx
        .collaboration
        .as_ref()
        .ok_or(Error::Unavailable)
        .and_then(|peer| peer.post_chat(generation, text.clone()));
    match result {
        Ok(()) => {
            ctx.session.mark_active();
            let _ = ctx.events.send(FeatureEvent::Chat(text.clone()));
            if ctx.options.echo_chat {
                let _ = sender.send(plain(text)).await;
            }
            Status::Ok
        }
        Err(Error::RateLimited) => Status::RateLimited,
        Err(Error::PermissionDenied) => Status::Denied,
        Err(Error::Protocol(_)) => Status::Invalid,
        Err(_) => Status::Unavailable,
    }
}

pub(super) async fn receive_legacy(
    ctx: Arc<Context>,
    sender: MessageSender,
    mut receiver: MessageReceiver,
) -> Result<()> {
    let mut last_notice: Option<Instant> = None;
    loop {
        let incoming = receiver.recv().await?;
        if ctx.require(Permission::Chat).is_err() {
            continue;
        }
        let Some(Payload::ChatMessage(chat)) = incoming.payload else {
            continue;
        };
        validate_text(&chat.text)?;
        if ctx.session.info().role != Role::Device {
            let _ = ctx.events.send(FeatureEvent::Chat(chat.text));
        } else if post_result(&ctx, None, chat.text, &sender).await == Status::RateLimited {
            let now = Instant::now();
            if last_notice.is_none_or(|at| now.duration_since(at) >= Duration::from_secs(1)) {
                let _ = sender.try_send(plain(Error::RateLimited.to_string()));
                last_notice = Some(now);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn sending_follows_a_rejoin_that_arrives_after_the_grant() {
        let joined = |generation| {
            Some(GroupChatJoined {
                generation,
                ..Default::default()
            })
        };
        let (state, observed) = watch::channel(joined(1));
        let (_grants, grants) = watch::channel(vec![Permission::Chat]);
        let (outgoing, mut posts) = mpsc::channel(SEND_LIMIT);
        let chat = GroupChat {
            state: observed,
            grants,
            messages: broadcast::channel(1).0,
            observation: Arc::new(Mutex::new(Observation {
                state: state.clone(),
                updates: broadcast::channel(1).0,
            })),
            outgoing,
        };
        let host = async {
            let stale = posts.recv().await.unwrap();
            assert_eq!(stale.generation, 1);
            stale.reply.send(Err(Error::Unavailable)).unwrap();
            state.send_replace(joined(2));
            let post = posts.recv().await.unwrap();
            assert_eq!((post.generation, post.text.as_str()), (2, "hello"));
            post.reply.send(Ok(())).unwrap();
            std::future::pending().await
        };
        tokio::select! {
            sent = chat.send("hello") => sent.unwrap(),
            () = host => unreachable!(),
        }
    }
}
