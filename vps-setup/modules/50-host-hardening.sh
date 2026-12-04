# shellcheck shell=bash
# Small independent host-hardening modules:
#   fail2ban, sysctl, swap, fs-blacklist, auto-updates

#==========================================================================
# fail2ban
#==========================================================================
fail2ban_check() { :; }

fail2ban_apply() {
  section "🚫 fail2ban: sshd jail"
  # python3-systemd: needed by backend=systemd on 22.04 (not a hard dep there).
  run apt_get install fail2ban python3-systemd
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0

  # Never ban the operator: with 3 strikes a reconnect loop can self-ban,
  # and on a VPS that can mean paying for console access.
  local ignore="127.0.0.1/8 ::1"
  if [[ -n "$ALLOWED_SSH_IP" ]]; then
    ignore+=" $ALLOWED_SSH_IP"
  elif [[ -n "$ADMIN_CLIENT_IP" ]] && valid_ip "$ADMIN_CLIENT_IP"; then
    ignore+=" $ADMIN_CLIENT_IP"     # IPv4 or IPv6 (the original ignored v6 clients)
    info "Your current IP ($ADMIN_CLIENT_IP) is excluded from bans"
  fi

  local ports
  ports="$(firewall_ssh_ports | tr -s ' ' ',' | sed 's/,$//')"
  write_file /etc/fail2ban/jail.local 0644 <<EOF || true
# Managed by vps-setup (fail2ban module)
[DEFAULT]
ignoreip = $ignore
# iptables is always present (ufw depends on it); the nftables action needs
# the 'nft' binary, which minimal images do not ship.
banaction = iptables-multiport
banaction_allports = iptables-allports

[sshd]
enabled  = true
port     = $ports
backend  = systemd
maxretry = 3
findtime = 10m
bantime  = 2h
bantime.increment = true
EOF
  systemctl enable fail2ban >/dev/null 2>&1 || true
  systemctl restart fail2ban || die "fail2ban failed to start (journalctl -u fail2ban -n 50)"
  local i
  for i in 1 2 3 4 5; do fail2ban-client status sshd >/dev/null 2>&1 && break; sleep 1; done
  fail2ban-client status sshd >/dev/null 2>&1 || die "fail2ban is running but the sshd jail is not active"
  ok "fail2ban sshd jail active on port(s) $ports"
}

fail2ban_verify() {
  check "fail2ban running"           "systemctl is-active --quiet fail2ban"
  check "fail2ban sshd jail active"  "fail2ban-client status sshd"
}

#==========================================================================
# sysctl
#==========================================================================
SYSCTL_FILE=/etc/sysctl.d/99-vps-setup.conf

sysctl_check() {
  is_container_virt && warn "Running inside $VIRT: many sysctls are read-only here; failures will be warnings."
  return 0
}

# IP forwarding turns the host into a router. Docker needs it for container
# networking; rootless Podman and a container-free host do not.
sysctl_needs_forwarding() { [[ "$RUNTIME" == docker ]]; }

sysctl_render() {
  cat <<'EOF'
# Managed by vps-setup (sysctl module)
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
# IPv6: accept_ra deliberately untouched (SLAAC on cloud VPSes)
net.ipv6.conf.all.accept_redirects=0
net.ipv6.conf.default.accept_redirects=0
net.ipv6.conf.all.accept_source_route=0
net.ipv6.conf.default.accept_source_route=0
kernel.randomize_va_space=2
kernel.kptr_restrict=2
kernel.dmesg_restrict=1
kernel.yama.ptrace_scope=1
fs.suid_dumpable=0
fs.protected_hardlinks=1
fs.protected_symlinks=1
fs.protected_fifos=1
fs.protected_regular=1
kernel.unprivileged_bpf_disabled=2
vm.swappiness=10
EOF
  if sysctl_needs_forwarding; then
    printf '# Required by Docker\nnet.ipv4.ip_forward=1\n'
  fi
}

