use super::{annotation_filter, screen_lock::macos_screen_locked, screen_number};
use crate::{CaptureError, Result};
use dispatch2::DispatchQueue;
use objc2::{
    DefinedClass, MainThreadMarker, MainThreadOnly, define_class, msg_send,
    rc::{Retained, autoreleasepool},
    sel,
};
use objc2_app_kit::{
    NSAppearance, NSAppearanceCustomization, NSAppearanceNameAqua, NSAppearanceNameDarkAqua,
    NSApplication, NSApplicationActivationPolicy,
    NSApplicationDidChangeScreenParametersNotification, NSBackingStoreType, NSColor, NSEvent,
    NSEventModifierFlags, NSEventType, NSFloatingWindowLevel, NSPanel, NSScreen,
    NSWindowCollectionBehavior, NSWindowSharingType, NSWindowStyleMask,
};
use objc2_foundation::{
    NSDistributedNotificationCenter, NSGlobalDomain, NSNotification, NSNotificationCenter,
    NSObject, NSPoint, NSRect, NSString, NSUserDefaults,
};
use std::{
    cell::RefCell,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU32, Ordering},
    },
    thread,
};

mod hot_key;
mod view;
use view::{Card, RestoreButton, button_frame, rect};

type Action = Arc<dyn Fn() + Send + Sync>;
static NEXT_CONTROLS: AtomicU32 = AtomicU32::new(1);
static RECOVERING: AtomicBool = AtomicBool::new(false);

thread_local! {
    static CONTROLS: RefCell<Option<Controls>> = const { RefCell::new(None) };
    static REGISTRATIONS: RefCell<Vec<Registration>> = const { RefCell::new(Vec::new()) };
}

/// Registration with the shared native recovery panel and shortcut.
pub struct MatchRecoveryControls {
    id: u32,
    active: Arc<AtomicBool>,
}

impl MatchRecoveryControls {
    /// Schedules the shortcut and a capture-excluded panel on the original primary display.
    pub fn show(primary: u32, recover: Action) -> Self {
        Self::register(primary, None, recover)
    }

    /// Shows the application name and registers its restoration alongside window matching.
    pub fn show_app_view(primary: u32, app_name: String, recover: Action) -> Self {
        Self::register(primary, Some(app_name), recover)
    }

    fn register(primary: u32, app_name: Option<String>, recover: Action) -> Self {
        let id = NEXT_CONTROLS.fetch_add(1, Ordering::Relaxed);
        let active = Arc::new(AtomicBool::new(true));
        let live = active.clone();
        DispatchQueue::main().exec_async(move || {
            if live.load(Ordering::Acquire) {
                autoreleasepool(|_| {
                    REGISTRATIONS.with_borrow_mut(|entries| {
                        entries.push(Registration {
                            id,
                            primary,
                            app_name,
                            active: live,
                            recover,
                        });
                    });
                    refresh();
                });
            }
        });
        Self { id, active }
    }
}

impl Drop for MatchRecoveryControls {
    fn drop(&mut self) {
        self.active.store(false, Ordering::Release);
        let id = self.id;
        DispatchQueue::main().exec_async(move || {
            autoreleasepool(|_| {
                REGISTRATIONS.with_borrow_mut(|entries| {
                    entries.retain(|entry| entry.id != id);
                });
                refresh();
            });
        });
    }
}

#[derive(Clone)]
struct Registration {
    id: u32,
    primary: u32,
    app_name: Option<String>,
    active: Arc<AtomicBool>,
    recover: Action,
}

struct Controls {
    id: u32,
    panel_id: u32,
    primary: u32,
    app_name: Option<String>,
    active: Arc<AtomicBool>,
    hot_key: Option<hot_key::HotKey>,
    panel: Option<Panel>,
    observer: Retained<PanelObserver>,
}

impl Drop for Controls {
    fn drop(&mut self) {
        // SAFETY: This object was registered on both centers and is still retained.
        unsafe {
            NSNotificationCenter::defaultCenter().removeObserver(self.observer.as_ref());
            NSDistributedNotificationCenter::defaultCenter().removeObserver(self.observer.as_ref());
        }
    }
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[ivars = u32]
    struct PanelObserver;

    impl PanelObserver {
        #[unsafe(method(panelEnvironmentChanged:))]
        fn environment_changed(&self, _: &NSNotification) {
            let id = *self.ivars();
            DispatchQueue::main().exec_async(move || autoreleasepool(|_| reposition(id)));
        }
    }
);

