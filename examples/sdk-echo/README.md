# SDK echo

This independent workspace crate depends only on `kd-sdk`. It connects to a device
ID, completes Noise and authentication, requests Chat, verifies one echoed message
and performs encrypted Close/echo.

```sh
KD_DATA_DIR=data/echo cargo run -p sdk-echo -- http://example.com:8080 device-one 'example password'
```

Run a host with Chat permission, for example `kubedesk serve --pattern --approve
auto` and the same server address. Use different data directories for the host and
example. An omitted password selects local approval when the host offers it.
