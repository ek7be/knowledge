# shellcheck shell=bash
# base: system update, core packages, timezone. Always runs.

base_check() {
  [[ "$OS_ID" == "ubuntu" || "$OS_ID" == "debian" ]] \
    || warn "Tested on Ubuntu 22.04/24.04; detected '$OS_ID $OS_VERSION'. Continuing."
  command -v apt-get >/dev/null || die "apt-get not found - only Debian/Ubuntu are supported"
}

base_apply() {
  section "📦 base: system update & core packages"
  run apt_get update
  run apt_get full-upgrade
  run apt_get install curl gnupg ca-certificates sudo iproute2 jq

  for c in visudo ss jq curl; do
    command -v "$c" >/dev/null || [[ "${DRY_RUN:-false}" == "true" ]] || die "'$c' still missing after install"
  done

  if grep -qxF -- "$TIMEZONE" <<<"$(timedatectl list-timezones 2>/dev/null || true)"; then
    run timedatectl set-timezone "$TIMEZONE"
    ok "Timezone: $TIMEZONE"
  else
    warn "Unknown timezone '$TIMEZONE' - keeping $(timedatectl show -p Timezone --value 2>/dev/null || echo current)"
  fi

  if [[ -f /var/run/reboot-required ]]; then
    warn "A reboot is required to finish applying updates (after this script)."
  fi
}

base_verify() {
  check "core tools present (visudo, ss, jq)" 'command -v visudo && command -v ss && command -v jq'
}
