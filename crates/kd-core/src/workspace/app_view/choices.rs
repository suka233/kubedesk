use std::collections::HashSet;

use kd_capture::WindowTarget;
use kd_session::runtime::AppViewStartWindows;

use super::*;

const DISCOVERY_WINDOW: Duration = Duration::from_secs(2);
const MENU_POLL: Duration = Duration::from_secs(2);

pub(super) fn initial(
    mut windows: Vec<native::AppWindow>,
    selection: AppViewStartWindows,
) -> Outcome<Vec<native::AppWindow>> {
    match selection {
        AppViewStartWindows::WholeApplication => {}
        AppViewStartWindows::Frontmost => windows.truncate(1),
        AppViewStartWindows::Existing(ids) => {
            windows.retain(|window| ids.contains(&window.window.id.0));
            if windows.len() != ids.len() {
                return Err(Code::WindowNotFound);
            }
        }
        AppViewStartWindows::New => windows.clear(),
    }
    Ok(windows)
}

pub(super) fn catalog(
    owner: Process,
    windows: &[native::AppWindow],
    can_open_new_window: bool,
    excluded: impl Fn(Window) -> bool,
) -> wire::AppViewWindowCatalog {
    wire::AppViewWindowCatalog {
        windows: windows
            .iter()
            .enumerate()
            .filter(|(_, item)| item.window.owner == owner && !excluded(item.window))
            .map(|(position, window)| wire::AppViewWindowChoice {
                window_id: window.window.id.0,
                title: window.title[..window.title.floor_char_boundary(1024)].into(),
                frontmost: position == 0,
                ..Default::default()
            })
            .collect(),
        can_open_new_window,
    }
}

pub(super) fn add_previews(owner: Process, catalog: &mut wire::AppViewWindowCatalog) {
    let targets: Vec<_> = catalog
        .windows
        .iter()
        .map(|window| WindowTarget {
            id: window.window_id,
            owner_pid: owner.pid,
        })
        .collect();
    let mut previews = kd_capture::macos_window_previews(&targets);
    for window in &mut catalog.windows {
        if let Some((width, height, rgba)) = previews.remove(&window.window_id) {
            let mut png = Vec::new();
            if image::codecs::png::PngEncoder::new(&mut png)
                .write_image(&rgba, width, height, image::ExtendedColorType::Rgba8)
                .is_ok()
            {
                window.thumbnail_png = png;
            }
        }
    }
}

pub(super) struct WindowChoices {
    pub(super) catalog: watch::Sender<wire::AppViewWindowCatalog>,
    pub(super) discovery: Arc<WindowDiscovery>,
    menu_check: Instant,
    can_open_new_window: bool,
}

impl WindowChoices {
    pub(super) fn new() -> Self {
        Self {
            catalog: watch::channel(wire::AppViewWindowCatalog::default()).0,
            discovery: Arc::default(),
            menu_check: Instant::now(),
            can_open_new_window: false,
        }
    }

    pub(super) fn refresh_menu(&mut self, owner: Process) {
        if Instant::now() >= self.menu_check {
            self.menu_check = Instant::now() + MENU_POLL;
            if let Ok(available) = native::can_open_app_window(owner) {
                self.can_open_new_window = available;
            }
        }
    }

    pub(super) fn publish(
        &self,
        owner: Process,
        windows: &[native::AppWindow],
        excluded: impl Fn(Window) -> bool,
    ) {
        let catalog = catalog(owner, windows, self.can_open_new_window, excluded);
        self.catalog.send_if_modified(|previous| {
            if *previous == catalog {
                return false;
            }
            *previous = catalog;
            true
        });
    }
}

#[derive(Default)]
pub(super) struct WindowDiscovery(Mutex<Option<RemoteInput>>);

struct RemoteInput {
    at: Instant,
    before: HashSet<u64>,
}

