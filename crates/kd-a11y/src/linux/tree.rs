use crate::{
    tree::{TreeStore, normalize_role},
    *,
};
use atspi::{
    AccessibilityConnection, AtspiError, CoordType, ObjectRefOwned, ScrollType, State,
    proxy::{
        accessible::{AccessibleProxy, ObjectRefExt},
        proxy_ext::ProxyExt,
    },
    zbus,
};
use std::{collections::HashSet, future::Future, pin::Pin, time::Duration};
use tokio::runtime::Runtime;

fn atspi_error(error: AtspiError) -> Error {
    match error {
        AtspiError::InterfaceNotAvailable(_) => Error::Unsupported("AT-SPI interface"),
        error => platform_error(error),
    }
}

async fn bounded<T>(future: impl Future<Output = Result<T>>) -> Result<T> {
    tokio::time::timeout(Duration::from_secs(30), future)
        .await
        .map_err(|_| Error::Unavailable("AT-SPI operation timed out".into()))?
}

pub(crate) struct Backend {
    runtime: Runtime,
    connection: AccessibilityConnection,
    store: TreeStore<ObjectRefOwned>,
}

impl Backend {
    pub fn new() -> Result<Self> {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(platform_error)?;
        let connection = runtime.block_on(bounded(async {
            AccessibilityConnection::new()
                .await
                .map_err(|error| Error::Unavailable(format!("AT-SPI bus: {error}")))
        }))?;
        Ok(Self {
            runtime,
            connection,
            store: TreeStore::default(),
        })
    }

    pub fn snapshot(&mut self, target: WindowTarget, options: SnapshotOptions) -> Result<Snapshot> {
        self.store.begin(options);
        let window = resolve_window(target)?;
        self.runtime.block_on(bounded(async {
            let root = window_root(&self.connection, &window).await?;
            let root = walk(
                self.connection.connection(),
                &mut self.store,
                root,
                0,
                &mut HashSet::new(),
            )
            .await?;
            Ok(Snapshot {
                window,
                root,
                truncated: self.store.truncated,
            })
        }))
    }

    pub fn action(&mut self, id: ElementId, action: Action) -> Result<()> {
        let object = self.store.get(id)?.clone();
        self.runtime.block_on(bounded(perform(
            self.connection.connection(),
            &object,
            action,
        )))
    }
}

async fn window_root(
    connection: &AccessibilityConnection,
    window: &WindowInfo,
) -> Result<ObjectRefOwned> {
    if window.pid == 0 {
        return Err(Error::Unavailable(
            "X11 window does not publish its process ID".into(),
        ));
    }
    let registry = connection
        .root_accessible_on_registry()
        .await
        .map_err(atspi_error)?;
    let apps = registry.get_children().await.map_err(platform_error)?;
    let dbus = zbus::fdo::DBusProxy::new(connection.connection())
        .await
        .map_err(platform_error)?;
    let mut best = None;
    let mut best_score = 0;
    let mut ambiguous = false;
    for app in apps.into_iter().take(10_000) {
        let Some(name) = app.name() else {
            continue;
        };
        if dbus
            .get_connection_unix_process_id(name.clone().into())
            .await
            .ok()
            != Some(window.pid)
        {
            continue;
        }
        let app = app
            .as_accessible_proxy(connection.connection())
            .await
            .map_err(atspi_error)?;
        let count = app
            .child_count()
            .await
            .map_err(platform_error)?
            .clamp(0, 10_000);
        for index in 0..count {
            let child = app
                .get_child_at_index(index)
                .await
                .map_err(platform_error)?;
            let proxy = child
                .as_accessible_proxy(connection.connection())
                .await
                .map_err(atspi_error)?;
            let named = !window.title.is_empty()
                && proxy.name().await.ok().as_deref() == Some(window.title.as_str());
            let bounds = bounds(&proxy).await;
            let positioned = bounds.is_some_and(|bounds| {
                // Some providers omit decorations in their top-level extents.
                let a = bounds.rect;
                let b = window.bounds.rect;
                (i64::from(a.x) - i64::from(b.x)).abs() <= 32
                    && (i64::from(a.y) - i64::from(b.y)).abs() <= 64
                    && (i64::from(a.width) - i64::from(b.width)).abs() <= 64
                    && (i64::from(a.height) - i64::from(b.height)).abs() <= 128
            });
            let exact = bounds == Some(window.bounds);
            let score = u8::from(named) * 2 + u8::from(positioned) * 4 + u8::from(exact) * 8;
            if score > best_score {
                best = Some(child);
                best_score = score;
                ambiguous = false;
            } else if score != 0 && score == best_score {
                ambiguous = true;
            }
        }
    }
    if ambiguous {
        return Err(Error::Unavailable("AT-SPI window root is ambiguous".into()));
    }
    best.ok_or_else(|| Error::Unavailable("window is not exported by an AT-SPI application".into()))
}

