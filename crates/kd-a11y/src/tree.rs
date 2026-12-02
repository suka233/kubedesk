use crate::{Error, PixelBounds, Result, WindowInfo};
use std::sync::atomic::{AtomicU64, Ordering};

static NEXT_SNAPSHOT: AtomicU64 = AtomicU64::new(1);

/// An opaque control reference scoped to one client's most recent snapshot.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct ElementId {
    generation: u64,
    index: usize,
}

/// Optional states distinguish false from a property the provider cannot report.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct NodeState {
    /// Whether the control accepts interaction.
    pub enabled: Option<bool>,
    /// Whether the control can receive keyboard focus.
    pub focusable: Option<bool>,
    /// Whether it currently has keyboard focus.
    pub focused: Option<bool>,
    /// Whether an item is selected.
    pub selected: Option<bool>,
    /// Whether an expandable control is expanded.
    pub expanded: Option<bool>,
    /// Whether a checkbox or switch is on; mixed/unknown is `None`.
    pub toggled: Option<bool>,
}

/// A copied accessibility node. Its native object stays on the worker thread.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Node {
    /// Reference used by control actions.
    pub id: ElementId,
    /// Normalized role, such as `button`, `text_field`, or `menu_item`.
    pub role: String,
    /// Accessible name, empty if the provider has none.
    pub name: String,
    /// Application-assigned automation identifier, if present.
    pub automation_id: Option<String>,
    /// Exposed text or numeric value; protected values are omitted.
    pub value: Option<String>,
    /// Provider-reported states.
    pub state: NodeState,
    /// Physical pixel bounds, when reported by the provider.
    pub bounds: Option<PixelBounds>,
    /// Children in provider order, subject to the snapshot limits.
    pub children: Vec<Node>,
}

impl Node {
    pub(crate) fn empty(role: String, name: String) -> Self {
        Self {
            id: ElementId {
                generation: 0,
                index: 0,
            },
            role,
            name,
            automation_id: None,
            value: None,
            state: NodeState::default(),
            bounds: None,
            children: Vec::new(),
        }
    }

    /// Iterates over this subtree in depth-first preorder, including this node.
    pub fn walk(&self) -> impl Iterator<Item = &Node> {
        let mut pending = vec![self];
        std::iter::from_fn(move || {
            let node = pending.pop()?;
            pending.extend(node.children.iter().rev());
            Some(node)
        })
    }
}

/// Limits on a snapshot's returned tree.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
pub struct SnapshotOptions {
    /// Root depth is zero. The maximum supported depth is 128.
    pub max_depth: usize,
    /// Includes the root. Must be in `1..=100_000`.
    pub max_nodes: usize,
}

impl Default for SnapshotOptions {
    fn default() -> Self {
        Self {
            max_depth: 12,
            max_nodes: 2_000,
        }
    }
}

impl SnapshotOptions {
    pub(crate) fn validate(self) -> Result<()> {
        if self.max_depth > 128 || self.max_nodes == 0 || self.max_nodes > 100_000 {
            return Err(Error::InvalidInput(
                "max_depth must be <= 128 and max_nodes must be in 1..=100000",
            ));
        }
        Ok(())
    }
}

/// A bounded, point-in-time accessibility tree.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Snapshot {
    /// Window whose accessible root was captured.
    pub window: WindowInfo,
    /// Root at depth zero.
    pub root: Node,
    /// True if a limit, unavailable child, or provider cycle omitted any content.
    pub truncated: bool,
}

impl Snapshot {
    /// Finds all matching nodes in the captured tree, without further native calls.
    pub fn find<'a>(&'a self, query: &Query) -> impl Iterator<Item = &'a Node> {
        self.root.walk().filter(move |node| query.matches(node))
    }

    /// Prunes a copied tree in preorder to smaller limits; native IDs remain valid.
    pub fn clipped(mut self, options: SnapshotOptions) -> Result<Self> {
        options.validate()?;
        let mut remaining = options.max_nodes;
        prune(
            &mut self.root,
            0,
            options,
            &mut remaining,
            &mut self.truncated,
        );
        Ok(self)
    }
}

