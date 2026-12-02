use std::{io, sync::Arc};

use kd_session::runtime::WorkspaceZoomPreferences;

use crate::Node;

pub(crate) struct Preferences {
    node: Arc<Node>,
    host: String,
}

impl Preferences {
    pub(crate) fn new(node: Arc<Node>, host: String) -> Self {
        Self { node, host }
    }
}

impl WorkspaceZoomPreferences for Preferences {
    fn level(&self, app: &str) -> i32 {
        self.node
            .state
            .lock()
            .expect("state poisoned")
            .settings
            .workspace_zoom
            .get(&self.host)
            .and_then(|apps| apps.get(app).copied())
            .unwrap_or_default()
    }

    fn remember(&self, app: &str, level: i32) -> io::Result<()> {
        let mut state = self.node.state.lock().expect("state poisoned");
        let apps = state
            .settings
            .workspace_zoom
            .entry(self.host.clone())
            .or_default();
        let previous = if level == 0 {
            apps.remove(app)
        } else {
            apps.insert(app.into(), level)
        };
        if let Err(error) = state.save() {
            let apps = state
                .settings
                .workspace_zoom
                .get_mut(&self.host)
                .expect("host entry");
            if let Some(previous) = previous {
                apps.insert(app.into(), previous);
            } else {
                apps.remove(app);
            }
            return Err(io::Error::other(error));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn signed_steps_persist_by_authenticated_host_and_app() {
        let root = tempfile::tempdir().unwrap();
        let open = || {
            crate::Node::new(crate::NodeConfig {
                data_dir: Some(root.path().into()),
                server: Some(String::new()),
                ..Default::default()
            })
            .unwrap()
        };
        let node = open();
        let host = Preferences::new(node.clone(), "first-host".into());
        let other = Preferences::new(node.clone(), "second-host".into());
        host.remember("com.apple.Terminal", 2).unwrap();
        host.remember("com.microsoft.VSCode", -1).unwrap();
        assert_eq!(other.level("com.apple.Terminal"), 0);
        drop((host, other, node));

        let host = Preferences::new(open(), "first-host".into());
        assert_eq!(host.level("com.apple.Terminal"), 2);
        assert_eq!(host.level("com.microsoft.VSCode"), -1);
        host.remember("com.apple.Terminal", 0).unwrap();
        assert_eq!(host.level("com.apple.Terminal"), 0);
        assert_eq!(host.level("com.microsoft.VSCode"), -1);
    }
}
