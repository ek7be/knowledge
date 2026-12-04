# Changelog

## 4.0.0 — modular rewrite

Split into `lib/`, `modules/`, `platforms/`; component selection
(`--only/--skip/--with`, `--platform dokploy|coolify|none`); preflight of all
modules before any change; `--dry-run`, `--yes`, `--config`; verification of
effective state. Fixes every issue listed in README.md → "Audit of v3".

### 4.0.0, continued

`--runtime docker|podman|none`. Rootless Podman module (subuids, linger,
Quadlet, auto-update timer). `ip_forward` is enabled only for Docker. Audit
and AIDE cover Podman paths.

## 3.7.0 and earlier (from the v3 script header)

```text
v3.7.0 Verified Security Fixes:
- CRITICAL: Phase 19 no longer always fails. 'test -O' compares against the
  EFFECTIVE uid, which is root, so a correctly user-owned authorized_keys
  always reported FALSE - the script exited non-zero on a healthy server and
  wrote "NOT verified ready" into the notes.
- CRITICAL: Docker-published ports are now default-deny. The old DOCKER-USER
  integration only jumped to ufw-user-forward, so every container port that
  was not explicitly denied (databases, caches, admin UIs) was reachable
  from the internet, because Docker bypasses UFW's INPUT chain. Now only
  published 80/443 pass; everything else arriving externally is dropped, and
  container-to-container/outbound traffic is untouched.
- CRITICAL: Dokploy port 3000 is now blocked BEFORE the installer runs, not
  after. Previously the admin panel was internet-reachable for the whole
  install window with its initial credentials.
- Port 3000 deny uses --ctorigdstport semantics, so a container mapping
  443 -> 8443 is still correctly identified by its published port.
- SSH: Ubuntu 24.04 docs confirm accept_ra=1 is ignored once forwarding is on,
  so forcing accept_ra=0 could strip IPv6 after reboot on a SLAAC VPS. Removed.
- Audit: removed '-e 2' (auditctl(8): config then only changeable by reboot).
- Audit: the docker.sock '-w' watch never fired (connect() is not a watched
  operation on an inode). Replaced with execve rules on the client binaries.
- Audit: the unscoped open/openat -F exit= rules evaluated every syscall on
  the host and could flood the audit queue. Now path-scoped.
- AppArmor: stop writing a hand-rolled docker-default over Docker's own
  built-in profile (docker-ce ships no /etc/apparmor.d files).
- AIDE: exclude volatile paths (Docker storage, logs, caches) so daily checks
  report signal instead of guaranteed noise. Exclusion prefix corrected to
  '!/path' - '!=/path' is a parse error that --config-check exits 0 on.
- AIDE config now validated on output, since --config-check returns 0 on error.
- Fail2Ban: ignoreip now includes the operator's IP, preventing a self-ban
  lockout that could otherwise require paid console access.
- unattended-upgrades: added the Docker repository origin, which was silently
  never updated, and enabled/verified the real scheduler timer.
- Phase 6 is now idempotent AND migrates an older DOCKER-USER block instead of
  duplicating or skipping it; verifies the live ruleset and restores the
  backup if the reload fails.

v3.6.0 SSH Survives openssh-server Upgrades:
- CRITICAL: ssh.socket is now masked (not just disabled) - masked units
  cannot be re-enabled by openssh-server package maintainer scripts
- Field report: an unattended openssh upgrade stopped ssh.service and it
  never restarted - SSH dead for months (Connection refused) while
  Dokploy kept serving traffic
- Added: systemd socket drop-in listening on $SSH_PORT (defense-in-depth:
  if socket activation ever returns, it uses the configured port)
- Fixed: error-restore path unmasks ssh.socket before re-enabling it

v3.5.0 Automatic Dokploy Port Security:
- NEW: Automatic blocking of Dokploy port 3000 after installation
- Added: UFW route rules to properly block Docker-published ports
- Added: Clear instructions for SSH tunnel access
- Added: Guidance for reverse proxy setup
- Ensures: Dokploy admin panel not exposed to internet by default
- Security: Prevents unauthorized access to Dokploy dashboard

v3.4.5 Systemd Socket Activation Fix:
- FIXED: SSH port changes now work on Ubuntu 24.04 with systemd socket activation
- Added: Detection and disabling of ssh.socket that overrides sshd_config port
- Added: Proper service name detection (ssh.service vs sshd.service)
- Added: Enhanced debugging output when port verification fails
- Added: Socket state backup for safe restoration on errors
- Ensures: SSH listens on configured port, not default port 22

v3.4.4 Passwordless Sudo Configuration:
- FIXED: Admin user can now use sudo without password prompt
- Added: Automatic passwordless sudo configuration for admin user
- Added: Sudoers file validation to prevent lockout
- Added: Re-run safety (checks if already configured)
- Idempotent: Works on fresh installs and existing user setups
- Required: Passwordless sudo is essential for Docker/Dokploy management

v3.4.3 Critical SSH Configuration Fix:
- FIXED: Include directive detection now handles commented directives
- FIXED: Removes all existing Include directives before adding new one
- Added: Verification after Include directive insertion
- Added: Post-restart verification that SSH is listening on correct port
- Enhanced: Better error messages and troubleshooting guidance
- Ensures: SSH port changes work reliably on Ubuntu 24.04 (Noble Numbat)

v3.4.2 Critical Bug Fix:
- FIXED: SSH port changes not applied (Include directive missing)
- Added: Automatic Include directive insertion in main sshd_config
- Added: Conflict resolution (comments out existing Port directives)
- Ensures: Drop-in configs in /etc/ssh/sshd_config.d/ are properly loaded

v3.4.1 User Experience & Security:
- Added: Optional hash preservation prompt after Dokploy installation
- Added: Saved hash file with usage instructions (/root/dokploy-installer-hash.txt)
- Improved: First-run manual review, future-run automatic verification

v3.4 Idempotency & Operational Safety:
- Added: UFW re-run protection with user prompt (prevents rule loss)
- Enhanced: UFW Docker integration with strict corruption detection
- Added: SSH hardening file validation (duplicate directive checking)
- Fixed: Operational risk of wiping custom firewall rules on re-run
- Added: Audit rules for Docker socket monitoring (docker group = root)
- Added: Comprehensive auditd rules for security-critical paths
- Fixed: CrowdSec installer 'return' outside function bug

v3.3 Security Improvements (Security Audit Response):
- CRITICAL: Added installer hash verification with manual confirmation
- CRITICAL: Fixed AIDE auto-update trust issue (manual review required)
- CRITICAL: Fixed UFW Docker rules duplication on re-run
- Added: SSH hardening (PermitEmptyPasswords, UseDNS, MaxStartups)
- Added: AllowTcpForwarding local (was 'no', broke tunnels)
- Fixed: SSH key validation using ssh-keygen (was grep)
- Fixed: Home directory resolution using getent (was eval)
- Enhanced: Docker group security warning (root-equivalent access)

v3.2.1 Bug Fixes (Community Review):
- Fixed: BSD stat command → Linux stat -c%s
- Fixed: AIDE weekly update permissions (600, root:root)
- Fixed: AppArmor wildcard enforcement (Docker profile only)
- Added: Timezone validation before setting
- Added: Syslog fallback for AIDE alerts
- Added: Documentation for sudo password requirement
- Added: Documentation for docker group logout

v3.2 Security Improvements:
- AIDE: Proper database setup with backups
- AIDE: Automated daily checks and weekly updates
- AIDE: Secure permissions and log rotation

v3.1 Security Improvements:
- SSH: Drop-in config (preserves Include directives)
- Docker: no-new-privileges enabled
- UFW: Interface-agnostic DOCKER-USER integration
- Installers: Download-inspect-execute pattern
```
