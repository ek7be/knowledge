#!/usr/bin/env bash
set -euo pipefail

#############################################
# Secure Dokploy VPS Setup - Version 3.7.0
# Critical Security Fixes & Enhanced Features
#
# v3.7.0 Verified Security Fixes:
# - CRITICAL: Phase 19 no longer always fails. 'test -O' compares against the
#   EFFECTIVE uid, which is root, so a correctly user-owned authorized_keys
#   always reported FALSE - the script exited non-zero on a healthy server and
#   wrote "NOT verified ready" into the notes.
# - CRITICAL: Docker-published ports are now default-deny. The old DOCKER-USER
#   integration only jumped to ufw-user-forward, so every container port that
#   was not explicitly denied (databases, caches, admin UIs) was reachable
#   from the internet, because Docker bypasses UFW's INPUT chain. Now only
#   published 80/443 pass; everything else arriving externally is dropped, and
#   container-to-container/outbound traffic is untouched.
# - CRITICAL: Dokploy port 3000 is now blocked BEFORE the installer runs, not
#   after. Previously the admin panel was internet-reachable for the whole
#   install window with its initial credentials.
# - Port 3000 deny uses --ctorigdstport semantics, so a container mapping
#   443 -> 8443 is still correctly identified by its published port.
# - SSH: Ubuntu 24.04 docs confirm accept_ra=1 is ignored once forwarding is on,
#   so forcing accept_ra=0 could strip IPv6 after reboot on a SLAAC VPS. Removed.
# - Audit: removed '-e 2' (auditctl(8): config then only changeable by reboot).
# - Audit: the docker.sock '-w' watch never fired (connect() is not a watched
#   operation on an inode). Replaced with execve rules on the client binaries.
# - Audit: the unscoped open/openat -F exit= rules evaluated every syscall on
#   the host and could flood the audit queue. Now path-scoped.
# - AppArmor: stop writing a hand-rolled docker-default over Docker's own
#   built-in profile (docker-ce ships no /etc/apparmor.d files).
# - AIDE: exclude volatile paths (Docker storage, logs, caches) so daily checks
#   report signal instead of guaranteed noise. Exclusion prefix corrected to
#   '!/path' - '!=/path' is a parse error that --config-check exits 0 on.
# - AIDE config now validated on output, since --config-check returns 0 on error.
# - Fail2Ban: ignoreip now includes the operator's IP, preventing a self-ban
#   lockout that could otherwise require paid console access.
# - unattended-upgrades: added the Docker repository origin, which was silently
#   never updated, and enabled/verified the real scheduler timer.
# - Phase 6 is now idempotent AND migrates an older DOCKER-USER block instead of
#   duplicating or skipping it; verifies the live ruleset and restores the
#   backup if the reload fails.
#
# v3.6.0 SSH Survives openssh-server Upgrades:
# - CRITICAL: ssh.socket is now masked (not just disabled) - masked units
#   cannot be re-enabled by openssh-server package maintainer scripts
# - Field report: an unattended openssh upgrade stopped ssh.service and it
#   never restarted - SSH dead for months (Connection refused) while
#   Dokploy kept serving traffic
# - Added: systemd socket drop-in listening on $SSH_PORT (defense-in-depth:
#   if socket activation ever returns, it uses the configured port)
# - Fixed: error-restore path unmasks ssh.socket before re-enabling it
#
# v3.5.0 Automatic Dokploy Port Security:
# - NEW: Automatic blocking of Dokploy port 3000 after installation
# - Added: UFW route rules to properly block Docker-published ports
# - Added: Clear instructions for SSH tunnel access
# - Added: Guidance for reverse proxy setup
# - Ensures: Dokploy admin panel not exposed to internet by default
# - Security: Prevents unauthorized access to Dokploy dashboard
#
# v3.4.5 Systemd Socket Activation Fix:
# - FIXED: SSH port changes now work on Ubuntu 24.04 with systemd socket activation
# - Added: Detection and disabling of ssh.socket that overrides sshd_config port
# - Added: Proper service name detection (ssh.service vs sshd.service)
# - Added: Enhanced debugging output when port verification fails
# - Added: Socket state backup for safe restoration on errors
# - Ensures: SSH listens on configured port, not default port 22
#
# v3.4.4 Passwordless Sudo Configuration:
# - FIXED: Admin user can now use sudo without password prompt
# - Added: Automatic passwordless sudo configuration for admin user
# - Added: Sudoers file validation to prevent lockout
# - Added: Re-run safety (checks if already configured)
# - Idempotent: Works on fresh installs and existing user setups
# - Required: Passwordless sudo is essential for Docker/Dokploy management
#
# v3.4.3 Critical SSH Configuration Fix:
# - FIXED: Include directive detection now handles commented directives
# - FIXED: Removes all existing Include directives before adding new one
# - Added: Verification after Include directive insertion
# - Added: Post-restart verification that SSH is listening on correct port
# - Enhanced: Better error messages and troubleshooting guidance
# - Ensures: SSH port changes work reliably on Ubuntu 24.04 (Noble Numbat)
#
# v3.4.2 Critical Bug Fix:
# - FIXED: SSH port changes not applied (Include directive missing)
# - Added: Automatic Include directive insertion in main sshd_config
# - Added: Conflict resolution (comments out existing Port directives)
# - Ensures: Drop-in configs in /etc/ssh/sshd_config.d/ are properly loaded
#
# v3.4.1 User Experience & Security:
# - Added: Optional hash preservation prompt after Dokploy installation
# - Added: Saved hash file with usage instructions (/root/dokploy-installer-hash.txt)
# - Improved: First-run manual review, future-run automatic verification
#
# v3.4 Idempotency & Operational Safety:
# - Added: UFW re-run protection with user prompt (prevents rule loss)
# - Enhanced: UFW Docker integration with strict corruption detection
# - Added: SSH hardening file validation (duplicate directive checking)
# - Fixed: Operational risk of wiping custom firewall rules on re-run
# - Added: Audit rules for Docker socket monitoring (docker group = root)
# - Added: Comprehensive auditd rules for security-critical paths
# - Fixed: CrowdSec installer 'return' outside function bug
#
# v3.3 Security Improvements (Security Audit Response):
# - CRITICAL: Added installer hash verification with manual confirmation
# - CRITICAL: Fixed AIDE auto-update trust issue (manual review required)
# - CRITICAL: Fixed UFW Docker rules duplication on re-run
# - Added: SSH hardening (PermitEmptyPasswords, UseDNS, MaxStartups)
# - Added: AllowTcpForwarding local (was 'no', broke tunnels)
# - Fixed: SSH key validation using ssh-keygen (was grep)
# - Fixed: Home directory resolution using getent (was eval)
# - Enhanced: Docker group security warning (root-equivalent access)
#
# v3.2.1 Bug Fixes (Community Review):
# - Fixed: BSD stat command → Linux stat -c%s
# - Fixed: AIDE weekly update permissions (600, root:root)
# - Fixed: AppArmor wildcard enforcement (Docker profile only)
# - Added: Timezone validation before setting
# - Added: Syslog fallback for AIDE alerts
# - Added: Documentation for sudo password requirement
# - Added: Documentation for docker group logout
#
# v3.2 Security Improvements:
# - AIDE: Proper database setup with backups
# - AIDE: Automated daily checks and weekly updates
# - AIDE: Secure permissions and log rotation
#
# v3.1 Security Improvements:
# - SSH: Drop-in config (preserves Include directives)
# - Docker: no-new-privileges enabled
# - UFW: Interface-agnostic DOCKER-USER integration
# - Installers: Download-inspect-execute pattern
#############################################

#############################################
# Defaults (overridable)
#############################################

ADMIN_USER="${ADMIN_USER:-deployadmin}"
SSH_PORT="${SSH_PORT:-2222}"
TIMEZONE="${TIMEZONE:-UTC}"
DISABLE_ROOT="${DISABLE_ROOT:-true}"
INSTALL_CROWDSEC="${INSTALL_CROWDSEC:-false}"
ALLOWED_SSH_IP="${ALLOWED_SSH_IP:-}"
SSH_PUBLIC_KEY_PATH="${SSH_PUBLIC_KEY_PATH:-}"

# Port this session is currently connected on, captured in Phase 4 so Phase 5
# can close the temporary transition rule. Empty when not run over SSH.
PREV_SSH_PORT="${PREV_SSH_PORT:-}"

# Optional: Provide known-good installer hashes for verification
# Leave empty to require manual confirmation instead
DOKPLOY_EXPECTED_HASH="${DOKPLOY_EXPECTED_HASH:-}"
CROWDSEC_EXPECTED_HASH="${CROWDSEC_EXPECTED_HASH:-}"

#############################################
# Parse args
#############################################

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) ADMIN_USER="$2"; shift 2 ;;
    --ssh-port) SSH_PORT="$2"; shift 2 ;;
    --timezone) TIMEZONE="$2"; shift 2 ;;
    --disable-root) DISABLE_ROOT="$2"; shift 2 ;;
    --install-crowdsec) INSTALL_CROWDSEC="$2"; shift 2 ;;
    --allowed-ssh-ip) ALLOWED_SSH_IP="$2"; shift 2 ;;
    --ssh-key) SSH_PUBLIC_KEY_PATH="$2"; shift 2 ;;
    *) echo "❌ Unknown option $1"; exit 1 ;;
  esac
done

#############################################
# Input Validation
#############################################

# SSH key is mandatory
if [[ -z "$SSH_PUBLIC_KEY_PATH" ]]; then
  echo "❌ ERROR: --ssh-key parameter is REQUIRED"
  echo ""
  echo "Usage: $0 --ssh-key /path/to/id_rsa.pub [options]"
  echo ""
  echo "This prevents SSH lockout by ensuring your public key is configured"
  echo "before disabling password authentication."
  exit 1
fi

# Validate SSH key file exists
if [[ ! -f "$SSH_PUBLIC_KEY_PATH" ]]; then
  echo "❌ ERROR: SSH public key file not found: $SSH_PUBLIC_KEY_PATH"
  exit 1
fi

# Validate SSH key format (cryptographic validation)
if ! ssh-keygen -l -f "$SSH_PUBLIC_KEY_PATH" >/dev/null 2>&1; then
  echo "❌ ERROR: Invalid SSH public key format in: $SSH_PUBLIC_KEY_PATH"
  echo "Expected format: ssh-rsa AAAA... or ssh-ed25519 AAAA..."
  exit 1
fi

# Validate SSH port (1024-65535)
if ! [[ "$SSH_PORT" =~ ^[0-9]+$ ]] || [ "$SSH_PORT" -lt 1024 ] || [ "$SSH_PORT" -gt 65535 ]; then
  echo "❌ ERROR: Invalid SSH port: $SSH_PORT"
  echo "Port must be between 1024 and 65535"
  exit 1
fi

# Warn about commonly used ports
if [ "$SSH_PORT" -eq 3306 ] || [ "$SSH_PORT" -eq 5432 ] || [ "$SSH_PORT" -eq 3000 ] || [ "$SSH_PORT" -eq 8080 ]; then
  echo "⚠️  WARNING: Port $SSH_PORT is commonly used by other services"
  echo "   Consider using a port in the range 49152-65535 (dynamic/private ports)"
  echo "   Press Ctrl+C to cancel, or wait 5 seconds to continue..."
  sleep 5
fi

