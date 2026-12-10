use std::sync::{Mutex, mpsc};

use kd_capture::{DisplayInfo, WindowTarget, popup_trace};

use super::{Kind, WindowInfo, frame, frame_fits, overlaps, visible, window_info};
use crate::workspace::app_view::*;

const PROBE_INTERVAL: Duration = Duration::from_millis(8);
const PROBE_BUDGET: Duration = Duration::from_millis(48);
const DISCOVERY_WINDOW: Duration = Duration::from_secs(2);

#[derive(Clone)]
struct Click {
    window_id: u64,
    injected_at: Instant,
    stage: DisplayInfo,
}

#[derive(Default)]
struct State {
    click: Option<Click>,
    fast_scan_at: Option<Instant>,
    latest_scan_at: Option<Instant>,
}

pub(in super::super) struct WindowUpdates {
    pub(in super::super) windows: watch::Sender<Vec<WindowInfo>>,
    state: Mutex<State>,
}

impl Default for WindowUpdates {
    fn default() -> Self {
        Self {
            windows: watch::channel(Vec::new()).0,
            state: Mutex::default(),
        }
    }
}

impl WindowUpdates {
    pub(in super::super) fn start_probe(
        self: &Arc<Self>,
        pid: u32,
    ) -> std::io::Result<mpsc::SyncSender<()>> {
        let (wake, requests) = mpsc::sync_channel(1);
        let updates = self.clone();
        thread::Builder::new()
            .name("app-view.popup".into())
            .spawn(move || {
                let mut retry = false;
                loop {
                    let result = if retry {
                        requests.recv_timeout(PROBE_INTERVAL)
                    } else {
                        requests
                            .recv()
                            .map_err(|_| mpsc::RecvTimeoutError::Disconnected)
                    };
                    if result == Err(mpsc::RecvTimeoutError::Disconnected) {
                        break;
                    }
                    retry = updates.probe(pid, Instant::now(), |target| {
                        kd_capture::with_platform_context(|| {
                            kd_capture::macos_windows_above(target)
                        })
                    });
                }
            })?;
        Ok(wake)
    }

    pub(in super::super) fn clicked(
        &self,
        window_id: u64,
        stage: &DisplayInfo,
        injected_at: Instant,
    ) {
        self.state.lock().expect("popup state").click = Some(Click {
            window_id,
            injected_at,
            stage: stage.clone(),
        });
    }

    fn probe(
        &self,
        pid: u32,
        started: Instant,
        read: impl FnOnce(WindowTarget) -> kd_capture::Result<Vec<DesktopWindow>>,
    ) -> bool {
        let Some(click) = self.state.lock().expect("popup state").click.clone() else {
            return false;
        };
        if started.saturating_duration_since(click.injected_at) >= PROBE_BUDGET {
            return false;
        }
        if let Ok(windows) = read(WindowTarget {
            id: click.window_id,
            owner_pid: pid,
        }) {
            let observed = Instant::now();
            self.update(started, observed, Some(click.injected_at), |current| {
                let Some(popup) = find_popup(&click, pid, current, &windows) else {
                    return false;
                };
                current.push(popup);
                true
            });
        }
        self.state
            .lock()
            .expect("popup state")
            .click
            .as_ref()
            .is_some_and(|click| click.injected_at.elapsed() + PROBE_INTERVAL < PROBE_BUDGET)
    }

    pub(super) fn update(
        &self,
        started: Instant,
        observed: Instant,
        fast_click: Option<Instant>,
        apply: impl FnOnce(&mut Vec<WindowInfo>) -> bool,
    ) {
        let mut discovery = None;
        self.windows.send_if_modified(|current| {
            let mut state = self.state.lock().expect("popup state");
            if state.latest_scan_at.is_some_and(|at| at > observed)
                || state.fast_scan_at.is_some_and(|at| at > started)
                || fast_click.is_some_and(|at| {
                    state
                        .click
                        .as_ref()
                        .is_none_or(|click| at != click.injected_at)
                })
            {
                return false;
            }
            let click = state
                .click
                .as_ref()
                .map(|click| (click.window_id, click.injected_at))
                .filter(|(_, injected_at)| {
                    observed >= *injected_at
                        && observed.duration_since(*injected_at) < DISCOVERY_WINDOW
                });
            let existing: Vec<_> = click
                .into_iter()
                .flat_map(|(id, _)| {
                    current.iter().filter_map(move |window| {
                        (window.parent_window_id == Some(id)).then_some(window.window_id)
                    })
                })
                .collect();
            let changed = apply(current);
            if fast_click.is_none() || changed {
                state.latest_scan_at = Some(observed);
            }
            if changed {
                if fast_click.is_some() {
                    state.fast_scan_at = Some(observed);
                }
                if let Some((window_id, injected_at)) = click
                    && let Some(popup) = current.iter().find(|window| {
                        window.parent_window_id == Some(window_id)
                            && window.kind() == Kind::Popup
                            && !existing.contains(&window.window_id)
                    })
                {
                    discovery = Some((window_id, injected_at, popup.window_id, Instant::now()));
                    state.click = None;
                }
            }
            changed
        });
        if let Some((window_id, injected_at, popup_id, published)) = discovery {
            let elapsed_ms = observed.duration_since(injected_at).as_secs_f64() * 1_000.0;
            tracing::info!(
                window_id,
                popup_id,
                elapsed_ms,
                fast = fast_click.is_some(),
                injected_us = popup_trace::uptime_us(injected_at),
                quartz_started_us = popup_trace::uptime_us(started),
                quartz_us = popup_trace::uptime_us(observed),
                inventory_us = popup_trace::uptime_us(published),
                "app view popup discovered after input"
            );
        }
    }
}