async fn bounds(proxy: &AccessibleProxy<'_>) -> Option<PixelBounds> {
    let proxies = proxy.proxies().await.ok()?;
    let component = proxies.component().await.ok()?;
    let (x, y, width, height) = component.get_extents(CoordType::Screen).await.ok()?;
    if width < 0 || height < 0 || x == i32::MIN || y == i32::MIN {
        return None;
    }
    Some(PixelBounds {
        rect: Rect {
            x,
            y,
            width: width as u32,
            height: height as u32,
        },
        display_id: None,
    })
}

fn walk<'a>(
    connection: &'a zbus::Connection,
    store: &'a mut TreeStore<ObjectRefOwned>,
    object: ObjectRefOwned,
    depth: usize,
    visited: &'a mut HashSet<ObjectRefOwned>,
) -> Pin<Box<dyn Future<Output = Result<Node>> + 'a>> {
    Box::pin(async move {
        let proxy = object
            .as_accessible_proxy(connection)
            .await
            .map_err(atspi_error)?;
        let role = normalize_role(&proxy.get_role_name().await.map_err(platform_error)?);
        let mut node = Node::empty(role, proxy.name().await.map_err(platform_error)?);
        let state = proxy.get_state().await.map_err(platform_error)?;
        if state.contains(State::Defunct) {
            return Err(Error::StaleElement);
        }
        if node.role == "text" && state.contains(State::Editable) {
            node.role = "text_field".into();
        }
        node.automation_id = proxy.accessible_id().await.ok().filter(|s| !s.is_empty());
        if node.automation_id.is_none() {
            node.automation_id = proxy.get_attributes().await.ok().and_then(|attributes| {
                attributes
                    .get("id")
                    .or_else(|| attributes.get("automation-id"))
                    .cloned()
            });
        }
        node.state = NodeState {
            enabled: Some(state.contains(State::Enabled) && state.contains(State::Sensitive)),
            focusable: Some(state.contains(State::Focusable)),
            focused: Some(state.contains(State::Focused)),
            selected: state
                .contains(State::Selectable)
                .then_some(state.contains(State::Selected)),
            expanded: state
                .contains(State::Expandable)
                .then_some(state.contains(State::Expanded)),
            toggled: if matches!(node.role.as_str(), "check_box" | "toggle_button" | "switch")
                && !state.contains(State::Indeterminate)
            {
                Some(state.contains(State::Checked))
            } else {
                None
            },
        };
        node.bounds = bounds(&proxy).await;
        if node.role != "password_text"
            && let Ok(proxies) = proxy.proxies().await
        {
            if let Ok(text) = proxies.text().await {
                let count = text.character_count().await.unwrap_or(0).clamp(0, 16_384);
                node.value = text.get_text(0, count).await.ok();
            } else if let Ok(value) = proxies.value().await {
                node.value = value.current_value().await.ok().map(|v| v.to_string());
            }
        }
        let mut node = store.add(object.clone(), node);
        visited.insert(object.clone());
        let count = match proxy.child_count().await {
            Ok(count) => count.max(0),
            Err(error) => {
                tracing::debug!(%error, "AT-SPI child count unavailable");
                store.truncated = true;
                return Ok(node);
            }
        };
        if count == 0 {
            return Ok(node);
        }
        if depth == store.options.max_depth || store.full() {
            store.truncated = true;
            return Ok(node);
        }
        for index in 0..count {
            if store.full() {
                store.truncated = true;
                break;
            }
            let child = match proxy.get_child_at_index(index).await {
                Ok(child) if !child.is_null() && !visited.contains(&child) => child,
                Ok(_) => {
                    store.truncated = true;
                    continue;
                }
                Err(error) => {
                    tracing::debug!(%error, "AT-SPI child unavailable");
                    store.truncated = true;
                    continue;
                }
            };
            match walk(connection, store, child, depth + 1, visited).await {
                Ok(child) => node.children.push(child),
                Err(error) => {
                    tracing::debug!(%error, "AT-SPI node unavailable");
                    store.truncated = true;
                }
            }
        }
        Ok(node)
    })
}

