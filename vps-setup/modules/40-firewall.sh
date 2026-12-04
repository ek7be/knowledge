# shellcheck shell=bash
# firewall: UFW host firewall (INPUT). Docker-published ports are handled by
# the separate docker-firewall module, because Docker bypasses INPUT.

# The port(s) sshd will listen on once this run is done. If the ssh module is
# skipped, sshd keeps its CURRENT port - allowing --ssh-port instead would
# lock you out the moment UFW is enabled.
firewall_ssh_ports() {
  if module_selected ssh; then
    echo "$SSH_PORT"
  else
    mkdir -p /run/sshd
    sshd -T 2>/dev/null | awk '$1=="port"{print $2}' | sort -u | tr '\n' ' '
  fi
}

firewall_allow_ssh() {
  local p cidr
  for p in $(firewall_ssh_ports); do
    if [[ -n "$ALLOWED_SSH_IP" ]]; then
      ufw allow from "$ALLOWED_SSH_IP" to any port "$p" proto tcp comment 'vps-setup: ssh' >/dev/null
    else
      ufw limit "$p/tcp" comment 'vps-setup: ssh' >/dev/null
    fi
    # Platforms that SSH into their own host from a container (Coolify).
    for cidr in ${SSH_ROOT_FROM_CIDRS:-}; do
      ufw allow from "$cidr" to any port "$p" proto tcp comment 'vps-setup: platform ssh to host' >/dev/null
    done
  done
}

firewall_check() {
  local ports
  ports="$(firewall_ssh_ports)"
  [[ -n "${ports// }" ]] || die "Cannot determine which port sshd uses; refusing to enable a firewall blind"
}

firewall_apply() {
  section "🛡️  firewall: UFW"
  run apt_get install ufw
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0

  if ufw_active; then
    local mode="$UFW_MODE"
    if [[ "$mode" == "ask" ]]; then
      ufw status numbered | head -25
      ask mode "UFW is already active. [keep] existing rules and add ours, [reset] them, or [abort]?" keep
    fi
    case "$mode" in
      keep)  ok "Keeping existing UFW rules; adding missing ones" ;;
      reset) warn "Resetting UFW (backups in $BACKUP_DIR)"; ufw --force reset >/dev/null ;;
      *)     die "Aborted at UFW step" ;;
    esac
  fi

  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  firewall_allow_ssh

  local p
  for p in $PUBLIC_HOST_PORTS; do
    ufw allow "$p" comment 'vps-setup: public' >/dev/null
  done
  ufw --force enable >/dev/null
  ok "UFW enabled: ssh $(firewall_ssh_ports)| public: $PUBLIC_HOST_PORTS"

  # Close the temporary rule the ssh module opened for the previous port.
  if [[ "${TEMP_SSH_RULE_ADDED:-false}" == "true" ]]; then
    ufw --force delete allow "$CURRENT_SSH_PORT/tcp" >/dev/null 2>&1 || true
    ok "Removed temporary rule for previous SSH port $CURRENT_SSH_PORT (your open session stays up)"
  fi
}

firewall_verify() {
  local p
  check "ufw active"                   "ufw status | grep -q 'Status: active'"
  check "ufw default deny incoming"    "ufw status verbose | grep -q 'deny (incoming)'"
  for p in $(firewall_ssh_ports); do
    check "ufw allows SSH port $p"     "ufw status | grep -qE '^$p/tcp[[:space:]]'"
  done
  if [[ -n "$CURRENT_SSH_PORT" && " $(firewall_ssh_ports) " != *" $CURRENT_SSH_PORT "* ]]; then
    check "previous SSH port $CURRENT_SSH_PORT no longer allowed" "! ufw status | grep -qE '^$CURRENT_SSH_PORT/tcp[[:space:]]'"
  fi
}