sysctl_apply() {
  section "🔐 sysctl: kernel & network hardening"
  sysctl_render | write_file "$SYSCTL_FILE" 0644 || true
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0

  # Superseded v3 file (it always forced ip_forward=1).
  if [[ -f /etc/sysctl.d/99-hardening.conf ]] && grep -q 'Docker networking (REQUIRED' /etc/sysctl.d/99-hardening.conf; then
    backup_once /etc/sysctl.d/99-hardening.conf
    rm -f /etc/sysctl.d/99-hardening.conf
    info "Removed v3 sysctl file /etc/sysctl.d/99-hardening.conf"
  fi

  # Apply only our file. 'sysctl --system' exits non-zero if ANY file on the
  # host has an unsupported key, and the original then aborted the whole run.
  local log="$BACKUP_DIR/sysctl-apply.log"
  sysctl -p "$SYSCTL_FILE" >"$log" 2>&1 || warn "some sysctl keys were rejected - see $log"
  # NOTE: unprivileged_bpf_disabled=1 is sticky until reboot; 1 is still "disabled".

  # Turn forwarding OFF only if nothing needs it: no Docker installed and no
  # other config (WireGuard, a VPN, ...) asks for it.
  if ! sysctl_needs_forwarding && [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" == 1 ]] \
     && ! command -v dockerd >/dev/null 2>&1 \
     && ! grep -rqsE '^[[:space:]]*net\.ipv4\.ip_forward[[:space:]]*=[[:space:]]*1' /etc/sysctl.conf /etc/sysctl.d/; then
    sysctl -w net.ipv4.ip_forward=0 >/dev/null 2>&1 || true
    info "IP forwarding disabled (not needed with --runtime $RUNTIME)"
  fi
  ok "sysctl hardening applied"
}

sysctl_verify() {
  if sysctl_needs_forwarding; then
    check "net.ipv4.ip_forward = 1 (Docker)"        "[[ \$(sysctl -n net.ipv4.ip_forward) == 1 ]]"
  fi
  check "ICMP redirects ignored"                    "[[ \$(sysctl -n net.ipv4.conf.default.accept_redirects) == 0 ]]"
  check "ptrace restricted (yama)"                  "[[ \$(sysctl -n kernel.yama.ptrace_scope 2>/dev/null || echo 1) -ge 1 ]]"
  check "unprivileged BPF disabled"                 "[[ \$(sysctl -n kernel.unprivileged_bpf_disabled 2>/dev/null || echo 2) -ge 1 ]]"
}

#==========================================================================
# swap
#==========================================================================
swap_check() {
  [[ "$SWAP_SIZE" =~ ^[0-9]+[MG]$ ]] || die "SWAP_SIZE must look like 2G or 512M, got '$SWAP_SIZE'"
  is_container_virt && warn "swap cannot be created inside $VIRT; the swap module will be skipped at run time"
  return 0
}

swap_apply() {
  section "💾 swap"
  is_container_virt && { info "Skipped (container virtualization)"; return 0; }
  if [[ -n "$(swapon --show --noheadings 2>/dev/null || true)" ]]; then
    ok "Swap already active: $(swapon --show --noheadings | awk '{print $1" "$3}' | tr '\n' ' ')"
  else
    [[ "${DRY_RUN:-false}" == "true" ]] && { info "[dry-run] would create /swapfile ($SWAP_SIZE)"; return 0; }
    if [[ "$(findmnt -no FSTYPE /)" == "btrfs" ]]; then
      die "/ is btrfs: create the swapfile with 'btrfs filesystem mkswapfile' or skip this module with --skip swap"
    fi
    [[ -f /swapfile ]] || fallocate -l "$SWAP_SIZE" /swapfile 2>/dev/null \
      || dd if=/dev/zero of=/swapfile bs=1M count=$(( ${SWAP_SIZE%[MG]} * $([[ $SWAP_SIZE == *G ]] && echo 1024 || echo 1) )) status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    ok "/swapfile ($SWAP_SIZE) enabled"
  fi
  # Only persist /swapfile if it is what we are actually swapping on. The
  # original appended it to fstab even when swap came from a partition or
  # zram, leaving a failing swap unit at every boot.
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0
  if grep -qx /swapfile <<<"$(swapon --show=NAME --noheadings 2>/dev/null || true)" && ! grep -qE '^/swapfile[[:space:]]' /etc/fstab; then
    backup_once /etc/fstab
    echo '/swapfile none swap sw 0 0' >>/etc/fstab
    ok "/swapfile added to /etc/fstab"
  fi
}

swap_verify() {
  is_container_virt && return 0
  check "swap active" "swapon --show --noheadings | grep -q ."
}

#==========================================================================
# fs-blacklist
#==========================================================================
# squashfs and udf were removed from the original list: Ubuntu snaps ARE
# squashfs images (snapd, lxd and some provider agents stop working after
# reboot), and Azure delivers provisioning data on a UDF volume.
fs_blacklist_check() {
  is_container_virt && warn "Cannot manage kernel modules inside $VIRT; fs-blacklist will be a no-op"
  return 0
}

fs_blacklist_apply() {
  section "💾 fs-blacklist: unused filesystem modules"
  local m
  {
    echo "# Managed by vps-setup (fs-blacklist module)"
    for m in $FS_BLACKLIST; do printf 'install %s /bin/false\nblacklist %s\n' "$m" "$m"; done
  } | write_file /etc/modprobe.d/vps-setup-fs-blacklist.conf 0644 || true
  # Migrate the v3 file, which also blocked squashfs/udf.
  if [[ -f /etc/modprobe.d/disable-filesystems.conf ]] && grep -q 'secure-dokploy\|squashfs' /etc/modprobe.d/disable-filesystems.conf; then
    backup_once /etc/modprobe.d/disable-filesystems.conf
    run rm -f /etc/modprobe.d/disable-filesystems.conf
    info "Removed v3 blacklist (it disabled squashfs, which breaks snaps)"
  fi
  ok "Blacklisted: $FS_BLACKLIST"
}

fs_blacklist_verify() {
  check "filesystem blacklist present" "[[ -f /etc/modprobe.d/vps-setup-fs-blacklist.conf ]]"
}

#==========================================================================
# auto-updates
#==========================================================================
auto_updates_check() {
  [[ "$AUTO_REBOOT" == "true" || "$AUTO_REBOOT" == "false" ]] || die "AUTO_REBOOT must be true|false"
}

auto_updates_apply() {
  section "🔄 auto-updates: unattended-upgrades"
  run apt_get install unattended-upgrades

  # Written explicitly instead of 'dpkg-reconfigure', whose outcome depends
  # on a debconf answer that may already be 'no'.
  write_file /etc/apt/apt.conf.d/20auto-upgrades 0644 <<'EOF' || true
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
  write_file /etc/apt/apt.conf.d/52vps-setup-unattended 0644 <<EOF || true
// Managed by vps-setup (auto-updates module)
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Automatic-Reboot "$AUTO_REBOOT";
Unattended-Upgrade::Automatic-Reboot-Time "$AUTO_REBOOT_TIME";
EOF

  # Docker CE auto-updates are OPT-IN. A docker-ce upgrade restarts dockerd
  # (all containers, no live-restore under Swarm) at a random time, and
  # Engine 29 raised the minimum API version, which broke older Traefik
  # builds used by PaaS proxies. Upgrade Docker deliberately instead.
  if [[ "$DOCKER_AUTO_UPDATE" == "true" ]]; then
    write_file /etc/apt/apt.conf.d/51vps-setup-docker-origin 0644 <<'EOF' || true
Unattended-Upgrade::Origins-Pattern { "origin=Docker,label=Docker CE"; };
EOF
  else
    run rm -f /etc/apt/apt.conf.d/51vps-setup-docker-origin /etc/apt/apt.conf.d/51unattended-upgrades-docker
  fi

  run systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
  run systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true
  ok "Security updates automatic (reboot: $AUTO_REBOOT, docker-ce: $DOCKER_AUTO_UPDATE)"
  [[ "$AUTO_REBOOT" == "false" ]] && info "Kernel updates need a manual reboot - watch /var/run/reboot-required"
  return 0
}

auto_updates_verify() {
  check "apt-daily-upgrade.timer enabled"      "systemctl is-enabled --quiet apt-daily-upgrade.timer"
  check "unattended-upgrade enabled in apt"    "apt-config dump | grep -q 'APT::Periodic::Unattended-Upgrade \"1\"'"
}
