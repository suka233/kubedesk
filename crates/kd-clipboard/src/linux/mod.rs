mod files;

use crate::{
    Clipboard, ClipboardContent, ClipboardSnapshot, Error, FileContentProvider, FileDescriptor,
    LocalFiles, Result, formats,
    worker::{Backend, Handle, Worker},
};
use files::Deferred;
use std::{
    collections::HashMap,
    sync::{Arc, Mutex, mpsc},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use x11rb::{
    connection::{Connection, RequestConnection},
    protocol::{
        Event,
        xfixes::{ConnectionExt as _, SelectionEventMask},
        xproto::*,
    },
    rust_connection::RustConnection,
    wrapper::ConnectionExt as _,
};

const MAX_BYTES: usize = 256 * 1024 * 1024;
const TIMEOUT: Duration = Duration::from_secs(15);
static OWN_WINDOWS: Mutex<Vec<Window>> = Mutex::new(Vec::new());

fn platform(error: impl std::fmt::Display) -> Error {
    Error::Platform(error.to_string())
}
fn invalid(message: &str) -> Error {
    Error::Invalid(message.into())
}

#[derive(Clone, Copy)]
struct Atoms {
    clipboard: Atom,
    targets: Atom,
    timestamp: Atom,
    multiple: Atom,
    atom_pair: Atom,
    incr: Atom,
    utf8: Atom,
    html: Atom,
    png: Atom,
    uri: Atom,
    gnome: Atom,
    data: Atom,
    clock: Atom,
}

impl Atoms {
    fn new(conn: &RustConnection) -> Result<Self> {
        let atom = |name: &[u8]| -> Result<_> {
            Ok(conn
                .intern_atom(false, name)
                .map_err(platform)?
                .reply()
                .map_err(platform)?
                .atom)
        };
        Ok(Self {
            clipboard: atom(b"CLIPBOARD")?,
            targets: atom(b"TARGETS")?,
            timestamp: atom(b"TIMESTAMP")?,
            multiple: atom(b"MULTIPLE")?,
            atom_pair: atom(b"ATOM_PAIR")?,
            incr: atom(b"INCR")?,
            utf8: atom(b"UTF8_STRING")?,
            html: atom(b"text/html")?,
            png: atom(b"image/png")?,
            uri: atom(b"text/uri-list")?,
            gnome: atom(b"x-special/gnome-copied-files")?,
            data: atom(b"_KD_SELECTION_DATA")?,
            clock: atom(b"_KD_SELECTION_TIME")?,
        })
    }
}

#[derive(Clone)]
struct Offer {
    timestamp: u32,
    formats: Vec<(Atom, Arc<Vec<u8>>)>,
    contents: Vec<ClipboardContent>,
    deferred: Option<Arc<Deferred>>,
}

struct Outgoing {
    target: Atom,
    bytes: Arc<Vec<u8>>,
    offset: usize,
    touched: Instant,
}
struct Rendered {
    request: SelectionRequestEvent,
    offer: Offer,
    result: Result<Arc<Vec<u8>>>,
}
struct SelectionData {
    kind: Atom,
    format: u8,
    bytes: Vec<u8>,
}

impl SelectionData {
    fn atoms(&self) -> Result<Vec<u32>> {
        if self.kind != u32::from(AtomEnum::ATOM)
            || self.format != 32
            || !self.bytes.len().is_multiple_of(4)
        {
            return Err(invalid("invalid selection TARGETS"));
        }
        Ok(self
            .bytes
            .chunks_exact(4)
            .map(|chunk| u32::from_ne_bytes(chunk.try_into().expect("four byte chunk")))
            .collect())
    }
    fn bytes(self, target: Atom) -> Result<Vec<u8>> {
        if self.kind != target || self.format != 8 {
            return Err(invalid("unexpected selection type or format"));
        }
        Ok(self.bytes)
    }
}

struct X11Clipboard {
    conn: RustConnection,
    root: Window,
    window: Window,
    atoms: Atoms,
    owner: Window,
    sequence: u64,
    current: Option<Offer>,
    outgoing: HashMap<(Window, Atom), Outgoing>,
    rendered_tx: mpsc::Sender<Rendered>,
    rendered_rx: mpsc::Receiver<Rendered>,
    jobs: Vec<JoinHandle<()>>,
    leases: Vec<Arc<Deferred>>,
}

impl X11Clipboard {
    fn new() -> Result<Self> {
        let (conn, screen) = x11rb::connect(None).map_err(platform)?;
        let root = conn.setup().roots[screen].root;
        let atoms = Atoms::new(&conn)?;
        let window = request_window(&conn, root)?;
        conn.xfixes_query_version(2, 0)
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        conn.xfixes_select_selection_input(
            window,
            atoms.clipboard,
            SelectionEventMask::SET_SELECTION_OWNER
                | SelectionEventMask::SELECTION_WINDOW_DESTROY
                | SelectionEventMask::SELECTION_CLIENT_CLOSE,
        )
        .map_err(platform)?
        .check()
        .map_err(platform)?;
        let owner = conn
            .get_selection_owner(atoms.clipboard)
            .map_err(platform)?
            .reply()
            .map_err(platform)?
            .owner;
        let (rendered_tx, rendered_rx) = mpsc::channel();
        OWN_WINDOWS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .push(window);
        let mut backend = Self {
            conn,
            root,
            window,
            atoms,
            owner,
            sequence: u64::from(owner),
            current: None,
            outgoing: HashMap::new(),
            rendered_tx,
            rendered_rx,
            jobs: Vec::new(),
            leases: Vec::new(),
        };
        // A worker opened after another session wrote the clipboard missed its
        // XFixes notification. Read the timestamp from that in-process owner.
        if backend.owns_change()
            && let Ok(Some(data)) = backend.receive(atoms.timestamp)
            && data.kind == u32::from(AtomEnum::INTEGER)
            && data.format == 32
            && let Ok(bytes) = data.bytes.try_into()
            && backend.sequence == u64::from(owner)
        {
            backend.sequence = (u64::from(u32::from_ne_bytes(bytes)) << 32) | u64::from(owner);
        }
        Ok(backend)
    }

    fn notify(&self, request: SelectionRequestEvent, property: Atom) -> Result<()> {
        self.conn
            .send_event(
                false,
                request.requestor,
                EventMask::NO_EVENT,
                SelectionNotifyEvent {
                    response_type: SELECTION_NOTIFY_EVENT,
                    sequence: 0,
                    time: request.time,
                    requestor: request.requestor,
                    selection: request.selection,
                    target: request.target,
                    property,
                },
            )
            .map_err(platform)?
            .check()
            .map_err(platform)
    }

    fn timestamp(&mut self) -> Result<u32> {
        self.conn
            .change_property8(
                PropMode::APPEND,
                self.window,
                self.atoms.clock,
                AtomEnum::INTEGER,
                &[],
            )
            .map_err(platform)?
            .check()
            .map_err(platform)?;
        let deadline = Instant::now() + TIMEOUT;
        loop {
            if Instant::now() >= deadline {
                return Err(platform("X11 timestamp timed out"));
            }
            if let Some(event) = self.conn.poll_for_event().map_err(platform)? {
                if let Event::PropertyNotify(event) = &event
                    && event.window == self.window
                    && event.atom == self.atoms.clock
                {
                    return Ok(event.time);
                }
                self.event(event)?;
            } else {
                thread::sleep(Duration::from_millis(2));
            }
        }
    }

    fn publish(&mut self, mut offer: Offer) -> Result<()> {
        let timestamp = self.timestamp()?;
        self.conn
            .set_selection_owner(self.window, self.atoms.clipboard, timestamp)
            .map_err(platform)?
            .check()
            .map_err(platform)?;
        if self
            .conn
            .get_selection_owner(self.atoms.clipboard)
            .map_err(platform)?
            .reply()
            .map_err(platform)?
            .owner
            != self.window
        {
            return Err(platform("could not acquire CLIPBOARD selection"));
        }
        offer.timestamp = timestamp;
        self.current = Some(offer);
        self.owner = self.window;
        self.sequence = (u64::from(timestamp) << 32) | u64::from(self.window);
        Ok(())
    }

    fn targets(&self, offer: &Offer) -> Vec<Atom> {
        let mut targets = vec![
            self.atoms.targets,
            self.atoms.timestamp,
            self.atoms.multiple,
        ];
        targets.extend(offer.formats.iter().map(|(target, _)| *target));
        if offer.deferred.is_some() {
            targets.extend([self.atoms.uri, self.atoms.gnome]);
        }
        targets
    }

    fn multiple_pairs(&self, request: &SelectionRequestEvent) -> Result<Vec<u32>> {
        if request.property == x11rb::NONE {
            return Err(invalid("MULTIPLE requires a property"));
        }
        let value = self
            .conn
            .get_property(
                false,
                request.requestor,
                request.property,
                self.atoms.atom_pair,
                0,
                4096,
            )
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        if value.type_ != self.atoms.atom_pair || value.bytes_after != 0 || value.format != 32 {
            return Err(invalid("invalid MULTIPLE property"));
        }
        let pairs: Vec<_> = value
            .value32()
            .ok_or_else(|| invalid("invalid atom pairs"))?
            .collect();
        if !pairs.len().is_multiple_of(2) {
            return Err(invalid("incomplete atom pair"));
        }
        Ok(pairs)
    }

    fn serve(&mut self, request: SelectionRequestEvent) -> Result<()> {
        let Some(offer) = self.current.clone() else {
            return self.notify(request, x11rb::NONE);
        };
        if request.selection != self.atoms.clipboard
            || request.owner != self.window
            || (request.time != x11rb::CURRENT_TIME
                && (request.time.wrapping_sub(offer.timestamp) as i32) < 0)
        {
            return self.notify(request, x11rb::NONE);
        }
        let needs_files = request.target == self.atoms.uri
            || request.target == self.atoms.gnome
            || (request.target == self.atoms.multiple
                && self
                    .multiple_pairs(&request)?
                    .chunks_exact(2)
                    .any(|pair| pair[0] == self.atoms.uri || pair[0] == self.atoms.gnome));
        if needs_files && let Some(deferred) = offer.deferred.clone() {
            if self.jobs.len() >= 16 {
                return self.notify(request, x11rb::NONE);
            }
            let tx = self.rendered_tx.clone();
            self.jobs.push(
                thread::Builder::new()
                    .name("clipboard-files".into())
                    .spawn(move || {
                        let result = deferred.uris().map(Arc::new);
                        let _ = tx.send(Rendered {
                            request,
                            offer,
                            result,
                        });
                    })?,
            );
            return Ok(());
        }
        self.finish(request, &offer, None)
    }

    fn finish(
        &mut self,
        request: SelectionRequestEvent,
        offer: &Offer,
        uris: Option<Arc<Vec<u8>>>,
    ) -> Result<()> {
        let property = if request.property == x11rb::NONE {
            request.target
        } else {
            request.property
        };
        if request.target == self.atoms.multiple {
            let mut pairs = self.multiple_pairs(&request)?;
            let mut used = Vec::new();
            for pair in pairs.chunks_exact_mut(2) {
                let (target, output) = (pair[0], pair[1]);
                if target == self.atoms.multiple
                    || output == x11rb::NONE
                    || output == property
                    || used.contains(&output)
                    || !self.convert(offer, target, request.requestor, output, uris.clone())?
                {
                    pair[1] = x11rb::NONE;
                }
                used.push(output);
            }
            self.conn
                .change_property32(
                    PropMode::REPLACE,
                    request.requestor,
                    property,
                    self.atoms.atom_pair,
                    &pairs,
                )
                .map_err(platform)?
                .check()
                .map_err(platform)?;
            self.notify(request, property)
        } else if self.convert(offer, request.target, request.requestor, property, uris)? {
            self.notify(request, property)
        } else {
            self.notify(request, x11rb::NONE)
        }
    }

    fn convert(
        &mut self,
        offer: &Offer,
        target: Atom,
        requestor: Window,
        property: Atom,
        uris: Option<Arc<Vec<u8>>>,
    ) -> Result<bool> {
        if target == self.atoms.targets {
            self.conn
                .change_property32(
                    PropMode::REPLACE,
                    requestor,
                    property,
                    AtomEnum::ATOM,
                    &self.targets(offer),
                )
                .map_err(platform)?
                .check()
                .map_err(platform)?;
        } else if target == self.atoms.timestamp {
            self.conn
                .change_property32(
                    PropMode::REPLACE,
                    requestor,
                    property,
                    AtomEnum::INTEGER,
                    &[offer.timestamp],
                )
                .map_err(platform)?
                .check()
                .map_err(platform)?;
        } else {
            let bytes = if target == self.atoms.uri {
                uris
            } else if target == self.atoms.gnome {
                uris.map(|uris| {
                    let mut copied = b"copy\n".to_vec();
                    copied.extend(uris.iter().copied().filter(|byte| *byte != b'\r'));
                    Arc::new(copied)
                })
            } else {
                offer
                    .formats
                    .iter()
                    .find(|(kind, _)| *kind == target)
                    .map(|(_, bytes)| bytes.clone())
            };
            let Some(bytes) = bytes else {
                return Ok(false);
            };
            self.send_bytes(requestor, property, target, bytes)?;
        }
        Ok(true)
    }

    fn chunk_size(&self) -> usize {
        self.conn
            .maximum_request_bytes()
            .saturating_sub(64)
            .min(64 * 1024)
    }

    fn send_bytes(
        &mut self,
        requestor: Window,
        property: Atom,
        target: Atom,
        bytes: Arc<Vec<u8>>,
    ) -> Result<()> {
        if bytes.len() > MAX_BYTES {
            return Err(invalid("selection exceeds size limit"));
        }
        if bytes.len() > self.chunk_size() {
            if self.outgoing.len() >= 64 || self.outgoing.contains_key(&(requestor, property)) {
                return Err(platform("too many active selection transfers"));
            }
            self.conn
                .change_window_attributes(
                    requestor,
                    &ChangeWindowAttributesAux::new()
                        .event_mask(EventMask::PROPERTY_CHANGE | EventMask::STRUCTURE_NOTIFY),
                )
                .map_err(platform)?
                .check()
                .map_err(platform)?;
            self.conn
                .change_property32(
                    PropMode::REPLACE,
                    requestor,
                    property,
                    self.atoms.incr,
                    &[bytes.len() as u32],
                )
                .map_err(platform)?
                .check()
                .map_err(platform)?;
            self.outgoing.insert(
                (requestor, property),
                Outgoing {
                    target,
                    bytes,
                    offset: 0,
                    touched: Instant::now(),
                },
            );
        } else {
            self.conn
                .change_property8(PropMode::REPLACE, requestor, property, target, &bytes)
                .map_err(platform)?
                .check()
                .map_err(platform)?;
        }
        Ok(())
    }

    fn event(&mut self, event: Event) -> Result<()> {
        match event {
            Event::XfixesSelectionNotify(event) if event.selection == self.atoms.clipboard => {
                self.owner = event.owner;
                self.sequence =
                    (u64::from(event.selection_timestamp) << 32) | u64::from(event.owner);
            }
            Event::SelectionRequest(request) => {
                if let Err(error) = self.serve(request) {
                    tracing::debug!(%error, "selection request failed");
                    let _ = self.notify(request, x11rb::NONE);
                }
            }
            Event::PropertyNotify(event) if event.state == Property::DELETE => {
                let key = (event.window, event.atom);
                if let Some(mut transfer) = self.outgoing.remove(&key) {
                    let end = (transfer.offset + self.chunk_size()).min(transfer.bytes.len());
                    let result = self
                        .conn
                        .change_property8(
                            PropMode::REPLACE,
                            event.window,
                            event.atom,
                            transfer.target,
                            &transfer.bytes[transfer.offset..end],
                        )
                        .map_err(platform)
                        .and_then(|cookie| cookie.check().map_err(platform));
                    if let Err(error) = result {
                        tracing::debug!(%error, "selection requestor stopped receiving");
                    } else if transfer.offset < transfer.bytes.len() {
                        transfer.offset = end;
                        transfer.touched = Instant::now();
                        self.outgoing.insert(key, transfer);
                    }
                }
            }
            Event::DestroyNotify(event) => {
                self.outgoing
                    .retain(|(window, _), _| *window != event.window);
            }
            _ => {}
        }
        Ok(())
    }

    fn pump(&mut self) -> Result<()> {
        while let Some(event) = self.conn.poll_for_event().map_err(platform)? {
            self.event(event)?;
        }
        self.completed()
    }

    fn completed(&mut self) -> Result<()> {
        while let Ok(rendered) = self.rendered_rx.try_recv() {
            let result = match rendered.result {
                Ok(uris) => self.finish(rendered.request, &rendered.offer, Some(uris)),
                Err(error) => {
                    tracing::warn!(%error, "deferred clipboard files unavailable");
                    self.notify(rendered.request, x11rb::NONE)
                }
            };
            if let Err(error) = result {
                tracing::debug!(%error, "deferred selection requestor disconnected");
            }
        }
        let mut index = 0;
        while index < self.jobs.len() {
            if self.jobs[index].is_finished() {
                let _ = self.jobs.swap_remove(index).join();
            } else {
                index += 1;
            }
        }
        self.outgoing
            .retain(|_, transfer| transfer.touched.elapsed() < TIMEOUT);
        self.conn.flush().map_err(platform)
    }

    fn receive(&mut self, target: Atom) -> Result<Option<SelectionData>> {
        // A fresh window isolates delayed replies from a timed-out conversion.
        let window = request_window(&self.conn, self.root)?;
        let result = self.receive_inner(window, target);
        let _ = self
            .conn
            .destroy_window(window)
            .map(|cookie| cookie.check());
        result
    }

    fn receive_inner(&mut self, window: Window, target: Atom) -> Result<Option<SelectionData>> {
        let time = self.timestamp()?;
        self.conn
            .convert_selection(window, self.atoms.clipboard, target, self.atoms.data, time)
            .map_err(platform)?
            .check()
            .map_err(platform)?;
        let deadline = Instant::now() + TIMEOUT;
        loop {
            if Instant::now() >= deadline {
                return Err(platform("selection conversion timed out"));
            }
            if let Some(event) = self.conn.poll_for_event().map_err(platform)? {
                if let Event::SelectionNotify(event) = &event
                    && event.requestor == window
                    && event.selection == self.atoms.clipboard
                    && event.target == target
                {
                    if event.property == x11rb::NONE {
                        return Ok(None);
                    }
                    if event.property != self.atoms.data {
                        return Err(invalid("unexpected selection property"));
                    }
                    break;
                }
                self.event(event)?;
            } else {
                self.completed()?;
                thread::sleep(Duration::from_millis(2));
            }
        }
        let value = self.property(window, false)?;
        if value.type_ != self.atoms.incr {
            self.conn
                .delete_property(window, self.atoms.data)
                .map_err(platform)?
                .check()
                .map_err(platform)?;
            return Ok(Some(SelectionData {
                kind: value.type_,
                format: value.format,
                bytes: value.value,
            }));
        }
        // Some selection owners omit the INCR allocation hint. Never
        // allocate from it; enforce the size limit on every received chunk.
        if value.format != 32
            || value.value.len() > 4
            || value
                .value32()
                .and_then(|mut values| values.next())
                .is_some_and(|size| size as usize > MAX_BYTES)
        {
            return Err(invalid("invalid INCR size hint"));
        }
        self.conn
            .delete_property(window, self.atoms.data)
            .map_err(platform)?
            .check()
            .map_err(platform)?;
        let mut data: Option<SelectionData> = None;
        let mut idle = Instant::now();
        let overall = Instant::now();
        loop {
            if idle.elapsed() >= TIMEOUT || overall.elapsed() >= Duration::from_secs(60) {
                return Err(platform("INCR selection timed out"));
            }
            if let Some(event) = self.conn.poll_for_event().map_err(platform)? {
                if let Event::PropertyNotify(event) = &event
                    && event.window == window
                    && event.atom == self.atoms.data
                    && event.state == Property::NEW_VALUE
                {
                    let chunk = self.property(window, true)?;
                    if chunk.type_ == self.atoms.incr || ![8, 16, 32].contains(&chunk.format) {
                        return Err(invalid("invalid INCR chunk type"));
                    }
                    let result = data.get_or_insert_with(|| SelectionData {
                        kind: chunk.type_,
                        format: chunk.format,
                        bytes: Vec::new(),
                    });
                    if result.kind != chunk.type_
                        || result.format != chunk.format
                        || result.bytes.len().saturating_add(chunk.value.len()) > MAX_BYTES
                    {
                        return Err(invalid("inconsistent or oversized INCR selection"));
                    }
                    if chunk.value.is_empty() {
                        return Ok(data);
                    }
                    result.bytes.extend_from_slice(&chunk.value);
                    idle = Instant::now();
                } else {
                    self.event(event)?;
                }
            } else {
                self.completed()?;
                thread::sleep(Duration::from_millis(2));
            }
        }
    }

    fn property(&self, window: Window, delete: bool) -> Result<GetPropertyReply> {
        let value = self
            .conn
            .get_property(
                delete,
                window,
                self.atoms.data,
                AtomEnum::ANY,
                0,
                (MAX_BYTES / 4 + 1) as u32,
            )
            .map_err(platform)?
            .reply()
            .map_err(platform)?;
        if value.bytes_after != 0 || value.value.len() > MAX_BYTES {
            return Err(invalid("selection exceeds size limit"));
        }
        Ok(value)
    }
}

fn request_window(conn: &RustConnection, root: Window) -> Result<Window> {
    let window = conn.generate_id().map_err(platform)?;
    conn.create_window(
        0,
        window,
        root,
        0,
        0,
        1,
        1,
        0,
        WindowClass::INPUT_ONLY,
        0,
        &CreateWindowAux::new().event_mask(EventMask::PROPERTY_CHANGE),
    )
    .map_err(platform)?
    .check()
    .map_err(platform)?;
    Ok(window)
}

impl Backend for X11Clipboard {
    fn sequence(&self) -> u64 {
        self.sequence
    }
    fn owns_change(&self) -> bool {
        OWN_WINDOWS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .contains(&self.owner)
    }

    fn read(&mut self) -> Result<ClipboardSnapshot> {
        self.pump()?;
        let owner = self
            .conn
            .get_selection_owner(self.atoms.clipboard)
            .map_err(platform)?
            .reply()
            .map_err(platform)?
            .owner;
        if owner == self.window
            && let Some(offer) = &self.current
        {
            return Ok(ClipboardSnapshot {
                sequence: self.sequence,
                contents: offer.contents.clone(),
                file_provider: offer
                    .deferred
                    .as_ref()
                    .map(|deferred| deferred.provider.clone()),
            });
        }
        if owner == x11rb::NONE {
            return Ok(ClipboardSnapshot {
                sequence: self.sequence,
                contents: Vec::new(),
                file_provider: None,
            });
        }
        let sequence = self.sequence;
        let targets = self
            .receive(self.atoms.targets)?
            .map(|data| data.atoms())
            .transpose()?
            .unwrap_or_else(|| vec![self.atoms.utf8]);
        let mut contents = Vec::new();
        let mut file_provider: Option<Arc<dyn FileContentProvider>> = None;
        let file_target = if targets.contains(&self.atoms.uri) {
            Some(self.atoms.uri)
        } else if targets.contains(&self.atoms.gnome) {
            Some(self.atoms.gnome)
        } else {
            None
        };
        if let Some(target) = file_target
            && let Some(data) = self.receive(target)?
        {
            let paths = files::paths(&data.bytes(target)?, target == self.atoms.gnome)?;
            if !paths.is_empty() {
                let local = Arc::new(LocalFiles::from_paths(paths)?);
                contents.push(ClipboardContent::Files(local.descriptors().to_vec()));
                file_provider = Some(local);
            }
        }
        if targets.contains(&self.atoms.png)
            && let Some(data) = self.receive(self.atoms.png)?
        {
            let png = data.bytes(self.atoms.png)?;
            formats::validate_png(&png)?;
            contents.push(ClipboardContent::Image(png));
        }
        let text = if targets.contains(&self.atoms.utf8) {
            self.receive(self.atoms.utf8)?
                .map(|data| {
                    String::from_utf8(data.bytes(self.atoms.utf8)?)
                        .map_err(|_| invalid("invalid selection UTF-8"))
                })
                .transpose()?
        } else {
            None
        };
        if targets.contains(&self.atoms.html)
            && let Some(data) = self.receive(self.atoms.html)?
        {
            let html = String::from_utf8(data.bytes(self.atoms.html)?)
                .map_err(|_| invalid("invalid selection HTML UTF-8"))?;
            contents.push(ClipboardContent::Html {
                html,
                alt_text: text.clone().unwrap_or_default(),
            });
        }
        if let Some(text) = text {
            contents.push(ClipboardContent::Text(text));
        }
        self.pump()?;
        let end_owner = self
            .conn
            .get_selection_owner(self.atoms.clipboard)
            .map_err(platform)?
            .reply()
            .map_err(platform)?
            .owner;
        if end_owner != owner || self.sequence != sequence {
            return Err(platform("clipboard changed during read; retry"));
        }
        Ok(ClipboardSnapshot {
            sequence,
            contents,
            file_provider,
        })
    }

    fn write(&mut self, content: ClipboardContent) -> Result<()> {
        let (formats, contents) = match content {
            ClipboardContent::Text(text) => (
                vec![(self.atoms.utf8, Arc::new(text.as_bytes().to_vec()))],
                vec![ClipboardContent::Text(text)],
            ),
            ClipboardContent::Html { html, alt_text } => (
                vec![
                    (self.atoms.html, Arc::new(html.as_bytes().to_vec())),
                    (self.atoms.utf8, Arc::new(alt_text.as_bytes().to_vec())),
                ],
                vec![
                    ClipboardContent::Html {
                        html,
                        alt_text: alt_text.clone(),
                    },
                    ClipboardContent::Text(alt_text),
                ],
            ),
            ClipboardContent::Image(png) => (
                vec![(self.atoms.png, Arc::new(png.clone()))],
                vec![ClipboardContent::Image(png)],
            ),
            ClipboardContent::Files(_) => {
                return Err(invalid("use write_files_deferred for files"));
            }
        };
        if formats.iter().any(|(_, bytes)| bytes.len() > MAX_BYTES) {
            return Err(invalid("selection exceeds size limit"));
        }
        self.publish(Offer {
            timestamp: 0,
            formats,
            contents,
            deferred: None,
        })
    }

    fn files(
        &mut self,
        entries: Vec<FileDescriptor>,
        provider: Arc<dyn FileContentProvider>,
    ) -> Result<()> {
        let contents = vec![ClipboardContent::Files(entries.clone())];
        let deferred = Arc::new(Deferred::new(entries, provider));
        self.publish(Offer {
            timestamp: 0,
            formats: Vec::new(),
            contents,
            deferred: Some(deferred.clone()),
        })?;
        self.leases.push(deferred);
        Ok(())
    }
}

impl Drop for X11Clipboard {
    fn drop(&mut self) {
        for job in self.jobs.drain(..) {
            let _ = job.join();
        }
        let _ = self
            .conn
            .destroy_window(self.window)
            .map(|cookie| cookie.check());
        OWN_WINDOWS
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .retain(|window| *window != self.window);
    }
}

pub(crate) fn start() -> Result<Box<dyn Clipboard>> {
    let (tx, rx) = mpsc::channel();
    let (ready_tx, ready_rx) = mpsc::channel();
    let join = thread::Builder::new()
        .name("clipboard-x11".into())
        .spawn(move || {
            let backend = match X11Clipboard::new() {
                Ok(backend) => backend,
                Err(error) => {
                    let _ = ready_tx.send(Err(error));
                    return;
                }
            };
            let mut worker = Worker::new(backend);
            let _ = ready_tx.send(Ok(()));
            loop {
                if let Err(error) = worker.backend.pump() {
                    tracing::error!(%error, "X11 clipboard stopped");
                    break;
                }
                worker.changed();
                if !worker.drain(&rx) {
                    break;
                }
                thread::sleep(Duration::from_millis(5));
            }
        })?;
    ready_rx.recv().map_err(|_| Error::Stopped)??;
    Ok(Box::new(Handle {
        tx,
        join: Some(join),
    }))
}

#[cfg(test)]
mod tests;