fn refresh() {
    let selected = REGISTRATIONS.with_borrow(|entries| {
        let active = entries
            .iter()
            .filter(|entry| entry.active.load(Ordering::Acquire));
        let matching = active.clone().find(|entry| entry.app_name.is_none());
        let mut selected = active
            .rev()
            .find(|entry| entry.app_name.is_some())
            .or(matching)?
            .clone();
        if let Some(matching) = matching {
            selected.primary = matching.primary;
        }
        Some(selected)
    });
    let Some(Registration {
        id,
        primary,
        app_name,
        active,
        ..
    }) = selected
    else {
        CONTROLS.with_borrow_mut(Option::take);
        return;
    };
    if CONTROLS.with_borrow(|controls| {
        controls
            .as_ref()
            .is_some_and(|state| state.id == id && state.primary == primary)
    }) {
        return;
    }
    // Give the replacement panel its own ID so an earlier exclusion callback cannot reveal it.
    let panel_id = NEXT_CONTROLS.fetch_add(1, Ordering::Relaxed);
    let main = MainThreadMarker::new().expect("AppKit queue");
    let _ = NSApplication::sharedApplication(main);
    CONTROLS.with_borrow_mut(|controls| {
        // A new match can be queued while removal of the old panel is still pending.
        controls.take();
        let hot_key = hot_key::HotKey::register(main, panel_id)
            .map_err(|status| tracing::warn!(status, "desktop recovery shortcut unavailable"))
            .ok();
        // SAFETY: The observer is initialized on the AppKit thread and kept until removal.
        let observer: Retained<PanelObserver> =
            unsafe { msg_send![super(PanelObserver::alloc(main).set_ivars(panel_id)), init] };
        unsafe {
            NSNotificationCenter::defaultCenter().addObserver_selector_name_object(
                observer.as_ref(),
                sel!(panelEnvironmentChanged:),
                Some(NSApplicationDidChangeScreenParametersNotification),
                None,
            );
            let distributed = NSDistributedNotificationCenter::defaultCenter();
            for name in [
                "AppleInterfaceThemeChangedNotification",
                "com.apple.screenIsUnlocked",
            ] {
                distributed.addObserver_selector_name_object(
                    observer.as_ref(),
                    sel!(panelEnvironmentChanged:),
                    Some(&NSString::from_str(name)),
                    None,
                );
            }
        }
        *controls = Some(Controls {
            id,
            primary,
            app_name,
            active,
            panel_id,
            hot_key,
            panel: None,
            observer,
        });
    });
    reposition(panel_id);
}

#[derive(Clone, Copy, Debug)]
enum Trigger {
    Shortcut,
    Button,
    ControlsUnavailable,
}

fn invoke(id: u32, trigger: Trigger) -> bool {
    let registration = CONTROLS.with_borrow(|controls| {
        controls
            .as_ref()
            .filter(|state| state.panel_id == id && state.active.load(Ordering::Acquire))
            .map(|state| state.id)
    });
    let Some(registration) = registration else {
        return false;
    };
    if RECOVERING.swap(true, Ordering::AcqRel) {
        return true;
    }
    let target = match trigger {
        Trigger::Shortcut => None,
        Trigger::Button | Trigger::ControlsUnavailable => Some(registration),
    };
    let actions = REGISTRATIONS.with_borrow(|entries| recovery_actions(entries, target));
    tracing::info!(
        ?trigger,
        ?target,
        registrations = actions.len(),
        "desktop recovery invoked"
    );
    let restore = move || {
        for action in actions {
            action();
        }
        RECOVERING.store(false, Ordering::Release);
    };
    if let Err(error) = thread::Builder::new()
        .name("desktop-recovery".into())
        .spawn(restore.clone())
    {
        tracing::warn!(%error, "could not start desktop recovery worker");
        restore();
    }
    true
}

fn recovery_actions(entries: &[Registration], target: Option<u32>) -> Vec<Action> {
    // Restore app windows before removing any matched display they were borrowed from.
    [true, false]
        .into_iter()
        .flat_map(|app_view| {
            entries
                .iter()
                .filter(move |entry| {
                    entry.app_name.is_some() == app_view
                        && target.is_none_or(|id| entry.id == id)
                        && entry.active.load(Ordering::Acquire)
                })
                .map(|entry| entry.recover.clone())
        })
        .collect()
}

fn reposition(id: u32) {
    if macos_screen_locked() == Some(true) {
        return;
    }
    let main = MainThreadMarker::new().expect("AppKit queue");
    let recover = CONTROLS.with_borrow_mut(|controls| {
        let Some(state) = controls
            .as_mut()
            .filter(|state| state.panel_id == id && state.active.load(Ordering::Acquire))
        else {
            return false;
        };
        let frame = screen_frame(main, state.primary);
        if let Some(panel) = &state.panel {
            if let Some(frame) = frame {
                panel.position(frame);
                if panel.ready && !panel.window.isVisible() {
                    panel.window.orderFrontRegardless();
                }
            } else {
                panel.window.orderOut(None);
            }
            return state.hot_key.is_none() && frame.is_none();
        }
        if let Some(frame) = frame {
            match Panel::new(
                main,
                frame,
                id,
                state.hot_key.is_some(),
                state.app_name.as_deref(),
            ) {
                Ok(panel) => state.panel = Some(panel),
                Err(error) => tracing::warn!(%error, "desktop recovery panel unavailable"),
            }
        }
        state.hot_key.is_none() && state.panel.is_none()
    });
    if recover && macos_screen_locked() != Some(true) {
        invoke(id, Trigger::ControlsUnavailable);
    }
}

