use std::{
    collections::{HashMap, VecDeque},
    hash::Hash,
    net::IpAddr,
    time::Duration,
};

use serde::{Deserialize, Serialize};
use tokio::time::Instant;

const MINUTE: Duration = Duration::from_secs(60);
const HOUR: Duration = Duration::from_secs(3600);
const DAY: Duration = Duration::from_secs(24 * 3600);

#[derive(Debug, Default, Clone, Copy, Serialize, Deserialize)]
pub(super) struct Limits {
    connects_per_minute_per_controller: u64,
    connects_per_minute_per_ip: u64,
    distinct_targets_per_day_per_controller: u64,
    registrations_per_hour_per_ip: u64,
    pub relay_bytes_per_second_per_session: u64,
}

struct Window<K> {
    duration: Duration,
    requests: HashMap<K, VecDeque<Instant>>,
}

impl<K: Eq + Hash> Window<K> {
    fn new(duration: Duration) -> Self {
        Self {
            duration,
            requests: HashMap::new(),
        }
    }

    fn available(&mut self, key: &K, limit: u64, now: Instant) -> bool {
        limit == 0
            || self.requests.get_mut(key).is_none_or(|requests| {
                Self::expire(requests, now, self.duration);
                (requests.len() as u64) < limit
            })
    }

    fn record(&mut self, key: K, now: Instant) {
        self.requests.entry(key).or_default().push_back(now);
    }

    fn expire(requests: &mut VecDeque<Instant>, now: Instant, duration: Duration) {
        while requests
            .front()
            .is_some_and(|at| now.duration_since(*at) >= duration)
        {
            requests.pop_front();
        }
    }

    fn prune(&mut self, now: Instant) {
        self.requests.retain(|_, requests| {
            Self::expire(requests, now, self.duration);
            !requests.is_empty()
        });
    }
}

#[derive(Default)]
struct Target {
    last_success: Option<Instant>,
    pending: usize,
}

impl Target {
    fn active(&self, now: Instant) -> bool {
        self.pending != 0
            || self
                .last_success
                .is_some_and(|at| now.duration_since(at) < DAY)
    }
}

pub(crate) struct Traffic {
    pub(super) limits: Limits,
    controller: Window<String>,
    ip: Window<Option<IpAddr>>,
    registration: Window<Option<IpAddr>>,
    targets: HashMap<String, HashMap<String, Target>>,
    pending: HashMap<String, (String, String)>,
}

impl Traffic {
    pub(super) fn new(limits: Limits) -> Self {
        Self {
            limits,
            controller: Window::new(MINUTE),
            ip: Window::new(MINUTE),
            registration: Window::new(HOUR),
            targets: HashMap::new(),
            pending: HashMap::new(),
        }
    }

    pub fn connect(&mut self, controller: &str, ip: Option<IpAddr>, now: Instant) -> bool {
        let controller_limit = self.limits.connects_per_minute_per_controller;
        let ip_limit = self.limits.connects_per_minute_per_ip;
        let controller_allowed = if controller_limit != 0 {
            let controller = controller.to_owned();
            let allowed = self
                .controller
                .available(&controller, controller_limit, now);
            if allowed {
                self.controller.record(controller, now);
            }
            allowed
        } else {
            true
        };
        let ip_allowed = self.ip.available(&ip, ip_limit, now);
        if ip_allowed && ip_limit != 0 {
            self.ip.record(ip, now);
        }
        controller_allowed && ip_allowed
    }

    pub fn can_register(&mut self, ip: Option<IpAddr>, now: Instant) -> bool {
        self.registration
            .available(&ip, self.limits.registrations_per_hour_per_ip, now)
    }

    pub fn registered(&mut self, ip: Option<IpAddr>, now: Instant) {
        if self.limits.registrations_per_hour_per_ip != 0 {
            self.registration.record(ip, now);
        }
    }

    pub fn reserve_target(
        &mut self,
        controller: &str,
        target: &str,
        session: &str,
        now: Instant,
    ) -> bool {
        let limit = self.limits.distinct_targets_per_day_per_controller;
        if limit == 0 {
            return true;
        }
        let targets = self.targets.entry(controller.to_owned()).or_default();
        targets.retain(|_, target| target.active(now));
        if !targets.contains_key(target) && targets.len() as u64 >= limit {
            return false;
        }
        targets.entry(target.to_owned()).or_default().pending += 1;
        self.pending.insert(
            session.to_owned(),
            (controller.to_owned(), target.to_owned()),
        );
        true
    }

    pub fn settle_target(&mut self, session: &str, confirmed: bool, now: Instant) {
        if let Some((controller, target)) = self.pending.remove(session) {
            let targets = self
                .targets
                .get_mut(&controller)
                .expect("reserved controller");
            let entry = targets.get_mut(&target).expect("reserved target");
            entry.pending -= 1;
            if confirmed {
                entry.last_success = Some(now);
            }
            if !entry.active(now) {
                targets.remove(&target);
            }
            if targets.is_empty() {
                self.targets.remove(&controller);
            }
        }
    }

    pub fn prune(&mut self) {
        let now = Instant::now();
        self.controller.prune(now);
        self.ip.prune(now);
        self.registration.prune(now);
        self.targets.retain(|_, targets| {
            targets.retain(|_, target| target.active(now));
            !targets.is_empty()
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn distinct_targets_reserve_only_while_pending_and_expire_after_last_success() {
        let mut traffic = Traffic::new(Limits {
            distinct_targets_per_day_per_controller: 1,
            ..Limits::default()
        });
        let now = Instant::now() + DAY;
        assert!(traffic.reserve_target("caller", "first", "a", now));
        assert!(traffic.reserve_target("caller", "first", "b", now));
        assert!(!traffic.reserve_target("caller", "second", "c", now));
        traffic.settle_target("a", false, now);
        assert!(!traffic.reserve_target("caller", "second", "c", now));
        traffic.settle_target("b", false, now);
        assert!(traffic.reserve_target("caller", "second", "c", now));
        traffic.settle_target("c", true, now);
        let later = now + HOUR;
        assert!(traffic.reserve_target("caller", "second", "d", later));
        traffic.settle_target("d", true, later);
        assert!(!traffic.reserve_target("caller", "first", "e", now + DAY));
        assert!(traffic.reserve_target("caller", "first", "e", later + DAY));
    }
}
