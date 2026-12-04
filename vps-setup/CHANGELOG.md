# Changelog

## Unreleased

- `setup.sh maintain`: the monthly upgrade routine. It backs up the
  Coolify/Dokploy panel, runs a full OS upgrade with Docker held, and can
  upgrade the platform (`--platform-upgrade`) and then Docker (`--docker`).
  Afterwards it checks that containers came back, re-runs the hardening
  checks, refreshes the AIDE baseline and offers a reboot. `NOTIFY_URL`
  POSTs the result.
- `setup.sh` records what it applied in `/etc/vps-setup/state.env` for
  `maintain`.
- Platform hooks `_healthy`, `_backup`, `_upgrade` and `_preflight` (Coolify
  warns while its self-updater is on).

## 1.0.0

- Modular layout: `lib/`, `modules/`, `platforms/`, bundled into one file by
  `build.sh`.
- Component selection with `--only`, `--skip` and `--with`, plus
  `--platform dokploy|coolify|none` and `--runtime docker|podman|none`.
- Every selected module passes preflight before anything changes.
- `--dry-run`, `--yes` and `--config`.
- Verification of the effective state, reported in
  `/root/VPS_SETUP_NOTES.txt`.
- Rootless Podman module (subuids, linger, Quadlet, auto-update timer).
  `ip_forward` is enabled only for Docker.
- Cleans up legacy config files left by earlier setups (old sshd, sysctl,
  modprobe, audit and AIDE files).
- shellcheck and container smoke tests (`tests/run.sh`).