fn screen_frame(main: MainThreadMarker, id: u32) -> Option<NSRect> {
    let key = NSString::from_str("NSScreenNumber");
    let screen = NSScreen::screens(main)
        .into_iter()
        .find(|screen| screen_number(screen, &key) == Some(id))?;
    Some(bottom_center(screen.frame(), screen.visibleFrame()))
}

fn bottom_center(screen: NSRect, visible: NSRect) -> NSRect {
    let width = view::WIDTH.min(visible.size.width - 24.0);
    let center = screen.origin.x + (screen.size.width - width) / 2.0;
    let x = center.clamp(
        visible.origin.x,
        visible.origin.x + visible.size.width - width,
    );
    rect(
        x.round(),
        (visible.origin.y + 24.0).round(),
        width,
        view::HEIGHT,
    )
}

fn system_appearance() -> Option<Retained<NSAppearance>> {
    // Use the global preference because the frontend can override NSApp.appearance.
    // SAFETY: The domain and appearance names are framework constants.
    let (global, light, dark) = unsafe {
        (
            NSGlobalDomain,
            NSAppearanceNameAqua,
            NSAppearanceNameDarkAqua,
        )
    };
    let dark_mode = NSUserDefaults::standardUserDefaults()
        .persistentDomainForName(global)
        .and_then(|domain| domain.objectForKey(&NSString::from_str("AppleInterfaceStyle")))
        .and_then(|style| style.downcast::<NSString>().ok())
        .is_some_and(|style| *style == *NSString::from_str("Dark"));
    NSAppearance::appearanceNamed(if dark_mode { dark } else { light })
}

struct Panel {
    window: Retained<NSPanel>,
    card: Retained<Card>,
    button: Retained<RestoreButton>,
    _exclusion: Arc<annotation_filter::AnnotationWindow>,
    ready: bool,
}

impl Panel {
    fn new(
        main: MainThreadMarker,
        frame: NSRect,
        id: u32,
        shortcut: bool,
        app_name: Option<&str>,
    ) -> Result<Self> {
        let copy = view::PanelText::system(shortcut, app_name);
        let window = NSPanel::initWithContentRect_styleMask_backing_defer(
            NSPanel::alloc(main),
            frame,
            NSWindowStyleMask::Borderless | NSWindowStyleMask::NonactivatingPanel,
            NSBackingStoreType::Buffered,
            false,
        );
        // SAFETY: Rust owns the window reference and AppKit must not release it on close.
        unsafe { window.setReleasedWhenClosed(false) };
        window.setTitle(&NSString::from_str(&copy.title));
        window.setFloatingPanel(true);
        window.setHidesOnDeactivate(false);
        window.setCanHide(false);
        window.setLevel(NSFloatingWindowLevel);
        window.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::FullScreenAuxiliary,
        );
        window.setOpaque(false);
        window.setBackgroundColor(Some(&NSColor::clearColor()));
        window.setHasShadow(false);
        window.setIgnoresMouseEvents(true);
        let window_id = u32::try_from(window.windowNumber())
            .ok()
            .filter(|&id| id != 0)
            .ok_or_else(|| CaptureError::Platform("recovery panel has no capture ID".into()))?;
        let exclusion = Arc::new(annotation_filter::reserve_annotation_window(window_id));
        let card = Card::new(
            main,
            rect(0.0, 0.0, frame.size.width, frame.size.height),
            copy.clone(),
        );
        let button = RestoreButton::new(
            main,
            button_frame(frame.size.width),
            copy,
            Arc::new(move || {
                invoke(id, Trigger::Button);
            }),
        );
        card.addSubview(&button);
        let panel = Self {
            window,
            card,
            button,
            _exclusion: exclusion.clone(),
            ready: false,
        };
        panel.position(frame);
        // Shareable content needs an ordered window. Until exclusion is confirmed, this
        // surface is transparent, has no content or shadow, and cannot receive clicks.
        panel.window.orderFrontRegardless();
        thread::Builder::new()
            .name("recovery-capture-filter".into())
            .spawn(move || {
                let result = autoreleasepool(|_| exclusion.exclude());
                DispatchQueue::main()
                    .exec_async(move || autoreleasepool(|_| finish_exclusion(id, result)));
            })
            .map_err(|error| CaptureError::Platform(error.to_string()))?;
        Ok(panel)
    }

    fn position(&self, frame: NSRect) {
        self.window.setAppearance(system_appearance().as_deref());
        if self.window.frame() != frame {
            self.window.setFrame_display(frame, false);
            self.card.setFrameSize(frame.size);
            self.button.setFrame(button_frame(frame.size.width));
        }
    }
}

