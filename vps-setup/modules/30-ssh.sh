# shellcheck shell=bash
# ssh: key-only sshd on a custom port, upgrade-proof against ssh.socket.
#
# Platforms can widen access through SSH_ROOT_FROM_CIDRS (Coolify manages its
# own host by SSHing in as root from its Docker network).

SSHD_CONFIG="/etc/ssh/sshd_config"
# '00-' and not '99-': sshd keeps the FIRST value it reads for each keyword,
# and drop-ins are read in lexical order. Provider images ship files such as
# 50-cloud-init.conf with 'PasswordAuthentication yes', which beat a 99- file,
# so the original left password login ON on those images.
SSHD_HARDENING="/etc/ssh/sshd_config.d/00-hardening.conf"
SSHD_LEGACY_HARDENING="/etc/ssh/sshd_config.d/99-hardening.conf"
SSH_SOCKET_DROPIN="/etc/systemd/system/ssh.socket.d/port.conf"

ssh_unit() {
  if systemctl cat ssh.service >/dev/null 2>&1; then echo ssh; else echo sshd; fi
}

# ssh_supported <cipher|kex|mac> <comma-list>: keep only algorithms this
# OpenSSH build knows. An unknown name makes 'sshd -t' fail outright, so a
# hardcoded post-quantum KEX would break older releases.
ssh_supported() {
  local kind="$1" want="$2" have out="" a
  have="$(ssh -Q "$kind" 2>/dev/null || true)"
  [[ -n "$have" ]] || { printf '%s' "$want"; return 0; }   # cannot query: let sshd -t judge
  local -a algos
  IFS=, read -r -a algos <<<"$want"
  for a in "${algos[@]}"; do
    grep -qxF -- "$a" <<<"$have" && out+="${out:+,}$a"
  done
  printf '%s' "$out"
}

ssh_check() {
  [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1024 && SSH_PORT <= 65535 )) \
    || die "Invalid --ssh-port '$SSH_PORT' (1024-65535)"
  case "$SSH_PORT" in 3000|3306|5432|6001|6002|6379|8000|8080)
    die "--ssh-port $SSH_PORT collides with a common service/platform port" ;;
  esac
  if [[ -n "$ALLOWED_SSH_IP" ]]; then valid_ip "$ALLOWED_SSH_IP" || die "Invalid --allowed-ssh-ip '$ALLOWED_SSH_IP'"; fi

  # If the user module is skipped, the account must already be reachable.
  if ! module_selected user; then
    local home
    home="$(getent passwd "$ADMIN_USER" | cut -d: -f6 || true)"
    [[ -n "$home" && -s "$home/.ssh/authorized_keys" ]] \
      || die "ssh module needs '$ADMIN_USER' with a non-empty authorized_keys (enable the 'user' module)"
  fi

  if [[ -n "$CURRENT_SSH_PORT" && "$CURRENT_SSH_PORT" != "$SSH_PORT" ]]; then
    warn "SSH moves from port $CURRENT_SSH_PORT to $SSH_PORT. If your provider has a CLOUD firewall"
    warn "(Hetzner/AWS/GCP/Oracle security groups), open $SSH_PORT there first or you will be locked out."
  fi
}

ssh_render_config() {
  local allow="$ADMIN_USER" permit_root="no" cidr
  [[ -n "$ALLOWED_SSH_IP" ]] && allow="$ADMIN_USER@$ALLOWED_SSH_IP"
  if [[ -n "${SSH_ROOT_FROM_CIDRS:-}" ]]; then
    permit_root="prohibit-password"
    for cidr in $SSH_ROOT_FROM_CIDRS; do allow+=" root@$cidr"; done
  fi
  cat <<EOF
# Managed by vps-setup (ssh module). Read FIRST among drop-ins, so it wins.
Port $SSH_PORT
PermitRootLogin $permit_root
PasswordAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
X11Forwarding no
AllowTcpForwarding local
AllowAgentForwarding no
MaxAuthTries 3
MaxStartups 10:30:60
LoginGraceTime 20
ClientAliveInterval 300
ClientAliveCountMax 2
UseDNS no
AllowUsers $allow

Ciphers $(ssh_supported cipher chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com)
KexAlgorithms $(ssh_supported kex mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group-exchange-sha256)
MACs $(ssh_supported mac hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com)
EOF
}

ssh_restore_and_die() {
  warn "Restoring the previous SSH configuration..."
  rm -f "$SSHD_HARDENING" "$SSH_SOCKET_DROPIN"
  local b="$BACKUP_DIR/etc__ssh__sshd_config"
  [[ -f "$b" ]] && cp -a "$b" "$SSHD_CONFIG"
  [[ -f "$BACKUP_DIR/etc__ssh__sshd_config.d__99-hardening.conf" ]] && cp -a "$BACKUP_DIR/etc__ssh__sshd_config.d__99-hardening.conf" "$SSHD_LEGACY_HARDENING"
  systemctl daemon-reload
  if [[ -f "$BACKUP_DIR/ssh.socket.was-active" ]]; then
    # The original re-enabled the socket while its port drop-in still said
    # $SSH_PORT, so the "restored" sshd listened on the NEW port: a lockout
    # on the error path. The drop-in is removed above.
    systemctl unmask ssh.socket || true
    systemctl stop "$(ssh_unit)" || true
    systemctl enable --now ssh.socket || true
  else
    systemctl restart "$(ssh_unit)" || true
  fi
  die "$1 - SSH configuration restored (check: journalctl -u $(ssh_unit) -n 50)"
}