fn prune(
    node: &mut Node,
    depth: usize,
    options: SnapshotOptions,
    remaining: &mut usize,
    truncated: &mut bool,
) {
    *remaining -= 1;
    if depth == options.max_depth {
        *truncated |= !node.children.is_empty();
        node.children.clear();
        return;
    }
    let mut kept = 0;
    for child in &mut node.children {
        if *remaining == 0 {
            break;
        }
        prune(child, depth + 1, options, remaining, truncated);
        kept += 1;
    }
    *truncated |= kept != node.children.len();
    node.children.truncate(kept);
}

/// A case-sensitive accessible-name condition.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub enum NameMatch {
    /// Exact equality.
    Exact(String),
    /// Substring match.
    Contains(String),
}

/// Node conditions combined with logical AND. Missing conditions match anything.
#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
pub struct Query {
    /// Exact or substring accessible-name match.
    pub name: Option<NameMatch>,
    /// Normalized role, compared case-insensitively after role normalization.
    pub role: Option<String>,
    /// Exact automation identifier.
    pub automation_id: Option<String>,
}

impl Query {
    /// Tests one node against all supplied conditions.
    pub fn matches(&self, node: &Node) -> bool {
        self.name.as_ref().is_none_or(|name| match name {
            NameMatch::Exact(name) => node.name == *name,
            NameMatch::Contains(name) => node.name.contains(name),
        }) && self
            .role
            .as_ref()
            .is_none_or(|role| normalize_role(role) == node.role)
            && self
                .automation_id
                .as_ref()
                .is_none_or(|id| node.automation_id.as_ref() == Some(id))
    }
}

pub(crate) fn normalize_role(role: &str) -> String {
    let role = role.strip_prefix("AX").unwrap_or(role);
    let has_lowercase = role.chars().any(|ch| ch.is_ascii_lowercase());
    let mut normalized = String::new();
    for (index, ch) in role.chars().enumerate() {
        if has_lowercase && ch.is_ascii_uppercase() && index > 0 && !normalized.ends_with('_') {
            normalized.push('_');
        }
        if ch == ' ' || ch == '-' || ch == '_' {
            if !normalized.ends_with('_') {
                normalized.push('_');
            }
        } else {
            normalized.extend(ch.to_lowercase());
        }
    }
    match normalized.trim_matches('_') {
        "push_button" => "button".into(),
        "edit" | "entry" => "text_field".into(),
        "static_text" | "label" => "text".into(),
        "checkbox" => "check_box".into(),
        "radiobutton" => "radio_button".into(),
        "frame" => "window".into(),
        "pop_up_button" => "combo_box".into(),
        role => role.into(),
    }
}

/// Native references and the budget are kept together to prevent unbounded walks.
pub(crate) struct TreeStore<E> {
    generation: u64,
    elements: Vec<E>,
    pub options: SnapshotOptions,
    pub truncated: bool,
}

impl<E> Default for TreeStore<E> {
    fn default() -> Self {
        Self {
            generation: 0,
            elements: Vec::new(),
            options: SnapshotOptions::default(),
            truncated: false,
        }
    }
}

impl<E> TreeStore<E> {
    pub fn begin(&mut self, options: SnapshotOptions) {
        self.elements.clear();
        self.generation = NEXT_SNAPSHOT.fetch_add(1, Ordering::Relaxed);
        self.options = options;
        self.truncated = false;
    }

    pub fn full(&self) -> bool {
        self.remaining() == 0
    }

    pub fn remaining(&self) -> usize {
        self.options.max_nodes - self.elements.len()
    }

