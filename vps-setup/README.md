# vps-setup

Modular hardening for a fresh Ubuntu (22.04/24.04) or Debian VPS, with an
optional PaaS: **Dokploy**, **Coolify**, or **none**, and a choice of
container runtime: **Docker**, rootless **Podman**, or none.

## Quick start

```bash
./build.sh                                   # -> dist/vps-setup.sh (single file)
scp dist/vps-setup.sh ~/.ssh/id_ed25519.pub root@SERVER:/root/
ssh root@SERVER
./vps-setup.sh --ssh-key /root/id_ed25519.pub --dry-run    # preflight + plan, changes nothing
./vps-setup.sh --ssh-key /root/id_ed25519.pub              # Dokploy (default)
./vps-setup.sh --ssh-key /root/id_ed25519.pub --platform coolify
./vps-setup.sh --ssh-key /root/id_ed25519.pub --platform none --skip aide
./vps-setup.sh --ssh-key /root/id_ed25519.pub --runtime podman      # rootless Podman, no Docker
./vps-setup.sh --ssh-key /root/id_ed25519.pub --runtime none        # no containers at all
```

New to this? Follow the step-by-step [SETUP-GUIDE.md](SETUP-GUIDE.md).

Or copy the whole folder and run `./setup.sh` (same flags). `--list` shows what
would run, `--help` shows every flag, and `config.example.env` shows every setting.

**Before running:** if your provider has a *cloud* firewall (Hetzner, AWS, GCP,
Oracle), open the new SSH port there first. Keep your current SSH session open
until `ssh -p 2222 deployadmin@SERVER` works from a new terminal.

## Modules

They run in this order. `--only`, `--skip` and `--with` take comma lists.

| module | does | default |
|---|---|---|
| base | apt full-upgrade (non-interactive), core tools, timezone | always |
| user | admin user, NOPASSWD sudo, appends SSH key | on |
| ssh | key-only, custom port, `00-hardening.conf`, ssh.socket masked | on |
| firewall | UFW deny-in, SSH (limit / IP-restricted), 80/443 | on |
| docker-firewall | DOCKER-USER default-deny: only `PUBLIC_CONTAINER_PORTS` reach containers | with `--runtime docker` |
| fail2ban | sshd jail, your current IP whitelisted | on |
| sysctl | network/kernel hardening, `ip_forward=1` | on |
| swap | swapfile if no swap exists | on |
| fs-blacklist | cramfs, freevxfs, jffs2, hfs, hfsplus | on |
| auto-updates | unattended security upgrades (Docker CE opt-in) | on |
| docker | Docker CE, merged daemon.json (log rotation, no-new-privileges) | with `--runtime docker` |
| podman | rootless Podman + Quadlet for the admin user, linger, subuids | with `--runtime podman` |
| audit | auditd rules generated for the CPU architecture | on |
| apparmor | enable + check Docker's profile | on |
| crowdsec | agent + iptables bouncer | **off** (`--with crowdsec`) |
| platform | `--platform dokploy\|coolify\|none`; blocks panel ports *before* install | on |
| aide | integrity baseline, taken last so it includes the platform | on |

Each run does three passes. It runs **preflight** checks for every selected
module and changes nothing if any fail. It then **applies** the modules. Last
it **verifies** the *effective* state, such as `sshd -T` and the live
`iptables`, and records the result in `/root/VPS_SETUP_NOTES.txt`. The original
of every file changed is in `/root/vps-setup-backup-*/`, along with a full log.

### Container runtime

`--runtime` picks what runs containers. The default is `docker`.

| | `docker` (default) | `podman` | `none` |
|---|---|---|---|
| Use with | Dokploy, Coolify, or `--platform none` | `--platform none` (the default here) | `--platform none` (the default here) |
| Daemon | root `dockerd`; the docker group is root-equivalent | none; containers run as the admin user | – |
| Published ports | bypass UFW, so the `docker-firewall` module filters them | a user-space listener, so plain UFW rules apply | – |
| `ip_forward` | on (Docker needs it) | off, unless something else sets it | off, unless something else sets it |
| Long-running services | compose / Swarm / the PaaS | Quadlet units in `~/.config/containers/systemd/` | – |
| Needs | any supported release | Ubuntu 24.04+ or Debian 13+ (Podman ≥ 4.4) | – |

