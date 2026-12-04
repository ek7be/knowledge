# shellcheck shell=bash
# platform: install the selected PaaS (dokploy | coolify | none).
#
# Each platforms/<name>.sh defines:
#   platform_<name>_configure  set PUBLIC_CONTAINER_PORTS, PANEL_PORTS,
#                              SSH_ROOT_FROM_CIDRS, AIDE_PLATFORM_EXCLUDES
#                              (runs before any check, so other modules see them)
#   platform_<name>_installed  0 if already installed
#   platform_<name>_install    run the upstream installer
#   platform_<name>_verify     check() lines
#   platform_<name>_notes      access instructions (stdout)

platform_call() {
  local fn="platform_${PLATFORM}_$1"; shift
  if declare -F "$fn" >/dev/null; then "$fn" "$@"; fi
}

platform_check() {
  [[ "$PLATFORM" == "none" ]] && return 0
  declare -F "platform_${PLATFORM}_install" >/dev/null || die "Unknown --platform '$PLATFORM' (available: $(available_platforms))"
  module_selected docker || command -v docker >/dev/null || die "--platform $PLATFORM needs Docker (enable the 'docker' module)"
  if ! platform_call installed; then
    local p
    for p in 80 443 $PANEL_PORTS; do
      if port_listening "$p"; then
        die "Port $p is already in use; the $PLATFORM installer needs it free"
      fi
    done
  fi
}

# Panel ports are blocked BEFORE the installer runs, so the panel (with its
# first-login setup screen) is never internet-reachable. The docker-firewall
# default-deny already covers them; these route rules are the second layer
# for hosts where that module is skipped.
platform_block_panel_ports() {
  local p
  ufw_active || { warn "UFW inactive: panel ports $PANEL_PORTS are NOT blocked"; return 0; }
  for p in $PANEL_PORTS; do
    if ! ufw_has "^$p/tcp[[:space:]]+DENY FWD"; then
      ufw route deny proto tcp to any port "$p" comment "vps-setup: $PLATFORM panel" >/dev/null
    fi
  done
  ufw reload >/dev/null
  for p in $PANEL_PORTS; do
    ufw_has "^$p/tcp[[:space:]]+DENY FWD" || die "Could not block panel port $p - not installing $PLATFORM"
  done
  ok "Panel port(s) $PANEL_PORTS blocked from the internet before install"
}

platform_apply() {
  section "🚀 platform: $PLATFORM"
  [[ "$PLATFORM" == "none" ]] && { info "No PaaS selected - plain hardened Docker host"; return 0; }
  [[ "${DRY_RUN:-false}" == "true" ]] && { info "[dry-run] would block $PANEL_PORTS and run the $PLATFORM installer"; return 0; }
  [[ -n "$PANEL_PORTS" ]] && platform_block_panel_ports
  if platform_call installed; then
    ok "$PLATFORM already installed - skipping installer (upgrade: setup.sh maintain --platform-upgrade)"
  else
    platform_call install
  fi
}

platform_verify() {
  [[ "$PLATFORM" == "none" ]] && return 0
  local p
  for p in $PANEL_PORTS; do
    check "panel port $p blocked (ufw route deny)" "ufw status | grep -qE '^$p/tcp[[:space:]]+DENY FWD'"
  done
  platform_call verify
}
