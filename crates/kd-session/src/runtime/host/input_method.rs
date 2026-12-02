use kd_proto::v1 as wire;

#[cfg(target_os = "macos")]
mod macos;
#[cfg(any(target_os = "macos", test))]
mod sources;

pub(super) struct InputMethod {
    #[cfg(target_os = "macos")]
    negotiated: bool,
    #[cfg(target_os = "macos")]
    mode: Option<wire::SetInputMethodMode>,
    #[cfg(target_os = "macos")]
    session: Option<macos::Session>,
}

impl InputMethod {
    pub(super) fn new(_negotiated: bool) -> Self {
        Self {
            #[cfg(target_os = "macos")]
            negotiated: _negotiated,
            #[cfg(target_os = "macos")]
            mode: None,
            #[cfg(target_os = "macos")]
            session: None,
        }
    }

    pub(super) fn set_mode(&mut self, _mode: wire::SetInputMethodMode) {
        #[cfg(target_os = "macos")]
        if self.negotiated && wire::InputMethodMode::try_from(_mode.mode).is_ok() {
            self.mode = Some(_mode);
        }
    }

    pub(super) async fn update_access(
        &mut self,
        _uses_system_sources: bool,
        _granted: bool,
        _suspended: bool,
    ) {
        #[cfg(target_os = "macos")]
        if _granted
            && _uses_system_sources
            && let Some(mode) = &self.mode
        {
            if self.session.is_none() {
                self.session = Some(macos::Session::new().await);
            }
            let local =
                !_suspended && !mode.view_only && mode.mode() == wire::InputMethodMode::Local;
            if let Some(session) = &mut self.session {
                session.set_local(local).await;
            }
        } else if let Some(mut session) = self.session.take() {
            // A new grant requires a fresh mode from the controller.
            self.mode = None;
            session.set_local(false).await;
        }
    }

    pub(super) async fn switch(&self) {
        #[cfg(target_os = "macos")]
        if self.mode.as_ref().is_some_and(|mode| !mode.view_only)
            && let Some(session) = &self.session
        {
            session.switch().await;
        }
    }

    pub(super) async fn changed(&mut self) -> Option<wire::InputSource> {
        #[cfg(target_os = "macos")]
        if let Some(session) = &mut self.session {
            return session.changed().await;
        }
        std::future::pending().await
    }
}
