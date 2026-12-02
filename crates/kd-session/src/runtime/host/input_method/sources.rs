use std::collections::HashSet;

use kd_proto::v1::InputSource;
use tokio::sync::oneshot;

pub(super) trait Backend {
    type Source: Clone + PartialEq;

    fn current(&self) -> Option<Self::Source>;
    fn ascii(&self) -> Option<Self::Source>;
    fn enabled_keyboards(&self) -> Vec<Self::Source>;
    fn describe(&self, source: &Self::Source) -> Option<InputSource>;
    fn select(&mut self, source: &Self::Source) -> bool;
}

pub(super) struct Sources<B: Backend> {
    backend: B,
    original: Option<B::Source>,
    local: HashSet<u64>,
}

impl<B: Backend> Sources<B> {
    pub(super) fn new(backend: B) -> Self {
        Self {
            backend,
            original: None,
            local: HashSet::new(),
        }
    }

    pub(super) fn set_local(&mut self, session: u64, active: bool) {
        if active {
            self.local.insert(session);
        } else if self.local.remove(&session)
            && self.local.is_empty()
            && let Some(original) = self.original.take()
        {
            self.backend.select(&original);
        }
    }

    pub(super) fn refresh(&mut self) -> Option<InputSource> {
        let current = self.backend.current();
        if self.local.is_empty() {
            return current
                .as_ref()
                .and_then(|source| self.backend.describe(source));
        }
        if self.original.is_none() {
            self.original = current.clone();
        }
        let description = current
            .as_ref()
            .and_then(|source| self.backend.describe(source));
        if self.original.is_some()
            && !description
                .as_ref()
                .is_some_and(|source| source.ascii_capable)
            && let Some(ascii) = self.backend.ascii()
            && self.backend.select(&ascii)
        {
            return self
                .backend
                .current()
                .as_ref()
                .and_then(|source| self.backend.describe(source));
        }
        description
    }

    pub(super) fn switch(&mut self) {
        if !self.local.is_empty() {
            return;
        }
        let sources = self.backend.enabled_keyboards();
        let current = self.backend.current();
        let next = sources
            .iter()
            .position(|source| Some(source) == current.as_ref())
            .map_or(0, |index| index + 1);
        for source in sources.iter().skip(next).chain(sources.iter().take(next)) {
            if Some(source) != current.as_ref() && self.backend.select(source) {
                break;
            }
        }
    }
}

/// Schedules restoration even if the host task is cancelled during acquisition.
pub(super) struct LocalLease(Option<Box<dyn FnOnce() -> oneshot::Receiver<()>>>);

impl LocalLease {
    pub(super) fn new(release: impl FnOnce() -> oneshot::Receiver<()> + 'static) -> Self {
        Self(Some(Box::new(release)))
    }

    pub(super) fn release(mut self) -> oneshot::Receiver<()> {
        self.0.take().expect("active lease")()
    }
}

impl Drop for LocalLease {
    fn drop(&mut self) {
        if let Some(release) = self.0.take() {
            drop(release());
        }
    }
}

#[cfg(test)]
mod tests {
    use std::{cell::RefCell, rc::Rc};

    use super::*;

    struct FakeBackend {
        selected: &'static str,
    }

    impl Backend for FakeBackend {
        type Source = &'static str;

        fn current(&self) -> Option<Self::Source> {
            Some(self.selected)
        }

        fn ascii(&self) -> Option<Self::Source> {
            Some("ABC")
        }

        fn enabled_keyboards(&self) -> Vec<Self::Source> {
            vec!["Pinyin", "ABC", "Kana"]
        }

        fn describe(&self, source: &Self::Source) -> Option<InputSource> {
            Some(InputSource {
                id: (*source).into(),
                localized_name: (*source).into(),
                ascii_capable: *source == "ABC",
            })
        }

        fn select(&mut self, source: &Self::Source) -> bool {
            self.selected = source;
            true
        }
    }

    fn selected(sources: &mut Sources<FakeBackend>) -> String {
        sources.refresh().unwrap().id
    }

    fn acquire(sources: Rc<RefCell<Sources<FakeBackend>>>, id: u64) -> LocalLease {
        let lease = LocalLease::new({
            let sources = sources.clone();
            move || {
                sources.borrow_mut().set_local(id, false);
                let (done, received) = oneshot::channel();
                done.send(()).unwrap();
                received
            }
        });
        sources.borrow_mut().set_local(id, true);
        lease
    }

    #[test]
    fn explicit_local_to_remote_transition_restores_and_allows_switching() {
        let mut sources = Sources::new(FakeBackend { selected: "Pinyin" });
        assert_eq!(selected(&mut sources), "Pinyin");
        sources.switch();
        assert_eq!(selected(&mut sources), "ABC");
        sources.switch();
        assert_eq!(selected(&mut sources), "Kana");
        let sources = Rc::new(RefCell::new(sources));
        let lease = acquire(sources.clone(), 1);
        assert_eq!(selected(&mut sources.borrow_mut()), "ABC");
        lease.release().try_recv().unwrap();
        assert_eq!(selected(&mut sources.borrow_mut()), "Kana");
        sources.borrow_mut().switch();
        assert_eq!(selected(&mut sources.borrow_mut()), "Pinyin");
    }

    #[test]
    fn only_the_last_disconnect_restores_the_original_source() {
        let sources = Rc::new(RefCell::new(Sources::new(FakeBackend {
            selected: "Pinyin",
        })));
        let first = acquire(sources.clone(), 1);
        assert_eq!(selected(&mut sources.borrow_mut()), "ABC");
        let last = acquire(sources.clone(), 2);
        first.release().try_recv().unwrap();
        sources.borrow_mut().switch();
        assert_eq!(selected(&mut sources.borrow_mut()), "ABC");
        sources.borrow_mut().backend.selected = "Kana";
        assert_eq!(selected(&mut sources.borrow_mut()), "ABC");
        drop(last);
        assert_eq!(selected(&mut sources.borrow_mut()), "Pinyin");
    }

    #[tokio::test]
    async fn cancelling_the_host_future_releases_its_input_source() {
        let local = tokio::task::LocalSet::new();
        local
            .run_until(async {
                let sources = Rc::new(RefCell::new(Sources::new(FakeBackend { selected: "Kana" })));
                let (started, waiting) = oneshot::channel();
                let host = tokio::task::spawn_local({
                    let sources = sources.clone();
                    async move {
                        let _lease = acquire(sources.clone(), 1);
                        assert_eq!(selected(&mut sources.borrow_mut()), "ABC");
                        started.send(()).unwrap();
                        std::future::pending::<()>().await;
                    }
                });
                waiting.await.unwrap();
                host.abort();
                assert!(host.await.unwrap_err().is_cancelled());
                assert_eq!(selected(&mut sources.borrow_mut()), "Kana");
            })
            .await;
    }
}
