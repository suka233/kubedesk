use super::*;
use core_foundation::date::{CFDate, kCFAbsoluteTimeIntervalSince1970};
use objc2_foundation::NSString;
use std::{collections::VecDeque, path::PathBuf};

const NOTIFICATION_CENTER: &str = "com.apple.notificationcenterui";
const DOCK: &str = "com.apple.dock";
const READ_BUDGET: Duration = Duration::from_millis(250);
const MAX_NODES: usize = 192;

/// Read-only Notification Center and Dock activity for one process.
#[derive(Default)]
pub struct AppActivity {
    /// Visible notifications attributed to the application, or `None` if unavailable.
    pub notifications: Option<Vec<AppNotification>>,
    /// The Dock label, empty if cleared, or `None` if skipped or unavailable.
    pub badge: Option<String>,
}

/// Fields exposed by Notification Center for an individual notification.
pub struct AppNotification {
    /// Stable notification identifier, when exposed.
    pub id: Option<String>,
    /// Visible title, possibly empty.
    pub title: String,
    /// Visible body, possibly empty.
    pub body: String,
    /// Delivery time in Unix milliseconds, when exposed as an absolute date.
    pub timestamp_ms: Option<u64>,
}

/// Reads activity without opening Notification Center or requesting accessibility access.
/// The caller's permission callback is checked before each AX read.
pub fn read_app_activity(
    process: Process,
    read_badge: bool,
    allowed: &dyn Fn() -> bool,
) -> AppActivity {
    // SAFETY: This process-wide preflight does not request permission or enter AppKit.
    let allowed_now = allowed();
    let trusted = allowed_now && unsafe { AXIsProcessTrusted() };
    if !trusted {
        if read_badge {
            tracing::debug!(
                pid = process.pid,
                allowed = allowed_now,
                "Dock badge read skipped before AX access"
            );
        }
        return AppActivity::default();
    }

    objc2::rc::autoreleasepool(|_| {
        let Some(app) =
            NSRunningApplication::runningApplicationWithProcessIdentifier(process.pid as i32)
                .filter(|app| identity(app) == Some(process))
        else {
            if read_badge {
                tracing::debug!(
                    pid = process.pid,
                    "Dock badge read skipped because the application identity changed"
                );
            }
            return AppActivity::default();
        };
        let badge = if read_badge {
            let deadline = Instant::now() + READ_BUDGET;
            let allowed = || allowed() && Instant::now() < deadline;
            if let Some(path) = app_path(&app) {
                read_dock_badge(&path, &allowed)
            } else {
                tracing::debug!(
                    pid = process.pid,
                    "Dock badge read skipped because the application bundle has no file URL"
                );
                None
            }
        } else {
            None
        };
        if !allowed() {
            return AppActivity::default();
        }

        let name = app
            .localizedName()
            .map(|name| name.to_string().trim().to_owned());
        let bundle = app.bundleIdentifier().map(|id| id.to_string());
        // Name-only matching is unsafe when two running applications share a display name.
        let name = name.filter(|name| {
            !name.is_empty()
                && NSWorkspace::sharedWorkspace()
                    .runningApplications()
                    .iter()
                    .all(|running| {
                        running.processIdentifier() == app.processIdentifier()
                            || running
                                .localizedName()
                                .is_none_or(|other| other.to_string().trim() != name.as_str())
                    })
        });
        let source = Source {
            bundle: bundle.as_deref(),
            name: name.as_deref(),
        };
        let deadline = Instant::now() + READ_BUDGET;
        let allowed = || allowed() && Instant::now() < deadline;
        let notifications = system_application(NOTIFICATION_CENTER, &allowed)
            .and_then(|root| root.elements("AXWindows").ok())
            .and_then(|windows| scan_notifications(windows, &source));
        AppActivity {
            notifications,
            badge,
        }
    })
}

fn app_path(app: &NSRunningApplication) -> Option<PathBuf> {
    let url = app.bundleURL()?;
    // SAFETY: NSURL is toll-free bridged to CFURL; the get-rule wrapper retains it.
    let url = unsafe { CFURL::wrap_under_get_rule(std::ptr::from_ref(&*url).cast()) };
    url.to_path()
}

