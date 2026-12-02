use super::*;
use base64::{Engine, prelude::BASE64_STANDARD};
use kd_a11y::{Accessibility, InputMonitor, SnapshotOptions, WindowTarget};
use kd_session::runtime::{DisplayMap, HostResources};
use std::{collections::HashMap, sync::Arc, time::Instant};

/// Default native backend, reusing the host's capture and input resource factory.
pub struct DesktopAgent {
    #[cfg(target_os = "linux")]
    cursor_sensor: Option<Box<dyn kd_capture::CursorSource>>,
    #[cfg(target_os = "linux")]
    cursor_seen: Option<(i32, i32)>,
    factory: crate::ResourceFactory,
    resources: Option<HostResources>,
    displays: Option<DisplayMap>,
    monitor: Option<InputMonitor>,
    seen: Option<Instant>,
    activity_generation: u64,
    paused: bool,
    accessibility: Option<Arc<Accessibility>>,
    snapshots: HashMap<u64, (u64, u32, u32, Vec<u8>)>,
    next_frame: u64,
}
impl DesktopAgent {
    /// Creates hardware monitoring before accepting any coordinate operation.
    pub fn new(factory: crate::ResourceFactory) -> Self {
        Self::create(factory, true)
    }
    /// Synthetic capture without querying the native desktop or permitting input.
    pub fn headless(factory: crate::ResourceFactory) -> Self {
        Self::create(factory, false)
    }
    fn create(factory: crate::ResourceFactory, native: bool) -> Self {
        #[cfg(target_os = "linux")]
        let mut cursor_sensor = native
            .then(kd_capture::default_cursor_source)
            .and_then(Result::ok);
        #[cfg(target_os = "linux")]
        let cursor_seen = cursor_sensor
            .as_mut()
            .and_then(|c| c.poll().ok())
            .map(|c| (c.position_pixels.x, c.position_pixels.y));
        let monitor = native
            .then(InputMonitor::start)
            .transpose()
            .map_err(|error| tracing::warn!(%error,"agent hardware monitoring unavailable"))
            .ok()
            .flatten();
        let seen = monitor.as_ref().and_then(|m| {
            let statistics = m.statistics();
            statistics.last_input.max(statistics.unattributed_input)
        });
        let paused = monitor.is_none();
        Self {
            #[cfg(target_os = "linux")]
            cursor_sensor,
            #[cfg(target_os = "linux")]
            cursor_seen,
            factory,
            resources: None,
            displays: None,
            monitor,
            seen,
            activity_generation: 0,
            paused,
            accessibility: None,
            snapshots: HashMap::new(),
            next_frame: 1,
        }
    }
    fn resources(&mut self) -> crate::Result<&mut HostResources> {
        if self.resources.is_none() {
            self.resources = Some((self.factory)()?);
        }
        Ok(self.resources.as_mut().expect("resources initialized"))
    }
    fn layout(&mut self) -> crate::Result<kd_proto::v1::DisplayList> {
        self.resources()?;
        let resources = self.resources.as_mut().expect("resources initialized");
        let native = resources.capturer.displays().map_err(failure)?;
        let changed = if let Some(map) = &mut self.displays {
            map.update(native)?
        } else {
            self.displays = Some(DisplayMap::new(native)?);
            true
        };
        let map = self.displays.as_ref().expect("display map initialized");
        if changed {
            resources.input.release_all().map_err(failure)?;
            resources.input = (resources.rebuild_input)(map.input_geometries()).map_err(failure)?;
            self.snapshots.clear();
        }
        Ok(map.display_list())
    }
    async fn accessibility(&mut self) -> crate::Result<Arc<Accessibility>> {
        if self.accessibility.is_none() {
            let client = tokio::task::spawn_blocking(Accessibility::new)
                .await
                .map_err(failure)?
                .map_err(failure)?;
            self.accessibility = Some(Arc::new(client));
        }
        Ok(self
            .accessibility
            .as_ref()
            .expect("accessibility initialized")
            .clone())
    }
    async fn tree(&mut self, params: &Value) -> crate::Result<kd_a11y::Snapshot> {
        let target = if let Some(title) = params.get("window").and_then(Value::as_str) {
            let windows = kd_a11y::list_windows().map_err(failure)?;
            let mut matching = windows.iter().filter(|w| w.title == title);
            let window = matching.next().ok_or_else(|| failure("window not found"))?;
            if matching.next().is_some() {
                return Err(failure("ambiguous window title; use window_id"));
            }
            WindowTarget::Window(window.id)
        } else if let Some(id) = params.get("window_id").and_then(Value::as_u64) {
            WindowTarget::Window(kd_a11y::WindowId(id))
        } else {
            WindowTarget::Foreground
        };
        let options = SnapshotOptions {
            max_depth: params
                .get("max_depth")
                .and_then(Value::as_u64)
                .unwrap_or(12) as usize,
            max_nodes: params
                .get("max_nodes")
                .and_then(Value::as_u64)
                .unwrap_or(2000) as usize,
        };
        // The protocol bounds returned trees more tightly than the native library.
        if options.max_depth > 32 || !(1..=5000).contains(&options.max_nodes) {
            return Err(failure("tree limits exceeded"));
        }
        let client = self.accessibility().await?;
        tokio::task::spawn_blocking(move || client.snapshot(target, options))
            .await
            .map_err(failure)?
            .map_err(failure)
    }
    async fn screenshot(&mut self, params: &Value) -> crate::Result<Value> {
        let displays = self.layout()?;
        let display_id = params
            .get("display_id")
            .and_then(Value::as_u64)
            .unwrap_or_else(|| {
                displays
                    .displays
                    .iter()
                    .find(|d| d.primary)
                    .unwrap_or(&displays.displays[0])
                    .id
            });
        let native_id = self
            .displays
            .as_ref()
            .expect("display map initialized")
            .get(display_id)
            .ok_or_else(|| failure("display not found"))?
            .id
            .clone();
        let resources = self.resources()?;
        let mut frames = resources
            .capturer
            .start(
                &native_id,
                kd_capture::CaptureOptions {
                    target_fps: 10,
                    ..Default::default()
                },
            )
            .map_err(failure)?;
        let captured = tokio::time::timeout(Duration::from_secs(5), frames.recv()).await;
        resources.capturer.stop().map_err(failure)?;
        let frame = captured
            .map_err(failure)?
            .ok_or_else(|| failure("capture ended"))?;
        let rgba = frame.to_rgba().map_err(failure)?.to_vec();
        let since = params.get("since").and_then(Value::as_u64);
        let previous = self
            .snapshots
            .get(&display_id)
            .filter(|p| Some(p.0) == since && p.1 == frame.width && p.2 == frame.height);
        let rect = match previous {
            Some(previous) => changed_rect(&previous.3, &rgba, frame.width, frame.height),
            None => Some((0, 0, frame.width, frame.height)),
        };
        let mut patches = Vec::new();
        if let Some((x, y, width, height)) = rect {
            let mut cropped = Vec::with_capacity(width as usize * height as usize * 4);
            for row in y..y + height {
                let offset = (row as usize * frame.width as usize + x as usize) * 4;
                cropped.extend_from_slice(&rgba[offset..offset + width as usize * 4]);
            }
            let mut png = Vec::new();
            use image::ImageEncoder;
            image::codecs::png::PngEncoder::new(&mut png)
                .write_image(&cropped, width, height, image::ExtendedColorType::Rgba8)
                .map_err(failure)?;
            if png.len() > 5 * 1024 * 1024 {
                return Err(failure("screenshot exceeds wire size limit"));
            }
            patches.push(json!({"x":x,"y":y,"width":width,"height":height,"png_base64":BASE64_STANDARD.encode(png)}));
        }
        let frame_id = self.next_frame;
        self.next_frame += 1;
        let full = previous.is_none();
        // Retain one full pixel baseline per agent, bounding multi-display cache memory.
        self.snapshots.clear();
        self.snapshots
            .insert(display_id, (frame_id, frame.width, frame.height, rgba));
        let geometry: Vec<_> = displays.displays.iter().map(|d| json!({"id":d.id,"name":d.name,"width":d.width,"height":d.height,"scale":d.scale,"x":d.x,"y":d.y,"primary":d.primary})).collect();
        Ok(
            json!({"frame_id":frame_id,"base_frame_id":if full { None } else { since },"full":full,"display_id":display_id,"width":frame.width,"height":frame.height,"coordinate_system":"display-local physical pixels; display origins are virtual-desktop pixels","displays":geometry,"patches":patches}),
        )
    }
    async fn perform(&mut self, method: &str, params: Value) -> crate::Result<Value> {
        match method {
            "exec" => {
                let options = serde_json::from_value(params).map_err(failure)?;
                Ok(serde_json::to_value(execute(options).await?).map_err(failure)?)
            }
            "screenshot" => self.screenshot(&params).await,
            "list_windows" => {
                let windows = tokio::task::spawn_blocking(kd_a11y::list_windows)
                    .await
                    .map_err(failure)?
                    .map_err(failure)?;
                serde_json::to_value(windows).map_err(failure)
            }
            "ui_tree" => serde_json::to_value(self.tree(&params).await?).map_err(failure),
            "ui_find" => {
                let tree = self.tree(&params).await?;
                if tree.truncated {
                    return Err(failure(
                        "accessibility tree is truncated; narrow the window or increase tree limits",
                    ));
                }
                let query = kd_a11y::Query {
                    name: params
                        .get("name")
                        .and_then(Value::as_str)
                        .map(|s| kd_a11y::NameMatch::Exact(s.into())),
                    role: params.get("role").and_then(Value::as_str).map(String::from),
                    automation_id: params
                        .get("automation_id")
                        .and_then(Value::as_str)
                        .map(String::from),
                };
                let nodes: Vec<_> = tree.find(&query).collect();
                serde_json::to_value(nodes).map_err(failure)
            }
            "ui_action" => {
                let element = serde_json::from_value(
                    params
                        .get("element_id")
                        .cloned()
                        .ok_or_else(|| failure("element_id is required"))?,
                )
                .map_err(failure)?;
                let action = match text(&params, "action")? {
                    "invoke" => kd_a11y::Action::Invoke,
                    "set_value" => kd_a11y::Action::SetValue(text(&params, "value")?.into()),
                    "focus" => kd_a11y::Action::Focus,
                    "expand" => kd_a11y::Action::Expand,
                    "collapse" => kd_a11y::Action::Collapse,
                    "toggle" => kd_a11y::Action::Toggle,
                    _ => return Err(failure("unsupported control action")),
                };
                let client = self.accessibility().await?;
                tokio::task::spawn_blocking(move || client.perform(element, action))
                    .await
                    .map_err(failure)?
                    .map_err(failure)?;
                Ok(json!({"performed":true}))
            }
            "type_text" => {
                self.resources()?
                    .input
                    .text(text(&params, "text")?)
                    .map_err(failure)?;
                Ok(json!({"typed":true}))
            }
            "keyboard" => {
                let usage = params
                    .get("usage_code")
                    .and_then(Value::as_u64)
                    .and_then(|v| u32::try_from(v).ok())
                    .ok_or_else(|| failure("usage_code is required"))?;
                let keys = params
                    .get("modifiers")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default();
                let input = &mut self.resources()?.input;
                let result = (|| {
                    for key in keys {
                        let key = key
                            .as_u64()
                            .and_then(|v| u32::try_from(v).ok())
                            .ok_or_else(|| failure("invalid modifier"))?;
                        input.key(kd_input::HidUsage(key), true).map_err(failure)?;
                    }
                    input
                        .key(kd_input::HidUsage(usage), true)
                        .map_err(failure)?;
                    input
                        .key(kd_input::HidUsage(usage), false)
                        .map_err(failure)?;
                    Ok(json!({"pressed":true}))
                })();
                input.release_all().map_err(failure)?;
                result
            }
            "mouse" => {
                let displays = self.layout()?;
                let display_id = params
                    .get("display_id")
                    .and_then(Value::as_u64)
                    .unwrap_or(1);
                let display = displays
                    .displays
                    .iter()
                    .find(|d| d.id == display_id)
                    .ok_or_else(|| failure("unknown display"))?;
                let resources = self.resources()?;
                let action = text(&params, "action")?;
                if action == "wheel" {
                    let dx = params.get("dx").and_then(Value::as_f64).unwrap_or(0.0);
                    let dy = params.get("dy").and_then(Value::as_f64).unwrap_or(0.0);
                    resources
                        .input
                        .mouse_wheel(dx, dy, kd_input::ScrollUnit::Line)
                        .map_err(failure)?;
                } else {
                    let x = params
                        .get("x")
                        .and_then(Value::as_f64)
                        .ok_or_else(|| failure("x is required"))?;
                    let y = params
                        .get("y")
                        .and_then(Value::as_f64)
                        .ok_or_else(|| failure("y is required"))?;
                    if x < 0.0
                        || y < 0.0
                        || x >= f64::from(display.width)
                        || y >= f64::from(display.height)
                    {
                        return Err(failure("coordinates outside display"));
                    }
                    resources
                        .input
                        .mouse_move(display_id, x, y)
                        .map_err(failure)?;
                    if action == "click" {
                        let button = match params
                            .get("button")
                            .and_then(Value::as_str)
                            .unwrap_or("left")
                        {
                            "left" => kd_input::MouseButton::Left,
                            "right" => kd_input::MouseButton::Right,
                            "middle" => kd_input::MouseButton::Middle,
                            _ => return Err(failure("invalid mouse button")),
                        };
                        let result = resources.input.mouse_button(button, true);
                        let release = resources.input.release_all();
                        result.map_err(failure)?;
                        release.map_err(failure)?;
                    } else if action != "move" {
                        return Err(failure("invalid mouse action"));
                    }
                }
                Ok(json!({"performed":true}))
            }
            _ => Err(failure("unsupported agent method")),
        }
    }
}
#[async_trait(?Send)]
impl AgentBackend for DesktopAgent {
    fn activity_generation(&self) -> u64 {
        self.activity_generation
    }
    fn requires_privileged_consent(&self) -> bool {
        #[cfg(target_os = "windows")]
        {
            use windows_sys::Win32::{Foundation::CloseHandle, Security::*, System::Threading::*};
            let mut token = std::ptr::null_mut();
            // SAFETY: query-only current-process token, closed after the scalar query.
            if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) } == 0 {
                return true;
            }
            let mut elevation = TOKEN_ELEVATION::default();
            let mut length = 0;
            // SAFETY: valid token and a correctly sized writable elevation record.
            let result = unsafe {
                GetTokenInformation(
                    token,
                    TokenElevation,
                    (&mut elevation as *mut TOKEN_ELEVATION).cast(),
                    std::mem::size_of::<TOKEN_ELEVATION>() as u32,
                    &mut length,
                )
            };
            // SAFETY: the successful token query transferred ownership to this function.
            unsafe {
                CloseHandle(token);
            }
            result == 0 || elevation.TokenIsElevated != 0
        }
        #[cfg(not(target_os = "windows"))]
        {
            false
        }
    }
    async fn call(&mut self, method: &str, params: Value) -> AgentReply {
        if matches!(method, "mouse" | "keyboard" | "type_text") && self.paused() {
            return AgentReply::error(AgentStatus::Paused, "已暂停：等待本地确认");
        }
        let result = self.perform(method, params).await;
        // X11 has no per-client XTest provenance. Observe external pointer motion
        // conservatively as a handoff as well; acknowledged own moves refresh it.
        #[cfg(target_os = "linux")]
        if method == "mouse" {
            self.cursor_seen = self
                .cursor_sensor
                .as_mut()
                .and_then(|c| c.poll().ok())
                .map(|c| (c.position_pixels.x, c.position_pixels.y));
        }
        match result {
            Ok(result) => AgentReply::ok(result),
            Err(error) => AgentReply::error(AgentStatus::Failed, error.to_string()),
        }
    }
    fn paused(&mut self) -> bool {
        let mut activity = false;
        #[cfg(target_os = "linux")]
        if let Some(position) = self
            .cursor_sensor
            .as_mut()
            .and_then(|c| c.poll().ok())
            .map(|c| (c.position_pixels.x, c.position_pixels.y))
        {
            if self
                .cursor_seen
                .is_some_and(|previous| previous != position)
            {
                self.paused = true;
                activity = true;
            }
            self.cursor_seen = Some(position);
        }
        if let Some(monitor) = &self.monitor {
            let statistics = monitor.statistics();
            let last_activity = statistics.last_input.max(statistics.unattributed_input);
            activity |=
                last_activity.is_some_and(|last| self.seen.is_none_or(|previous| last > previous));
            if !monitor.is_active() || statistics.failure.is_some() || activity {
                self.paused = true;
            }
            self.seen = last_activity;
        } else {
            self.paused = true;
        }
        if activity {
            self.activity_generation = self.activity_generation.saturating_add(1);
        }
        if self.paused
            && let Some(resources) = &mut self.resources
        {
            let _ = resources.input.release_all();
        }
        self.paused
    }
    fn resume(&mut self) -> bool {
        let available = self
            .monitor
            .as_ref()
            .is_some_and(|m| m.is_active() && m.statistics().failure.is_none());
        if available {
            #[cfg(target_os = "linux")]
            {
                self.cursor_seen = self
                    .cursor_sensor
                    .as_mut()
                    .and_then(|c| c.poll().ok())
                    .map(|c| (c.position_pixels.x, c.position_pixels.y));
            }
            self.seen = self.monitor.as_ref().and_then(|m| {
                let statistics = m.statistics();
                statistics.last_input.max(statistics.unattributed_input)
            });
            self.paused = false;
        }
        available
    }
}
impl Drop for DesktopAgent {
    fn drop(&mut self) {
        if let Some(resources) = &mut self.resources {
            let _ = resources.input.release_all();
            let _ = resources.capturer.stop();
        }
    }
}
fn text<'a>(params: &'a Value, name: &str) -> crate::Result<&'a str> {
    params
        .get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| failure(format!("{name} is required")))
}
fn failure(error: impl std::fmt::Display) -> crate::Error {
    crate::Error::Configuration(error.to_string())
}

fn changed_rect(
    previous: &[u8],
    current: &[u8],
    width: u32,
    height: u32,
) -> Option<(u32, u32, u32, u32)> {
    let (mut left, mut top, mut right, mut bottom) = (width, height, 0, 0);
    for y in 0..height {
        for x in 0..width {
            let offset = (y as usize * width as usize + x as usize) * 4;
            if previous[offset..offset + 4] != current[offset..offset + 4] {
                left = left.min(x);
                top = top.min(y);
                right = right.max(x + 1);
                bottom = bottom.max(y + 1);
            }
        }
    }
    (right > left && bottom > top).then(|| (left, top, right - left, bottom - top))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn delta_contains_every_changed_pixel_and_unchanged_frames_have_no_patch() {
        let old = vec![0; 4 * 4 * 4];
        let mut next = old.clone();
        assert_eq!(changed_rect(&old, &next, 4, 4), None);
        next[4] = 1;
        next[(3 * 4 + 2) * 4] = 1;
        assert_eq!(changed_rect(&old, &next, 4, 4), Some((1, 0, 2, 4)));
    }
}
