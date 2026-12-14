use kd_sdk::{AppViewCaret, AppViewFiles, AppViewFilesAction, FeatureHandle};
use serde_json::{Value, json};

use crate::{
    api::{BridgeError, NativeEvent},
    features::failure,
    runtime::emit,
};

#[derive(Default)]
pub(crate) struct Drag {
    #[cfg(any(target_os = "macos", target_os = "windows"))]
    active: std::cell::RefCell<Option<Prepared>>,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
struct Prepared {
    id: u64,
    #[cfg(target_os = "windows")]
    token: u64,
    #[cfg(target_os = "macos")]
    files: std::sync::Arc<PromisedFiles>,
}

#[cfg(target_os = "macos")]
struct PromisedFiles {
    remote: kd_sdk::AppViewRemoteFiles,
    stage: std::sync::OnceLock<Result<tempfile::TempDir, String>>,
}

#[cfg(target_os = "windows")]
mod windows {
    use kd_sdk::AppViewRemoteFiles;
    use std::{
        collections::HashMap,
        sync::{
            LazyLock, Mutex,
            atomic::{AtomicU64, Ordering},
        },
    };

    static NEXT: AtomicU64 = AtomicU64::new(1);
    static DRAGS: LazyLock<Mutex<HashMap<u64, AppViewRemoteFiles>>> = LazyLock::new(Mutex::default);

    pub(super) fn register(files: AppViewRemoteFiles) -> u64 {
        let token = NEXT.fetch_add(1, Ordering::Relaxed);
        DRAGS
            .lock()
            .expect("file drag registry")
            .insert(token, files);
        token
    }

    pub(super) fn take(token: u64) -> Option<AppViewRemoteFiles> {
        DRAGS.lock().expect("file drag registry").remove(&token)
    }

