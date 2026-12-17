# Setting up a new VPS with vps-setup

This guide takes a brand-new VPS to a hardened server running Dokploy,
Coolify, or plain Docker. For flags and module details, see
[README.md](README.md).

## What this is for

A fresh VPS from most providers comes up with a public IP and root SSH on
port 22. Often password login is on and there is no firewall. Bots start
guessing passwords within minutes. Installing a PaaS such as Dokploy or
Coolify on top adds an admin panel. Until you create its first account, that
panel is open to anyone who finds it.

`vps-setup` does the groundwork in one run, so the server is locked down
*before* anything is exposed:

- **Access:** a named admin user with your SSH key and sudo. SSH moves to a
  custom port, is key-only, and refuses root login. SSH keeps working after
  `openssh-server` upgrades.
- **Firewall:** UFW allows only SSH, 80 and 443. Docker-published ports are
  dropped by default too. Docker normally bypasses UFW, so a database you
  publish by accident would otherwise be on the internet.
- **Host hardening:**
  - fail2ban, with your own IP whitelisted
  - kernel and network sysctls
  - swap
  - automatic security updates
  - auditd
  - AppArmor
  - an AIDE file-integrity baseline
- **Platform:** Docker CE plus your choice of Dokploy, Coolify, or nothing.
  Without a PaaS you can use rootless **Podman** instead of Docker, or no
  container runtime at all (see [Without Docker](#without-docker-podman-or-no-containers)).
  Its admin panel port is blocked *before* the installer runs, and you reach
  it through an SSH tunnel.
- **Proof:** at the end the script checks the *effective* state and writes a
  report. Every file it changed is backed up first.

It is meant for **one server you administer yourself**: a side project, a
small production app, or a homelab box on a VPS. It is not a replacement for
configuration management across a fleet.

## What you need

| | |
|---|---|
| A VPS | **Ubuntu 24.04 LTS** recommended (22.04 and Debian 12 also work). KVM-based. At least 2 GB RAM for Dokploy/Coolify, 4 GB is comfortable. x86_64 or ARM. |
| Root access | Root SSH, or a sudo user such as `ubuntu` on AWS/Oracle |
| Console access | The provider's web console or VNC, as a safety net if SSH ever breaks |
| Your computer | macOS or Linux with `ssh` and `scp`. Docker only if you want to run the tests |
| Optional | A domain name, for serving the panel over HTTPS later |

Choose these values now, because you will use them throughout:

| Setting | Example | Notes |
|---|---|---|
| Admin username | `deployadmin` | Lowercase. Not `root`. |
| SSH port | `2222` | 1024–65535. Anything not used by another service. |
| Platform | `dokploy` | `dokploy`, `coolify` or `none` |
| Runtime | `docker` | `docker`, `podman` or `none`. Dokploy and Coolify need `docker`. |
| Your IP (optional) | `203.0.113.7` | Only if it is static. It limits SSH to that address. |

## Step 1: Create an SSH key on your computer

Skip this step if you already have a key you want to use.

```bash
ssh-keygen -t ed25519 -C "vps-admin" -f ~/.ssh/vps_admin
```

You get two files. `~/.ssh/vps_admin` is the **private** key, which never
leaves your computer. `~/.ssh/vps_admin.pub` is the **public** key, which goes
to the server. The script refuses a private key if you pass one by mistake.

## Step 2: Create the VPS

In your provider's panel, create the server with Ubuntu 24.04. If the
provider offers to add an SSH key at creation, add `vps_admin.pub`. That gives
you key-based root login straight away.

Note the server's public IP. This guide calls it `SERVER_IP`.

## Step 3: Open the new SSH port in the provider's cloud firewall

**This is the most common way to lock yourself out.** Hetzner, AWS, GCP,
Oracle, DigitalOcean and others can have a firewall *outside* the server
("Firewalls", "Security groups" or "Security lists"). If one is attached,
allow these:

- TCP **22**, for now, so you can log in to run the script
- TCP **your new SSH port** (for example 2222)
- TCP **80** and **443**, plus UDP **443** if you want HTTP/3

If no cloud firewall is attached, skip this step. The script sets up the
firewall on the server itself.

## Step 4: Build the single-file script

On your computer, in this repository:

```bash
cd vps-setup
./build.sh
```

This writes `dist/vps-setup.sh`, one file that contains all the modules.

## Step 5: Copy the script and your public key to the server

```bash
scp dist/vps-setup.sh ~/.ssh/vps_admin.pub root@SERVER_IP:/root/
```

If your provider gives you a sudo user instead of root, copy to that user's
home instead:

```bash
scp dist/vps-setup.sh ~/.ssh/vps_admin.pub ubuntu@SERVER_IP:~/
```

## Step 6: Log in and do a dry run

```bash
ssh root@SERVER_IP
```

Start with `--list` to see which modules will run with your flags:

```bash
./vps-setup.sh --platform dokploy --list
```

Then do a dry run. It runs every preflight check and prints the planned
changes **without changing anything**:

```bash
./vps-setup.sh --ssh-key /root/vps_admin.pub --user deployadmin --ssh-port 2222 --platform dokploy --dry-run
```

Fix anything it complains about before going further. For example, an LXC
container VPS has to add `--skip audit`, and a port 80 that is already in use
blocks the platform install.

**If you are logged in as a sudo user and not as root,** run the script with
`sudo --preserve-env=SSH_CONNECTION ./vps-setup.sh …`. Plain `sudo` drops that
variable. The script uses it to whitelist your IP in fail2ban and to close
the old SSH port cleanly.

## Step 7: Run it for real

Use a stable connection, and expect 5–15 minutes.

```bash
./vps-setup.sh --ssh-key /root/vps_admin.pub --user deployadmin --ssh-port 2222 --platform dokploy
```

Some common variants:

```bash
# Coolify instead of Dokploy
./vps-setup.sh --ssh-key /root/vps_admin.pub --platform coolify
```

```bash
# Plain hardened Docker host, no PaaS
./vps-setup.sh --ssh-key /root/vps_admin.pub --platform none
```

```bash
# SSH only from your static IP, plus CrowdSec
./vps-setup.sh --ssh-key /root/vps_admin.pub --allowed-ssh-ip 203.0.113.7 --with crowdsec
```

What happens, and where it may ask you something:

1. **Summary and a 10-second countdown.** Press Ctrl+C to cancel.
2. **Preflight** checks every module. If one fails, nothing has been changed
   yet.
3. **Modules run in order.** SSH moves to the new port at this point.
   **Your current session stays connected.** Do not close it.
4. **The installer prompt.** The script downloads the Dokploy or Coolify
   installer, shows its SHA-256 hash, and asks you to type `EXECUTE`. You can
   read the installer first in another terminal with `less /root/dokploy-installer.*.sh`.
   The hash is saved to `/root/installer-hashes.txt` so you can pin it next
   time.
5. **The firewall prompt,** only when UFW is already active, such as on a
   re-run. Choose `keep`, `reset` or `abort`. `keep` is the safe default.
6. **The AIDE baseline** runs last and can take several minutes.
7. **Verification:** a list of ✅ and ❌ results, then a pointer to
   `/root/VPS_SETUP_NOTES.txt`.

To run it unattended, add `--yes`. It accepts defaults and runs the installers
without the `EXECUTE` prompt. Do that only once you have pinned the installer
hashes (see Step 12).

## Step 8: Test the new login **before closing the old session**

Open a **new terminal** on your computer:

```bash
ssh -i ~/.ssh/vps_admin -p 2222 deployadmin@SERVER_IP
```

Once logged in, check sudo:

```bash
sudo whoami
```

It should print `root` without asking for a password.

If both work, you can close the original root session.

If the new login fails, stay in the old session and see
[Troubleshooting](#troubleshooting).

Add a shortcut to `~/.ssh/config` on your computer so you don't have to type
the options each time:

```sshconfig
Host myvps
    HostName SERVER_IP
    User deployadmin
    Port 2222
    IdentityFile ~/.ssh/vps_admin
    IdentitiesOnly yes
```

After that, `ssh myvps` is enough.

Finally, remove port **22** from the cloud firewall if you opened it in Step 3.

## Step 9: Reboot if asked

If the script ends with "Reboot required", reboot from your new session:

```bash
sudo reboot
```

Wait a minute and `ssh myvps` again. This confirms that SSH, the firewall and
your platform all come back after a restart, which is worth knowing now and
not during an incident.

## Step 10: Open the platform panel through an SSH tunnel

The panel ports are blocked from the internet. You reach them through SSH.

### Dokploy

```bash
ssh -L 3000:localhost:3000 myvps
```

Leave that running, then open <http://localhost:3000> in your browser.
**Create the admin account right away.** The first visitor to the setup
screen becomes the owner.

### Coolify

Coolify uses three ports:

```bash
ssh -L 8000:localhost:8000 -L 6001:localhost:6001 -L 6002:localhost:6002 myvps
```

Open <http://localhost:8000> and register the admin account right away.

Then make one required change. Go to **Servers → localhost**, set **Port** to
your SSH port (for example `2222`), and click **Validate**. Coolify manages
its own host over SSH and assumes port 22. The script allows that root login
key-only, and only from Docker's internal network ranges.

## Step 11: Put the panel on a domain with HTTPS (recommended)

Tunnelling works, but a proper domain is easier to use day to day:

1. Create a DNS `A` record, for example `panel.example.com` pointing to
   `SERVER_IP`.
2. Set it as the panel domain:
   - **Dokploy:** Settings → Server domain. Enter the domain and enable
     HTTPS (Let's Encrypt).
   - **Coolify:** Settings → Instance domain, entered as
     `https://panel.example.com`.
3. The panel is now served by the platform's proxy on 443. The raw panel
   ports stay blocked.

Turn on two-factor authentication in the panel while you are there.

## Step 12: Pin the installer hashes for future runs

After you have reviewed an installer once, record its hash so that later
runs check it automatically. Look up the saved value:

```bash
sudo cat /root/installer-hashes.txt
```

Then pass it to the script on future runs:

```bash
sudo DOKPLOY_EXPECTED_HASH=<hash> ./vps-setup.sh --ssh-key … --yes
```

You can also put it in a config file (see `config.example.env`). If the
installer changes upstream, the run stops with a hash mismatch, and you
review the new version before trusting it.

## Choosing components

Everything is on by default except CrowdSec. Some common adjustments:

| You want | Use |
|---|---|
| No integrity monitoring (saves time and disk I/O) | `--skip aide` |
| An LXC/OpenVZ "VPS" (auditd cannot run there) | `--skip audit` |
| To keep root's password usable for the provider console | `--keep-root-password` |
| Extra protection from a shared IP blocklist | `--with crowdsec` |
| To re-apply only the firewall later | `--only firewall,docker-firewall --ufw-mode keep` |
| A public container port beyond 80/443 | `PUBLIC_CONTAINER_PORTS="80 443 8443"` in a config file |
| Images that need `sudo` or setuid inside the container | `DOCKER_NO_NEW_PRIVILEGES=false` |
| Containers without Docker (rootless) | `--runtime podman` |
| No containers at all | `--runtime none` |
| Unattended kernel reboots | `AUTO_REBOOT=true` and `AUTO_REBOOT_TIME=04:00` |

Instead of a long command line, keep your settings in a file:

```bash
cp config.example.env my-server.env    # edit it
scp dist/vps-setup.sh my-server.env ~/.ssh/vps_admin.pub root@SERVER_IP:/root/
```

On the server, protect the file and pass it in:

```bash
chmod 600 /root/my-server.env
```

```bash
./vps-setup.sh --config /root/my-server.env
```

## Without Docker: Podman or no containers

Dokploy and Coolify are built on Docker, so they need it. If you don't want
a PaaS, you have two other options.

### Rootless Podman

Rootless Podman needs Ubuntu 24.04+ or Debian 13+. Replace Step 7's command with:

```bash
./vps-setup.sh --ssh-key /root/vps_admin.pub --runtime podman
```

The platform defaults to `none`. Compared with Docker:

- **No root daemon.** Containers run under your admin user, so a container
  escape lands in an unprivileged account. With Docker, the `docker` group is
  root-equivalent.
- **The firewall just works.** Published ports are held by a user-space
  listener, so ordinary `ufw allow` rules decide what is reachable. You do not
  need the DOCKER-USER workaround.
- **Containers are systemd services.** You write a small unit file and
  systemd starts it at boot, restarts it and logs to the journal.
- **No IP forwarding.** The host is not turned into a router.

Run your first service as the admin user, without sudo. Create
`~/.config/containers/systemd/web.container`:

```ini
[Container]
Image=docker.io/library/caddy:2
PublishPort=80:80
PublishPort=443:443
Label=io.containers.autoupdate=registry

[Install]
WantedBy=default.target
```

Then load and start it:

```bash
systemctl --user daemon-reload
```

```bash
systemctl --user start web
```

Check its status and logs:

```bash
systemctl --user status web
```

```bash
journalctl --user -u web -f
```

It starts at boot even when nobody is logged in, because the script enables
"linger" for the admin user. Containers with the `autoupdate` label are
updated weekly by `podman-auto-update.timer`.

Things to know:

- **Never run `sudo podman run -p …`.** Rootful Podman publishes ports the
  way Docker does, bypassing UFW.
- **Opening an extra port** is ordinary UFW:
  ```bash
  sudo ufw allow 8443/tcp
  ```
- **Binding 80/443.** Rootless containers can bind 80/443 because the script
  sets `net.ipv4.ip_unprivileged_port_start=80`. That applies to every local
  user. Set `PODMAN_UNPRIVILEGED_PORT_START=1024` if you'd rather put the
  proxy elsewhere.
- **Compose files.** If you prefer them, install `podman-compose`. Quadlet is
  the better fit for services that should survive reboots.

### No containers

```bash
./vps-setup.sh --ssh-key /root/vps_admin.pub --runtime none
```

This gives you the hardened base on its own: SSH, firewall, fail2ban,
sysctls, updates, auditd, AppArmor and AIDE. Use it for a database server,
a VPN endpoint, or anything installed from apt.

## Living with the server

**Re-running is safe.** Files are only rewritten when their content changes.
Docker and sshd restart only when their configuration changed. An installed
platform is detected and not reinstalled.

**Opening an extra port to a container.** Use the port inside the container,
which is the right-hand side of `-p 5433:5432`:

```bash
sudo ufw route allow proto tcp to any port 5432
```

**Checking on things:**

```bash
sudo cat /root/VPS_SETUP_NOTES.txt          # what was done, how to roll back
sudo ufw status verbose                     # firewall
sudo iptables -S DOCKER-USER                # container port filter
sudo fail2ban-client status sshd            # bans
sudo ausearch -k identity -ts recent        # user/group changes
sudo aide --check                           # integrity check, on demand
```

**After intended system changes** (new packages, config edits), refresh the
AIDE baseline so the daily report stays meaningful:

```bash
sudo aide --update && sudo mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db
```

**Monthly maintenance.** Security updates install themselves every day, but
the rest does not: non-security updates, CrowdSec, Docker, the platform, and
the reboot that loads a new kernel. Once a month, at a quiet hour:

1. Take a snapshot of the server in your provider's console. This is your
   only full rollback.
2. Read the release notes of your platform
   ([Coolify](https://github.com/coollabsio/coolify/releases),
   [Dokploy](https://github.com/Dokploy/dokploy/releases)), and check that it
   supports the Docker version you are about to get.
3. See what is pending:
   ```bash
   sudo ./vps-setup.sh maintain --dry-run
   ```
4. Run the full routine:
   ```bash
   sudo ./vps-setup.sh maintain --platform-upgrade --docker
   ```
   It backs up the panel, upgrades the OS, then the platform, then Docker,
   checks that every container came back and the hardening still holds,
   refreshes the AIDE baseline and offers a reboot. Leave out
   `--platform-upgrade` or `--docker` to skip those parts.
5. Copy the panel backup it printed (`/root/vps-maintain-*/`) off the server.

Use the `vps-setup.sh` you built from the **current** sources. If you pinned
installer hashes (Step 12) and the platform has released a new installer,
the upgrade stops with a hash mismatch. Review the new installer, then update
the hash in your config.

If you use Coolify, turn off its own Auto Update (Settings), so it is only
upgraded by this routine, after a snapshot.

## Troubleshooting

### The new SSH login is refused or times out

From the session that is still open:

- Check that sshd is on the new port:
  ```bash
  sudo ss -tlnp | grep sshd
  ```
- Check that UFW allows the port:
  ```bash
  sudo ufw status
  ```
- Check the provider's cloud firewall (Step 3).
- "Permission denied (publickey)" means the key is wrong. Check that you are
  using `-i ~/.ssh/vps_admin` and the right user. On the server, check the
  installed key:
  ```bash
  sudo cat /home/deployadmin/.ssh/authorized_keys
  ```

### Locked out completely

Use the provider's web console, log in as root, and run:

```bash
rm /etc/ssh/sshd_config.d/00-hardening.conf /etc/systemd/system/ssh.socket.d/port.conf
```

```bash
systemctl daemon-reload && systemctl restart ssh && ufw disable
```

This restores plain sshd on port 22 with no firewall. Fix the cause, then
re-run the script. If root's password is locked and the console needs one,
most providers can reset it from their panel. That situation is what
`--keep-root-password` is for.

### Banned by fail2ban

This can happen after a different IP or several failed attempts. From the
console:

```bash
sudo fail2ban-client set sshd unbanip YOUR_IP
```

### The script stopped with ❌ FAILED

The message names the failing line. The full log is in
`/root/vps-setup-backup-*/setup.log`. Fix the cause and re-run. Modules that
already ran are applied again, but they only change what differs.

### Verification shows ❌ items

The server works, but it is not in the intended state. The labels point at
what to look at. A common example is "dokploy swarm service running" failing
while the service is still starting. Wait a minute and run the checks again:

```bash
sudo ./vps-setup.sh --ssh-key … --only platform --yes
```

### A container port I published is unreachable

That is the default-deny working. Allow it explicitly (see "Opening an extra
port to a container"), or serve it through the platform's proxy on 443.

## Testing changes to the scripts

On your computer, with Docker running:

```bash
tests/run.sh
```

```bash
tests/run.sh 22.04
```

This runs shellcheck and 64 smoke tests against real sshd, ufw/iptables,
visudo and the auditd syscall tables. It cannot cover reboots, systemd
service restarts, or the platform installers. Test those on a throwaway VPS
before you rely on a change.