fn find_popup(
    click: &Click,
    pid: u32,
    current: &[WindowInfo],
    windows: &[DesktopWindow],
) -> Option<WindowInfo> {
    let stage = &click.stage;
    let offset = stage.position_points;
    let stage_bounds = LogicalRect {
        x: offset.x,
        y: offset.y,
        width: f64::from(stage.width) / stage.scale_factor,
        height: f64::from(stage.height) / stage.scale_factor,
    };
    let root = windows.iter().find(|window| {
        window.id == click.window_id && window.owner.pid == pid && visible(window)
    })?;
    let root_bounds = frame(root);
    let published = current
        .iter()
        .find(|window| window.window_id == root.id && window.parent_window_id.is_none())?;
    // Placement or display changes will be reconciled by the regular scan.
    if !frame_fits(root_bounds, stage_bounds)
        || (
            published.x_points,
            published.y_points,
            published.width_points,
            published.height_points,
        ) != (
            root_bounds.x - offset.x,
            root_bounds.y - offset.y,
            root_bounds.width,
            root_bounds.height,
        )
    {
        return None;
    }
    let (z, popup) = windows
        .iter()
        .enumerate()
        .take_while(|(_, window)| window.id != root.id)
        .find(|(_, window)| {
            let bounds = frame(window);
            window.layer > 0
                && window.owner.pid == pid
                && visible(window)
                && overlaps(bounds, root_bounds)
                && !current.iter().any(|known| known.window_id == window.id)
                && !windows
                    .iter()
                    .take_while(|other| other.id != root.id)
                    .any(|other| {
                        // Let the full inventory resolve a popup shared with a higher root.
                        other.layer == 0
                            && overlaps(bounds, frame(other))
                            && (other.contains(window.origin) || !root.contains(window.origin))
                            && current.iter().any(|known| {
                                known.window_id == other.id && known.parent_window_id.is_none()
                            })
                    })
        })?;
    Some(window_info(
        (z, popup),
        Kind::Popup,
        Some(root.id),
        &popup.title,
        false,
        stage_bounds,
        stage.scale_factor,
    ))
}

#[cfg(test)]
mod tests {
    use super::super::tests::{OWNER, stage, surface};
    use super::*;

    #[test]
    fn input_probe_publishes_before_a_pending_inventory_scan() {
        let updates = WindowUpdates::default();
        let stage = stage();
        let root = surface(1, OWNER.pid, 0, 810.0);
        let mut popup = surface(2, OWNER.pid, 10, 830.0);
        popup.size = (60.0, 50.0);
        let foreign = surface(3, OWNER.pid + 1, 10, 835.0);
        let root_info = window_info(
            (0, &root),
            Kind::Normal,
            None,
            "",
            true,
            LogicalRect {
                x: 800.0,
                y: 0.0,
                width: 640.0,
                height: 400.0,
            },
            stage.scale_factor,
        );
        updates.windows.send_replace(vec![root_info.clone()]);
        let now = Instant::now();
        updates.probe(OWNER.pid, now, |_| panic!("idle probe queried Quartz"));
        updates.clicked(root.id, &stage, now);

        updates.probe(OWNER.pid, now, |target| {
            assert_eq!(
                target,
                WindowTarget {
                    id: root.id,
                    owner_pid: OWNER.pid
                }
            );
            Ok(vec![foreign, popup.clone(), root.clone()])
        });
        let visible = updates.windows.borrow().clone();
        assert_eq!(visible.len(), 2);
        assert_eq!(visible[1].window_id, popup.id);
        assert_eq!(visible[1].parent_window_id, Some(root.id));
        assert_eq!(visible[1].kind(), Kind::Popup);
        assert_eq!(visible[1].width_px, 120);

        // An AX/placement pass that began before the click cannot replace the newer list.
        let before_click = now - PROBE_INTERVAL;
        updates.update(before_click, now, None, |_| {
            panic!("applied stale inventory")
        });
        assert_eq!(*updates.windows.borrow(), visible);
        updates.probe(OWNER.pid, now, |_| panic!("queried after discovery"));

        let after = Instant::now();
        updates.update(after, after, None, |windows| {
            *windows = vec![root_info];
            true
        });
        assert_eq!(updates.windows.borrow().len(), 1);
        updates.clicked(root.id, &stage, now);
        updates.probe(OWNER.pid, now + PROBE_BUDGET, |_| {
            panic!("probe exceeded its budget")
        });
    }
}