    pub fn add(&mut self, element: E, mut node: Node) -> Node {
        debug_assert!(!self.full());
        node.id = ElementId {
            generation: self.generation,
            index: self.elements.len(),
        };
        self.elements.push(element);
        node
    }

    pub fn get(&self, id: ElementId) -> Result<&E> {
        if id.generation != self.generation {
            return Err(Error::StaleElement);
        }
        self.elements.get(id.index).ok_or(Error::StaleElement)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{PixelBounds, WindowId};

    fn fixture() -> Snapshot {
        let mut root = Node::empty("window".into(), "Editor".into());
        let mut panel = Node::empty("group".into(), "Actions".into());
        let mut button = Node::empty("button".into(), "Save file".into());
        button.automation_id = Some("save".into());
        panel.children = vec![button, Node::empty("button".into(), "Close".into())];
        root.children = vec![panel, Node::empty("text".into(), "Save file".into())];
        Snapshot {
            window: WindowInfo {
                id: WindowId(1),
                title: "Editor".into(),
                process_name: "editor".into(),
                pid: 1,
                bounds: PixelBounds::default(),
                is_foreground: true,
                is_minimized: Some(false),
            },
            root,
            truncated: false,
        }
    }

    #[test]
    fn query_combines_name_role_and_identifier() {
        let tree = fixture();
        let query = Query {
            name: Some(NameMatch::Contains("Save".into())),
            role: Some("Button".into()),
            automation_id: Some("save".into()),
        };
        assert_eq!(tree.find(&query).count(), 1);
        assert_eq!(
            tree.find(&Query {
                name: Some(NameMatch::Exact("Save".into())),
                ..Query::default()
            })
            .count(),
            0
        );
        assert_eq!(
            tree.find(&Query {
                name: Some(NameMatch::Exact("Save file".into())),
                ..Query::default()
            })
            .count(),
            2
        );
    }

    #[test]
    fn pruning_is_preorder_bounded_and_marks_only_omissions() {
        let tree = fixture()
            .clipped(SnapshotOptions {
                max_depth: 2,
                max_nodes: 3,
            })
            .unwrap();
        assert_eq!(
            tree.root
                .walk()
                .map(|n| n.name.as_str())
                .collect::<Vec<_>>(),
            ["Editor", "Actions", "Save file"]
        );
        assert!(tree.truncated);
        let tree = fixture()
            .clipped(SnapshotOptions {
                max_depth: 0,
                max_nodes: 50,
            })
            .unwrap();
        assert_eq!(tree.root.walk().count(), 1);
        assert!(tree.truncated);
        let tree = fixture()
            .clipped(SnapshotOptions {
                max_depth: 2,
                max_nodes: 5,
            })
            .unwrap();
        assert_eq!(tree.root.walk().count(), 5);
        assert!(!tree.truncated);
        assert!(
            fixture()
                .clipped(SnapshotOptions {
                    max_depth: 3,
                    max_nodes: 0
                })
                .is_err()
        );
    }

    #[test]
    fn ids_are_invalidated_across_snapshots_and_clients() {
        let mut a = TreeStore::default();
        a.begin(SnapshotOptions::default());
        let node = a.add(42, Node::empty("button".into(), "Save".into()));
        assert_eq!(*a.get(node.id).unwrap(), 42);
        let mut b = TreeStore::<i32>::default();
        b.begin(SnapshotOptions::default());
        assert!(matches!(b.get(node.id), Err(Error::StaleElement)));
        a.begin(SnapshotOptions::default());
        assert!(matches!(a.get(node.id), Err(Error::StaleElement)));
    }

    #[test]
    fn platform_roles_share_search_names() {
        for role in ["AXButton", "Button", "BUTTON", "push button"] {
            assert_eq!(normalize_role(role), "button");
        }
        for role in ["AXTextField", "Edit", "entry"] {
            assert_eq!(normalize_role(role), "text_field");
        }
        assert_eq!(normalize_role("AXMenuItem"), "menu_item");
    }
}
