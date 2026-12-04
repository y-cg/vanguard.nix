# AGENTS.md

## Cursor Cloud specific instructions

This repository is a **Nix flake** that packages third-party CLI tools. There is no Node/Python app server to run; development means building flake outputs and using the devenv shell for helper scripts.

### Services

| Component | Required? | Notes |
|-----------|-----------|--------|
| **Nix daemon** | Yes | Determinate Nix is installed at `/nix`. New shells should load `/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh` (also appended to `~/.bashrc`). |
| **devenv** | Recommended | Installed via `nix profile install github:cachix/devenv/v2.1.2 -L --accept-flake-config`. Binary is on `$HOME/.nix-profile/bin`. |
| **direnv** | Optional | `.envrc` runs `use devenv`; install system `direnv` and run `direnv allow` if you want auto-loading. |
| **Long-running servers** | No | Nothing listens on a port for local dev. |

### Cursor Cloud boot (`environment.json`)

Cloud VMs here boot with `tini`/`pod-daemon`, **not systemd**, so `nix-daemon.service` never auto-starts. Without the daemon, `devenv update` fails with `Connection refused` on `/nix/var/nix/daemon-socket/socket`.

Repo config in `.cursor/environment.json`:

- **`install`** → `.cursor/scripts/cloud-install.sh` (starts Determinate Nix if needed, then `devenv update`)
- **`start`** → `.cursor/scripts/ensure-nix-daemon.sh` (keeps the daemon available every session)

Do **not** use `systemctl restart nix-daemon` in this environment; it is offline. Use `.cursor/scripts/ensure-nix-daemon.sh` instead (starts `/usr/local/bin/determinate-nixd daemon` with sudo).

### Standard commands

See `.github/workflows/ci.yml` for the canonical CI loop.

- **Enter dev shell:** `devenv shell` (from repo root; includes `nix-update`)
- **List package names:** `nix eval --json .#packages.x86_64-linux --apply builtins.attrNames`
- **CI plan:** `scripts/ci-plan.sh --event pull_request --base <rev> --head <rev>` prints the build matrix for packages whose `packages/<name>/` path changed. `scripts/ci-plan.sh --event workflow_dispatch --packages <name>[,<name>...]` lists jobs for exactly those packages. Build one with `nix build ".#packages.<system>.<name>"`. To run CI for one package on a pull request, comment `build <package>` on it; CI replies with a link to the run.
- **Updates:** packages with `passthru.updateScript` are bumped daily by `.github/workflows/update-packages.yml` (`scripts/update-plan.sh` lists them). A named dispatch of a package with no updateScript runs `nix-update --flake --version=unstable`. `origin` and `antigravity-acp` set `passthru.ciCache = "skip"`.
- **Build one package:** `nix build .#<name>` then run `./result/bin/<program>`
- **Format Nix:** `devenv shell -- nixfmt --check flake.nix devenv.nix packages/` (or `nix shell nixpkgs#nixfmt-rfc-style -c nixfmt --check …`)

### Cachix / substituters

devenv and CI expect substitutes from `https://devenv.cachix.org` and `https://cachix.cachix.org`. Cloud VMs should have `trusted-users` include your dev user (e.g. `ubuntu`) in `/etc/nix/nix.custom.conf` plus the `extra-substituters` / `extra-trusted-public-keys` from the devenv flake docs. Without this, `nix profile install` for devenv may compile from source for a long time.

### Gotchas

- Parallel `nix profile add` / `nix shell` invocations against devenv can contend on the Nix eval cache SQLite DB; run one install at a time.
- After changing `/etc/nix/nix.custom.conf`, restart the Nix daemon before heavy builds. On Cursor Cloud, run `.cursor/scripts/ensure-nix-daemon.sh` (not `systemctl`).
- Snapshot images may leave a stale daemon socket; `ensure-nix-daemon.sh` removes it when the daemon is unreachable.
- Rust package builds run `cargo test` in `checkPhase` (e.g. `bttf`); full CI of all packages can take a long time on a cold cache.