impl WindowDiscovery {
    pub(super) fn record(&self, owner: Process) {
        let mut input = self.0.lock().expect("app window discovery");
        if input
            .as_ref()
            .is_some_and(|recent| recent.at.elapsed() < DISCOVERY_WINDOW)
        {
            return;
        }
        *input = windows::all_windows().ok().map(|windows| RemoteInput {
            at: Instant::now(),
            before: windows
                .into_iter()
                .filter(|window| window.owner.pid == owner.pid)
                .map(|window| window.id)
                .collect(),
        });
    }

    pub(super) fn discovered(
        &self,
        windows: &[native::AppWindow],
        last_hardware_input: Option<Instant>,
        scanned_at: Instant,
    ) -> Vec<Window> {
        let mut input = self.0.lock().expect("app window discovery");
        let Some(recent) = input.as_mut() else {
            return Vec::new();
        };
        if last_hardware_input.is_some_and(|at| at >= recent.at)
            || scanned_at.saturating_duration_since(recent.at) >= DISCOVERY_WINDOW
        {
            *input = None;
            return Vec::new();
        }
        if scanned_at < recent.at {
            return Vec::new();
        }
        windows
            .iter()
            .filter(|item| !item.minimized)
            .filter_map(|item| {
                recent
                    .before
                    .insert(item.window.id.0)
                    .then_some(item.window)
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OWNER: Process = Process {
        pid: 25,
        started: 1,
    };

    fn window(id: u64) -> native::AppWindow {
        native::AppWindow {
            window: Window {
                id: WindowId(id),
                owner: OWNER,
            },
            title: format!("Window {id}"),
            dialog: false,
            focused: id == 1,
            minimized: false,
            has_close_button: true,
            title_bar: None,
            window_buttons: None,
            sheets: Vec::new(),
        }
    }

    #[test]
    fn chooses_only_the_requested_roots() {
        let windows = || (1..=3).map(window).collect();
        let ids = |windows: Vec<native::AppWindow>| {
            windows
                .iter()
                .map(|item| item.window.id.0)
                .collect::<Vec<_>>()
        };
        assert_eq!(
            ids(initial(windows(), AppViewStartWindows::Frontmost).unwrap()),
            [1]
        );
        assert_eq!(
            ids(initial(windows(), AppViewStartWindows::Existing(vec![2])).unwrap()),
            [2]
        );
        assert!(
            initial(windows(), AppViewStartWindows::New)
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            ids(initial(windows(), AppViewStartWindows::WholeApplication).unwrap()),
            [1, 2, 3]
        );
        assert!(matches!(
            initial(windows(), AppViewStartWindows::Existing(vec![2, 8])),
            Err(Code::WindowNotFound)
        ));
    }

    #[test]
    fn new_roots_require_remote_input_and_a_clean_hardware_interval() {
        let at = Instant::now();
        let recent = || {
            Some(RemoteInput {
                at,
                before: HashSet::from([1, 2]),
            })
        };
        let discovery = WindowDiscovery::default();
        let mut dialog = window(3);
        dialog.dialog = true;
        let windows = [window(1), window(2), dialog];

        assert!(discovery.discovered(&windows, None, at).is_empty());
        *discovery.0.lock().unwrap() = recent();
        let after = at + WINDOW_POLL;
        assert!(
            discovery
                .discovered(&windows, Some(after), after)
                .is_empty()
        );
        assert!(discovery.discovered(&windows, None, after).is_empty());

        *discovery.0.lock().unwrap() = recent();
        assert!(
            discovery
                .discovered(&windows, None, at - WINDOW_POLL)
                .is_empty()
        );
        assert_eq!(
            discovery.discovered(&windows, None, after),
            [windows[2].window]
        );
        assert!(discovery.discovered(&windows, None, after).is_empty());

        *discovery.0.lock().unwrap() = recent();
        assert!(
            discovery
                .discovered(&windows, None, at + DISCOVERY_WINDOW)
                .is_empty()
        );
    }
}
