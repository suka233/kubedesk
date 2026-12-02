# Contributing

Use Conventional Commits for commit messages, for example `feat(transport): add connection metrics` or `fix(web-sdk): correct package exports`.

Keep changes within the module boundaries described in [Architecture](docs/architecture.md). Document public APIs and include tests with behavior changes. Platform-specific code belongs in the corresponding feature crate.

From the repository root, run:

```sh
just fmt
just ci
```

Use crates.io dependencies with licenses allowed by `deny.toml`. Keep the production TypeScript license allowlist in `scripts/check-licenses.mjs` aligned with that configuration. Retain both `Cargo.lock` and `pnpm-lock.yaml` when updating dependencies.

Keep local brand settings in the ignored `config/brand.toml` file.

## Licensing

Pull requests are merged only after the author has agreed to the [Contributor License Agreement](CLA.md).

Contributions take the license of the directory they land in. Code under `crates/kd-server` and `apps/web-admin` is AGPL-3.0-only; everything else is Apache-2.0. Do not add a normal or build dependency from any other crate or package on these two; test-only dependencies are fine. `just ci` checks this.