Dokploy (Swarm) and Coolify drive Docker Engine directly, so they refuse any
other runtime. Rootless Podman lets containers bind 80/443 because the script
sets `PODMAN_UNPRIVILEGED_PORT_START=80`. Set it to `1024` to keep the classic
privileged-port boundary. Never use `sudo podman run -p`: rootful Podman
DNATs like Docker and bypasses UFW.

### Platforms

| | Dokploy | Coolify | none |
|---|---|---|---|
| panel ports (blocked; use SSH tunnel) | 3000 | 8000, 6001, 6002 | – |
| public container ports | 80, 443 | 80, 443 | 80, 443 |
| SSH changes | – | root allowed **key-only from Docker ranges** (Coolify SSHes into its own host as root) | – |
| after install | open panel via tunnel, create admin | tunnel, create admin, **set localhost server port to your SSH port** | – |

To add a platform, create `platforms/<name>.sh` with
`platform_<name>_configure/_installed/_install/_verify/_notes`. Nothing else
changes, because `--platform` lists the platforms by scanning for those functions.
For `maintain`, also define `_healthy`, `_backup <dir>` and `_upgrade`
(optionally `_preflight`).

### Module contract

Each `modules/NN-name.sh` defines `<name>_check` (no side effects),
`<name>_apply` and `<name>_verify` (made of `check "label" 'shell condition'`
lines). Writes go through `write_file`, which backs the file up, writes only on
change and reports whether it changed. That is how Docker and sshd restart only
when needed.

## Maintenance

`auto-updates` installs **security** updates daily, and nothing else. Run
`maintain` monthly, after taking a snapshot in your provider's console, for
everything it leaves out:

```bash
sudo ./setup.sh maintain --dry-run                       # what is pending
sudo ./setup.sh maintain                                 # OS only, Docker held
sudo ./setup.sh maintain --platform-upgrade --docker     # the full routine
```

| step | what it does |
|---|---|
| backup | dumps the Coolify/Dokploy database and config to `/root/vps-maintain-*/` (the panel only, not your apps' volumes; copy it off the server) |
| OS | `apt full-upgrade` across all repos, including non-security updates and CrowdSec. Docker CE is held unless you pass `--docker` |
| platform | `--platform-upgrade` re-runs the platform's installer (Coolify: `install.sh`; Dokploy: `install.sh update`), with the same hash check as at install, then waits until it is healthy |
| Docker | `--docker` upgrades Docker CE **after** the platform, so a failure is easy to pin on one step. A major version change asks first |
| check | every container that was running is running again, and the hardening checks (`sshd -T`, UFW, DOCKER-USER, daemon.json and so on) still pass |
| AIDE | refreshes the baseline so the daily report shows only new changes. The diff it absorbed is kept in `aide-update.log`. Skipped if any check failed |
| reboot | if a reboot is required, asks (or `--reboot` / `--no-reboot`) |

It reads `/etc/vps-setup/state.env`, which `setup.sh` writes. On a server
set up before that file existed, pass `--config`. Set `NOTIFY_URL` (for
example an [ntfy](https://ntfy.sh) topic) to have the result POSTed to you.
Turn off Coolify's own Auto Update (Settings), so that upgrades go through
this routine; `maintain` warns while it is on.

## Testing

```bash
tests/run.sh          # shellcheck + 64 smoke tests in an Ubuntu 24.04 container
tests/run.sh 22.04
```

These tests drive real `sshd -t/-T`, ufw/iptables (DOCKER-USER), visudo,
adduser and the auditd syscall tables. Containers cannot cover systemd
restarts, reboots, auditd loading into the kernel, or the Dokploy and Coolify
installers, so do the first real run on a throwaway VPS. The Podman module
has also been run in a systemd-booted Ubuntu 24.04 container, where a rootless
Quadlet unit served HTTP on port 80.

## Known limits

- Ubuntu/Debian with apt only. KVM-class VPSes are best supported. On
  LXC/OpenVZ, use `--skip audit`; swap and fs-blacklist become no-ops.
- The CrowdSec bouncer filters INPUT, so it does not block traffic to
  Docker-published 80/443. Use a Traefik CrowdSec plugin for that.
- Coolify's Docker source ranges (`COOLIFY_DOCKER_CIDRS`) default to
  `10.0.0.0/8 172.16.0.0/12`. On a provider whose private network also uses
  10.x, other VPC hosts may *attempt* root SSH, which is still key-only.
  Narrow the ranges after the first run.
