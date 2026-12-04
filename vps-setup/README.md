# vps-setup

Modular hardening for a fresh Ubuntu (22.04/24.04) or Debian VPS, with an
optional PaaS: **Dokploy**, **Coolify**, or **none**. It replaces
`secure-dokploy-setup-v3.sh` (3.7.0, one 2,767-line file).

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

### Module contract

Each `modules/NN-name.sh` defines `<name>_check` (no side effects),
`<name>_apply` and `<name>_verify` (made of `check "label" 'shell condition'`
lines). Writes go through `write_file`, which backs the file up, writes only on
change and reports whether it changed. That is how Docker and sshd restart only
when needed.

## Testing

```bash
tests/run.sh          # shellcheck + 53 smoke tests in an Ubuntu 24.04 container
tests/run.sh 22.04
```

These tests drive real `sshd -t/-T`, ufw/iptables (DOCKER-USER), visudo,
adduser and the auditd syscall tables. Containers cannot cover systemd
restarts, reboots, auditd loading into the kernel, or the Dokploy and Coolify
installers, so do the first real run on a throwaway VPS. The Podman module
has also been run in a systemd-booted Ubuntu 24.04 container, where a rootless
Quadlet unit served HTTP on port 80.

## Audit of v3 (what 4.0 fixes)

**Critical: the script aborts, locks you out, or leaves the server exposed**

1. **The script never completed.** `verify "label" ss -tln | grep -q ":2222 "`
   pipes verify's *output* into grep. The grep fails, and `set -e` killed the
   script at Phase 19 on every run, before the notes file was written. Other
   checks had the same shape (`ufw status | grep`, `sysctl | grep`). *Reproduced.*
2. **Password login stayed on for many provider images.** sshd uses the
   *first* value it reads, and `99-hardening.conf` is read after files like
   `50-cloud-init.conf` (`PasswordAuthentication yes`). *Reproduced with
   `sshd -T`.* The fix is `00-hardening.conf`, plus a check of the effective
   config before restarting.
3. **The SSH error path could lock you out.** The restore re-enabled
   `ssh.socket` but left its drop-in, which still listened on the *new* port.
4. **arm64 hosts aborted at Phase 13.** The audit rules used `open` and `stime`,
   which do not exist on aarch64 (Hetzner CAX, Oracle Ampere). *Checked with
   `ausyscall --exact`.*
5. **`INSTALL_CROWDSEC=true` aborted the run.** install.crowdsec.net only adds
   the apt repo, so `systemctl enable crowdsec` failed. No bouncer was
   installed either.
6. **AppArmor phase could exit silently.** An empty `grep` inside `$(...)`
   tripped `set -e` when docker-default was not loaded.

**High**

7. `squashfs` was blacklisted, which breaks snaps after a reboot. `udf` was
   too, and Azure delivers provisioning data on UDF.
8. A *private* key passed as `--ssh-key` was accepted (`ssh-keygen -l` reads
   both) and appended to authorized_keys. *Reproduced.*
9. If authorized_keys lacked a final newline, the new key was glued onto the
   last line, breaking both keys. *Reproduced.*
10. Bare `read -p` prompts. Under `curl | bash` they consume the script's
    own lines, and in automation they hang.
11. `apt full-upgrade` without `noninteractive`/`confold` can stop at a dpkg
    conffile prompt.
12. sysctl: `got=$(sysctl -n <missing key>)` aborted the run, as did any
    unrelated bad file under `sysctl --system` (common on LXC VPSes).
13. On a re-run, `aideinit` stops at an overwrite prompt.
14. Coolify cannot work with `PermitRootLogin no` and `AllowUsers <admin>`.

**Medium**

15. Docker CE auto-updates were enabled. Each upgrade restarts every
    container, and Engine 29 raised the minimum API version, which broke older
    Traefik builds. Docker updates are now opt-in.
16. `/swapfile` was added to fstab even when swap came from a partition or
    zram, leaving a failing unit at every boot.
17. The AIDE baseline was taken *before* Dokploy was installed, so the first
    report was all expected changes. It also ran its own daily job next to
    Ubuntu's `dailyaidecheck`, and a weekly full rescan.
18. Audit rules: unscoped `setuid/setgid/capset` (noisy on a Docker host,
    which contradicted the script's own comment), and a no-op
    `-w /var/run/docker.sock/` watch.
19. `daemon.json` was overwritten (dropping keys Coolify adds) and Docker was
    restarted on every re-run, restarting all containers.
20. Re-running on a host installed via get.docker.com caused an apt
    `Signed-By` conflict.
21. Fifteen `cmd | grep -q` sites under `pipefail`: if grep exits early, cmd
    can die of SIGPIPE and the result flips (shellcheck SC2337).
22. Smaller issues: an existing admin user was not added to `sudo`. Sudoers
    was written into place before validation. Fail2ban ignored IPv6 admin IPs.
    DOCKER-USER had no IPv6 equivalent. Root wrote predictable `/tmp` files. A
    flag missing its value failed with "unbound variable".
23. Notes inaccuracies. "`ss` should show 127.0.0.1:3000 only" is false
    (Docker binds 0.0.0.0). "Immutable audit configuration" had been removed.
    `aa-enforce /etc/apparmor.d/docker-default` points to a file that does not
    exist.

## Known limits

- Ubuntu/Debian with apt only. KVM-class VPSes are best supported. On
  LXC/OpenVZ, use `--skip audit`; swap and fs-blacklist become no-ops.
- The CrowdSec bouncer filters INPUT, so it does not block traffic to
  Docker-published 80/443. Use a Traefik CrowdSec plugin for that.
- Coolify's Docker source ranges (`COOLIFY_DOCKER_CIDRS`) default to
  `10.0.0.0/8 172.16.0.0/12`. On a provider whose private network also uses
  10.x, other VPC hosts may *attempt* root SSH, which is still key-only.
  Narrow the ranges after the first run.