fn system_application<'a>(bundle: &str, allowed: &'a dyn Fn() -> bool) -> Option<AxNode<'a>> {
    if !allowed() {
        return None;
    }
    let apps =
        NSRunningApplication::runningApplicationsWithBundleIdentifier(&NSString::from_str(bundle));
    let pid = apps.firstObject()?.processIdentifier().try_into().ok()?;
    let element = Element::application(pid).ok()?;
    Some(AxNode { element, allowed })
}

struct AxNode<'a> {
    element: Element,
    allowed: &'a dyn Fn() -> bool,
}

impl AxNode<'_> {
    fn prepare(&self) -> Result<()> {
        if !(self.allowed)() {
            return Err(Error::Unavailable("desktop activity".into()));
        }
        self.element.set_messaging_timeout(0.05)
    }

    fn value(&self, attribute: &str) -> Result<Option<CFType>> {
        self.prepare()?;
        self.element.attribute(attribute)
    }

    fn elements(&self, attribute: &str) -> Result<Vec<Self>> {
        self.prepare()?;
        let count = self.element.count(attribute)?.min(MAX_NODES);
        if !(self.allowed)() {
            return Err(Error::Unavailable("desktop activity".into()));
        }
        Ok(self
            .element
            .elements(attribute, count)?
            .into_iter()
            .map(|element| Self {
                element,
                allowed: self.allowed,
            })
            .collect())
    }
}

trait NotificationNode: Sized {
    fn text(&self, attribute: &str) -> Result<Option<String>>;
    fn children(&self) -> Result<Vec<Self>>;
    fn date_ms(&self, attribute: &str) -> Result<Option<u64>>;
}

impl NotificationNode for AxNode<'_> {
    fn text(&self, attribute: &str) -> Result<Option<String>> {
        Ok(self
            .value(attribute)?
            .and_then(|value| value.downcast::<CFString>())
            .map(|value| value.to_string()))
    }

    fn children(&self) -> Result<Vec<Self>> {
        self.elements("AXChildren")
    }

    fn date_ms(&self, attribute: &str) -> Result<Option<u64>> {
        Ok(self.value(attribute)?.and_then(|value| {
            let date = value.downcast::<CFDate>()?;
            // SAFETY: The Core Foundation epoch offset is a constant.
            let millis = (date.abs_time() + unsafe { kCFAbsoluteTimeIntervalSince1970 }) * 1000.0;
            (millis.is_finite() && millis >= 0.0).then_some(millis as u64)
        }))
    }
}

struct Source<'a> {
    bundle: Option<&'a str>,
    name: Option<&'a str>,
}

fn scan_notifications<N: NotificationNode>(
    windows: Vec<N>,
    source: &Source<'_>,
) -> Option<Vec<AppNotification>> {
    let mut pending: Vec<_> = windows.into_iter().rev().collect();
    let mut notifications = Vec::new();
    let mut incomplete = false;
    for _ in 0..MAX_NODES {
        let Some(node) = pending.pop() else { break };
        let role = match node.text("AXSubrole") {
            Ok(role) => role,
            Err(_) => {
                incomplete = true;
                continue;
            }
        };
        let single = matches!(
            role.as_deref(),
            Some(
                "AXNotificationCenterBanner"
                    | "AXNotificationCenterAlert"
                    | "AXNotificationCenterNotification"
            )
        );
        let stack = matches!(
            role.as_deref(),
            Some("AXNotificationCenterAlertStack" | "AXNotificationCenterBannerStack")
        );
        if single || stack {
            match parse_notification(&node, source) {
                Ok(Some(notification)) => notifications.push(notification),
                Ok(None) => {}
                Err(_) => incomplete = true,
            }
        }
        if !single {
            match node.children() {
                Ok(children) => pending.extend(children.into_iter().rev()),
                Err(_) => incomplete = true,
            }
        }
    }
    (!notifications.is_empty() || (!incomplete && pending.is_empty())).then_some(notifications)
}

