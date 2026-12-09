use kd_session::runtime::{
    AppViewActivityRead, AppViewActivitySnapshot, AppViewNotificationSample,
};

use super::{Lease, native};

pub(super) fn activity_reader(lease: &Lease) -> Option<AppViewActivityRead> {
    let process = native::Process {
        pid: lease.target.pid,
        started: lease.target.process_started?,
    };
    Some(Box::new(move |read_badge, allowed| {
        let activity = native::read_app_activity(process, read_badge, allowed);
        AppViewActivitySnapshot {
            notifications: activity.notifications.map(|notifications| {
                notifications
                    .into_iter()
                    .map(|notification| AppViewNotificationSample {
                        id: notification.id,
                        title: notification.title,
                        body: notification.body,
                        timestamp_ms: notification.timestamp_ms,
                    })
                    .collect()
            }),
            badge: activity.badge,
        }
    }))
}
