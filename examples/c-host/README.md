# C host

The example links the SDK static library with the system C compiler, initializes
one device, hosts Chat with a one-time password and prints JSON events. It drives
native resources on the main thread and receives callbacks on a library thread.
The callback submits `host.start`, demonstrating request submission from a callback.

```sh
sh crates/kd-sdk/generate-header.sh
sh examples/c-host/run.sh '{"server":"http://127.0.0.1:8080","data_dir":"data/c-host","device_name":"C host"}' 30
```

Start a local server separately. The example exits after the supplied duration and
closes all sessions before freeing the handle. Add `--pattern` after the duration
for synthetic capture and no-op input. It requests only Chat permission, so it
does not capture the desktop. `KD_C_HOST_SKIP_BUILD=1` reuses an existing executable.

The generated header is checked in. `cbindgen` is needed only to regenerate it;
building and using the C example needs Cargo, a system C compiler and the native
dependencies required by the SDK. Build output lives under `target/c-host/debug/` (or the explicit `CARGO_TARGET_DIR`).

Strings passed into the SDK are borrowed for the call. Event JSON is borrowed
until the callback returns. Only strings returned by the SDK (such as
`kd_last_error`) are released with `kd_string_free`. Call `kd_client_destroy` on
the thread that created the client, after other request calls have finished;
callback code and context remain alive until destruction returns.