fn parse_notification<N: NotificationNode>(
    node: &N,
    source: &Source<'_>,
) -> Result<Option<AppNotification>> {
    let bundle = node.text("AXBundleIdentifier")?;
    if let Some(bundle) = bundle.as_deref()
        && Some(bundle.trim()) != source.bundle
    {
        return Ok(None);
    }

    let mut fields = Vec::new();
    for child in node.children()? {
        if child.text("AXRole")?.as_deref() == Some("AXStaticText")
            && let Some(identifier) = child.text("AXIdentifier")?
        {
            fields.push((identifier, child));
        }
    }
    let field = |identifiers: &[&str]| {
        identifiers.iter().find_map(|identifier| {
            fields
                .iter()
                .find(|(id, _)| id == identifier)
                .map(|(_, child)| child)
        })
    };
    let read_field = |identifiers: &[&str]| -> Result<Option<String>> {
        let Some(child) = field(identifiers) else {
            return Ok(None);
        };
        child.text("AXValue")
    };
    if bundle.is_none() {
        let sender = match node.text("AXApplicationName")? {
            Some(sender) => Some(sender),
            None => read_field(&["appName", "applicationName", "header"])?,
        };
        let Some(sender) = sender else {
            return Err(Error::Unsupported("notification sender"));
        };
        if Some(sender.trim()) != source.name {
            return Ok(None);
        }
    }

    // A combined accessibility description can contain another application's preview.
    // Only read explicitly identified content fields after matching the sender.
    let title = match read_field(&["title"])? {
        Some(title) => title,
        None => node.text("AXTitle")?.unwrap_or_default(),
    };
    let body = match read_field(&["body"])? {
        Some(body) => body,
        None => node.text("AXBody")?.unwrap_or_default(),
    };
    if title.trim().is_empty() && body.trim().is_empty() {
        return Err(Error::Unsupported("notification content"));
    }
    let timestamp_ms = match node.date_ms("AXDateTime")? {
        None => {
            field(&["timestamp", "date"]).and_then(|child| child.date_ms("AXValue").ok().flatten())
        }
        value => value,
    };
    let id = node
        .text("AXIdentifier")?
        .filter(|id| notification_uuid(id))
        .map(|mut id| {
            id.make_ascii_lowercase();
            id
        });
    Ok(Some(AppNotification {
        id,
        title,
        body,
        timestamp_ms,
    }))
}

fn notification_uuid(identifier: &str) -> bool {
    identifier.len() == 36
        && identifier.bytes().enumerate().all(|(index, byte)| {
            if matches!(index, 8 | 13 | 18 | 23) {
                byte == b'-'
            } else {
                byte.is_ascii_hexdigit()
            }
        })
}

trait DockNode: NotificationNode {
    fn file_path(&self) -> Result<Option<PathBuf>>;
    fn badge(&self) -> Result<Option<String>>;
}

impl DockNode for AxNode<'_> {
    fn file_path(&self) -> Result<Option<PathBuf>> {
        let Some(value) = self.value("AXURL")? else {
            return Ok(None);
        };
        value
            .downcast::<CFURL>()
            .and_then(|url| url.to_path())
            .map(Some)
            .ok_or(Error::Unsupported("Dock item file URL"))
    }

    fn badge(&self) -> Result<Option<String>> {
        match self.value("AXStatusLabel")? {
            Some(value) => cf_text(&value)
                .map(Some)
                .ok_or(Error::Unsupported("Dock badge value")),
            None => Ok(None),
        }
    }
}

fn read_dock_badge(path: &Path, allowed: &dyn Fn() -> bool) -> Option<String> {
    let Some(dock) = system_application(DOCK, allowed) else {
        tracing::debug!("Dock badge read could not get the Dock AX application");
        return None;
    };
    match dock.children() {
        Ok(children) => {
            tracing::debug!(children = children.len(), "Dock AX root read");
            scan_dock_badge(children, path, allowed)
        }
        Err(error) => {
            tracing::debug!(%error, "Dock AX root children read failed");
            None
        }
    }
}