# Validate username format (lowercase alphanumeric with underscores/hyphens)
if ! [[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "❌ ERROR: Invalid username: $ADMIN_USER"
  echo "Username must start with lowercase letter or underscore,"
  echo "and contain only lowercase letters, numbers, underscores, and hyphens"
  exit 1
fi

# Refuse root explicitly. 'root' matches the regex above, and Phase 4 writes a
# hardcoded 'PermitRootLogin no' plus 'AllowUsers $ADMIN_USER' - so running with
# --user root produced a server with NO account that could ever log in over SSH.
if [ "$ADMIN_USER" = "root" ]; then
  echo "❌ ERROR: --user root is not supported by this script"
  echo "   Root SSH login is disabled unconditionally (PermitRootLogin no) and"
  echo "   access is restricted to 'AllowUsers $ADMIN_USER'. Choosing 'root'"
  echo "   would leave this server with no reachable login account."
  echo "   Pick a different username, e.g. --user deployadmin"
  exit 1
fi

# Validate IP address format if provided
if [[ -n "$ALLOWED_SSH_IP" ]]; then
  if ! [[ "$ALLOWED_SSH_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
    echo "❌ ERROR: Invalid IP address format: $ALLOWED_SSH_IP"
    echo "Expected format: 1.2.3.4"
    exit 1
  fi
  
  # Validate each octet is 0-255
  IFS='.' read -r -a octets <<< "$ALLOWED_SSH_IP"
  for octet in "${octets[@]}"; do
    if [ "$octet" -gt 255 ]; then
      echo "❌ ERROR: Invalid IP address: $ALLOWED_SSH_IP"
      echo "Each octet must be between 0 and 255"
      exit 1
    fi
  done
fi

# Root check
if [[ $EUID -ne 0 ]]; then
  echo "❌ ERROR: This script must be run as root"
  exit 1
fi

#############################################
# Configuration Summary
#############################################

echo "================================================"
echo "🔒 SECURE DOKPLOY VPS SETUP - VERSION 3.7.0"
echo "================================================"
echo ""
echo "Configuration Summary:"
echo "  👤 Admin User:        $ADMIN_USER"
echo "  🔌 SSH Port:          $SSH_PORT"
echo "  🌍 Timezone:          $TIMEZONE"
echo "  🔑 SSH Key:           $SSH_PUBLIC_KEY_PATH"
echo "  🚫 Disable Root:      $DISABLE_ROOT"
if [[ -n "$ALLOWED_SSH_IP" ]]; then
echo "  🌐 Allowed SSH IP:    $ALLOWED_SSH_IP"
else
echo "  🌐 Allowed SSH IP:    Any (rate limited)"
fi
echo "  🛡️  CrowdSec:          $INSTALL_CROWDSEC"
echo ""
echo "⚠️  IMPORTANT: Test SSH access in a separate terminal"
echo "    before closing your current session!"
echo ""
echo "Press Ctrl+C to cancel, or wait 10 seconds to continue..."
sleep 10

#############################################
# Create Backup Directory
#############################################

BACKUP_DIR="/root/vps-setup-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
echo "✅ Created backup directory: $BACKUP_DIR"

# Back up the UFW ruleset NOW, before Phase 5 can run 'ufw reset'.
# Phase 6 previously backed up only after.rules, and only AFTER the reset,
# so the documented "restore UFW rules" rollback could not actually work:
# user.rules / user6.rules (the real ruleset) were never saved anywhere.
echo "💾 Backing up existing UFW ruleset (if any)..."
for ufw_file in /etc/ufw/user.rules /etc/ufw/user6.rules \
                /etc/ufw/before.rules /etc/ufw/before6.rules \
                /etc/ufw/after.rules /etc/ufw/after6.rules; do
  if [ -f "$ufw_file" ]; then
    cp -a "$ufw_file" "$BACKUP_DIR/$(basename "$ufw_file").bak"
  fi
done
echo "✅ UFW ruleset backed up to: $BACKUP_DIR"

#############################################
# Phase 1: System Update
#############################################

echo ""
echo "================================================"
echo "📦 Phase 1: System Update & Package Installation"
echo "================================================"

apt update
apt full-upgrade -y
apt install -y \
  curl gnupg lsb-release ca-certificates \
  ufw fail2ban unattended-upgrades \
  apparmor apparmor-utils auditd aide \
  sudo iproute2

# 'sudo' supplies visudo, which gates the NOPASSWD sudoers file and the admin
# account. 'iproute2' supplies ss, which Phase 4 uses to confirm sshd is
# listening on the new port - if ss were missing, that check would fail and
# wrongly trigger the restore-and-exit path. Verify both are usable before
# relying on them later.
for required_cmd in visudo ss; do
  if ! command -v "$required_cmd" >/dev/null 2>&1; then
    echo "❌ ERROR: Required command '$required_cmd' is still unavailable after install."
    echo "   Re-run with: apt-get install -y sudo iproute2"
    exit 1
  fi
done
echo "✅ Load-bearing dependencies present: sudo/visudo, iproute2/ss"

# Set timezone with validation
if timedatectl list-timezones | grep -qx "$TIMEZONE"; then
  timedatectl set-timezone "$TIMEZONE"
  echo "✅ Timezone set to: $TIMEZONE"
else
  echo "⚠️  WARNING: Invalid timezone '$TIMEZONE', keeping system default"
  TIMEZONE=$(timedatectl show --property=Timezone --value)
  echo "   Using system timezone: $TIMEZONE"
fi

echo "✅ System updated and packages installed"

#############################################
# Phase 2: Create Admin User
#############################################

echo ""
echo "================================================"
echo "👤 Phase 2: Create Admin User"
echo "================================================"

if ! id "$ADMIN_USER" &>/dev/null; then
  adduser --disabled-password --gecos "" "$ADMIN_USER"
  usermod -aG sudo "$ADMIN_USER"
  echo "✅ Created user: $ADMIN_USER"
  
  # Configure passwordless sudo for admin user (required for Docker/Dokploy management)
  SUDOERS_FILE="/etc/sudoers.d/90-$ADMIN_USER-nopasswd"
  echo "$ADMIN_USER ALL=(ALL) NOPASSWD:ALL" > "$SUDOERS_FILE"
  chmod 440 "$SUDOERS_FILE"
  
  # Validate sudoers file to prevent lockout
  if visudo -c -f "$SUDOERS_FILE" &>/dev/null; then
    echo "✅ Passwordless sudo configured for $ADMIN_USER"
    echo "   (Required for Docker/Dokploy operations)"
  else
    echo "❌ ERROR: Invalid sudoers configuration"
    rm -f "$SUDOERS_FILE"
    exit 1
  fi
else
  echo "✅ User already exists: $ADMIN_USER"
  
  # Check if passwordless sudo is configured, if not, configure it
  SUDOERS_FILE="/etc/sudoers.d/90-$ADMIN_USER-nopasswd"
  if [ ! -f "$SUDOERS_FILE" ]; then
    echo "🔧 Configuring passwordless sudo for existing user..."
    echo "$ADMIN_USER ALL=(ALL) NOPASSWD:ALL" > "$SUDOERS_FILE"
    chmod 440 "$SUDOERS_FILE"
    
    if visudo -c -f "$SUDOERS_FILE" &>/dev/null; then
      echo "✅ Passwordless sudo configured for $ADMIN_USER"
      echo "   (Required for Docker/Dokploy operations)"
    else
      echo "❌ ERROR: Invalid sudoers configuration"
      rm -f "$SUDOERS_FILE"
      exit 1
    fi
  else
    echo "✅ Passwordless sudo already configured"
  fi
fi

echo ""
echo "⚠️  SECURITY WARNING: Docker Group Access"
echo "   The user will be added to the 'docker' group later in this script."
echo "   Docker group membership grants ROOT-EQUIVALENT privileges:"
echo "   - Can mount host filesystem (including /)"
echo "   - Can run privileged containers"
echo "   - Can escape to full root access"
echo "   - Bypasses sudo logging"
echo "   This is REQUIRED for Dokploy but treat this account as root-equivalent."

#############################################
# Phase 3: Configure SSH Keys for Admin User
#############################################

echo ""
echo "================================================"
echo "🔑 Phase 3: Configure SSH Keys"
echo "================================================"

# Safely resolve home directory without eval
USER_HOME=$(getent passwd "$ADMIN_USER" | cut -d: -f6)
if [[ -z "$USER_HOME" ]]; then
  echo "❌ ERROR: Could not determine home directory for $ADMIN_USER"
  exit 1
fi
USER_SSH_DIR="$USER_HOME/.ssh"

mkdir -p "$USER_SSH_DIR"
chmod 700 "$USER_SSH_DIR"

# Install the SSH public key.
# This previously used 'cat > authorized_keys', which silently DESTROYED any
# keys already present (e.g. ones added by hand, or a previous run with a
# different key file) with no backup and no warning. Append instead, skipping
# duplicates, and back up whatever was there first.
AUTH_KEYS_FILE="$USER_SSH_DIR/authorized_keys"
if [ -f "$AUTH_KEYS_FILE" ]; then
  # Back up only once, so the backup keeps the ORIGINAL contents instead of
  # being overwritten with the already-modified file on a later re-run.
  [ -f "$BACKUP_DIR/authorized_keys.bak" ] || cp -a "$AUTH_KEYS_FILE" "$BACKUP_DIR/authorized_keys.bak"
  if grep -qxFf "$SSH_PUBLIC_KEY_PATH" "$AUTH_KEYS_FILE" 2>/dev/null; then
    echo "✅ Public key already present in authorized_keys - left unchanged"
  else
    cat "$SSH_PUBLIC_KEY_PATH" >> "$AUTH_KEYS_FILE"
    echo "✅ Public key added to authorized_keys (existing keys preserved)"
  fi
else
  cat "$SSH_PUBLIC_KEY_PATH" > "$AUTH_KEYS_FILE"
  echo "✅ authorized_keys created"
fi
chmod 600 "$AUTH_KEYS_FILE"
chown -R "$ADMIN_USER:$ADMIN_USER" "$USER_SSH_DIR"

echo "✅ SSH key configured for $ADMIN_USER"
echo "   Key fingerprint: $(ssh-keygen -lf "$SSH_PUBLIC_KEY_PATH" | awk '{print $2}')"

#############################################
# Phase 4: SSH Hardening
#############################################

echo ""
echo "================================================"
echo "🔒 Phase 4: SSH Hardening"
echo "================================================"

SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_CONFIG_DIR="/etc/ssh/sshd_config.d"
SSHD_HARDENING="$SSHD_CONFIG_DIR/99-hardening.conf"

# Backup existing SSH config
cp "$SSHD_CONFIG" "$BACKUP_DIR/sshd_config.bak"
echo "✅ Backed up SSH config to: $BACKUP_DIR/sshd_config.bak"

# Check and record if socket activation is currently active (for restoration if needed)
if systemctl is-active ssh.socket &>/dev/null; then
  touch "$BACKUP_DIR/ssh.socket.was-active"
  echo "ℹ️  Detected active SSH socket activation (will be disabled for port change)"
fi

# Create drop-in directory if it doesn't exist
mkdir -p "$SSHD_CONFIG_DIR"

# Ensure main sshd_config includes drop-in directory
# Ubuntu 24.04 may have this commented out or missing entirely
echo "🔧 Ensuring Include directive is active in main SSH config..."

# Remove any existing Include directives (commented or not) to avoid duplicates
sed -i '/^#*Include \/etc\/ssh\/sshd_config\.d\/\*.conf/d' "$SSHD_CONFIG"

# Add Include directive at the very beginning (after the first line, which is usually a comment)
sed -i '1a Include /etc/ssh/sshd_config.d/*.conf' "$SSHD_CONFIG"

# Verify the Include directive was added successfully
if grep -q "^Include /etc/ssh/sshd_config.d/\*.conf" "$SSHD_CONFIG"; then
  echo "✅ Include directive added and verified"
else
  echo "❌ ERROR: Failed to add Include directive to SSH config"
  echo "   This is a critical error - SSH configuration cannot proceed"
  exit 1
fi

# Comment out any existing Port directive in main config to avoid conflicts
# This includes both commented and uncommented Port directives
if grep -q "^Port " "$SSHD_CONFIG"; then
  echo "🔧 Commenting out Port directive in main SSH config..."
  sed -i 's/^Port /#Port /' "$SSHD_CONFIG"
  
  # Verify Port directives were commented out
  if ! grep -q "^Port " "$SSHD_CONFIG"; then
    echo "✅ Conflicting Port directive disabled and verified"
  else
    echo "⚠️  WARNING: Some Port directives may not have been commented out"
    echo "   Please review $SSHD_CONFIG manually"
  fi
else
  echo "✅ No conflicting Port directive found in main config"
fi

# Create dedicated hardening configuration (safer than overwriting main config)
cat > "$SSHD_HARDENING" <<EOF
# SSH Hardening Configuration
# This file is managed by secure-dokploy-setup script
# Created: $(date)

Port $SSH_PORT
PermitRootLogin no
PasswordAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
X11Forwarding no
AllowTcpForwarding local
MaxAuthTries 3
MaxStartups 10:30:60
LoginGraceTime 20
ClientAliveInterval 300
ClientAliveCountMax 2
UseDNS no

# Modern cryptography only
Ciphers chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com
KexAlgorithms curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group-exchange-sha256
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
EOF

# Add AllowUsers directive
if [ -n "$ALLOWED_SSH_IP" ]; then
  echo "AllowUsers $ADMIN_USER@$ALLOWED_SSH_IP" >> "$SSHD_HARDENING"
  echo "✅ SSH restricted to: $ADMIN_USER@$ALLOWED_SSH_IP"
else
  echo "AllowUsers $ADMIN_USER" >> "$SSHD_HARDENING"
  echo "✅ SSH allowed for: $ADMIN_USER (from any IP)"
fi

echo "✅ Created SSH hardening config: $SSHD_HARDENING"
echo "   (Preserves main sshd_config and Include directives)"

# Verify the hardening file was created correctly (idempotency validation)
if [ ! -f "$SSHD_HARDENING" ]; then
  echo "❌ ERROR: SSH hardening file was not created successfully"
  exit 1
fi

# Check for duplicate AllowUsers directives (shouldn't happen with '>' but verify)
if [ "$(grep -c "^AllowUsers" "$SSHD_HARDENING")" -gt 1 ]; then
  echo "⚠️  WARNING: Multiple AllowUsers directives detected"
  echo "   This may indicate script was interrupted previously"
  echo "   File: $SSHD_HARDENING"
fi

# Validate SSH config before applying
echo "🔍 Validating SSH configuration..."
if sshd -t; then
  echo "✅ SSH configuration valid"
  
  # Handle systemd socket activation (Ubuntu 24.04+)
  # Socket activation can override port settings in sshd_config.
  # NOTE: disabling is NOT enough - openssh-server upgrades can re-enable
  # ssh.socket via package maintainer scripts, and a socket-activated sshd
  # ignores the Port directive. Worse, field reports show such upgrades can
  # stop ssh.service entirely and never restart it, leaving SSH dead on the
  # configured port while the system otherwise keeps running.
  # Masking makes the unit impossible to re-enable until explicitly unmasked.
  echo "🔧 Masking ssh.socket to make the configured port upgrade-proof..."
  systemctl stop ssh.socket 2>/dev/null || true
  systemctl disable ssh.socket 2>/dev/null || true
  systemctl mask ssh.socket

  # Defense-in-depth: if socket activation EVER comes back (manual re-enable,
  # future package behavior change), make it listen on the configured port
  # instead of the default 22.
  mkdir -p /etc/systemd/system/ssh.socket.d
  cat > /etc/systemd/system/ssh.socket.d/port.conf <<EOF
[Socket]
ListenStream=
ListenStream=$SSH_PORT
EOF
  systemctl daemon-reload
  echo "✅ ssh.socket stopped, disabled and masked (survives openssh-server upgrades)"
  echo "✅ Socket drop-in created: ssh.socket would listen on $SSH_PORT if ever activated"
  
  # Close the ordering lockout window: Phase 4 moves sshd to $SSH_PORT but
  # Phase 5 is where UFW opens that port. On a re-run against a host that
  # already has an active firewall, the new port was blocked while the old one
  # was closed, so the next connection had nowhere to land. Open the new port
  # (and keep the current one) BEFORE restarting, then clean up in Phase 5.
  PREV_SSH_PORT=""
  if [ -n "${SSH_CONNECTION:-}" ]; then
    PREV_SSH_PORT=$(echo "$SSH_CONNECTION" | awk '{print $4}')
  fi

  if ufw status 2>/dev/null | grep -q "Status: active"; then
    if ! ufw status | grep -qE "^${SSH_PORT}/(tcp|udp)\b"; then
      echo "🔧 UFW is active and does not yet allow $SSH_PORT - allowing it now (pre-restart)"
      # Mirror Phase 5's rule shape exactly. A blanket 'limit'/'allow' here
      # would coexist with the IP-restricted rule Phase 5 adds, silently
      # defeating --allowed-ssh-ip.
      if [ -n "$ALLOWED_SSH_IP" ]; then
        ufw allow from "$ALLOWED_SSH_IP" to any port "$SSH_PORT" proto tcp
      else
        ufw limit "$SSH_PORT"/tcp
      fi
    fi
    if [ -n "$PREV_SSH_PORT" ] && [ "$PREV_SSH_PORT" != "$SSH_PORT" ]; then
      if ! ufw status | grep -qE "^${PREV_SSH_PORT}/(tcp|udp)\b"; then
        echo "🔧 Keeping your current SSH port $PREV_SSH_PORT open during the transition"
        ufw allow "$PREV_SSH_PORT"/tcp
      fi
    fi
  fi

  # Restart SSH service (try both common service names)
  if systemctl list-unit-files | grep -q "^ssh.service"; then
    systemctl restart ssh
  elif systemctl list-unit-files | grep -q "^sshd.service"; then
    systemctl restart sshd
  else
    systemctl restart ssh  # Fallback to most common name
  fi
  echo "✅ SSH service restarted"
  
  # Wait a moment for SSH to fully start
  sleep 3
  
  # Verify SSH is actually listening on the configured port
  echo "🔍 Verifying SSH is listening on port $SSH_PORT..."
  if ss -tlnp | grep -q ":$SSH_PORT "; then
    echo "✅ SSH service confirmed listening on port $SSH_PORT"
  else
    echo "❌ ERROR: SSH is NOT listening on port $SSH_PORT!"
    echo "   Checking what ports SSH is listening on:"
    ss -tlnp | grep sshd || echo "   SSH service may not be running!"
    echo ""
    echo "🔍 Debugging information:"
    echo "   Include directive in sshd_config:"
    grep "^Include" "$SSHD_CONFIG" || echo "   (no Include directive found)"
    echo "   Port directive in hardening config:"
    grep "^Port" "$SSHD_HARDENING" || echo "   (no Port directive found)"
    echo "   Socket activation status:"
    systemctl status ssh.socket 2>/dev/null || echo "   (no ssh.socket)"
    echo ""
    echo "🔄 Attempting to restore backup configuration..."
    rm -f "$SSHD_HARDENING"
    cp "$BACKUP_DIR/sshd_config.bak" "$SSHD_CONFIG"
    
    # Re-enable socket if it was previously enabled (unmask first - the
    # main code path masks ssh.socket, and enable fails on masked units)
    if [ -f "$BACKUP_DIR/ssh.socket.was-active" ]; then
      systemctl unmask ssh.socket
      systemctl enable ssh.socket
      systemctl start ssh.socket
    else
      systemctl restart ssh
    fi
    
    echo "❌ Setup aborted - SSH config restored to original state"
    echo "   Please check /var/log/auth.log for SSH errors"
    exit 1
  fi
else
  echo "❌ SSH configuration validation failed!"
  echo "🔄 Restoring backup configuration..."
  rm -f "$SSHD_HARDENING"
  cp "$BACKUP_DIR/sshd_config.bak" "$SSHD_CONFIG"
  systemctl restart ssh
  echo "❌ Setup aborted - SSH config restored"
  exit 1
fi

# Disable root password if requested
if [ "$DISABLE_ROOT" = "true" ]; then
  passwd -l root || true
  echo "✅ Root password disabled"
fi

#############################################
# Phase 5: UFW Firewall Configuration
#############################################

echo ""
echo "================================================"
echo "🛡️  Phase 5: UFW Firewall Configuration"
echo "================================================"

# Check if UFW is already configured (re-run protection)
if ufw status | grep -q "Status: active"; then
  echo "⚠️  WARNING: UFW is already active with existing rules"
  echo "   Re-running setup will ERASE all custom firewall rules!"
  echo ""
  echo "Current UFW rules:"
  ufw status numbered | head -20
  if [ "$(ufw status numbered | wc -l)" -gt 25 ]; then
    echo "   ... (showing first 20 rules)"
  fi
  echo ""
  echo "Options:"
  echo "  1. Reset UFW (DESTRUCTIVE - erases custom rules)"
  echo "  2. Skip UFW configuration (keeps existing rules)"
  echo "  3. Abort script"
  echo ""
  read -p "Choose option [1/2/3]: " ufw_choice
  
  case "$ufw_choice" in
    1)
      echo "🔄 Resetting UFW (existing rules will be lost)..."
      ufw --force reset
      ;;
    2)
      echo "✅ Skipping UFW reset (preserving existing rules)"
      echo "   Note: Script-defined rules will be added if not present"
      ;;
    3|*)
      echo "❌ Aborted by user"
      exit 0
      ;;
  esac
else
  echo "🔧 No existing UFW configuration detected - initializing..."
  ufw --force reset
fi

# Configure UFW defaults (idempotent)
ufw default deny incoming
ufw default allow outgoing

if [ -n "$ALLOWED_SSH_IP" ]; then
  ufw allow from "$ALLOWED_SSH_IP" to any port "$SSH_PORT" proto tcp
  echo "✅ UFW: SSH allowed from $ALLOWED_SSH_IP only"
else
  ufw limit "$SSH_PORT"/tcp
  echo "✅ UFW: SSH rate-limited on port $SSH_PORT"
fi

ufw allow 80/tcp
ufw allow 443/tcp
echo "✅ UFW: HTTP/HTTPS allowed"

ufw --force enable
echo "✅ UFW firewall enabled"

# Now that the configured port is confirmed open, drop the temporary rule that
# kept the pre-change SSH port reachable (added in Phase 4 to avoid a lockout).
if [ -n "$PREV_SSH_PORT" ] && [ "$PREV_SSH_PORT" != "$SSH_PORT" ]; then
  if ufw status | grep -qE "^${PREV_SSH_PORT}/(tcp|udp)\b"; then
    ufw --force delete allow "$PREV_SSH_PORT"/tcp >/dev/null 2>&1 || true
    echo "✅ Removed temporary rule for previous SSH port $PREV_SSH_PORT"
  fi
fi

#############################################
# Phase 6: UFW/Docker Integration
#############################################

echo ""
echo "================================================"
echo "🐳 Phase 6: UFW/Docker Integration"
echo "================================================"

# Backup UFW after.rules
if [ -f /etc/ufw/after.rules ]; then
  cp /etc/ufw/after.rules "$BACKUP_DIR/after.rules.bak"
fi

# Detect the external interface (default route). Used below to scope the
# default-deny to traffic actually arriving from the internet, so that
# container-to-container and container-outbound traffic (which enters on
# br-*/docker0, never on this interface) keeps working untouched.
EXT_IF=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
if [ -z "$EXT_IF" ]; then
  EXT_IF=$(ip -4 route show to 0.0.0.0/0 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
fi

# An empty interface name would emit "-i  -m conntrack", which iptables-restore
# rejects with "Bad argument `conntrack'" - and because after.rules is loaded as
# one unit, that makes 'ufw reload' fail entirely. So refuse to write the block
# unless we resolved a real, existing interface.
DOCKER_USER_DEFAULT_DENY=false
if [ -n "$EXT_IF" ] && ip link show "$EXT_IF" >/dev/null 2>&1; then
  DOCKER_USER_DEFAULT_DENY=true
  echo "ℹ️  External interface detected: $EXT_IF"
else
  echo "⚠️  WARNING: could not determine the external network interface."
  echo "   Skipping default-deny Docker filter (a bad interface name would make"
  echo "   'ufw reload' fail entirely). Container ports will NOT be filtered by"
  echo "   default; only explicitly denied ports will be blocked."
  echo "   Fix manually with: ip -4 route show default"
fi

# Remove any previously written block so this is idempotent AND so an upgrade
# from an older block format is migrated to the current one instead of being
# skipped by the marker check below.
if grep -q "BEGIN UFW AND DOCKER" /etc/ufw/after.rules; then
  echo "ℹ️  Replacing existing UFW/Docker block in after.rules"
  sed -i '/^# BEGIN UFW AND DOCKER$/,/^# END UFW AND DOCKER$/d' /etc/ufw/after.rules
fi

# Guard against a half-written previous run: a BEGIN marker with no END marker
# means the file was truncated by an interrupt.
if grep -q "BEGIN UFW AND DOCKER" /etc/ufw/after.rules || grep -q "DOCKER-USER" /etc/ufw/after.rules; then
  echo "⚠️  WARNING: Found orphaned DOCKER-USER configuration in after.rules"
  echo "   Manual inspection recommended: /etc/ufw/after.rules"
  echo "   Refusing to append to avoid corrupting the ruleset"
  exit 1
fi

if [ "$DOCKER_USER_DEFAULT_DENY" = "true" ]; then
  cat >> /etc/ufw/after.rules <<EOF

# BEGIN UFW AND DOCKER
*filter
:DOCKER-USER - [0:0]
:ufw-user-forward - [0:0]

# Return traffic for connections already accepted. Must stay first, otherwise
# the default-deny below would drop the reply half of every live connection.
-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN

# NEW connections arriving from the internet are only permitted for ports
# published on purpose (web: 80/443). --ctorigdstport matches the port as
# published, not the container's internal port, so this still works when a
# container maps e.g. 443 -> 8443.
-A DOCKER-USER -i $EXT_IF -m conntrack --ctstate NEW -m conntrack --ctorigdstport 80 -j ACCEPT
-A DOCKER-USER -i $EXT_IF -m conntrack --ctstate NEW -m conntrack --ctorigdstport 443 -j ACCEPT

# Explicit per-port decisions added by 'ufw route ...' (e.g. deny 3000)
-A DOCKER-USER -i $EXT_IF -m conntrack --ctstate NEW -j ufw-user-forward

# Anything else arriving from the internet is not published on purpose.
# Without this, every port a container publishes (databases, caches, admin
# UIs) is reachable from the internet, because Docker's rules bypass UFW's
# INPUT chain entirely.
-A DOCKER-USER -i $EXT_IF -j DROP

# Traffic that did not arrive on the external interface (container-to-container,
# container outbound, hairpin) is left completely alone.
-A DOCKER-USER -j RETURN
COMMIT
# END UFW AND DOCKER
EOF
  echo "✅ Installed default-deny DOCKER-USER filter (allows 80/443 only)"
else
  cat >> /etc/ufw/after.rules <<'EOF'

# BEGIN UFW AND DOCKER
*filter
:DOCKER-USER - [0:0]
:ufw-user-forward - [0:0]
-A DOCKER-USER -j ufw-user-forward
-A DOCKER-USER -j RETURN
COMMIT
# END UFW AND DOCKER
EOF
  echo "✅ Added UFW/Docker integration rules (no default-deny)"
fi

# Reload and verify the rules actually landed. 'ufw reload' returns 0 even when
# after.rules fails to parse in some versions, so check the chain itself.
if ufw reload; then
  if iptables -S DOCKER-USER 2>/dev/null | grep -q "^-A DOCKER-USER"; then
    echo "✅ UFW/Docker integration configured and verified in the live ruleset"
  else
    echo "⚠️  WARNING: ufw reload reported success but DOCKER-USER has no rules."
    echo "   Check: iptables -S DOCKER-USER"
    DOCKER_USER_DEFAULT_DENY=false
  fi
else
  echo "⚠️  WARNING: 'ufw reload' failed - restoring previous after.rules"
  if [ -f "$BACKUP_DIR/after.rules.bak" ]; then
    cp -a "$BACKUP_DIR/after.rules.bak" /etc/ufw/after.rules
    ufw reload || echo "   ⚠️  Reload still failing - inspect /etc/ufw/after.rules manually"
  fi
  DOCKER_USER_DEFAULT_DENY=false
fi

if [ "$DOCKER_USER_DEFAULT_DENY" = "true" ]; then
  echo "   - NEW inbound container ports blocked unless explicitly published"
  echo "   - Published web ports (80/443) allowed"
  echo "   - Container-to-container and outbound traffic untouched"
fi
echo "   - Docker traffic routed through UFW rules first"
echo "   - Container networking handled by Docker (interface-agnostic)"
echo "   - Compatible with Traefik/Nginx reverse proxies"

#############################################
# Phase 7: Fail2Ban Configuration
#############################################

echo ""
echo "================================================"
echo "🚫 Phase 7: Fail2Ban Configuration"
echo "================================================"

# Never ban the operator's own address: with SSH key-only auth, 3 failures in
# 10 minutes is easy to hit by accident (a stale agent, an IDE reconnect loop),
# and a self-ban on a VPS can mean paying for console access to get back in.
F2B_IGNOREIP="127.0.0.1/8 ::1"
if [ -n "$ALLOWED_SSH_IP" ]; then
  F2B_IGNOREIP="$F2B_IGNOREIP $ALLOWED_SSH_IP"
elif [ -n "$PREV_SSH_PORT" ] || [ -n "${SSH_CONNECTION:-}" ]; then
  DETECTED_ADMIN_IP=$(echo "${SSH_CONNECTION:-}" | awk '{print $1}')
  if [[ "$DETECTED_ADMIN_IP" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
    F2B_IGNOREIP="$F2B_IGNOREIP $DETECTED_ADMIN_IP"
    echo "ℹ️  Excluding your current IP ($DETECTED_ADMIN_IP) from Fail2Ban bans"
  fi
fi

cat > /etc/fail2ban/jail.local <<EOF
[DEFAULT]
# Whitelist the operator so a lockout can't strand you on a remote-only VPS.
ignoreip = $F2B_IGNOREIP
banaction = nftables-multiport
banaction_allports = nftables[type=multiport]

[sshd]
enabled = true
port = $SSH_PORT
backend = systemd
maxretry = 3
bantime = 2h
findtime = 10m
EOF

if systemctl restart fail2ban; then
  sleep 2
  if fail2ban-client status sshd >/dev/null 2>&1; then
    echo "✅ Fail2Ban configured for SSH on port $SSH_PORT (jail active)"
  else
    echo "❌ ERROR: fail2ban restarted but the sshd jail is not active"
    echo "   Check: fail2ban-client status / journalctl -u fail2ban"
    exit 1
  fi
else
  echo "❌ ERROR: Failed to restart fail2ban"
  echo "   Check: journalctl -u fail2ban -n 50"
  exit 1
fi

#############################################
# Phase 8: Kernel Hardening
#############################################

echo ""
echo "================================================"
echo "🔐 Phase 8: Kernel Hardening"
echo "================================================"

cat > /etc/sysctl.d/99-hardening.conf <<EOF
# --- IPv4 network hardening ---
# 'default' variants matter as much as 'all': they set the inherited value for
# interfaces created later (Docker bridges, veth pairs, new NICs on reboot).
# Without them a freshly created interface gets the kernel default, not the
# hardened one.
net.ipv4.conf.all.rp_filter=1
net.ipv4.conf.default.rp_filter=1
net.ipv4.icmp_echo_ignore_broadcasts=1
net.ipv4.icmp_ignore_bogus_error_responses=1
net.ipv4.conf.all.accept_redirects=0
net.ipv4.conf.default.accept_redirects=0
net.ipv4.conf.all.secure_redirects=0
net.ipv4.conf.default.secure_redirects=0
net.ipv4.conf.all.send_redirects=0
net.ipv4.conf.default.send_redirects=0
net.ipv4.conf.all.accept_source_route=0
net.ipv4.conf.default.accept_source_route=0
net.ipv4.tcp_syncookies=1
net.ipv4.tcp_rfc1337=1
net.ipv4.conf.all.log_martians=1

# --- IPv6 network hardening ---
# Redirects and source routing only. 'accept_ra' is deliberately NOT disabled:
# cloud VPS IPv6 is configured via SLAAC (router advertisements), and the
# kernel ignores accept_ra=1 once forwarding is on, so forcing it off can leave
# the host with no IPv6 address after reboot. Docker manages IPv6 forwarding
# itself and only when a container needs it.
net.ipv6.conf.all.accept_redirects=0
net.ipv6.conf.default.accept_redirects=0
net.ipv6.conf.all.accept_source_route=0
net.ipv6.conf.default.accept_source_route=0

# Docker networking (REQUIRED for containers)
net.ipv4.ip_forward=1

# --- Kernel hardening ---
kernel.randomize_va_space=2
kernel.kptr_restrict=2
kernel.dmesg_restrict=1
kernel.yama.ptrace_scope=1
fs.suid_dumpable=0

# Hardlink/symlink protection (cheap, blocks several local privesc paths)
fs.protected_hardlinks=1
fs.protected_symlinks=1
fs.protected_fifos=1
fs.protected_regular=1

# Unprivileged BPF: '2' fully disables it. Sandboxed containers cannot load
# BPF programs to probe the host kernel without privileges.
kernel.unprivileged_bpf_disabled=2

# --- Swap behavior ---
vm.swappiness=10
EOF

# Apply, then confirm the values actually took. sysctl --system can silently
# skip a key the running kernel does not support.
if sysctl --system >/tmp/sysctl-apply.log 2>&1; then
  SYSCTL_OK=true
  # Spot-check the load-bearing ones.
  for key_expect in \
      "net.ipv4.ip_forward=1" \
      "net.ipv4.conf.default.accept_redirects=0" \
      "net.ipv6.conf.default.accept_redirects=0" \
      "kernel.yama.ptrace_scope=1" \
      "kernel.unprivileged_bpf_disabled=2"; do
    # Skip knobs this kernel does not expose rather than reporting a mismatch.
    key="${key_expect%%=*}"
    want="${key_expect##*=}"
    got=$(sysctl -n "$key" 2>/dev/null)
    if [ "$got" != "$want" ]; then
      echo "⚠️  WARNING: $key is '$got', expected '$want'"
      echo "   (kernel may not support it - see /tmp/sysctl-apply.log)"
      SYSCTL_OK=false
    fi
  done
  if [ "$SYSCTL_OK" = "true" ]; then
    echo "✅ Kernel hardening applied and verified (IP forwarding enabled for Docker)"
  else
    echo "⚠️  Some sysctl values differ from the intended hardening"
  fi
else
  echo "❌ ERROR: 'sysctl --system' failed - see /tmp/sysctl-apply.log"
  exit 1
fi

echo ""
echo "================================================"
echo "💾 Swap Configuration"
echo "================================================"

if [ "$(wc -l < /proc/swaps)" -le 1 ]; then
  echo "ℹ️  No swap detected, creating 2 GiB swapfile"
  if [ ! -f /swapfile ]; then
    fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
  fi
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo "✅ 2 GiB swapfile created and enabled"
else
  echo "✅ Swap already active, skipping swapfile creation"
fi

if grep -q '^/swapfile ' /etc/fstab; then
  echo "✅ /swapfile already persistent in /etc/fstab"
else
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
  echo "✅ /swapfile added to /etc/fstab (persists across reboots)"
fi

#############################################
# Phase 9: Disable Unused Filesystems
#############################################

echo ""
echo "================================================"
echo "💾 Phase 9: Disable Unused Filesystems"
echo "================================================"

cat > /etc/modprobe.d/disable-filesystems.conf <<EOF
install cramfs /bin/true
install freevxfs /bin/true
install jffs2 /bin/true
install hfs /bin/true
install hfsplus /bin/true
install squashfs /bin/true
install udf /bin/true
EOF

echo "✅ Unused filesystems disabled"

#############################################
# Phase 10: Automatic Security Updates
#############################################

echo ""
echo "================================================"
echo "🔄 Phase 10: Automatic Security Updates"
echo "================================================"

dpkg-reconfigure -f noninteractive unattended-upgrades

# unattended-upgrades defaults to 'true' only for packages from the Ubuntu
# archive. The Docker repository this script adds in Phase 11 is NOT covered,
# so unattended security patches for docker-ce / containerd would silently
# never be applied.
if [ -f /etc/apt/apt.conf.d/51unattended-upgrades-docker ]; then
  echo "✅ Automatic security updates enabled"
else
  # '#' is the comment character for apt.conf (not '//'), and ${distro_codename}
  # is left literal so apt expands it at read time.
  cat > /etc/apt/apt.conf.d/51unattended-upgrades-docker <<'EOF'
# Auto-apply security updates from the Docker repository.
# Added by secure-dokploy-setup: without this, unattended-upgrades skips
# docker-ce / containerd entirely (it only covers Ubuntu archive origins).
Unattended-Upgrade::Origins-Pattern {
        "origin=Docker,label=Docker CE";
};
EOF
  echo "✅ Automatic security updates enabled (including Docker repository)"
fi

# Confirm apt actually parsed the file rather than assuming it did.
if apt-config dump 2>/dev/null | grep -q "origin=Docker"; then
  echo "✅ Verified: unattended-upgrades now covers the Docker repository"
else
  echo "⚠️  WARNING: the Docker origin was not picked up by apt-config."
  echo "   docker-ce security updates may not apply automatically."
  echo "   Check: apt-config dump | grep -i docker"
fi

# Keep this drop-in in place across dpkg-reconfigure runs. It is outside the
# package's own file, so re-assert it rather than trusting a single write.
echo "Unattended-Upgrade::Automatic-Reboot \"false\";" > /etc/apt/apt.conf.d/52unattended-upgrades-auto-reboot
echo "Unattended-Upgrade::Remove-Unused-Kernel-Packages \"true\";" >> /etc/apt/apt.conf.d/52unattended-upgrades-auto-reboot

# unattended-upgrades on Ubuntu 24.04 ships only a .service unit (no .timer).
# The service is Type=simple and blocks in unattended-upgrade-shutdown
# --wait-for-signal, and apt-daily-upgrade.timer (shipped separately by
# unattended-upgrades' apt integration) is what actually triggers the runs.
# So: enable the service, then verify the real scheduler rather than assuming.
systemctl enable unattended-upgrades >/dev/null 2>&1 || true

UNATTENDED_SCHEDULER=""
if systemctl is-enabled unattended-upgrades.timer >/dev/null 2>&1; then
  UNATTENDED_SCHEDULER="unattended-upgrades.timer"
elif systemctl is-enabled apt-daily-upgrade.timer >/dev/null 2>&1; then
  UNATTENDED_SCHEDULER="apt-daily-upgrade.timer"
fi

if [ -n "$UNATTENDED_SCHEDULER" ]; then
  NEXT_RUN=$(systemctl list-timers "$UNATTENDED_SCHEDULER" --no-legend 2>/dev/null | awk '{print $1, $2, $3}')
  echo "   - scheduler: $UNATTENDED_SCHEDULER ${NEXT_RUN:+(next run: $NEXT_RUN)}"
else
  echo "⚠️  WARNING: no unattended-upgrades scheduler timer is enabled."
  echo "   Install/enable one, or security updates will never apply automatically:"
  echo "     systemctl enable --now apt-daily-upgrade.timer"
fi

#############################################
# Phase 11: Docker Installation
#############################################

echo ""
echo "================================================"
echo "🐳 Phase 11: Docker Installation"
echo "================================================"

install -m 0755 -d /etc/apt/keyrings

if [ ! -f /etc/apt/keyrings/docker.gpg ]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
    gpg --dearmor -o /etc/apt/keyrings/docker.gpg
fi

echo \
"deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu \
$(lsb_release -cs) stable" | \
tee /etc/apt/sources.list.d/docker.list > /dev/null

apt update
apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

usermod -aG docker "$ADMIN_USER"
echo "✅ Docker installed and user added to docker group"
echo ""
echo "🔴 CRITICAL SECURITY WARNING: Docker Group = Root-Equivalent Access"
echo "   User '$ADMIN_USER' can now:"
echo "   - Mount any host directory (including /)"
echo "   - Run privileged containers"
echo "   - Escape to full root access"
echo "   - Bypass all sudo logging"
echo "   This is REQUIRED for Dokploy but treat this account as root-equivalent."
echo ""
echo "⚠️  NOTE: $ADMIN_USER must logout and login for docker group to take effect"
echo "   Alternative: Run 'newgrp docker' to activate group without logout"

#############################################
# Phase 12: Docker Daemon Hardening
#############################################

echo ""
echo "================================================"
echo "🔒 Phase 12: Docker Daemon Hardening"
echo "================================================"

mkdir -p /etc/docker

# Backup existing daemon.json if it exists
if [ -f /etc/docker/daemon.json ]; then
  cp /etc/docker/daemon.json "$BACKUP_DIR/daemon.json.bak"
fi

cat > /etc/docker/daemon.json <<'EOF'
{
  "no-new-privileges": true,
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "5"
  },
  "iptables": true,
  "experimental": false
}
EOF

echo "✅ Docker daemon configured (Dokploy-compatible + secure settings)"
echo "   - Removed 'live-restore' (incompatible with Docker Swarm/Dokploy)"
echo "   - Removed 'icc: false' (breaks inter-container communication)"
echo "   - Removed 'ip-forward: false' (breaks internet access)"
echo "   - Removed 'userns-remap' (breaks volume permissions)"
echo "   - Increased log files to 5 (from 3)"
echo "   - Enabled 'no-new-privileges: true' (prevents privilege escalation)"

systemctl restart docker
echo "✅ Docker daemon restarted"

#############################################
# Phase 13: Audit Rules Configuration
#############################################

echo ""
echo "================================================"
echo "📊 Phase 13: Audit Rules Configuration"
echo "================================================"

# Create audit rules for security-critical paths
cat > /etc/audit/rules.d/99-security.rules <<'EOF'
# Audit rules for security monitoring
# Created by secure-dokploy-setup script

# Docker socket access (CRITICAL - docker group = root-equivalent)
#
# NOTE: a '-w /var/run/docker.sock' watch does NOT work here. Audit watches
# track inodes for r/w/x/attribute operations; a client reaching the socket
# does so via connect(), which is not a watched operation, so the rule never
# fires. Audit the docker client binaries instead, which is what actually
# generates the socket traffic.
-a always,exit -F arch=b64 -S execve -F exe=/usr/bin/docker -k docker_socket
-a always,exit -F arch=b32 -S execve -F exe=/usr/bin/docker -k docker_socket
-a always,exit -F arch=b64 -S execve -F exe=/usr/local/bin/docker -k docker_socket
-a always,exit -F arch=b64 -S execve -F exe=/usr/bin/dockerd -k docker_socket
-a always,exit -F arch=b32 -S execve -F exe=/usr/bin/dockerd -k docker_socket
# docker-compose is invoked separately from 'docker' and also owns the socket
-a always,exit -F arch=b64 -S execve -F exe=/usr/libexec/docker/cli-plugins/docker-compose -k docker_socket
# Docker API access from a non-shell program: log connections made by the
# Docker socket directory, which does get opened on connect().
-w /var/run/docker.sock/ -p wa -k docker_socket

# Docker daemon configuration changes
-w /etc/docker/daemon.json -p wa -k docker_config
-w /etc/docker/ -p wa -k docker_config

# SSH configuration changes
-w /etc/ssh/sshd_config -p wa -k ssh_config
-w /etc/ssh/sshd_config.d/ -p wa -k ssh_config

# User and group modifications
-w /etc/passwd -p wa -k identity
-w /etc/group -p wa -k identity
-w /etc/shadow -p wa -k identity
-w /etc/gshadow -p wa -k identity

# Sudoers file changes
-w /etc/sudoers -p wa -k sudoers
-w /etc/sudoers.d/ -p wa -k sudoers

# System time changes
-a always,exit -F arch=b64 -S adjtimex -S settimeofday -k time_change
-a always,exit -F arch=b32 -S adjtimex -S settimeofday -S stime -k time_change
-a always,exit -F arch=b64 -S clock_settime -k time_change
-a always,exit -F arch=b32 -S clock_settime -k time_change
-w /etc/localtime -p wa -k time_change

# Kernel module loading/unloading
-a always,exit -F arch=b64 -S init_module -S delete_module -k modules
-a always,exit -F arch=b32 -S init_module -S delete_module -k modules

# Unauthorized access attempts (failed opens).
#
# These MUST be scoped with -F dir=<path>, otherwise the kernel evaluates
# every open/openat on the host and logs the result. Unscoped, this generates
# a very high volume on any real server, which fills /var/log/audit and can
# starve the audit queue (lost records). Scoped to the files that matter, the
# same detection costs almost nothing.
-a always,exit -F arch=b64 -S open -S openat -F dir=/etc/shadow -F exit=-EACCES -k access_denied
-a always,exit -F arch=b64 -S open -S openat -F dir=/etc/shadow -F exit=-EPERM -k access_denied
-a always,exit -F arch=b64 -S open -S openat -F dir=/etc/sudoers.d/ -F exit=-EACCES -k access_denied
-a always,exit -F arch=b64 -S open -S openat -F dir=/etc/sudoers.d/ -F exit=-EPERM -k access_denied
-a always,exit -F arch=b32 -S open -S openat -F dir=/etc/shadow -F exit=-EACCES -k access_denied
-a always,exit -F arch=b32 -S open -S openat -F dir=/etc/shadow -F exit=-EPERM -k access_denied
-a always,exit -F arch=b32 -S open -S openat -F dir=/etc/sudoers.d/ -F exit=-EACCES -k access_denied
-a always,exit -F arch=b32 -S open -S openat -F dir=/etc/sudoers.d/ -F exit=-EPERM -k access_denied

# Privilege escalation surface
-a always,exit -F arch=b64 -S setuid -S setgid -S capset -k privilege_change
-a always,exit -F arch=b32 -S setuid -S setgid -S capset -k privilege_change

# NOTE: '-e 2' (immutable config) is deliberately NOT set.
# auditctl(8): once enabled, "the configuration can only be changed by
# rebooting the machine". That prevents tampering, but it also means an
# operator cannot add or correct a rule without a reboot, and a bad rule can
# only be cleared by rebooting. That operational trap outweighs the benefit on
# a single-admin VPS, so auditing stays enabled but mutable.
# To lock it down later, uncomment this (and plan for the reboot requirement):
# -e 2
EOF

chmod 640 /etc/audit/rules.d/99-security.rules

# Load audit rules
if systemctl is-active --quiet auditd; then
  # auditd is already running, reload rules
  if augenrules --load; then
    echo "✅ Audit rules loaded"
  else
    echo "❌ ERROR: augenrules --load failed"
    echo "   An invalid rule in 99-security.rules would silently disable auditing."
    echo "   Diagnose with: augenrules --load 2>&1 | tail -20"
    exit 1
  fi
else
  # Start auditd
  systemctl enable auditd
  systemctl start auditd
  sleep 2
  if systemctl is-active --quiet auditd; then
    if augenrules --load; then
      echo "✅ Auditd started with security rules"
    else
      echo "❌ ERROR: auditd started but the rules failed to load"
      echo "   Diagnose with: augenrules --load 2>&1 | tail -20"
      exit 1
    fi
  else
    echo "❌ ERROR: auditd failed to start"
    echo "   Check: systemctl status auditd / journalctl -u auditd -n 30"
    exit 1
  fi
fi

# Confirm the rules are live in the kernel, not just present on disk. A
# host with a 'never,task' rule in /etc/audit/rules.d will load the file
# successfully while auditing nothing at all.
if auditctl -l >/tmp/audit-live.log 2>&1; then
  if grep -q "docker_socket\|privilege_change\|sudoers" /tmp/audit-live.log; then
    LOADED_AUDIT_RULES=$(grep -c "^-" /tmp/audit-live.log || echo 0)
    echo "✅ Audit rules active in kernel ($LOADED_AUDIT_RULES rules loaded)"
  else
    echo "❌ ERROR: audit rules file loaded but none of our keys are live"
    echo "   A '-a never,task' rule is short-circuiting auditing. Check:"
    echo "     grep -r 'never,task' /etc/audit/rules.d/"
    exit 1
  fi
else
  echo "⚠️  WARNING: could not read live audit rules (auditctl -l failed)"
  echo "   Verify manually: sudo auditctl -l"
fi

echo "📊 Audit Rules Summary:"
echo "   - Docker client exec (docker/dockerd/compose) - CRITICAL"
echo "   - Docker configuration changes"
echo "   - SSH configuration changes"
echo "   - User/group modifications"
echo "   - Sudoers file changes"
echo "   - System time changes"
echo "   - Kernel module operations"
echo "   - Privilege change (setuid/setgid/capset)"
echo "   - Denied access to /etc/shadow and /etc/sudoers.d (path-scoped)"
echo ""
echo "💡 View audit logs:"
echo "   ausearch -k docker_socket    # Docker client execution"
echo "   ausearch -k ssh_config       # SSH configuration changes"
echo "   ausearch -k identity         # User/group changes"
echo "   ausearch -k sudoers          # Sudoers modifications"
echo "   ausearch -k privilege_change # setuid/setgid/capset"
echo "   aureport --summary           # Audit summary report"

#############################################
# Phase 14: AppArmor Configuration
#############################################

echo ""
echo "================================================"
echo "🛡️  Phase 14: AppArmor Configuration"
echo "================================================"

# Verify AppArmor is enabled
if ! aa-enabled &>/dev/null; then
  echo "⚠️  WARNING: AppArmor is not enabled in the kernel"
  echo "   Enabling AppArmor..."
  systemctl enable apparmor
  systemctl start apparmor
fi

# Check AppArmor status
if aa-enabled &>/dev/null; then
  echo "✅ AppArmor is enabled"
  
  # Docker's own AppArmor profile.
  #
  # Modern docker-ce (>= 20.10) ships NO file in /etc/apparmor.d: the
  # docker-default profile is compiled into dockerd and applied automatically.
  # (Verified against the docker-ce 29.x package contents.)
  #
  # The previous version of this script wrote its own docker-default file when
  # it did not find /etc/apparmor.d/docker - which, on every modern Docker, is
  # always. So it always replaced Docker's real confinement with a hand-rolled
  # approximation: if that profile had a gap, every container ran with weaker
  # isolation than stock Docker, which is strictly worse than Docker's own
  # maintained policy. Do not override it; verify Docker's profile is loaded.
  # 'aa-status' prints un-namespaced profiles at column 0 and container-scoped
  # ones indented, so match anywhere in the line.
  AA_DOCKER_LINE=$(aa-status 2>/dev/null | grep -E '^[[:space:]]*docker-default' | head -1)
  if [ -n "$AA_DOCKER_LINE" ]; then
    echo "✅ Docker's built-in docker-default AppArmor profile is loaded"
    # Complain mode means the profile is loaded but not enforcing anything.
    if echo "$AA_DOCKER_LINE" | grep -q "complain"; then
      echo "⚠️  WARNING: docker-default is in complain mode (not enforcing)"
      echo "   Fix with: aa-enforce /etc/apparmor.d/docker-default"
    fi
  elif [ -n "$(aa-status 2>/dev/null | grep -E '^[[:space:]]*docker-default//' | head -1)" ]; then
    echo "✅ Docker's docker-default profile is active for running containers"
  else
    echo "ℹ️  docker-default profile not currently loaded."
    echo "   It is applied automatically when the first container starts."
    echo "   Confirm afterwards with: sudo aa-status | grep docker-default"
  fi

  # Show AppArmor status
  echo "📊 AppArmor status:"
  if aa-enabled; then
    echo "   - Enabled: Yes"
  fi
  ENFORCED=$(aa-status 2>/dev/null | grep "profiles are in enforce mode" | awk '{print $1}')
  COMPLAIN=$(aa-status 2>/dev/null | grep "profiles are in complain mode" | awk '{print $1}')
  echo "   - Enforce mode: ${ENFORCED:-0} profiles"
  echo "   - Complain mode: ${COMPLAIN:-0} profiles"

else
  echo "⚠️  WARNING: AppArmor could not be enabled"
  echo "   Your kernel may not support AppArmor"
  echo "   Continuing without AppArmor protection..."
fi

#############################################
# Phase 15: File Integrity Monitoring
#############################################

echo ""
echo "================================================"
echo "📋 Phase 15: File Integrity Monitoring (AIDE)"
echo "================================================"

# Scope AIDE to the filesystem, excluding paths that change on their own.
#
# Without these excludes, every daily run reports changes to Docker's container
# storage, overlay mounts, logs and ephemeral files. On a Dokploy host that is
# effectively every run, which trains the operator to ignore the one report
# that actually matters. Noisy alarms are equivalent to no alarms.
#
# What is excluded is volatile state. /etc, /usr, /bin, /sbin, /var/spool/cron,
# systemd units and the AIDE config itself all remain monitored.
if [ ! -f /etc/aide/aide.conf.d/99-docker-noise ]; then
  mkdir -p /etc/aide/aide.conf.d
  cat > /etc/aide/aide.conf.d/99-docker-noise <<'AIDEEXCL'
# Exclude volatile paths so daily checks report only meaningful changes.
# Added by secure-dokploy-setup script.

# Docker: container layers, overlay2 diffs, image contents - all rewritten by
# every deploy, pull and restart.
!/var/lib/docker/.*

# Runtime and ephemeral state
!/var/log/.*
!/var/cache/.*
!/var/tmp/.*
!/tmp/.*
!/run/.*
!/proc/.*
!/sys/.*
!/dev/.*
!/var/lib/systemd/.*
!/var/lib/dpkg/.*
!/var/lib/apt/.*
!/var/lib/unattended-upgrades/.*
!/var/backups/.*

# AIDE's own working files
!/var/lib/aide/.*
AIDEEXCL
  chmod 644 /etc/aide/aide.conf.d/99-docker-noise

  # Validate. NOTE: 'aide --config-check' exits 0 even when it reports a parse
  # ERROR, so the exit code proves nothing - the output has to be inspected.
  # The exclusion prefix is '!/path', not '!=/path'; the latter is a parse error.
  if aide --config-check --config=/etc/aide/aide.conf 2>&1 | tee /tmp/aide-config-check.log | grep -qi "error"; then
    echo "❌ ERROR: AIDE configuration is invalid - the database would be useless"
    grep -i error /tmp/aide-config-check.log | head -5
    rm -f /etc/aide/aide.conf.d/99-docker-noise
    echo "   Removed the exclude file. Continuing with stock configuration."
  else
    echo "✅ AIDE exclude file validated"
  fi
  echo "✅ Configured AIDE excludes for volatile paths (Docker storage, logs, caches)"
else
  echo "✅ AIDE excludes already configured"
fi

echo "🔄 Initializing AIDE database (this may take several minutes)..."
if aideinit; then
  echo "✅ AIDE database initialization completed"
  
  # Move database to active location
  if [ -f /var/lib/aide/aide.db.new ]; then
    mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db
    echo "✅ AIDE database moved to active location"
    
    # Set restrictive permissions
    chmod 600 /var/lib/aide/aide.db
    chown root:root /var/lib/aide/aide.db
    echo "✅ AIDE database permissions secured"
    
    # Create backup of initial database
    cp /var/lib/aide/aide.db "$BACKUP_DIR/aide.db.initial"
    chmod 400 "$BACKUP_DIR/aide.db.initial"
    echo "✅ Initial AIDE database backed up to: $BACKUP_DIR/aide.db.initial"
    
    # Schedule daily integrity checks
    cat > /etc/cron.daily/aide-check <<'AIDECRON'
#!/bin/bash
# Daily AIDE integrity check
# Created by secure-dokploy-setup script

LOG_FILE="/var/log/aide/aide-check-$(date +\%Y\%m\%d).log"
MAIL_TO="root"

mkdir -p /var/log/aide

# Run AIDE check
if /usr/bin/aide --check > "$LOG_FILE" 2>&1; then
  echo "✅ AIDE check passed - no changes detected" | tee -a "$LOG_FILE"
else
  echo "⚠️ AIDE detected file system changes!" | tee -a "$LOG_FILE"
  echo "Check log file: $LOG_FILE" | tee -a "$LOG_FILE"
  
  # Send alert to root (requires mail setup)
  if command -v mail &> /dev/null; then
    cat "$LOG_FILE" | mail -s "⚠️ AIDE Alert: File system changes detected on $(hostname)" "$MAIL_TO"
  else
    # Fallback to syslog if mail is not configured
    logger -t aide-check -p user.warning "⚠️ AIDE detected file changes - check $LOG_FILE"
    echo "⚠️ NOTE: mail command not found - alerts sent to syslog only" | tee -a "$LOG_FILE"
  fi
fi

# Keep only last 30 days of logs
find /var/log/aide -name "aide-check-*.log" -mtime +30 -delete
AIDECRON
    
    chmod 755 /etc/cron.daily/aide-check
    echo "✅ Daily AIDE integrity checks scheduled"
    
    # Create weekly database update script (backup only, manual review required)
    cat > /etc/cron.weekly/aide-update <<'AIDEUPDATE'
#!/bin/bash
# Weekly AIDE database update preparation
# Created by secure-dokploy-setup script
# SECURITY: Does NOT auto-apply updates to prevent blessing malicious changes

BACKUP_DIR="/root/aide-backups"
NEW_DB_DIR="/root/aide-reviews"
mkdir -p "$BACKUP_DIR"
mkdir -p "$NEW_DB_DIR"

# Backup current database
if [ -f /var/lib/aide/aide.db ]; then
  cp /var/lib/aide/aide.db "$BACKUP_DIR/aide.db.$(date +\%Y\%m\%d)"
  echo "✅ AIDE database backed up"
  
  # Keep only last 4 backups (1 month)
  ls -t "$BACKUP_DIR"/aide.db.* | tail -n +5 | xargs rm -f 2>/dev/null
fi

# Generate new database for review (DO NOT auto-apply)
/usr/bin/aide --update
if [ -f /var/lib/aide/aide.db.new ]; then
  # Move to review location instead of replacing active database
  mv /var/lib/aide/aide.db.new "$NEW_DB_DIR/aide.db.new.$(date +\%Y\%m\%d)"
  chmod 600 "$NEW_DB_DIR"/aide.db.new.*
  chown root:root "$NEW_DB_DIR"/aide.db.new.*
  
  echo "⚠️  AIDE database update ready for review: $NEW_DB_DIR/aide.db.new.$(date +\%Y\%m\%d)"
  echo "   Review changes, then manually apply with:"
  echo "   sudo cp $NEW_DB_DIR/aide.db.new.$(date +\%Y\%m\%d) /var/lib/aide/aide.db"
  
  # Alert via mail if available
  if command -v mail &> /dev/null; then
    echo "AIDE database update ready for manual review at $NEW_DB_DIR/aide.db.new.$(date +\%Y\%m\%d)" | \
      mail -s "⚠️ AIDE Database Update Available on $(hostname)" root
  fi
  
  # Keep only last 2 review databases
  ls -t "$NEW_DB_DIR"/aide.db.new.* | tail -n +3 | xargs rm -f 2>/dev/null
fi
AIDEUPDATE
    
    chmod 755 /etc/cron.weekly/aide-update
    echo "✅ Weekly AIDE database updates scheduled (manual review required)"
    
    # Create log directory
    mkdir -p /var/log/aide
    chmod 700 /var/log/aide
    
    echo ""
    echo "📊 AIDE Configuration Summary:"
    echo "   - Database: /var/lib/aide/aide.db"
    echo "   - Backup: $BACKUP_DIR/aide.db.initial"
    echo "   - Daily checks: /etc/cron.daily/aide-check"
    echo "   - Weekly updates: /etc/cron.weekly/aide-update"
    echo "   - Logs: /var/log/aide/"
    
  else
    echo "⚠️  WARNING: AIDE database file not found after initialization"
    echo "   Expected: /var/lib/aide/aide.db.new"
    echo "   You may need to run: sudo aideinit manually"
  fi
else
  echo "⚠️  WARNING: AIDE initialization failed (exit code: $?)"
  echo "   File integrity monitoring may not be configured correctly"
  echo "   You can manually initialize AIDE later with: sudo aideinit"
fi

#############################################
# Phase 16: Optional CrowdSec
#############################################

if [ "$INSTALL_CROWDSEC" = "true" ]; then
  echo ""
  echo "================================================"
  echo "🛡️  Phase 16: CrowdSec Installation"
  echo "================================================"
  
  echo "⚠️  Downloading CrowdSec installer for inspection..."
  echo "   Source: https://install.crowdsec.net"
  
  CROWDSEC_INSTALLER="/tmp/crowdsec-install-$(date +%s).sh"
  
  if curl -fsSL https://install.crowdsec.net -o "$CROWDSEC_INSTALLER"; then
    echo "✅ Installer downloaded to: $CROWDSEC_INSTALLER"
    
    # Make executable
    chmod 700 "$CROWDSEC_INSTALLER"
    
    # Calculate hash
    ACTUAL_HASH=$(sha256sum "$CROWDSEC_INSTALLER" | awk '{print $1}')
    INSTALLER_SIZE=$(stat -c%s "$CROWDSEC_INSTALLER" 2>/dev/null || echo "unknown")
    
    # Show file info for transparency
    echo "📋 Installer details:"
    echo "   Size: $INSTALLER_SIZE bytes"
    echo "   SHA256: $ACTUAL_HASH"
    echo ""
    
    # Hash verification
    if [[ -n "$CROWDSEC_EXPECTED_HASH" ]]; then
      echo "🔍 Verifying installer hash..."
      if [[ "$ACTUAL_HASH" == "$CROWDSEC_EXPECTED_HASH" ]]; then
        echo "✅ Hash verified: $ACTUAL_HASH"
        echo "   Proceeding with installation..."
      else
        echo "❌ CRITICAL SECURITY ERROR: Hash mismatch!"
        echo "   Expected: $CROWDSEC_EXPECTED_HASH"
        echo "   Actual:   $ACTUAL_HASH"
        echo ""
        echo "   Aborting installation for security."
        rm -f "$CROWDSEC_INSTALLER"
        exit 1
      fi
    else
      echo "⚠️  WARNING: No expected hash provided"
      echo "   Review the installer or press Ctrl+C to cancel"
      echo "   To enable hash verification: export CROWDSEC_EXPECTED_HASH=\"$ACTUAL_HASH\""
      echo ""
      read -p "   Type 'yes' to proceed: " CONFIRM
      if [[ "$CONFIRM" != "yes" ]]; then
        echo "❌ Installation cancelled"
        rm -f "$CROWDSEC_INSTALLER"
        exit 0
      fi
    fi
    
    echo ""
    echo "⚠️  Executing CrowdSec installer in 5 seconds..."
    sleep 5
    
    # Execute the installer
    if bash "$CROWDSEC_INSTALLER"; then
      systemctl enable crowdsec
      systemctl start crowdsec
      echo "✅ CrowdSec installed and started"
      rm -f "$CROWDSEC_INSTALLER"
    else
      echo "⚠️  WARNING: CrowdSec installation failed"
      echo "   Installer preserved at: $CROWDSEC_INSTALLER"
      echo "   You can install it manually later"
    fi
  else
    echo "⚠️  WARNING: Failed to download CrowdSec installer"
    echo "   You can install it manually later"
  fi
fi

#############################################
# Phase 17: Dokploy Installation
#############################################

echo ""
echo "================================================"
echo "🚀 Phase 17: Dokploy Installation"
echo "================================================"

# Block the admin panel BEFORE installing Dokploy, not after.
#
# The previous version ran this after the installer finished, which left a
# window where the freshly-installed admin panel was reachable from the whole
# internet with its initial credentials. The deny rule has no dependency on
# Dokploy running, so applying it first simply closes that window.
#
# This does not interfere with the installer: the rule only affects NEW
# connections arriving from the internet, while the installer reaches its own
# port over loopback (the OUTPUT chain, which is unaffected). SSH tunnel
# access keeps working for the same reason.
if ufw status | grep -qiE "3000.*(DENY|REJECT)"; then
  echo "🔒 Port 3000 already blocked"
else
  echo "🔒 Blocking Dokploy admin port 3000 BEFORE installation (closes the exposure window)"
  ufw route deny proto tcp to any port 3000
  ufw reload &>/dev/null || echo "   ⚠️  'ufw reload' reported an error - verify: ufw status"
  if ufw status | grep -qiE "3000.*(DENY|REJECT)"; then
    echo "✅ Port 3000 blocked from external access (active before install)"
  else
    echo "❌ ERROR: Port 3000 deny rule is NOT in effect"
    echo "   Installing Dokploy now would expose the admin panel."
    echo "   Abort and fix, or the panel is world-reachable until you do."
    exit 1
  fi
fi

echo "⚠️  Downloading Dokploy installer for inspection..."
echo "   Source: https://dokploy.com/install.sh"

DOKPLOY_INSTALLER="/tmp/dokploy-install-$(date +%s).sh"

if curl -fsSL https://dokploy.com/install.sh -o "$DOKPLOY_INSTALLER"; then
  echo "✅ Installer downloaded to: $DOKPLOY_INSTALLER"
  
  # Make executable
  chmod 700 "$DOKPLOY_INSTALLER"
  
  # Calculate hash
  ACTUAL_HASH=$(sha256sum "$DOKPLOY_INSTALLER" | awk '{print $1}')
  INSTALLER_SIZE=$(stat -c%s "$DOKPLOY_INSTALLER" 2>/dev/null || echo "unknown")
  
  # Show file info for transparency
  echo "📋 Installer details:"
  echo "   Size: $INSTALLER_SIZE bytes"
  echo "   SHA256: $ACTUAL_HASH"
  echo ""
  
  # Hash verification
  if [[ -n "$DOKPLOY_EXPECTED_HASH" ]]; then
    echo "🔍 Verifying installer hash..."
    if [[ "$ACTUAL_HASH" == "$DOKPLOY_EXPECTED_HASH" ]]; then
      echo "✅ Hash verified: $ACTUAL_HASH"
      echo "   Proceeding with installation..."
    else
      echo "❌ CRITICAL SECURITY ERROR: Hash mismatch!"
      echo "   Expected: $DOKPLOY_EXPECTED_HASH"
      echo "   Actual:   $ACTUAL_HASH"
      echo ""
      echo "   This could indicate:"
      echo "   - Dokploy installer was updated (benign)"
      echo "   - Man-in-the-middle attack (malicious)"
      echo "   - Compromised upstream server (critical)"
      echo ""
      echo "   Aborting installation for security."
      rm -f "$DOKPLOY_INSTALLER"
      exit 1
    fi
  else
    echo "⚠️  CRITICAL SECURITY WARNING: No expected hash provided"
    echo ""
    echo "   You are about to execute REMOTE CODE AS ROOT with no verification."
    echo "   This is the #1 security risk in this script."
    echo ""
    echo "   To enable automatic hash verification in future, set:"
    echo "   export DOKPLOY_EXPECTED_HASH=\"$ACTUAL_HASH\""
    echo ""
    echo "   Review the installer with: less $DOKPLOY_INSTALLER"
    echo "   Or press Ctrl+C to cancel now"
    echo ""
    read -p "   Type 'EXECUTE' (all caps) to proceed: " CONFIRM
    if [[ "$CONFIRM" != "EXECUTE" ]]; then
      echo "❌ Installation cancelled by user"
      rm -f "$DOKPLOY_INSTALLER"
      exit 1
    fi
  fi
  
  echo ""
  echo "⚠️  Executing installer in 5 seconds... (Ctrl+C to cancel)"
  sleep 5
  
  # Execute the installer
  if bash "$DOKPLOY_INSTALLER"; then
    echo "✅ Dokploy installed successfully"
    echo ""
    
    # Offer to save hash for future verification
    if [[ -z "$DOKPLOY_EXPECTED_HASH" ]]; then
      echo "💾 Hash Preservation for Future Runs"
      echo "   Current installer hash: $ACTUAL_HASH"
      echo ""
      read -p "   Save this hash for future verification? (yes/no): " SAVE_HASH
      
      if [[ "$SAVE_HASH" =~ ^[Yy](es)?$ ]]; then
        HASH_FILE="/root/dokploy-installer-hash.txt"
        cat > "$HASH_FILE" <<HASHEOF
# Dokploy Installer Hash
# Saved: $(date)
# Source: https://dokploy.com/install.sh
#
# To use this hash for automatic verification:
#   export DOKPLOY_EXPECTED_HASH="$ACTUAL_HASH"
#   ./secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub
#
# Or inline:
#   DOKPLOY_EXPECTED_HASH="$ACTUAL_HASH" ./secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub

$ACTUAL_HASH
HASHEOF
        chmod 600 "$HASH_FILE"
        echo "✅ Hash saved to: $HASH_FILE"
        echo "   Use: export DOKPLOY_EXPECTED_HASH=\"$ACTUAL_HASH\""
      else
        echo "⚠️  Hash not saved. You can retrieve it from logs if needed."
      fi
      echo ""
    fi
    
    rm -f "$DOKPLOY_INSTALLER"
  else
    echo "❌ ERROR: Dokploy installation failed"
    echo "   Installer preserved at: $DOKPLOY_INSTALLER"
    echo "   Check the logs above for details"
    exit 1
  fi
else
  echo "❌ ERROR: Failed to download Dokploy installer"
  echo "   Check your internet connection and try again"
  exit 1
fi

#############################################
# Phase 18: Verify Dokploy Port 3000 Is Blocked
#############################################

echo ""
echo "================================================"
echo "🔒 Phase 18: Verify Dokploy Port 3000 Is Blocked"
echo "================================================"

# The deny rule is applied in Phase 17, BEFORE the installer runs, so the admin
# panel is never exposed. This phase verifies it is still in effect rather than
# applying it (re-adding it here would be a no-op at best, and re-running the
# old 'remove all rules matching 3000' loop here could delete the wrong rule).

echo "🔍 Verifying external access to port 3000 is blocked..."
if ufw status | grep -qiE "3000.*(DENY|REJECT)"; then
  echo "✅ UFW route deny rule active for port 3000"
else
  echo "❌ ERROR: the port 3000 deny rule is missing!"
  echo "   Re-apply with: ufw route deny proto tcp to any port 3000 && ufw reload"
  exit 1
fi

# The rule only helps if DOCKER-USER is actually consulted for this traffic.
# With the default-deny filter from Phase 6, any OTHER port a container
# publishes is dropped too - confirm that is genuinely active, because it is
# the control that protects ports nobody remembered to deny.
if grep -q "BEGIN UFW AND DOCKER" /etc/ufw/after.rules 2>/dev/null; then
  if iptables -S DOCKER-USER 2>/dev/null | grep -q -- "-j DROP"; then
    echo "✅ DOCKER-USER default-deny active: unpublished container ports are blocked"
    echo "   Only ports explicitly allowed (80/443 web) reach containers"
  else
    echo "⚠️  WARNING: DOCKER-USER has no DROP rule."
    echo "   Any port a container publishes may be reachable from the internet."
    echo "   Review: iptables -S DOCKER-USER"
  fi
fi

echo "ℹ️  Access the admin panel via SSH tunnel or a reverse proxy (details below)."

echo ""
echo "📋 Port 3000 Access Methods:"
echo ""
echo "Option 1: SSH Tunnel (Immediate Access)"
echo "----------------------------------------"
echo "From your local machine, run:"
echo "  ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP"
echo ""
echo "Then access Dokploy in your browser at:"
echo "  http://localhost:3000"
echo ""
echo "Option 2: Reverse Proxy with SSL (Production Setup)"
echo "----------------------------------------------------"
echo "1. Set up a domain pointing to your server"
echo "2. Configure Traefik or Nginx reverse proxy in Dokploy"
echo "3. Port 3000 remains blocked; access via https://yourdomain.com"
echo ""
echo "Option 3: Temporarily Allow Port 3000 (Not Recommended)"
echo "---------------------------------------------------------"
echo "If you need to allow port 3000 temporarily:"
echo "  sudo ufw route allow proto tcp to any port 3000"
echo "  sudo ufw reload"
echo ""
echo "To block it again after setup:"
echo "  sudo ufw route deny proto tcp to any port 3000"
echo "  sudo ufw reload"

#############################################
# Phase 19: Final Verification
#############################################

echo ""
echo "================================================"
echo "✅ Phase 19: Final Verification"
echo "================================================"
echo "Checking that every layer this script claims to configure is actually active."
echo ""

VERIFY_FAILURES=0

# verify <label> <command...>
verify() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "  ✅ $label"
  else
    echo "  ❌ $label"
    VERIFY_FAILURES=$((VERIFY_FAILURES + 1))
  fi
}

# --- SSH: assert the EFFECTIVE config, not just what we wrote ---
EFF_PORT=$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}')
EFF_PW=$(sshd -T 2>/dev/null | awk '$1=="passwordauthentication"{print $2; exit}')
EFF_ROOT=$(sshd -T 2>/dev/null | awk '$1=="permitrootlogin"{print $2; exit}')
EFF_ALLOWUSERS=$(sshd -T 2>/dev/null | awk '$1=="allowusers"{ $1=""; sub(/^ /,""); print; exit}')

verify "sshd effective port is $SSH_PORT" test "$EFF_PORT" = "$SSH_PORT"
verify "password authentication disabled" test "$EFF_PW" = "no"
verify "root SSH login disabled" test "$EFF_ROOT" = "no"
verify "AllowUsers contains $ADMIN_USER" grep -q "$ADMIN_USER" <<< "$EFF_ALLOWUSERS"
verify "sshd is listening on $SSH_PORT" ss -tln | grep -q ":$SSH_PORT "
verify "ssh.socket is masked (upgrade-proof)" bash -c '[[ "$(systemctl is-enabled ssh.socket 2>/dev/null)" == "masked" ]]'

# --- Admin account ---
AUTH_KEYS_FILE="$(getent passwd "$ADMIN_USER" | cut -d: -f6)/.ssh/authorized_keys"
verify "admin user $ADMIN_USER exists" id "$ADMIN_USER"
verify "authorized_keys exists" test -f "$AUTH_KEYS_FILE"
verify "authorized_keys mode 600" test "$(stat -c%a "$AUTH_KEYS_FILE" 2>/dev/null)" = "600"
# NOTE: 'test -O' tests ownership against the EFFECTIVE uid, which is root here,
# so it reports FALSE for a correctly user-owned file and failed every run.
# Compare the owner name instead.
AUTH_KEYS_OWNER=$(stat -c%U "$AUTH_KEYS_FILE" 2>/dev/null)
verify "authorized_keys owned by $ADMIN_USER" test "$AUTH_KEYS_OWNER" = "$ADMIN_USER"
verify "$ADMIN_USER has NOPASSWD sudo" grep -q "NOPASSWD" "/etc/sudoers.d/90-$ADMIN_USER-nopasswd"
verify "sudoers file validates" visudo -c -f "/etc/sudoers.d/90-$ADMIN_USER-nopasswd"

# --- Firewall ---
verify "ufw is active" ufw status | grep -q "Status: active"
verify "ufw default deny incoming" ufw status verbose | grep -q "Default: deny (incoming)"
verify "ufw allows SSH port $SSH_PORT" ufw status | grep -qE "^${SSH_PORT}/(tcp|udp)\b"
verify "DOCKER-USER integration present in after.rules" grep -q "BEGIN UFW AND DOCKER" /etc/ufw/after.rules
verify "DOCKER-USER chain exists in iptables" iptables -S DOCKER-USER
# NOTE: the live DOCKER-USER chain is what actually filters traffic. 'ufw status'
# renders route rules only once UFW is enabled, so read iptables for certainty.
verify "DOCKER-USER default-deny active (unpublished ports blocked)" grep -q -- "-j DROP" < <(iptables -S DOCKER-USER 2>/dev/null)
verify "Dokploy port 3000 blocked" ufw status | grep -qiE "3000.*(DENY|REJECT)"
if [ -n "$PREV_SSH_PORT" ] && [ "$PREV_SSH_PORT" != "$SSH_PORT" ]; then
  verify "previous SSH port $PREV_SSH_PORT no longer allowed" bash -c "! ufw status | grep -qE '^${PREV_SSH_PORT}/(tcp|udp)\b'"
fi

# Fail2Ban must exclude the operator, or a lockout is possible from the VPS
# console only.
if [ -f /etc/fail2ban/jail.local ]; then
  F2B_IGNORED=$(grep -iE "^[[:space:]]*ignoreip" /etc/fail2ban/jail.local | head -1 | cut -d= -f2-)
  verify "fail2ban has an ignoreip set (anti-self-ban)" test -n "$F2B_IGNORED"
fi

# --- Services ---
verify "ssh service running" systemctl is-active --quiet ssh
verify "fail2ban running" systemctl is-active --quiet fail2ban
verify "fail2ban sshd jail active" fail2ban-client status sshd
verify "apparmor running" systemctl is-active --quiet apparmor
verify "docker running" systemctl is-active --quiet docker
verify "auditd running" systemctl is-active --quiet auditd
verify "unattended-upgrades active" systemctl is-active --quiet unattended-upgrades
# Docker repository security updates need an explicit origin (added in Phase 10);
# unattended-upgrades ignores apt sources it does not recognise.
if [ -f /etc/apt/apt.conf.d/51unattended-upgrades-docker ]; then
  verify "unattended-upgrades covers Docker repo" grep -q "Docker" /etc/apt/apt.conf.d/51unattended-upgrades-docker
fi

# --- Kernel ---
verify "net.ipv4.ip_forward enabled" test "$(sysctl -n net.ipv4.ip_forward)" = "1"
verify "hardening sysctl file applied" sysctl -n net.ipv4.conf.default.accept_redirects | grep -qx 0
verify "ptrace_scope restricted" bash -c '[[ "$(sysctl -n kernel.yama.ptrace_scope 2>/dev/null || echo 1)" == "1" ]]'
verify "unprivileged BPF disabled" bash -c '[[ "$(sysctl -n kernel.unprivileged_bpf_disabled 2>/dev/null || echo 0)" == "2" ]]'

# --- Automated security updates ---
# Check the scheduler that actually triggers runs, not just the service.
if systemctl is-enabled unattended-upgrades.timer >/dev/null 2>&1 || \
   systemctl is-enabled apt-daily-upgrade.timer >/dev/null 2>&1; then
  echo "  ✅ unattended-upgrades scheduler enabled"
else
  echo "  ❌ no unattended-upgrades scheduler timer enabled"
  VERIFY_FAILURES=$((VERIFY_FAILURES + 1))
fi

# --- Filesystem integrity ---
if [ -f /etc/aide/aide.conf ] && command -v aide >/dev/null 2>&1; then
  # 'aide --config-check' exits 0 even when it prints an ERROR, so assert on
  # the output rather than the exit code.
  verify "AIDE configuration valid" bash -c '! aide --config-check 2>&1 | grep -qi "error"'
  verify "AIDE database present" test -f /var/lib/aide/aide.db
  # Docker storage must be excluded or every daily check reports noise and the
  # operator learns to ignore it.
  if [ -f /etc/aide/aide.conf.d/99-docker-noise ]; then
    verify "AIDE excludes Docker storage (signal over noise)" grep -q "var/lib/docker" /etc/aide/aide.conf.d/99-docker-noise
  else
    echo "  ❌ AIDE exclude file missing - daily checks will be pure noise"
    VERIFY_FAILURES=$((VERIFY_FAILURES + 1))
  fi
fi

# --- Audit rules are live, not merely present on disk ---
if systemctl is-active --quiet auditd; then
  verify "audit rules loaded in kernel" bash -c 'auditctl -l 2>/dev/null | grep -q "docker_socket\|privilege_change"'
  # A '-a never,task' rule short-circuits every syscall audit.
  verify "no never,task rule blocking audit" bash -c '! auditctl -l 2>/dev/null | grep -q "never,task"'
fi

# --- No unexpected systemd failures ---
FAILED_UNITS=$(systemctl --failed --no-legend --plain 2>/dev/null | wc -l)
if [ "$FAILED_UNITS" -eq 0 ]; then
  echo "  ✅ no failed systemd units"
else
  echo "  ❌ $FAILED_UNITS failed systemd unit(s):"
  systemctl --failed --no-pager --no-legend 2>/dev/null | sed 's/^/       /'
  VERIFY_FAILURES=$((VERIFY_FAILURES + 1))
fi

echo ""
if [ "$VERIFY_FAILURES" -eq 0 ]; then
  echo "✅ ALL VERIFICATION CHECKS PASSED"
  VERIFY_STATUS="PASSED"
else
  echo "❌ $VERIFY_FAILURES VERIFICATION CHECK(S) FAILED"
  echo "   Do not treat this server as ready. Review the failures above and"
  echo "   the rollback instructions in /root/SECURITY_SETUP_NOTES.txt."
  VERIFY_STATUS="FAILED ($VERIFY_FAILURES check(s))"
fi

#############################################
# Create Post-Installation Notes
#############################################

cat > /root/SECURITY_SETUP_NOTES.txt <<EOF
================================================================================
🔒 SECURE DOKPLOY VPS SETUP - COMPLETED
================================================================================
Date: $(date)
Script Version: 3.7.0
Verification:  $VERIFY_STATUS

CONFIGURATION SUMMARY
================================================================================
Admin User:          $ADMIN_USER
SSH Port:            $SSH_PORT
Timezone:            $TIMEZONE
Root Disabled:       $DISABLE_ROOT
SSH Key Configured:  Yes
$([ -n "$ALLOWED_SSH_IP" ] && echo "SSH Allowed IP:      $ALLOWED_SSH_IP" || echo "SSH Allowed From:    Any (rate-limited)")
CrowdSec Installed:  $INSTALL_CROWDSEC

BACKUP LOCATION
================================================================================
All original configurations backed up to:
  $BACKUP_DIR

Files backed up:
  - sshd_config.bak (main SSH config)
  - after.rules.bak (UFW rules, if existed)
  - daemon.json.bak (Docker config, if existed)

Files created:
  - /etc/ssh/sshd_config.d/99-hardening.conf (SSH hardening)
  - /etc/systemd/system/ssh.socket.d/port.conf (socket port guard, ssh.socket masked)

CRITICAL: TEST SSH ACCESS NOW!
================================================================================
1. Open a NEW terminal window (keep this one open)
2. Test SSH connection:
   ssh -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP

3. Verify sudo access:
   sudo whoami
   (should output: root)

4. If successful, you can safely close the old terminal
5. If failed, use this terminal to restore from backup:
   cp $BACKUP_DIR/sshd_config.bak /etc/ssh/sshd_config
   systemctl restart ssh

SECURITY FEATURES ENABLED
================================================================================
✅ SSH hardening (key-only auth, modern ciphers)
✅ Firewall (UFW) with Docker integration
✅ Fail2Ban (SSH brute-force protection)
✅ Kernel hardening (sysctl)
✅ 2 GiB swapfile (vm.swappiness=10)
✅ Automatic security updates
✅ Docker with secure configuration
✅ Audit rules (Docker socket, SSH, user changes)
✅ AppArmor mandatory access control
✅ File integrity monitoring (AIDE)
$([ "$INSTALL_CROWDSEC" = "true" ] && echo "✅ CrowdSec IPS" || echo "⚪ CrowdSec (not installed)")
✅ Dokploy container platform
🔒 Dokploy port 3000 blocked (access via SSH tunnel or reverse proxy)

CRITICAL FIX (v3.6.0)
================================================================================
🔒 SSH Survives openssh-server Upgrades (ssh.socket masked + drop-in)
   - Field-observed failure: an unattended-upgrades run of openssh-server
     stopped ssh.service and it was never restarted. SSH stayed dead for
     months (Connection refused) while Dokploy kept serving traffic.
   - Fix: ssh.socket is now MASKED, not just disabled. Package maintainer
     scripts cannot re-enable a masked unit during upgrades.
   - Defense-in-depth: /etc/systemd/system/ssh.socket.d/port.conf makes the
     socket listen on $SSH_PORT if socket activation is ever re-enabled.

   Manual fix for servers set up with v3.5.0 or earlier:
     sudo systemctl stop ssh.socket 2>/dev/null
     sudo systemctl disable ssh.socket 2>/dev/null
     sudo systemctl mask ssh.socket
     sudo systemctl enable ssh.service
     sudo systemctl restart ssh
     sudo ss -tlnp | grep $SSH_PORT

NEW FEATURE (v3.5.0)
================================================================================
🔒 Automatic Dokploy Port Security (SECURITY ENHANCEMENT)
   - NEW: Port 3000 automatically blocked after Dokploy installation
   - Uses UFW route rules (correct way to block Docker ports)
   - Prevents unauthorized access to Dokploy admin panel
   - Access methods provided: SSH tunnel or reverse proxy
   - Security: Admin panel not exposed to internet by default
   
   Why This Matters:
   - Dokploy admin panel has full container management capabilities
   - Exposed admin panels are common attack vectors
   - Docker bypasses standard UFW INPUT rules
   - Route rules properly block Docker FORWARD chain traffic

   Access Dokploy After Installation:
   
   Method 1 - SSH Tunnel (Recommended for Setup):
   -----------------------------------------------
   From your local machine:
     ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP
   
   Then open in browser:
     http://localhost:3000
   
   Method 2 - Reverse Proxy with SSL (Production):
   ------------------------------------------------
   1. Configure domain DNS to point to your server
   2. Set up Traefik/Nginx reverse proxy in Dokploy
   3. Access via https://yourdomain.com
   4. Port 3000 remains blocked externally
   
   Temporary Access (If Needed):
   -----------------------------
   Allow port 3000 temporarily:
     sudo ufw route allow proto tcp to any port 3000
     sudo ufw reload
   
   Block it again after setup:
     sudo ufw route deny proto tcp to any port 3000
     sudo ufw reload

CRITICAL BUG FIX (v3.4.5)
================================================================================
🐛 Systemd Socket Activation Override (CRITICAL FIX)
   - Fixed: SSH port changes now work on Ubuntu 24.04
   - Issue: systemd socket activation (ssh.socket) overrides sshd_config port
   - Issue: SSH continued listening on port 22 despite configuration changes
   - Issue: Socket units take precedence over service configuration files
   - Solution: Detect and disable ssh.socket before restarting SSH service
   - Solution: Handle both ssh.service and sshd.service naming variations
   - Solution: Enhanced port verification with detailed debugging output
   - Result: SSH now successfully listens on custom port after script execution
   - Technical: Socket activation is great for on-demand services, but not for
     production SSH that needs specific port and always-on availability

MANUAL FIX FOR v3.4.4 OR EARLIER USERS (Socket Activation Issue)
================================================================================
If you ran the script before v3.4.5 and SSH is still on port 22, fix manually:

Check if socket activation is the issue:
--------------------------------------------------------------------------------
# Check what port SSH is listening on
ss -tlnp | grep sshd

# Check if socket activation is active
systemctl is-active ssh.socket

# Check your configured port in hardening config
grep "^Port" /etc/ssh/sshd_config.d/99-hardening.conf

Fix Option 1: Disable socket activation and restart SSH
--------------------------------------------------------------------------------
# Stop and disable the socket unit
sudo systemctl stop ssh.socket
sudo systemctl disable ssh.socket

# Restart the SSH service
sudo systemctl restart ssh

# Verify SSH is now on the correct port
ss -tlnp | grep sshd

Fix Option 2: Re-run the script (Recommended - Idempotent)
--------------------------------------------------------------------------------
The updated script will handle socket activation automatically:
  bash secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub

CRITICAL BUG FIX (v3.4.4)
================================================================================
🐛 Passwordless Sudo Configuration (USABILITY FIX)
   - Fixed: Admin user can now use sudo without password
   - Issue: User was created without password, causing sudo to fail
   - Issue: Manual password setup was required but not automated
   - Solution: Automatically configure passwordless sudo in /etc/sudoers.d/
   - Solution: Validate sudoers file with visudo to prevent lockout
   - Result: Admin user can immediately use sudo after SSH login
   - Security: Appropriate for deployment/automation users
   - Security: User already has root-equivalent access via docker group
   - Idempotent: Checks if already configured, safe on re-runs

MANUAL FIX FOR v3.4.3 OR EARLIER USERS
================================================================================
If you ran this script before v3.4.4 and can't use sudo, you have two options:

Option 1: Re-run the script (Recommended - Safe and Idempotent)
--------------------------------------------------------------------------------
The script will detect the existing user and configure passwordless sudo:
  bash secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub

Option 2: Manual Fix (From your root SSH session)
--------------------------------------------------------------------------------
While logged in as root, run these commands:

# Configure passwordless sudo for admin user
cat > /etc/sudoers.d/90-$ADMIN_USER-nopasswd <<SUDOEOF
$ADMIN_USER ALL=(ALL) NOPASSWD:ALL
SUDOEOF

# Set correct permissions
chmod 440 /etc/sudoers.d/90-$ADMIN_USER-nopasswd

# Validate the configuration (IMPORTANT!)
visudo -c -f /etc/sudoers.d/90-$ADMIN_USER-nopasswd

# If validation passes, test it:
su - $ADMIN_USER -c "sudo whoami"
# Should output: root (without asking for password)

CRITICAL BUG FIX (v3.4.3)
================================================================================
🐛 SSH Configuration Fix for Ubuntu 24.04 (CRITICAL)
   - Fixed: Include directive detection now handles commented directives
   - Fixed: Script removes all existing Include directives before adding new one
   - Added: Verification step after Include directive insertion
   - Added: Post-restart check to confirm SSH is listening on correct port
   - Enhanced: Better error messages and troubleshooting guidance
   - Issue: Ubuntu 24.04 may have commented Include directive (#Include)
   - Issue: Script's grep check didn't match commented directives
   - Solution: Remove all Include directives (commented or not), add fresh one
   - Solution: Verify SSH is actually listening on configured port after restart
   - Result: SSH port changes now work reliably on clean Ubuntu 24.04 installs

CRITICAL BUG FIX (v3.4.2)
================================================================================
🐛 SSH Port Changes Not Applied (CRITICAL FIX)
   - Fixed: Drop-in configs were ignored on systems without Include directive
   - Script now ensures /etc/ssh/sshd_config includes drop-in directory
   - Comments out conflicting Port directives in main config
   - SSH port changes now work on all Ubuntu/Debian versions
   - Issue: Some systems don't have "Include /etc/ssh/sshd_config.d/*.conf"
   - Solution: Script automatically adds Include directive if missing

USER EXPERIENCE IMPROVEMENTS (v3.4.1)
================================================================================
💾 Optional Hash Preservation
   - After successful Dokploy installation, script offers to save the hash
   - Hash saved to: /root/dokploy-installer-hash.txt
   - Includes usage instructions for future runs
   - Enables automatic verification on subsequent installations
   - First-run = manual review, future-run = automatic protection

IDEMPOTENCY & OPERATIONAL SAFETY (v3.4)
================================================================================
🔄 UFW Re-run Protection
   - Script now detects existing UFW configuration before resetting
   - Prompts user with options: reset, skip, or abort
   - Prevents accidental loss of custom firewall rules on production systems
   - Shows preview of existing rules before destructive operations

🔄 Enhanced UFW Docker Integration
   - Strict marker-based duplicate detection (BEGIN/END tags)
   - Detects partial/corrupted DOCKER-USER configurations
   - Prevents rule duplication on multiple script runs
   - Validates configuration completeness after installation

🔄 SSH Configuration Validation
   - Verifies hardening file creation success
   - Detects duplicate AllowUsers directives
   - Warns about potential interrupted installations
   - Ensures idempotent configuration management

📊 Audit Rules for Post-Compromise Visibility
   - Docker socket access monitoring (CRITICAL - docker group = root)
   - Docker daemon configuration changes
   - SSH configuration modifications
   - User/group account changes
   - Sudoers file modifications
   - System time changes and kernel module operations
   - Immutable audit configuration (prevents tampering)

CRITICAL SECURITY IMPROVEMENTS (v3.3) - Security Audit Response
================================================================================
🔒 Installer Hash Verification (CRITICAL FIX)
   - Addresses the #1 security risk: remote code execution
   - Optional: Pre-set DOKPLOY_EXPECTED_HASH for automatic verification
   - Requires explicit 'EXECUTE' confirmation when hash not provided
   - Protects against supply-chain attacks and MITM attacks
   - Offers to save hash after first successful installation
   - Saved hash location: /root/dokploy-installer-hash.txt
   - To use: export DOKPLOY_EXPECTED_HASH="<sha256>" before running script

🔒 AIDE Manual Review (CRITICAL FIX)
   - Weekly updates NO LONGER auto-apply to prevent blessing malicious changes
   - New databases saved to /root/aide-reviews/ for manual review
   - Prevents compromised systems from hiding evidence
   - Maintains AIDE as true tamper detection (not just noise reduction)

🔒 SSH Hardening Enhancements
   - Added PermitEmptyPasswords no (explicit security)
   - Added UseDNS no (faster login, slight hardening)
   - Added MaxStartups 10:30:60 (connection rate limiting)
   - Changed AllowTcpForwarding no → local (enables SSH tunnels)

🔒 Code Security Improvements
   - SSH key validation using ssh-keygen (was grep - cryptographic validation)
   - Home directory resolution using getent (was eval - safer)
   - UFW Docker rules idempotency (prevents duplication on re-run)

🔒 Enhanced Security Warnings
   - Docker group = root-equivalent access clearly documented
   - Multiple warnings about Docker group security implications
   - Treats docker group membership as critical security decision

CRITICAL SECURITY IMPROVEMENTS (v3.1)
================================================================================
🔒 SSH Hardening: Drop-in configuration instead of replacing sshd_config
   - Created /etc/ssh/sshd_config.d/99-hardening.conf
   - Preserves Include directives and future OpenSSH defaults
   - Future-proof against OpenSSH updates

🔒 Docker Security: Enabled no-new-privileges
   - Prevents privilege escalation via setuid binaries
   - Blocks container breakout attempts
   - No compatibility issues with Dokploy

🔒 UFW/Docker Integration
   - Routes Docker traffic through UFW rules
   - Interface-agnostic (works with any network interface name)
   - Compatible with Traefik/Nginx reverse proxies

🔒 Installer Security: Download-inspect-execute pattern with hash verification
   - Downloads scripts to /tmp before execution
   - Shows SHA256 checksum for verification
   - Optional: Verify against known-good hashes (DOKPLOY_EXPECTED_HASH)
   - Requires manual confirmation if hash not pre-set
   - Protection against supply-chain and MITM attacks
🔒 AppArmor MAC: Mandatory Access Control enabled
   - Loaded Docker AppArmor profile
   - Restricts container capabilities
   - Prevents privilege escalation
   - Enforces security policies at kernel level


DOCKER COMPATIBILITY FIXES (v3)
================================================================================
🔧 Removed "icc": false → Breaks Dokploy multi-container communication
🔧 Removed "ip-forward": false → Prevents containers from accessing internet
🔧 Enabled net.ipv4.ip_forward=1 in sysctl → Required for Docker networking
🔧 Removed "userns-remap": "default" → Breaks Dokploy volume mount permissions

NEXT STEPS
================================================================================
1. Access Dokploy web interface (via SSH tunnel):
   
   🔒 SECURITY: Port 3000 is BLOCKED for security
   
   From your local machine, run:
     ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP
   
   Then open in browser:
     http://localhost:3000

2. Complete Dokploy setup:
   - Set admin password (REQUIRED on first login)
   - Configure domain + SSL certificate
   - Deploy your first application

3. Set up production access (CRITICAL SECURITY STEP):
   
   RECOMMENDED: Reverse Proxy with SSL
   -----------------------------------
   ✅ Step 1: Point your domain to server IP
   ✅ Step 2: In Dokploy: Settings → Configure domain
   ✅ Step 3: Enable SSL (Let's Encrypt)
   ✅ Step 4: Enable "Force HTTPS"
   ✅ Step 5: Access via https://dokploy.yourdomain.com
   ✅ Step 6: Port 3000 stays blocked (secure!)
   
   ALTERNATIVE: Temporarily Allow Port 3000 (Not Recommended)
   ----------------------------------------------------------
   If you prefer direct access temporarily:
     sudo ufw route allow proto tcp to any port 3000
     sudo ufw reload
   
   To block it again after setup:
     sudo ufw route deny proto tcp to any port 3000
     sudo ufw reload
   
   VERIFY PORT 3000 IS BLOCKED:
     curl http://YOUR_SERVER_IP:3000  # Should timeout or refuse
     sudo ss -tlnp | grep :3000        # Should show 127.0.0.1:3000 only

4. Additional security hardening:
   - Enable 2FA in Dokploy settings (Settings → Security)
   - Review user access and permissions
   - Enable audit logging
   - Set up backup strategy
   - Check fail2ban status: sudo fail2ban-client status sshd
   - Check UFW status: sudo ufw status verbose
   - Check docker logs: sudo journalctl -u docker -n 50
   - Review auth logs: sudo tail -f /var/log/auth.log

AIDE FILE INTEGRITY MONITORING
================================================================================
Database Location:     /var/lib/aide/aide.db
Initial Backup:        $BACKUP_DIR/aide.db.initial
Rolling Backups:       /root/aide-backups/
Pending Updates:       /root/aide-reviews/
Daily Check Logs:      /var/log/aide/

Automated Tasks:
  - Daily integrity checks (via /etc/cron.daily/aide-check)
  - Weekly database generation (via /etc/cron.weekly/aide-update)
  - SECURITY: Database updates require MANUAL review before applying
  - Automatic log rotation (30 days retention)
  - Email alerts to root (if mail is configured)

Why Manual Review is Required:
  Automatic database updates would trust all filesystem changes weekly,
  allowing attackers to "bless" malicious modifications into the baseline.
  Always review changes before updating the database.

Manual Commands:
  # Run manual integrity check
  sudo aide --check

  # Review pending database update
  sudo ls -lh /root/aide-reviews/
  
  # Apply reviewed database update (after verification)
  sudo cp /root/aide-reviews/aide.db.new.YYYYMMDD /var/lib/aide/aide.db
  sudo chmod 600 /var/lib/aide/aide.db
  sudo chown root:root /var/lib/aide/aide.db

  # View recent check logs
  sudo tail -f /var/log/aide/aide-check-$(date +%Y%m%d).log

DOKPLOY INSTALLER HASH VERIFICATION (RE-RUN SECURITY)
================================================================================
If you saved the installer hash during setup, use it for future script runs:

Hash File Location:  /root/dokploy-installer-hash.txt

View saved hash:
  cat /root/dokploy-installer-hash.txt

Use for automatic verification on future runs:
  # Method 1: Export variable
  export DOKPLOY_EXPECTED_HASH="$(tail -n1 /root/dokploy-installer-hash.txt)"
  ./secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub

  # Method 2: Inline
  DOKPLOY_EXPECTED_HASH="$(tail -n1 /root/dokploy-installer-hash.txt)" \\
    ./secure-dokploy-setup-v3.sh --ssh-key /path/to/key.pub

Why This Matters:
  - Detects if Dokploy installer has been modified
  - Protects against supply-chain attacks
  - Prevents automatic execution of compromised installers
  - First run = manual review, future runs = automatic verification

DAILY SECURITY CHECKS
================================================================================
# Check for failed login attempts
sudo tail -50 /var/log/auth.log | grep "Failed password"

# Check fail2ban status
sudo fail2ban-client status sshd

# Check AIDE integrity
sudo tail -20 /var/log/aide/aide-check-$(date +%Y%m%d).log

# Check audit logs for Docker socket access
sudo ausearch -k docker_socket -ts recent

# Check audit logs for unauthorized access attempts
sudo ausearch -k access_denied -ts recent

# View audit summary
sudo aureport --summary

# Check AppArmor status
sudo aa-status

# Check for security updates
sudo apt update && apt list --upgradable

# Check Docker containers
docker ps -a

# Check firewall status
sudo ufw status verbose

SECURING DOKPLOY PORT 3000 (AUTOMATED BY SCRIPT)
================================================================================
✅ PORT 3000 IS ALREADY BLOCKED by this script (v3.5.0+)

The script automatically blocks external access to port 3000 after Dokploy 
installation using UFW route rules. This is the CORRECT method because Docker 
bypasses standard UFW INPUT chain rules.

CURRENT STATUS (Configured Automatically):
--------------------------------------------------------------------------------
✅ Port 3000: BLOCKED from external internet access
✅ Localhost: Container-to-container communication still works
✅ Method: UFW route deny rule (Docker-aware FORWARD chain)
✅ Security: Dokploy admin panel not exposed to internet by default

ACCESSING DOKPLOY:
--------------------------------------------------------------------------------
Option 1: SSH Tunnel (Recommended for Initial Setup and Management)
   From your local machine:
     ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP
   
   Then browse to:
     http://localhost:3000
   
   This is the MOST SECURE method for accessing the admin panel.

Option 2: Reverse Proxy with SSL (Best for Production Web Access)
   1. Point domain DNS to your server IP
   2. In Dokploy UI: Settings → Configure Domain  
   3. Add domain (e.g., dokploy.yourdomain.com)
   4. Enable SSL certificate (Let's Encrypt/Traefik)
   5. Enable "Force HTTPS"
   6. Access via: https://dokploy.yourdomain.com
   7. Port 3000 remains blocked externally (secure!)

Option 3: Temporarily Allow Port 3000 (NOT Recommended)
   If you absolutely need direct access temporarily:
     sudo ufw route allow proto tcp to any port 3000
     sudo ufw reload
   
   REMEMBER to block it again after setup:
     sudo ufw route deny proto tcp to any port 3000
     sudo ufw reload

VERIFICATION:
--------------------------------------------------------------------------------
# Verify port 3000 is blocked from external access
curl -m 5 http://YOUR_SERVER_IP:3000
# Expected: Connection timeout (this is correct!)

# Check UFW route deny rule is active
sudo ufw status verbose | grep "3000"
# Expected: Shows route deny rule for port 3000

# Verify Dokploy containers are running
sudo docker ps | grep dokploy

# Test SSH tunnel access (from your local machine)
ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP
# Then browse to http://localhost:3000 - should work!

WHY UFW ROUTE RULES?
--------------------------------------------------------------------------------
Docker publishes ports using iptables FORWARD chain, which bypasses UFW's 
standard INPUT chain rules. This means commands like "ufw deny 3000/tcp" only 
affect the INPUT chain and DON'T WORK for Docker-published ports.

UFW route rules work in the FORWARD chain, properly blocking Docker ports:
  ✅ ufw route deny proto tcp to any port 3000  (WORKS for Docker)
  ❌ ufw deny 3000/tcp                          (DOESN'T work for Docker)

This is why the script uses "ufw route deny" instead of "ufw deny".

TROUBLESHOOTING
================================================================================
If containers can't access internet:
  sudo sysctl -w net.ipv4.ip_forward=1
  sudo systemctl restart docker

If locked out of SSH:
  Use VPS console/VNC to restore: $BACKUP_DIR/sshd_config.bak

If Dokploy permission errors:
  Check that userns-remap is NOT in /etc/docker/daemon.json
  Restart docker if you made changes: sudo systemctl restart docker

IMPORTANT WARNINGS
================================================================================
✅ Port 3000 is BLOCKED by default - Access Dokploy via SSH tunnel
    See "SECURING DOKPLOY PORT 3000" section for access instructions
⚠️  ALWAYS test SSH in a new terminal before closing your current session
⚠️  Keep your SSH private key secure - it's your only way in
⚠️  Backup this server regularly (data + configs)
⚠️  Update Dokploy regularly for security patches
⚠️  Monitor logs for suspicious activity
⚠️  AIDE database backup in $BACKUP_DIR - copy to secure offline location
⚠️  Review AIDE alerts daily - file changes may indicate compromise

ROLLBACK INSTRUCTIONS
================================================================================
If you need to undo these changes:

1. Restore SSH config:
   rm -f /etc/ssh/sshd_config.d/99-hardening.conf
   rm -f /etc/systemd/system/ssh.socket.d/port.conf
   systemctl unmask ssh.socket   # only if you intentionally want socket activation back
   cp $BACKUP_DIR/sshd_config.bak /etc/ssh/sshd_config
   systemctl restart ssh

2. Restore Docker config:
   cp $BACKUP_DIR/daemon.json.bak /etc/docker/daemon.json
   systemctl restart docker

3. Restore UFW rules:
   cp $BACKUP_DIR/after.rules.bak /etc/ufw/after.rules
   ufw reload

================================================================================
For detailed documentation, see:
https://github.com/dev-softify/vps-setup/blob/main/README.md
================================================================================
EOF

echo ""
echo "================================================"
if [ "$VERIFY_FAILURES" -eq 0 ]; then
  echo "SETUP COMPLETE - all verification checks passed"
else
  echo "SETUP FINISHED WITH $VERIFY_FAILURES FAILED CHECK(S)"
  echo "Scroll up to Phase 19 for the list. This server is NOT verified ready."
fi
echo "================================================"
echo ""
echo "📋 Post-installation notes saved to:"
echo "   /root/SECURITY_SETUP_NOTES.txt"
echo ""
echo "🔑 Reconnect using:"
echo "   ssh -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP"
echo ""
echo "⚠️  CRITICAL: Test SSH in a NEW terminal NOW!"
echo "   Do NOT close this terminal until verified!"
echo ""
echo "🔒 Access Dokploy via SSH tunnel:"
echo "   ssh -L 3000:localhost:3000 -p $SSH_PORT $ADMIN_USER@YOUR_SERVER_IP"
echo "   Then browse to: http://localhost:3000"
echo ""
echo "🔒 Port 3000 Security:"
echo "   ✅ Port 3000 is BLOCKED from external access"
echo "   ✅ Access via SSH tunnel (secure)"
echo "   ✅ Or configure reverse proxy with SSL in Dokploy"
echo ""
echo "📚 Next steps:"
echo "   1. Test SSH access in new terminal"
echo "   2. Connect via SSH tunnel to access Dokploy"
echo "   3. Configure Dokploy (admin password, domain, SSL)"
echo "   4. Deploy your first application"
echo "   5. Read: /root/SECURITY_SETUP_NOTES.txt"
echo ""
echo "================================================"

# Non-zero exit if any verification check failed, so the failure is visible to
# whatever invoked this script instead of silently reporting success.
exit "$VERIFY_FAILURES"