impl Drop for Panel {
    fn drop(&mut self) {
        self.window.orderOut(None);
    }
}

fn finish_exclusion(id: u32, result: Result<()>) {
    let recover = CONTROLS.with_borrow_mut(|controls| {
        let Some(state) = controls
            .as_mut()
            .filter(|state| state.panel_id == id && state.active.load(Ordering::Acquire))
        else {
            return false;
        };
        if let Err(error) = result {
            state.panel.take();
            tracing::warn!(%error, "could not exclude desktop recovery panel from capture");
            return state.hot_key.is_none();
        }
        if let Some(panel) = &mut state.panel {
            panel.window.setSharingType(NSWindowSharingType::None);
            panel.window.setContentView(Some(&panel.card));
            panel.window.setHasShadow(true);
            panel.window.setIgnoresMouseEvents(false);
            panel.ready = true;
        }
        false
    });
    if recover && macos_screen_locked() != Some(true) {
        invoke(id, Trigger::ControlsUnavailable);
    }
}

pub(super) fn dispatch_macos_main(work: impl FnOnce() + Send + 'static) {
    if MainThreadMarker::new().is_some() {
        work();
    } else {
        DispatchQueue::main().exec_async(move || autoreleasepool(|_| work()));
    }
}

/// Runs a macOS accessory host with AppKit on the main thread, independent of the host worker.
pub fn run_macos_accessory<T: Send, F: FnOnce() -> T + Send>(serve: F) -> Result<T> {
    let main = MainThreadMarker::new()
        .ok_or_else(|| CaptureError::Platform("accessory host requires the main thread".into()))?;
    let app = NSApplication::sharedApplication(main);
    let _ = app.setActivationPolicy(NSApplicationActivationPolicy::Accessory);
    thread::scope(|scope| {
        let worker = thread::Builder::new().name("accessory-host".into()).stack_size(8 * 1024 * 1024).spawn_scoped(scope, move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(serve));
            DispatchQueue::main().exec_async(|| {
                autoreleasepool(|_| {
                    let main = MainThreadMarker::new().expect("AppKit queue");
                    let app = NSApplication::sharedApplication(main);
                    app.stop(None);
                    // The run loop observes stop when it processes an event.
                    if let Some(event) = NSEvent::otherEventWithType_location_modifierFlags_timestamp_windowNumber_context_subtype_data1_data2(
                        NSEventType::ApplicationDefined, NSPoint::ZERO, NSEventModifierFlags::empty(),
                        0.0, 0, None, 0, 0, 0,
                    ) {
                        app.postEvent_atStart(&event, true);
                    }
                });
            });
            result
        }).map_err(|error| CaptureError::Platform(error.to_string()))?;
        app.run();
        let result = worker
            .join()
            .unwrap_or_else(|panic| std::panic::resume_unwind(panic));
        Ok(result.unwrap_or_else(|panic| std::panic::resume_unwind(panic)))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shared_recovery_restores_active_application_before_window_matching() {
        use std::sync::Mutex;

        for app_opened_first in [false, true] {
            let calls = Arc::new(Mutex::new(Vec::new()));
            let entry = |id, app_name: Option<String>, active| {
                let calls = calls.clone();
                Registration {
                    id,
                    primary: 1,
                    app_name,
                    active: Arc::new(AtomicBool::new(active)),
                    recover: Arc::new(move || calls.lock().unwrap().push(id)),
                }
            };
            let mut entries = [
                entry(1, None, true),
                entry(2, Some("Browser".into()), true),
                entry(3, None, false),
                entry(4, Some("Editor".into()), true),
            ];
            if app_opened_first {
                entries.swap(0, 1);
            }
            for action in recovery_actions(&entries, None) {
                action();
            }
            assert_eq!(*calls.lock().unwrap(), [2, 4, 1]);
            calls.lock().unwrap().clear();
            for action in recovery_actions(&entries, Some(2)) {
                action();
            }
            assert_eq!(*calls.lock().unwrap(), [2]);
            assert!(recovery_actions(&entries, Some(3)).is_empty());
        }
    }

    #[test]
    fn positions_the_panel_on_the_saved_screen_in_appkit_coordinates() {
        let screen = rect(-1440.0, -180.0, 1440.0, 900.0);
        let desktop = rect(-1440.0, -140.0, 1440.0, 860.0);
        assert_eq!(
            bottom_center(screen, desktop),
            rect(-930.0, -116.0, 420.0, 148.0)
        );
    }
}
