# Local network experiments

Run real headless clients through two Linux NAT gateways in one local Docker
container. Docker Desktop with Linux containers, or a local Linux Docker engine,
must be running. The container needs `--privileged` for network namespaces,
firewall rules, and traffic control. No host ports or host network are used.

```sh
just netsim
just netsim cone-cone
sh tools/netsim/run.sh symmetric-symmetric
```

The first run builds the server and CLI for Docker's native architecture in an
official Rust image. The CLI uses `KubeDesk Dev` (`com.usekube.kubedesk.dev`) from
`config/brand.example.toml`. Cargo registry and target directories use persistent
BuildKit cache mounts. Subsequent runs reuse those caches. The runtime image is
Debian slim with network tools, Python, and the clients' codec libraries.

All scenarios run sequentially in one container with `--network none`. Each
scenario gets fresh namespaces, firewall state, device identities, and data
directories. Processes and namespaces are removed after each scenario. The
container is removed on exit. Images and build caches remain available locally.

```text
peerA 198.18.1.2 -- natA 198.18.1.1 / 203.0.113.11 --+
                                                   +-- internet bridge -- server 203.0.113.10
peerB 198.18.2.2 -- natB 198.18.2.1 / 203.0.113.12 --+
```

Only the two directly connected LANs and the shared `203.0.113.0/24` segment have
usable routes. Gateways block forwarded inbound traffic unless conntrack permits
it, drop unmatched packets addressed to the gateway itself, and reject routing
to the other LAN. Thus advertised LAN candidates cannot bypass the NAT experiment.

| Scenario | Gateways / impairment | Required result |
| --- | --- | --- |
| `cone-cone` | MASQUERADE on both gateways | `direct` |
| `cone-symmetric` | MASQUERADE / MASQUERADE `--random-fully` | Direct or relay; record actual path |
| `symmetric-symmetric` | MASQUERADE `--random-fully` on both | `relay-quic` or `relay-ws` |
| `lossy` | Cone gateways; 5% loss, 80 ms delay, 5 Mbps | Complete session, continuing video, host lowers its bitrate target at least once |
| `high-latency` | Cone gateways; no loss, 200 ms delay, 20 Mbps | `direct`, average delivered frame rate at least 15 fps |
| `ws-only` | Cone gateways; drop all forwarded UDP | `relay-ws` |
| `relay-burst` | Randomized masquerading on both gateways; 20 ms delay, 2 ms jitter, 20 Mbps and no configured loss; periodic full-screen changes | `relay-quic`, continuing video, and before/after delivery and target metrics |

The names describe Linux conntrack profiles. Randomized masquerading chooses
ports for new flows; it does not reproduce every hardware NAT's mapping,
filtering, or timeout policy. Cone filtering is conntrack based, rather than a
full-cone inbound accept rule. NAT randomness and packet loss are not seeded, so
the topology is repeatable but individual packet outcomes can differ.

For `lossy`, both gateways shape WAN **egress** with TBF (5 Mbps, 32 KiB burst)
and a child netem queue (80 ms, independent 5% loss, 256-packet limit). Each
direct packet crosses one impaired egress; the added direct RTT is approximately
160 ms. Queueing and retransmissions can add delay. `just netsim lossy` first
runs `cone-cone`; its delivered frames are recorded for reference.

For `high-latency`, both WAN egresses use 20 Mbps TBF and a child netem queue
with 200 ms delay and no configured loss. Each direct packet crosses one delayed
egress, so the added direct RTT is approximately 400 ms. The same 15-second
pattern session must deliver at least 225 frames. Host diagnostics include
congestion decisions in `serve.stderr.log` for all scenarios.

For `relay-burst`, the viewer requests `--path relay` and the host runs a
1280×720 synthetic display with 550 ms of full-screen changes every three
seconds. Use `sh tools/netsim/run.sh relay-burst` on each revision. The result
JSON includes the percentage of one-second windows with fewer than 20
delivered frames and the number of changes between consecutive host frame
rate target samples. The final viewer summary supplies the 15-second boundary.

Connections use `--duration 15 --json` and default to `--path auto` in the
other scenarios. Acceptance requires
exit code zero, exactly one final summary, at least 14 one-second samples,
nonzero delivered and decoded frames, a stable expected path, no frame counter
regression, and video progress in the final five-sample window. More than five
consecutive samples without video progress fails. For `lossy`, the host's
congestion samples must show a lower bitrate target at least once; automatic
quality lowers bitrate before frame rate, so delivered frames need not drop. A failure does not change any
scenario's expectation and does not skip the remaining scenarios. The command
returns nonzero if any scenario fails.
Missing statistics are shown as `-` in the table and `null` in result JSON.

Results are saved under `target/netsim/<UTC timestamp>-<process ID>/`:

- `summary.tsv` and `summary.json`: final table, including failures.
- `environment.json`: architecture, kernel, and program versions.
- Per scenario: verdict JSON, original CLI JSONL, stdout/stderr, discovery
  response, executed commands, routes/firewall/qdisc snapshots, and packet
  captures of the public bridge and both NATs with 128-byte snapshots.
  `cleanup.json` records namespace and process
  cleanup after each scenario.

The packet capture uses only synthetic traffic. Private device keys and the
server database stay in temporary container storage. Output is retained even
when the command fails.

Validate the acceptance parser without Docker:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tools/netsim -p 'test_*.py'
```
