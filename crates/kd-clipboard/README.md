# Clipboard

Synchronous clipboard access for macOS, Windows, and Linux with an X server.
On Linux the backend connects to `DISPLAY`, using `XAUTHORITY` when supplied.
It works with XWayland when the session exposes its X display and clipboard
bridge. A Wayland session without XWayland has no native adapter in this crate.
Other operating systems return `Error::Unsupported`.

```rust,no_run
use kd_clipboard::clipboard;
let clipboard = clipboard()?;
clipboard.write_text("Hello")?;
let snapshot = clipboard.read()?;
# Ok::<(), kd_clipboard::Error>(())
```

`ClipboardSnapshot::contents` contains Files, Image, HTML and Text in that order
when those representations are available. Images are always PNG bytes. HTML
includes its plain text alternative. File descriptors use relative UTF-8 paths,
sizes and optional Unix modification times in milliseconds. Directories and all
their descendants are separate entries. Parent directories must be explicit and
match the spelling of descendant paths exactly.
Paths must be portable across the supported systems and use fewer than
260 UTF-16 units. Device names, traversal, symlinks and case-insensitive
duplicates are rejected.

`LocalFiles::from_paths` builds an indexed provider for a local selection.
`ClipboardSnapshot::file_provider` reads a copied local selection using the same
indices even after clipboard contents change. File content itself is read when
opened; a snapshot does not freeze subsequent filesystem changes.

`write_files_deferred` accepts descriptors and `Arc<dyn FileContentProvider>`.
Each `open(index)` returns a blocking `Read + Send` starting at zero. Providers
must allow concurrent and repeated opens and must not panic or reenter clipboard
methods. `progress` reports fetched bytes and errors. Call these synchronous APIs
from a blocking worker; an async caller can use its runtime's blocking-task API.
An async provider can enter its own runtime from the native blocking thread.

On macOS, pasteboard items advertise delayed `public.file-url` data. The first
request downloads the complete selection into a private temporary directory,
then supplies URLs with the original names and extensions. No incomplete URL is
published. Any consumer requesting the file URL can trigger this operation,
including clipboard managers. A synchronous native request waits for completion.
Completed directories stay valid until the clipboard handle is dropped; a long
session can accumulate temporary file storage. Keep the handle alive for the
whole session and let applications finish using the URLs before dropping it.
The application's main AppKit run loop must remain active to serve requests
from other processes. A desktop UI normally already supplies this loop. The
CLI example keeps blocking input on a worker and pumps the main run loop.

On Windows, a dedicated STA thread offers `FileGroupDescriptorW` and indexed
`FileContents` streams through OLE. Reading a stream first opens the provider.
A temporary disk cache supports backward seeks and cloned streams without
requiring a seekable remote reader. Directories have attributes, files have
64-bit sizes, and filenames retain their extensions. Transfers are synchronous;
very large or slow transfers may block the receiving application's paste UI.

On Linux, the X11 selection advertises UTF-8 text, HTML, PNG, and local files
using `text/uri-list` and `x-special/gnome-copied-files`. Larger selections
use X11 incremental transfers. A file paste first writes the selection to a
private temporary directory and then supplies its URLs. Keep the clipboard
handle alive until the paste completes. Availability of other formats
across XWayland depends on the compositor and the receiving application.

`watch()` returns a blocking receiver of external change events. macOS polls
every 250 ms. Windows uses a hidden message window and clipboard notifications.
Linux uses XFixes selection notifications.
Self-generated writes are suppressed. A slow subscriber may receive coalesced
events and should read the current snapshot after a notification. Dropping the
handle stops its worker and releases deferred clipboard ownership. Linux
clipboard managers can retain immediate contents after the owner exits.
Shutdown waits for an active callback. Providers should use transport timeouts
so shutdown can finish.

Run `cargo run -p kd-clipboard --example clip_demo --` with one of:

- `watch`
- `put-text "Hello"`
- `put-html "<b>Hello</b>" "Hello"`
- `put-image image.png`
- `put-files-deferred directory` (offers the directory's children; keep it running)
- `dump`

The deferred-file example logs every provider open and adds one second of delay
per file. Native tests replace the interactive clipboard and run only with
`cargo test -p kd-clipboard --test native -- --ignored --test-threads=1`.
For a separate-process AppKit consumer, run
`python3 crates/kd-clipboard/tests/macos_interop.py` on macOS. It checks Chinese
filenames, directory structure, SHA-256 hashes, deferred opens, cache reuse and
image formats, and requires the Xcode command-line tools.
