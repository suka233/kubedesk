use super::*;

/// The host accessibility caret in global logical points.
pub struct AppViewScreenCaret {
    /// Native window containing the focused control.
    pub window_id: u64,
    /// Top-left corner in desktop points.
    pub origin: LogicalPoint,
    /// Width and height in desktop points.
    pub size: (f64, f64),
}

/// A blocking read tied to the selected application's process identity.
pub type AppViewCaretRead = Box<dyn FnOnce() -> Option<AppViewScreenCaret> + Send>;

#[derive(Default)]
pub(in crate::runtime::host) struct AppCaretUpdates {
    last: wire::AppViewCaret,
    active: Option<u64>,
    dirty: bool,
    generation: u64,
    next_read: Option<Instant>,
    pending: Option<(u64, CaretQuery)>,
}

type CaretQuery = tokio::task::JoinHandle<(Instant, Option<AppViewScreenCaret>)>;
const SAMPLE_INTERVAL: Duration = Duration::from_millis(34);

impl AppCaretUpdates {
    pub(in crate::runtime::host) fn text_injected(&mut self) {
        self.dirty = true;
    }
}

impl HostSession {
    pub(in crate::runtime::host) async fn poll_app_caret(
        &self,
        state: &mut AppCaretUpdates,
        grants: &[Permission],
        desktop_ready: bool,
    ) -> Result<()> {
        let app = self.focused_app_view().and_then(|app| {
            let active = self.app_views.get(&app.id)?;
            (desktop_ready
                && grants.contains(&Permission::View)
                && grants.contains(&Permission::Input)
                && !active.lease.restoring()
                && !app.paused.get()
                && app.owner == self.collaboration().peer().id()
                && self
                    .app_view_backend
                    .as_ref()
                    .and_then(|backend| backend.foreground())
                    .is_some_and(|owner| owner.pid == app.target.pid))
            .then_some((active, app))
        });
        let identity = app.as_ref().map(|(owned, _)| owned.id);
        if identity != state.active {
            state.active = identity;
            state.generation = state.generation.wrapping_add(1);
            state.dirty = true;
            self.clear_app_caret(state).await?;
        }
        if state
            .pending
            .as_ref()
            .is_some_and(|(_, task)| task.is_finished())
        {
            let (generation, pending) = state.pending.take().expect("finished caret query");
            let (finished, rect) = pending.await.unwrap_or_else(|_| (Instant::now(), None));
            state.next_read = Some(finished + SAMPLE_INTERVAL);
            if let Some((owned, published)) = &app
                && generation == state.generation
                && self.session.permissions().contains(&Permission::Input)
                && self.session.permissions().contains(&Permission::View)
                && !owned.lease.restoring()
                && !self.macos_locked()
            {
                if let Some(caret) =
                    rect.and_then(|caret| self.app_caret_geometry(published, caret))
                {
                    self.send_app_caret(state, caret).await?;
                } else {
                    self.clear_app_caret(state).await?;
                }
            }
        }
        if let Some((owned, _)) = app
            && state.pending.is_none()
            && state.next_read.is_none_or(|next| Instant::now() >= next)
            && let Some(read) = owned.lease.caret_reader(state.dirty)
        {
            state.dirty = false;
            state.pending = Some((
                state.generation,
                tokio::task::spawn_blocking(move || {
                    let rect = read();
                    (Instant::now(), rect)
                }),
            ));
        }
        Ok(())
    }

    async fn clear_app_caret(&self, state: &mut AppCaretUpdates) -> Result<()> {
        if state.last.rect.is_some() {
            self.send_app_caret(
                state,
                wire::AppViewCaret {
                    app_view_id: state.last.app_view_id,
                    ..Default::default()
                },
            )
            .await?;
        }
        Ok(())
    }

    async fn send_app_caret(
        &self,
        state: &mut AppCaretUpdates,
        caret: wire::AppViewCaret,
    ) -> Result<()> {
        if state.last != caret {
            self.session
                .control_sender()
                .send(message(Payload::AppViewCaret(caret)))
                .await?;
            state.last = caret;
        }
        Ok(())
    }

    fn app_caret_geometry(
        &self,
        app: &PublishedAppView,
        caret: AppViewScreenCaret,
    ) -> Option<wire::AppViewCaret> {
        let stage = app.live_info(&*self.resources.capturer).ok()?;
        let (display_id, origin) = if app.seamless.is_some() {
            let window = self.app_window_metadata(app.id, caret.window_id)?;
            let root = window.parent_window_id.unwrap_or(window.window_id);
            let (origin, _) = self
                .app_view_backend
                .as_ref()?
                .window_frame(&app.target, root)?;
            (window.stream_id?, origin)
        } else {
            let local = stage.point_to_local_pixel(caret.origin);
            if !u32::try_from(local.x).is_ok_and(|x| x < stage.width)
                || !u32::try_from(local.y).is_ok_and(|y| y < stage.height)
            {
                return None;
            }
            (self.displays.id(&stage.id)?, stage.position_points)
        };
        let rect = stream_rect(caret.origin, caret.size, origin, stage.scale_factor)?;
        Some(wire::AppViewCaret {
            app_view_id: app.scoped_id,
            display_id,
            window_id: caret.window_id,
            rect: Some(rect),
        })
    }
}

fn stream_rect(
    at: LogicalPoint,
    size: (f64, f64),
    origin: LogicalPoint,
    scale: f64,
) -> Option<wire::AppViewCaretRect> {
    let x = (at.x - origin.x) * scale;
    let y = (at.y - origin.y) * scale;
    let width = size.0 * scale;
    let height = size.1 * scale;
    ([x, y, width, height].iter().all(|value| value.is_finite()) && width >= 0.0 && height > 0.0)
        .then_some(wire::AppViewCaretRect {
            x,
            y,
            width,
            height,
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn window_and_display_origins_use_physical_pixels() {
        let at = LogicalPoint {
            x: -500.0,
            y: 100.0,
        };
        let size = (0.0, 16.0);
        let stage = LogicalPoint { x: -800.0, y: 50.0 };
        let window = LogicalPoint { x: -520.0, y: 80.0 };
        let stage_rect = stream_rect(at, size, stage, 2.0).unwrap();
        assert_eq!((stage_rect.x, stage_rect.y), (600.0, 100.0));
        let window_rect = stream_rect(at, size, window, 2.0).unwrap();
        assert_eq!(
            (
                window_rect.x,
                window_rect.y,
                window_rect.width,
                window_rect.height
            ),
            (40.0, 40.0, 0.0, 32.0)
        );
        assert!(stream_rect(at, (1.0, f64::NAN), window, 2.0).is_none());
    }
}
