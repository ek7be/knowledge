# shellcheck shell=bash
# podman: ROOTLESS Podman for the admin user, run as systemd services via
# Quadlet. Selected with --runtime podman (instead of Docker).
#
# Why rootless: containers run under the admin user's UIDs, not root, and
# there is no root daemon socket (unlike the docker group, which is
# root-equivalent). Published ports are opened by a user-space forwarder
# on the host, so they go through UFW's INPUT chain like any normal service:
# no DOCKER-USER workaround is needed. (ROOTFUL 'sudo podman run -p' uses
# DNAT and bypasses UFW just like Docker - avoid it on this host.)

podman_check() {
  # Quadlet (systemd units for containers) needs Podman >= 4.4:
  # Ubuntu 24.04 ships 4.9, Debian 13 ships 5.x; 22.04 (3.4) and Debian 12 (4.3) are too old.
  local min=""
  case "$OS_ID" in
    ubuntu) min=24.04 ;;
    debian) min=13 ;;
  esac
  if [[ -z "$min" ]] || ! dpkg --compare-versions "$OS_VERSION" ge "$min"; then
    die "--runtime podman needs Ubuntu 24.04+ or Debian 13+ (Podman >= 4.4 for Quadlet); this is $OS_ID $OS_VERSION"
  fi
  [[ "$PODMAN_UNPRIVILEGED_PORT_START" =~ ^[0-9]+$ ]] && (( PODMAN_UNPRIVILEGED_PORT_START <= 1024 )) \
    || die "PODMAN_UNPRIVILEGED_PORT_START must be 0-1024"
  if ! module_selected user && ! id "$ADMIN_USER" >/dev/null 2>&1; then
    die "podman module needs the admin user '$ADMIN_USER' (enable the 'user' module)"
  fi
  if command -v dockerd >/dev/null 2>&1; then
    warn "Docker is also installed. Both can coexist, but Docker-published ports still bypass UFW."
  fi
  return 0
}

# podman_ensure_subids <user>: rootless containers need a range of
# subordinate UIDs/GIDs. adduser normally assigns one; older or
# hand-made accounts may lack it.
podman_ensure_subids() {
  local u="$1" f start end
  for f in /etc/subuid /etc/subgid; do
    touch "$f"
    grep -q "^$u:" "$f" && continue
    end="$(awk -F: '{e=$2+$3; if (e>m) m=e} END{print m+0}' "$f")"
    start=$(( end > 100000 ? end : 100000 ))
    if [[ "$f" == /etc/subuid ]]; then
      usermod --add-subuids "$start-$((start + 65535))" "$u"
    else
      usermod --add-subgids "$start-$((start + 65535))" "$u"
    fi
    info "Assigned $f range $start-$((start + 65535)) to $u"
  done
}

podman_user_env() {
  local uid
  uid="$(id -u "$ADMIN_USER")"
  printf 'XDG_RUNTIME_DIR=/run/user/%s DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/%s/bus' "$uid" "$uid"
}

# Run a command as the admin user inside their systemd user session.
podman_as_user() {
  local env_vars
  env_vars="$(podman_user_env)"
  # shellcheck disable=SC2086 # env_vars is intentionally split into VAR=val words
  runuser -u "$ADMIN_USER" -- env $env_vars "$@"
}

podman_apply() {
  section "🦭 podman: rootless containers for $ADMIN_USER"
  # uidmap: newuidmap/newgidmap; passt/slirp4netns: rootless networking;
  # dbus-user-session: cgroup delegation for 'systemctl --user'.
  run apt_get install podman uidmap passt slirp4netns dbus-user-session
  [[ "${DRY_RUN:-false}" == "true" ]] && { info "[dry-run] would configure subuids, linger and Quadlet dir for $ADMIN_USER"; return 0; }

  podman_ensure_subids "$ADMIN_USER"

  # Let rootless containers bind 80/443 (a reverse proxy). This lowers the
  # privileged-port boundary for every local user; set 1024 to keep it.
  printf '# Managed by vps-setup (podman module)\nnet.ipv4.ip_unprivileged_port_start=%s\n' "$PODMAN_UNPRIVILEGED_PORT_START" \
    | write_file /etc/sysctl.d/60-vps-setup-podman.conf 0644 || true
  sysctl -p /etc/sysctl.d/60-vps-setup-podman.conf >/dev/null 2>&1 \
    || warn "could not set ip_unprivileged_port_start (rootless containers cannot bind ports < 1024)"

  # Linger: the user's systemd instance (and so their Quadlet containers)
  # starts at boot, without anyone logged in.
  loginctl enable-linger "$ADMIN_USER"
  local uid i
  uid="$(id -u "$ADMIN_USER")"
  for i in $(seq 1 10); do [[ -S "/run/user/$uid/bus" ]] && break; sleep 1; done
  [[ -S "/run/user/$uid/bus" ]] || warn "user session bus for $ADMIN_USER not up yet (fine after next login/reboot)"

  local home
  home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
  install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$home/.config" "$home/.config/containers" "$home/.config/containers/systemd"

  # Refresh storage/namespace state after subuid changes (no-op on a fresh user).
  podman_as_user podman system migrate >/dev/null 2>&1 || true
  # Weekly update of containers labelled io.containers.autoupdate=registry.
  podman_as_user systemctl --user enable --now podman-auto-update.timer >/dev/null 2>&1 \
    || info "enable later as $ADMIN_USER: systemctl --user enable --now podman-auto-update.timer"

  ok "Rootless Podman ready for $ADMIN_USER ($(podman --version))"
}

podman_verify() {
  check "podman installed"                     "command -v podman"
  check "$ADMIN_USER has subuid/subgid ranges"  "grep -q '^$ADMIN_USER:' /etc/subuid && grep -q '^$ADMIN_USER:' /etc/subgid"
  check "linger enabled for $ADMIN_USER"        "loginctl show-user '$ADMIN_USER' -p Linger | grep -qx Linger=yes"
  check "podman runs rootless as $ADMIN_USER"   "[[ \$(runuser -u '$ADMIN_USER' -- env $(podman_user_env) podman info --format '{{.Host.Security.Rootless}}') == true ]]"
}

podman_notes() {
  local home
  home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
  cat <<EOF
Rootless Podman for $ADMIN_USER. Run containers as that user, never with sudo
(rootful published ports bypass UFW). Define long-running containers as
Quadlet units in $home/.config/containers/systemd/, e.g. web.container:

  [Container]
  Image=docker.io/library/caddy:2
  PublishPort=443:443
  PublishPort=80:80
  Label=io.containers.autoupdate=registry
  [Install]
  WantedBy=default.target

then:  systemctl --user daemon-reload && systemctl --user start web
Only ports UFW allows ($PUBLIC_HOST_PORTS) are reachable from the internet;
open more with:  sudo ufw allow <port>/tcp
EOF
}