ssh_apply() {
  section "🔒 ssh: hardening, port $SSH_PORT"
  [[ "${DRY_RUN:-false}" == "true" ]] && { ssh_render_config | sed 's/^/   [dry-run] /'; return 0; }

  backup_once "$SSHD_CONFIG"
  backup_once "$SSHD_LEGACY_HARDENING"
  systemctl is-active --quiet ssh.socket && touch "$BACKUP_DIR/ssh.socket.was-active"

  # Make sure the drop-in directory is actually included.
  if ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG"; then
    sed -i '/^#*[[:space:]]*Include[[:space:]]\+\/etc\/ssh\/sshd_config\.d/d' "$SSHD_CONFIG"
    if [[ -s "$SSHD_CONFIG" ]]; then
      sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' "$SSHD_CONFIG"
    else
      echo 'Include /etc/ssh/sshd_config.d/*.conf' >"$SSHD_CONFIG"
    fi
    ok "Include directive added to $SSHD_CONFIG"
  fi
  # Port directives ADD listeners (they are not first-wins), so a 'Port 22' in
  # the main file would keep 22 open next to the new port.
  sed -i 's/^[[:space:]]*Port[[:space:]]/#&/' "$SSHD_CONFIG"

  rm -f "$SSHD_LEGACY_HARDENING"
  ssh_render_config | write_file "$SSHD_HARDENING" 0644 || true

  # sshd -t needs the privilege-separation dir, which does not exist on
  # 24.04 while sshd is socket-activated and idle.
  mkdir -p /run/sshd && chmod 755 /run/sshd
  sshd -t || ssh_restore_and_die "sshd -t rejected the configuration"

  # Assert the EFFECTIVE result before restarting - catches any other drop-in
  # or Match block that still overrides us.
  local eff
  eff="$(sshd -T -C user="$ADMIN_USER",host=localhost,addr=127.0.0.1 2>/dev/null || true)"
  [[ "$(awk '$1=="port"{print $2}' <<<"$eff" | sort -u | tr '\n' ' ')" == "$SSH_PORT " ]] \
    || ssh_restore_and_die "effective sshd port set is not exactly $SSH_PORT (another Port directive exists)"
  [[ "$(awk '$1=="passwordauthentication"{print $2}' <<<"$eff")" == "no" ]] \
    || ssh_restore_and_die "PasswordAuthentication is still enabled by another config file"

  # ssh.socket: mask (not just disable) so openssh-server upgrades cannot
  # bring socket activation back; drop-in keeps it on our port if they do.
  systemctl stop ssh.socket 2>/dev/null || true
  systemctl disable ssh.socket 2>/dev/null || true
  systemctl mask ssh.socket >/dev/null 2>&1 || true
  printf '[Socket]\nListenStream=\nListenStream=%s\n' "$SSH_PORT" | write_file "$SSH_SOCKET_DROPIN" 0644 || true
  systemctl daemon-reload
  systemctl enable "$(ssh_unit)" >/dev/null 2>&1 || true

  # If UFW is already active (re-run), open the new port and keep the
  # current one BEFORE restarting so the next connection has somewhere to land.
  if ufw_active; then
    firewall_allow_ssh
    if [[ -n "$CURRENT_SSH_PORT" && "$CURRENT_SSH_PORT" != "$SSH_PORT" ]]; then
      ufw allow "$CURRENT_SSH_PORT/tcp" >/dev/null   # no comment: keeps 'ufw delete' matching simple
      TEMP_SSH_RULE_ADDED=true
    fi
  fi

  systemctl restart "$(ssh_unit)"
  local i
  for i in 1 2 3 4 5; do
    port_listening "$SSH_PORT" && break
    sleep 1
  done
  port_listening "$SSH_PORT" || ssh_restore_and_die "sshd is not listening on $SSH_PORT after restart"
  ok "sshd listening on $SSH_PORT (ssh.socket masked)"

  if [[ "$DISABLE_ROOT" == "true" ]]; then
    passwd -l root >/dev/null 2>&1 || true
    ok "Root password locked"
  fi
}

ssh_verify() {
  local T="sshd -T -C user=$ADMIN_USER,host=localhost,addr=127.0.0.1 2>/dev/null"
  check "sshd effective port is only $SSH_PORT"   "[[ \$($T | awk '\$1==\"port\"{print \$2}' | sort -u | tr '\n' ' ') == '$SSH_PORT ' ]]"
  check "password authentication disabled"        "$T | grep -qx 'passwordauthentication no'"
  if [[ -n "${SSH_ROOT_FROM_CIDRS:-}" ]]; then
    check "root login key-only (platform needs it)" "$T | grep -qx 'permitrootlogin without-password'"
  else
    check "root SSH login disabled"               "$T | grep -qx 'permitrootlogin no'"
  fi
  check "AllowUsers includes $ADMIN_USER"         "$T | awk '\$1==\"allowusers\"' | grep -qw '$ADMIN_USER'"
  check "sshd listening on $SSH_PORT"             "ss -Htln 'sport = :$SSH_PORT' | grep -q ."
  check "ssh.socket masked (upgrade-proof)"       "[[ \$(systemctl is-enabled ssh.socket 2>/dev/null) == masked ]] || ! systemctl cat ssh.socket"
  check "ssh service enabled and running"         "systemctl is-active --quiet $(ssh_unit) && systemctl is-enabled --quiet $(ssh_unit)"
}
