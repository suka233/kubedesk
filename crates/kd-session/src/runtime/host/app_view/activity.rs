use std::{
    hash::{BuildHasher, RandomState},
    sync::{Once, atomic::Ordering},
    time::{SystemTime, UNIX_EPOCH},
};

use crate::runtime::{
    MAX_APP_BADGE_BYTES, MAX_APP_NAME_BYTES, MAX_APP_NOTIFICATION_BODY_BYTES,
    MAX_APP_NOTIFICATION_TITLE_BYTES,
};

use super::*;

const BADGE_INTERVAL: Duration = Duration::from_secs(2);
const NOTIFICATIONS_PER_SECOND: usize = 3;
const MAX_SEEN_NOTIFICATIONS: usize = 1 << 18;
static NOTIFICATIONS_UNAVAILABLE: Once = Once::new();

/// One notification observed for the selected application by the desktop backend.
pub struct AppViewNotificationSample {
    /// Stable OS identifier, when exposed by the notification provider.
    pub id: Option<String>,
    /// Visible notification title.
    pub title: String,
    /// Visible notification body.
    pub body: String,
    /// Delivery time in Unix milliseconds, when exposed by the operating system.
    pub timestamp_ms: Option<u64>,
}

/// Read-only desktop activity for the application owned by the app view.
#[derive(Default)]
pub struct AppViewActivitySnapshot {
    /// `None` if reading failed, `Some` with an empty list if no matches were visible.
    pub notifications: Option<Vec<AppViewNotificationSample>>,
    /// `None` if skipped or unavailable, `Some("")` if the badge is absent.
    pub badge: Option<String>,
}

/// A blocking activity query. The flag requests a badge read. Check the permission
/// callback before reading and between calls to the desktop provider.
pub type AppViewActivityRead =
    Box<dyn FnOnce(bool, &dyn Fn() -> bool) -> AppViewActivitySnapshot + Send>;

#[derive(Default)]
pub(super) struct AppViewActivity {
    catalog_id: u64,
    pending: Option<PendingRead>,
    next_badge: Option<Instant>,
    badge: String,
    overflow: usize,
}

impl AppViewActivity {
    pub(super) fn new(catalog_id: u64) -> Self {
        Self {
            catalog_id,
            ..Default::default()
        }
    }
}

struct PendingRead {
    allowed: Arc<AtomicBool>,
    work: tokio::task::JoinHandle<(AppViewActivitySnapshot, u64)>,
}

#[derive(Default)]
pub(in crate::runtime::host) struct AppViewNotifications {
    seen: HashSet<u64>,
    hashes: RandomState,
    sent: VecDeque<Instant>,
    sequence: u64,
}

impl AppViewNotifications {
    fn update(
        &mut self,
        activity: &mut AppViewActivity,
        target: &AppViewTarget,
        read: Option<(AppViewActivitySnapshot, u64)>,
        now: Instant,
    ) -> Vec<Payload> {
        while self
            .sent
            .front()
            .is_some_and(|&sent| now.duration_since(sent) >= Duration::from_secs(1))
        {
            self.sent.pop_front();
        }

        let mut updates = Vec::new();
        if activity.overflow > 0 && self.sent.len() < NOTIFICATIONS_PER_SECOND {
            let count = std::mem::take(&mut activity.overflow);
            updates.push(self.notification(
                target,
                format!("{count} 条新消息"),
                String::new(),
                unix_ms(),
                now,
            ));
        }

        let Some((snapshot, observed_ms)) = read else {
            return updates;
        };
        if let Some(samples) = snapshot.notifications {
            for sample in samples {
                if sample.title.trim().is_empty() && sample.body.trim().is_empty() {
                    continue;
                }
                let key = if let Some(id) = sample.id.as_ref() {
                    // The provider's UUID can reappear in history after the application relaunches.
                    self.hashes.hash_one((0u8, activity.catalog_id, id))
                } else {
                    self.hashes.hash_one((
                        1u8,
                        target.pid,
                        target.process_started,
                        sample.timestamp_ms,
                        sample.title.trim(),
                        sample.body.trim(),
                    ))
                };
                // Keep old IDs for the whole session so rediscovering history does not replay it.
                if self.seen.len() >= MAX_SEEN_NOTIFICATIONS || !self.seen.insert(key) {
                    continue;
                }
                if self.sent.len() < NOTIFICATIONS_PER_SECOND {
                    updates.push(self.notification(
                        target,
                        sample.title,
                        sample.body,
                        sample.timestamp_ms.unwrap_or(observed_ms),
                        now,
                    ));
                } else {
                    activity.overflow += 1;
                }
            }
        } else {
            NOTIFICATIONS_UNAVAILABLE
                .call_once(|| tracing::info!("notification reading unavailable"));
        }
        if let Some(text) = snapshot.badge {
            let text = bounded_text(&text, MAX_APP_BADGE_BYTES);
            if text != activity.badge {
                activity.badge.clone_from(&text);
                updates.push(Payload::AppViewBadge(wire::AppViewBadge {
                    text,
                    app_view_id: 0,
                }));
            }
        }
        updates
    }