fn accepted(success: bool) -> Result<()> {
    if success {
        Ok(())
    } else {
        Err(Error::Platform(
            "AT-SPI provider rejected the control action".into(),
        ))
    }
}

async fn named_action(proxy: &AccessibleProxy<'_>, names: &[&str]) -> Result<()> {
    let proxies = proxy.proxies().await.map_err(atspi_error)?;
    let action = proxies.action().await.map_err(atspi_error)?;
    let count = action
        .n_actions()
        .await
        .map_err(platform_error)?
        .clamp(0, 64);
    for index in 0..count {
        let name = action
            .get_name(index)
            .await
            .map_err(platform_error)?
            .to_ascii_lowercase();
        if names.contains(&name.as_str()) {
            return accepted(action.do_action(index).await.map_err(platform_error)?);
        }
    }
    Err(Error::Unsupported("named AT-SPI action"))
}

async fn perform(
    connection: &zbus::Connection,
    object: &ObjectRefOwned,
    action: Action,
) -> Result<()> {
    let proxy = object
        .as_accessible_proxy(connection)
        .await
        .map_err(atspi_error)?;
    let state = proxy.get_state().await.map_err(platform_error)?;
    if state.contains(State::Defunct) {
        return Err(Error::StaleElement);
    }
    let proxies = proxy.proxies().await.map_err(atspi_error)?;
    match action {
        Action::Invoke => named_action(&proxy, &["click", "press", "activate", "invoke"]).await,
        Action::SetValue(value) => accepted(
            proxies
                .editable_text()
                .await
                .map_err(atspi_error)?
                .set_text_contents(&value)
                .await
                .map_err(platform_error)?,
        ),
        Action::Focus => accepted(
            proxies
                .component()
                .await
                .map_err(atspi_error)?
                .grab_focus()
                .await
                .map_err(platform_error)?,
        ),
        Action::Toggle => {
            let role = normalize_role(&proxy.get_role_name().await.map_err(platform_error)?);
            if !matches!(role.as_str(), "check_box" | "toggle_button" | "switch") {
                return Err(Error::Unsupported("toggle pattern"));
            }
            named_action(&proxy, &["toggle", "click", "press", "activate"]).await
        }
        Action::Expand | Action::Collapse => {
            if !state.contains(State::Expandable) {
                return Err(Error::Unsupported("expand/collapse pattern"));
            }
            let expand = matches!(action, Action::Expand);
            if state.contains(State::Expanded) == expand {
                return Ok(());
            }
            let names = if expand {
                [
                    "expand",
                    "expand or contract",
                    "expand or collapse",
                    "toggle",
                    "activate",
                    "click",
                    "press",
                ]
            } else {
                [
                    "collapse",
                    "expand or contract",
                    "expand or collapse",
                    "toggle",
                    "activate",
                    "click",
                    "press",
                ]
            };
            named_action(&proxy, &names).await
        }
        Action::Select => {
            let parent = proxy.parent().await.map_err(platform_error)?;
            let parent = parent
                .as_accessible_proxy(connection)
                .await
                .map_err(atspi_error)?;
            let selection = parent
                .proxies()
                .await
                .map_err(atspi_error)?
                .selection()
                .await
                .map_err(atspi_error)?;
            accepted(
                selection
                    .select_child(proxy.get_index_in_parent().await.map_err(platform_error)?)
                    .await
                    .map_err(platform_error)?,
            )
        }
        Action::ScrollIntoView => accepted(
            proxies
                .component()
                .await
                .map_err(atspi_error)?
                .scroll_to(ScrollType::Anywhere)
                .await
                .map_err(platform_error)?
                || (state.contains(State::Showing) && state.contains(State::Visible)),
        ),
    }
}