fn scan_dock_badge<N: DockNode>(
    children: Vec<N>,
    path: &Path,
    allowed: &dyn Fn() -> bool,
) -> Option<String> {
    let started = Instant::now();
    let mut pending = VecDeque::from(children);
    for visited in 0..MAX_NODES {
        if !allowed() {
            tracing::debug!(
                visited,
                elapsed_ms = started.elapsed().as_millis(),
                "Dock badge access or time budget expired"
            );
            return None;
        }
        let Some(item) = pending.pop_front() else {
            tracing::debug!(
                visited,
                elapsed_ms = started.elapsed().as_millis(),
                "Dock badge scan ended without a readable matching item"
            );
            return None;
        };
        let subrole = match item.text("AXSubrole") {
            Ok(subrole) => subrole,
            Err(error) => {
                tracing::debug!(node = visited, %error, "Dock AXSubrole read failed");
                continue;
            }
        };
        if subrole.as_deref() != Some("AXApplicationDockItem") {
            match item.children() {
                Ok(children) => {
                    tracing::debug!(
                        node = visited,
                        ?subrole,
                        children = children.len(),
                        "Dock AX branch read"
                    );
                    pending.extend(children);
                }
                Err(error) => {
                    tracing::debug!(node = visited, ?subrole, %error, "Dock AXChildren read failed")
                }
            }
            continue;
        }
        let file_path = match item.file_path() {
            Ok(file_path) => file_path,
            Err(error) => {
                tracing::debug!(node = visited, %error, "Dock AXURL read failed");
                continue;
            }
        };
        let matches = file_path.as_deref() == Some(path);
        tracing::debug!(
            node = visited,
            file_url = file_path.is_some(),
            matches,
            "Dock application item read"
        );
        if !matches {
            continue;
        }
        match item.badge() {
            Ok(label) => {
                tracing::debug!(
                    node = visited,
                    read_label = label.is_some(),
                    label_bytes = label.as_ref().map_or(0, String::len),
                    elapsed_ms = started.elapsed().as_millis(),
                    "Dock AXStatusLabel read"
                );
                return Some(label.unwrap_or_default());
            }
            Err(error) => tracing::debug!(node = visited, %error, "Dock AXStatusLabel read failed"),
        }
    }
    tracing::debug!(
        pending = pending.len(),
        elapsed_ms = started.elapsed().as_millis(),
        "Dock badge scan reached its node limit"
    );
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Clone, Default)]
    struct Node {
        strings: Vec<(&'static str, &'static str)>,
        children: Vec<Node>,
        date_ms: Option<u64>,
        reject_value_read: bool,
        unavailable: bool,
        children_unavailable: bool,
    }

    impl NotificationNode for Node {
        fn text(&self, attribute: &str) -> Result<Option<String>> {
            assert!(attribute != "AXDescription" && attribute != "AXAttributedDescription");
            assert!(attribute != "AXValue" || !self.reject_value_read);
            if self.unavailable {
                return Err(Error::StaleElement);
            }
            Ok(self
                .strings
                .iter()
                .find(|(name, _)| *name == attribute)
                .map(|(_, value)| (*value).into()))
        }

        fn children(&self) -> Result<Vec<Self>> {
            if self.children_unavailable {
                return Err(Error::StaleElement);
            }
            Ok(self.children.clone())
        }

        fn date_ms(&self, _attribute: &str) -> Result<Option<u64>> {
            Ok(self.date_ms)
        }
    }

    impl DockNode for Node {
        fn file_path(&self) -> Result<Option<PathBuf>> {
            Ok(self.text("AXURL")?.map(PathBuf::from))
        }

        fn badge(&self) -> Result<Option<String>> {
            self.text("AXStatusLabel")
        }
    }

    #[test]
    fn dock_scan_skips_unreadable_branches_and_matches_the_bundle_path() {
        let path = Path::new("Applications/Example.app");
        let items = vec![
            Node {
                children_unavailable: true,
                ..Default::default()
            },
            Node {
                strings: vec![
                    ("AXSubrole", "AXApplicationDockItem"),
                    ("AXURL", "Applications/Other.app"),
                    ("AXStatusLabel", "42"),
                ],
                ..Default::default()
            },
            Node {
                strings: vec![
                    ("AXSubrole", "AXApplicationDockItem"),
                    ("AXURL", "Applications/Example.app"),
                    ("AXStatusLabel", "7"),
                ],
                ..Default::default()
            },
        ];
        assert_eq!(
            scan_dock_badge(items.clone(), path, &|| true).as_deref(),
            Some("7")
        );
        assert_eq!(scan_dock_badge(items, path, &|| false), None);

        let cleared = Node {
            strings: vec![
                ("AXSubrole", "AXApplicationDockItem"),
                ("AXURL", "Applications/Example.app"),
            ],
            ..Default::default()
        };
        assert_eq!(
            scan_dock_badge(vec![cleared], path, &|| true).as_deref(),
            Some("")
        );
    }

    fn text(id: &'static str, value: &'static str) -> Node {
        Node {
            strings: vec![
                ("AXRole", "AXStaticText"),
                ("AXIdentifier", id),
                ("AXValue", value),
            ],
            ..Node::default()
        }
    }

    #[test]
    fn scans_visible_records_using_exact_sender_and_typed_text() {
        let id = "7115B4F5-1589-4CCD-BEB2-AED02E81D188";
        let named = Node {
            strings: vec![
                ("AXSubrole", "AXNotificationCenterBanner"),
                ("AXIdentifier", id),
            ],
            children: vec![
                text("header", " Example "),
                text("title", "Hello"),
                text("body", "Preview"),
            ],
            date_ms: Some(1_800_000_000_000),
            ..Node::default()
        };
        let bundled = Node {
            strings: vec![
                ("AXSubrole", "AXNotificationCenterAlert"),
                ("AXBundleIdentifier", "com.example.chat"),
                ("AXTitle", "Another event"),
            ],
            ..Node::default()
        };
        let other_preview = Node {
            reject_value_read: true,
            ..text("title", "Example")
        };
        let unrelated = Node {
            strings: vec![("AXSubrole", "AXNotificationCenterBanner")],
            children: vec![text("header", "Example Plus"), other_preview.clone()],
            ..Node::default()
        };
        let unattributed = Node {
            strings: vec![("AXSubrole", "AXNotificationCenterBanner")],
            children: vec![other_preview.clone()],
            ..Node::default()
        };
        let wrong_bundle = Node {
            strings: vec![
                ("AXSubrole", "AXNotificationCenterAlert"),
                ("AXBundleIdentifier", "com.example.other"),
            ],
            children: vec![text("appName", "Example"), other_preview],
            ..Node::default()
        };
        let window = Node {
            children: vec![named, unrelated, unattributed, bundled, wrong_bundle],
            ..Node::default()
        };
        let source = Source {
            bundle: Some("com.example.chat"),
            name: Some("Example"),
        };
        let notifications = scan_notifications(vec![window], &source).unwrap();
        assert_eq!(notifications.len(), 2);
        assert_eq!(
            notifications[0].id.as_deref(),
            Some("7115b4f5-1589-4ccd-beb2-aed02e81d188")
        );
        assert_eq!(notifications[0].title, "Hello");
        assert_eq!(notifications[0].body, "Preview");
        assert_eq!(notifications[0].timestamp_ms, Some(1_800_000_000_000));
        assert_eq!(notifications[1].title, "Another event");
        assert_eq!(notifications[1].timestamp_ms, None);
    }

    #[test]
    fn drops_unavailable_and_ambiguous_sources() {
        let source = Source {
            bundle: Some("com.example.chat"),
            name: None,
        };
        let named = Node {
            strings: vec![("AXSubrole", "AXNotificationCenterAlert")],
            children: vec![
                text("appName", "Example"),
                Node {
                    reject_value_read: true,
                    ..text("body", "Preview")
                },
            ],
            ..Node::default()
        };
        assert!(scan_notifications(vec![named], &source).unwrap().is_empty());
        assert!(
            scan_notifications(
                vec![Node {
                    unavailable: true,
                    ..Node::default()
                }],
                &source
            )
            .is_none()
        );
        assert!(
            scan_notifications(Vec::<Node>::new(), &source)
                .unwrap()
                .is_empty()
        );
    }
}