    fn notification(
        &mut self,
        target: &AppViewTarget,
        title: String,
        body: String,
        timestamp_ms: u64,
        now: Instant,
    ) -> Payload {
        self.sent.push_back(now);
        self.sequence += 1;
        Payload::AppViewNotification(wire::AppViewNotification {
            app_name: bounded_text(&target.app_name, MAX_APP_NAME_BYTES),
            title: bounded_text(&title, MAX_APP_NOTIFICATION_TITLE_BYTES),
            body: bounded_text(&body, MAX_APP_NOTIFICATION_BODY_BYTES),
            timestamp_ms,
            sequence: self.sequence,
            app_view_id: 0,
        })
    }
}

fn bounded_text(value: &str, max_bytes: usize) -> String {
    let value = value.trim();
    value[..value.floor_char_boundary(max_bytes)].to_owned()
}

fn unix_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

impl PublishedAppView {
    pub(super) fn stop_activity(&self) {
        self.activity_allowed.store(false, Ordering::Release);
    }
}

impl HostSession {
    pub(in crate::runtime::host) fn stop_app_view_activity(&self) {
        if self.collaboration.is_some() {
            let owner = self.collaboration().peer().id();
            for app in self
                .published_app_views()
                .into_iter()
                .filter(|app| app.owner == owner)
            {
                app.stop_activity();
            }
        }
    }

    pub(in crate::runtime::host) async fn poll_app_view_activity(
        &mut self,
        grants: &[Permission],
        notifications: &mut AppViewNotifications,
    ) -> Result<()> {
        if grants.contains(&Permission::View) {
            let owner = self.collaboration().peer().id();
            for app in self
                .published_app_views()
                .into_iter()
                .filter(|app| app.owner == owner)
            {
                self.poll_one_app_view_activity(app, notifications).await?;
            }
        }
        Ok(())
    }