    /// Called once by the Windows runner on the OLE-initialized Flutter UI thread.
    /// Returns 1 for a drop, 0 for cancellation, -1 for failure, or -2 for an expired token.
    #[unsafe(no_mangle)]
    pub extern "C" fn kd_app_view_start_file_drag(token: u64) -> i32 {
        let Some(remote) = take(token) else {
            return -2;
        };
        match kd_sdk::start_file_drag(remote.descriptors().to_vec(), move || {
            remote.stage().map_err(std::io::Error::other)
        }) {
            Ok(dropped) => i32::from(dropped),
            Err(_) => -1,
        }
    }
}

#[cfg(target_os = "windows")]
impl Drop for Prepared {
    fn drop(&mut self) {
        windows::take(self.token);
    }
}

impl Drag {
    pub(crate) async fn call(
        &self,
        handle: &FeatureHandle,
        kind: &str,
        args: &Value,
    ) -> Result<String, BridgeError> {
        let number = |key: &str| {
            args[key]
                .as_u64()
                .filter(|&value| value != 0)
                .ok_or_else(|| BridgeError::new("invalid_argument", format!("Missing {key}")))
        };
        let value = match kind {
            "permissions" => {
                let (upload, download) = handle.app_view_file_permissions();
                json!({"upload": upload, "download": download})
            }
            "upload" => {
                let paths: Vec<std::path::PathBuf> = serde_json::from_value(args["paths"].clone())
                    .map_err(|error| BridgeError::new("invalid_argument", error.to_string()))?;
                let coordinate = |key: &str| {
                    args[key]
                        .as_i64()
                        .and_then(|value| i32::try_from(value).ok())
                        .ok_or_else(|| {
                            BridgeError::new("invalid_argument", format!("Invalid {key}"))
                        })
                };
                let position = kd_sdk::MouseMove {
                    display_id: number("display")?,
                    x: coordinate("x")?,
                    y: coordinate("y")?,
                };
                handle
                    .upload_app_view_window_files(
                        position,
                        args["window_id"].as_u64().unwrap_or_default(),
                        paths,
                    )
                    .await
                    .map_err(failure)?;
                Value::Null
            }
            #[cfg(any(target_os = "macos", target_os = "windows"))]
            "take" => {
                let id = number("id")?;
                if self.active.borrow().is_some() {
                    return Err(BridgeError::new("busy", "A file drag is already active"));
                }
                let remote = handle.take_app_view_files(id).await.map_err(failure)?;
                let roots: Vec<_> = remote
                    .descriptors()
                    .iter()
                    .filter(|file| !file.path.contains('/'))
                    .map(|file| json!({"name":file.path, "directory":file.is_directory}))
                    .collect();
                #[cfg(target_os = "windows")]
                let (token, prepared) = {
                    let token = windows::register(remote);
                    (token, Prepared { id, token })
                };
                #[cfg(target_os = "macos")]
                let (token, prepared) = (
                    id,
                    Prepared {
                        id,
                        files: std::sync::Arc::new(PromisedFiles {
                            remote,
                            stage: Default::default(),
                        }),
                    },
                );
                self.active.replace(Some(prepared));
                json!({"token":token,"files":roots})
            }
            #[cfg(target_os = "macos")]
            "promise" => {
                let id = number("id")?;
                let root = args["name"]
                    .as_str()
                    .ok_or_else(|| {
                        BridgeError::new("invalid_argument", "Missing promised file name")
                    })?
                    .to_owned();
                let files = self
                    .active
                    .borrow()
                    .as_ref()
                    .filter(|drag| drag.id == id)
                    .map(|drag| drag.files.clone())
                    .ok_or_else(|| BridgeError::new("closed", "File drag ended"))?;
                let path = tokio::task::spawn_blocking(move || files.path(&root))
                    .await
                    .map_err(|error| BridgeError::new("file_transfer", error.to_string()))??;
                json!(path)
            }
            "finish" => {
                let id = number("id")?;
                #[cfg(any(target_os = "macos", target_os = "windows"))]
                if self
                    .active
                    .borrow()
                    .as_ref()
                    .is_some_and(|drag| drag.id == id)
                {
                    self.active.replace(None);
                }
                handle.finish_app_view_files(id).await.map_err(failure)?;
                Value::Null
            }
            _ => return Err(BridgeError::unsupported("application file drop")),
        };
        Ok(value.to_string())
    }
}

#[cfg(target_os = "macos")]
impl PromisedFiles {
    fn path(&self, root: &str) -> Result<std::path::PathBuf, BridgeError> {
        if root.contains('/')
            || !self
                .remote
                .descriptors()
                .iter()
                .any(|entry| entry.path == root)
        {
            return Err(BridgeError::new(
                "invalid_argument",
                "Unknown promised file",
            ));
        }
        if !self.remote.available() {
            return Err(BridgeError::new(
                "permission_denied",
                "File drag is no longer allowed",
            ));
        }
        let directory = self
            .stage
            .get_or_init(|| self.remote.stage().map_err(|error| error.to_string()))
            .as_ref()
            .map_err(|error| BridgeError::new("file_transfer", error))?;
        Ok(directory.path().join(root))
    }
}

pub(crate) fn emit_caret(id: &str, caret: AppViewCaret) {
    let rect = caret
        .rect
        .map(|rect| json!([rect.x, rect.y, rect.width, rect.height]));
    emit(NativeEvent {
        kind: "app_view_caret".into(),
        session_id: id.into(),
        text: json!({"display":caret.display_id, "window":caret.window_id, "rect":rect, "app_view_id":caret.app_view_id})
            .to_string(),
        ..Default::default()
    });
}

pub(crate) fn emit_files(id: &str, selection: AppViewFiles) {
    let files: Vec<_> = selection
        .files
        .iter()
        .filter(|entry| entry.parent_index.is_none())
        .map(|entry| json!({"name":entry.name, "size":entry.size}))
        .collect();
    emit(NativeEvent {
        kind: "app_view_files".into(),
        session_id: id.into(),
        text: json!({
            "id": selection.id, "display": selection.display_id,
            "window_id": (selection.window_id != 0).then_some(selection.window_id),
            "offered": selection.action() == AppViewFilesAction::Offer,
            "files": files,
        })
        .to_string(),
        ..Default::default()
    });
}
