# shellcheck shell=bash
# docker-firewall: default-deny for Docker-published ports via DOCKER-USER.
#
# Docker's DNAT'd traffic goes through FORWARD, never UFW's INPUT, so without
# this every port a container publishes (databases, panels) is internet-
# reachable no matter what 'ufw status' says. Only PUBLIC_CONTAINER_PORTS
# (from the platform: 80/443) are let through from the external interface.

DF_BEGIN="# BEGIN UFW AND DOCKER"
DF_END="# END UFW AND DOCKER"

docker_firewall_check() {
  module_selected firewall || ufw_active \
    || die "docker-firewall needs UFW (enable the 'firewall' module)"
  [[ -n "$EXT_IF" ]] && ip link show "$EXT_IF" >/dev/null 2>&1 \
    || die "Cannot detect the external interface (ip -4 route show default). Set EXT_IF=... explicitly."
  local p
  for p in $PUBLIC_CONTAINER_PORTS; do
    [[ "$p" =~ ^[0-9]+$ ]] || die "PUBLIC_CONTAINER_PORTS must be plain port numbers, got '$p'"
  done
}

docker_firewall_render() {
  local p
  echo "$DF_BEGIN"
  echo "*filter"
  echo ":DOCKER-USER - [0:0]"
  echo ":ufw-user-forward - [0:0]"
  echo "# replies to accepted connections"
  echo "-A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
  echo "# published on purpose (matched on the PUBLISHED port, before DNAT)"
  for p in $PUBLIC_CONTAINER_PORTS; do
    echo "-A DOCKER-USER -i $EXT_IF -m conntrack --ctstate NEW -m conntrack --ctorigdstport $p -j ACCEPT"
  done
  echo "# explicit 'ufw route allow|deny' decisions"
  echo "-A DOCKER-USER -i $EXT_IF -m conntrack --ctstate NEW -j ufw-user-forward"
  echo "# everything else from the internet"
  echo "-A DOCKER-USER -i $EXT_IF -j DROP"
  echo "# container-to-container / outbound: untouched"
  echo "-A DOCKER-USER -j RETURN"
  echo "COMMIT"
  echo "$DF_END"
}

# df_install_block <rules-file>: replace our marked block, refuse on damage.
df_install_block() {
  local f="$1" tmp
  [[ -f "$f" ]] || return 0
  backup_once "$f"
  local nb ne
  nb=$(grep -cxF "$DF_BEGIN" "$f" || true); ne=$(grep -cxF "$DF_END" "$f" || true)
  [[ "$nb" == "$ne" && "$nb" -le 1 ]] || die "$f has unbalanced '$DF_BEGIN' markers - fix it by hand"
  tmp="$(mktemp)"
  sed "/^${DF_BEGIN}\$/,/^${DF_END}\$/d" "$f" >"$tmp"
  if grep -q "DOCKER-USER" "$tmp"; then
    rm -f "$tmp"; die "$f contains DOCKER-USER rules outside our markers (ufw-docker?). Remove them or skip this module."
  fi
  { cat "$tmp"; echo; docker_firewall_render; } | write_file "$f" 0640 || true
  rm -f "$tmp"
}

docker_firewall_apply() {
  section "🐳 docker-firewall: default-deny for published container ports"
  if [[ "${DRY_RUN:-false}" == "true" ]]; then docker_firewall_render | sed 's/^/   [dry-run] /'; return 0; fi

  df_install_block /etc/ufw/after.rules
  # Same block for IPv6: Docker >= 27 manages ip6tables too, so a container on
  # an IPv6-enabled network would otherwise be exposed over v6.
  if grep -q '^IPV6=yes' /etc/default/ufw 2>/dev/null; then
    df_install_block /etc/ufw/after6.rules
  fi

  if ufw reload >/dev/null && [[ "$(iptables -S DOCKER-USER 2>/dev/null || true)" == *"-j DROP"* ]]; then
    ok "DOCKER-USER default-deny live on $EXT_IF (allowed: $PUBLIC_CONTAINER_PORTS)"
  else
    warn "ufw reload failed or DOCKER-USER is empty - restoring previous rules files"
    local b
    for b in after.rules after6.rules; do
      [[ -f "$BACKUP_DIR/etc__ufw__$b" ]] && cp -a "$BACKUP_DIR/etc__ufw__$b" "/etc/ufw/$b"
    done
    ufw reload || true
    die "docker-firewall could not be applied (see: ufw reload; iptables -S DOCKER-USER)"
  fi
  info "To expose another container port later:  ufw route allow proto tcp to any port <CONTAINER-port>"
  info "(route rules see the port AFTER Docker's DNAT, i.e. the container-side port)"
}

docker_firewall_verify() {
  check "DOCKER-USER block present in after.rules" "grep -qxF '$DF_BEGIN' /etc/ufw/after.rules"
  check "DOCKER-USER default-deny live (iptables)" "iptables -S DOCKER-USER | grep -q -- '-i $EXT_IF -j DROP'"
}