    async fn poll_one_app_view_activity(
        &mut self,
        app: Rc<PublishedAppView>,
        notifications: &mut AppViewNotifications,
    ) -> Result<()> {
        let Some(active) = self.app_views.get_mut(&app.id) else {
            return Ok(());
        };
        if active.lease.restoring() {
            return Ok(());
        }
        let activity = &mut active.activity;

        let allowed = app.activity_allowed.clone();
        let grants = self.session.permission_changes();
        let session_end = self.session.ended();
        let app_exit = active.lease.exited();
        let restoring = active.lease.restoration();
        let can_read = move || {
            allowed.load(Ordering::Acquire)
                && *session_end.borrow() == SessionEnd::Open
                && grants.borrow().contains(&Permission::View)
                && !*app_exit.borrow()
                && restoring.as_ref().is_none_or(|status| !*status.borrow())
        };
        if !can_read() {
            return Ok(());
        }

        let mut read = None;
        if activity
            .pending
            .as_ref()
            .is_some_and(|pending| pending.work.is_finished())
        {
            let pending = activity.pending.take().expect("finished activity read");
            if let Ok(snapshot) = pending.work.await
                && pending.allowed.load(Ordering::Acquire)
                && can_read()
            {
                read = Some(snapshot);
            }
        }

        let now = Instant::now();
        let sender = self.session.control_sender();
        let updates = notifications.update(activity, &app.target, read, now);
        let count = updates
            .iter()
            .filter(|update| matches!(update, Payload::AppViewNotification(_)))
            .count();
        for mut update in updates {
            match &mut update {
                Payload::AppViewNotification(notification) => {
                    notification.app_view_id = app.scoped_id
                }
                Payload::AppViewBadge(badge) => badge.app_view_id = app.scoped_id,
                _ => unreachable!("app activity update"),
            }
            if !sender.send_if(message(update), &can_read).await? {
                break;
            }
        }
        // Count the batch at its latest enqueue time if the control queue was busy.
        let sent_at = Instant::now();
        for sent in notifications.sent.iter_mut().rev().take(count) {
            *sent = sent_at;
        }

        if activity.pending.is_none()
            && can_read()
            && let Some(reader) = active.lease.activity_reader()
        {
            let read_badge = activity.next_badge.is_none_or(|deadline| now >= deadline);
            if read_badge {
                activity.next_badge = Some(now + BADGE_INTERVAL);
            }
            activity.pending = Some(PendingRead {
                allowed: app.activity_allowed.clone(),
                work: tokio::task::spawn_blocking(move || {
                    if can_read() {
                        (reader(read_badge, &can_read), unix_ms())
                    } else {
                        (AppViewActivitySnapshot::default(), unix_ms())
                    }
                }),
            });
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn target() -> AppViewTarget {
        AppViewTarget {
            display: 1,
            pid: 7,
            process_started: Some(11),
            app_name: "Example".into(),
        }
    }

    fn sample(id: Option<&str>, title: &str) -> AppViewNotificationSample {
        AppViewNotificationSample {
            id: id.map(str::to_owned),
            title: title.into(),
            body: "Preview".into(),
            timestamp_ms: id.map(|_| 1234),
        }
    }

    #[test]
    fn burst_sends_three_then_one_summary_at_the_sliding_limit() {
        let mut notifications = AppViewNotifications::default();
        let mut activity = AppViewActivity::default();
        let target = target();
        let now = Instant::now();
        let samples = || {
            vec![
                sample(Some("1"), "First"),
                sample(Some("2"), "Second"),
                sample(Some("3"), "Third"),
                sample(Some("4"), "Same text"),
                sample(Some("5"), "Same text"),
                sample(Some("1"), "Edited first"),
                sample(None, "No native ID"),
                sample(None, "No native ID"),
            ]
        };
        let snapshot = || {
            Some((
                AppViewActivitySnapshot {
                    notifications: Some(samples()),
                    badge: None,
                },
                5678,
            ))
        };
        let first = notifications.update(&mut activity, &target, snapshot(), now);
        assert_eq!(first.len(), 3);
        for (index, payload) in first.into_iter().enumerate() {
            let Payload::AppViewNotification(notification) = payload else {
                panic!("expected a notification")
            };
            assert_eq!(notification.sequence, (index + 1) as u64);
            assert_eq!(notification.timestamp_ms, 1234);
        }
        assert!(
            notifications
                .update(
                    &mut activity,
                    &target,
                    snapshot(),
                    now + Duration::from_millis(999)
                )
                .is_empty()
        );
        let summary = notifications.update(
            &mut activity,
            &target,
            snapshot(),
            now + Duration::from_secs(1),
        );
        assert!(
            matches!(summary.as_slice(), [Payload::AppViewNotification(notification)]
            if notification.sequence == 4 && notification.title == "3 条新消息" && notification.body.is_empty())
        );
        let first_without_date = AppViewActivitySnapshot {
            notifications: Some(vec![sample(None, "Missing date")]),
            badge: None,
        };
        let next = notifications.update(
            &mut activity,
            &target,
            Some((first_without_date, 6789)),
            now + Duration::from_secs(1),
        );
        assert!(
            matches!(next.as_slice(), [Payload::AppViewNotification(notification)]
            if notification.sequence == 5 && notification.timestamp_ms == 6789)
        );
        let mut reopened = AppViewActivity::default();
        assert!(
            notifications
                .update(
                    &mut reopened,
                    &target,
                    snapshot(),
                    now + Duration::from_secs(2)
                )
                .is_empty()
        );
        let relaunched = AppViewTarget {
            pid: 8,
            process_started: Some(12),
            ..target
        };
        let history = AppViewActivitySnapshot {
            notifications: Some(vec![sample(Some("1"), "First")]),
            badge: None,
        };
        assert!(
            notifications
                .update(
                    &mut reopened,
                    &relaunched,
                    Some((history, 12345)),
                    now + Duration::from_secs(3)
                )
                .is_empty()
        );
    }

    #[test]
    fn missing_activity_never_clears_the_last_badge() {
        let mut notifications = AppViewNotifications::default();
        let mut activity = AppViewActivity::default();
        let target = target();
        let now = Instant::now();
        for (badge, expected) in [
            (Some(""), None),
            (Some("7"), Some("7")),
            (Some("7"), None),
            (None, None),
            (Some("7"), None),
            (Some("new"), Some("new")),
            (Some(""), Some("")),
            (Some(""), None),
        ] {
            let snapshot = AppViewActivitySnapshot {
                notifications: None,
                badge: badge.map(str::to_owned),
            };
            let events = notifications.update(&mut activity, &target, Some((snapshot, 0)), now);
            match expected {
                Some(text) => assert!(
                    matches!(events.as_slice(), [Payload::AppViewBadge(badge)] if badge.text == text)
                ),
                None => assert!(events.is_empty()),
            }
        }
    }
}
