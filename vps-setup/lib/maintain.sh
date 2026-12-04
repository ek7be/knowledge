# shellcheck shell=bash
# 'setup.sh maintain': the manual, periodic upgrade that unattended-upgrades
# deliberately does not do - non-security updates, third-party repos
# (CrowdSec), optionally Docker CE and the PaaS, then re-verification, an
# AIDE baseline refresh and a reboot. Defines functions only.

VPS_STATE_FILE=/etc/vps-setup/state.env
DOCKER_PKGS="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-ce-rootless-extras"
# Modules whose verify needs inputs a maintenance run does not have.
MAINT_NO_VERIFY=" user "

# write_state: record what setup.sh applied, so 'maintain' verifies the same
# things without needing the original flags.
write_state() {
  local v prev="" m
  # A partial run (--only firewall) must not shrink the recorded module set.
  # Written with %q, so the list looks like base\ ssh\ aide: strip the quoting.
  [[ -f "$VPS_STATE_FILE" ]] && prev="$(sed -n 's/^SELECTED=//p' "$VPS_STATE_FILE" | tr -d "\\\\'\"")"
  for m in $prev; do module_selected "$m" || SELECTED+=" $m"; done
  install -d -m 700 "$(dirname "$VPS_STATE_FILE")"
  {
    echo "# Written by vps-setup ${VPS_SETUP_VERSION:-?} on $(date -Is). Read by 'setup.sh maintain'."
    for v in ADMIN_USER SSH_PORT ALLOWED_SSH_IP RUNTIME PLATFORM SELECTED PUBLIC_HOST_PORTS \
             PUBLIC_CONTAINER_PORTS DOCKER_NO_NEW_PRIVILEGES AUTO_REBOOT; do
      printf '%s=%q\n' "$v" "${!v:-}"
    done
  } >"$VPS_STATE_FILE"
  chmod 600 "$VPS_STATE_FILE"
}

load_state() {
  [[ -f "$VPS_STATE_FILE" ]] || return 1
  [[ "$(stat -c '%u %a' "$VPS_STATE_FILE" 2>/dev/null)" =~ ^0\ [0-7][0-5]0$ ]] \
    || die "$VPS_STATE_FILE must be owned by root and not group/world-writable"
  # shellcheck source=/dev/null
  source "$VPS_STATE_FILE"
}

maintain_usage() {
  cat <<EOF
vps-setup $VPS_SETUP_VERSION maintain - periodic upgrade of a server set up with vps-setup

Usage: sudo ./setup.sh maintain [options]

By default: back up the PaaS panel, full OS upgrade (all repos except Docker
CE), re-verify the hardening, refresh the AIDE baseline, offer a reboot.

  --docker            also upgrade Docker CE (restarts EVERY container)
  --platform-upgrade  also upgrade Coolify/Dokploy via its installer (before Docker)
  --reboot            reboot at the end if one is required, without asking
  --no-reboot         never reboot (only report)
  --skip-backup       do not back up the PaaS panel first
  --config FILE       settings file (as for setup.sh); overrides $VPS_STATE_FILE
  --yes               non-interactive: assume a provider snapshot exists, take defaults
  --dry-run           show what would be upgraded; change nothing

Set NOTIFY_URL (config file) to get the result POSTed as text, e.g. an
ntfy.sh topic or a healthchecks.io ping URL.

Recommended monthly, right after a provider snapshot:
  sudo ./setup.sh maintain --platform-upgrade --docker
EOF
}

maintain_parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --docker)           M_DOCKER=true; shift ;;
      --platform-upgrade) M_PLATFORM=true; shift ;;
      --reboot)           M_REBOOT=yes; shift ;;
      --no-reboot)        M_REBOOT=no; shift ;;
      --skip-backup)      M_BACKUP=false; shift ;;
      --config)           [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "--config needs a value"; shift 2 ;;
      --yes|-y)           ASSUME_YES=true; shift ;;
      --dry-run)          DRY_RUN=true; shift ;;
      -h|--help)          maintain_usage; exit 0 ;;
      *)                  maintain_usage >&2; die "Unknown maintain option: $1" ;;
    esac
  done
}

# apt that waits for a running unattended-upgrades instead of failing on the lock.
m_apt() { apt_get -o DPkg::Lock::Timeout=900 "$@"; }

# wait_until <seconds> <label> <shell-condition>
wait_until() {
  local secs="$1" label="$2" cond="$3" i
  for ((i = 0; i < secs; i += 5)); do
    ( set +o pipefail; eval "$cond" ) >/dev/null 2>&1 && { ok "$label"; return 0; }
    sleep 5
  done
  warn "$label: not reached after ${secs}s"
  return 1
}

# Stable identity of running containers: the Swarm service name (task
# containers get new names on restart), else the container name.
running_containers() {
  command -v docker >/dev/null 2>&1 || return 0
  docker ps --format '{{with index .Labels "com.docker.swarm.service.name"}}{{.}}{{else}}{{.Names}}{{end}}' 2>/dev/null | sort -u || true
}

detect_platform() {
  command -v docker >/dev/null 2>&1 || { echo none; return; }
  if platform_coolify_installed; then echo coolify
  elif platform_dokploy_installed; then echo dokploy
  else echo none; fi
}

# "5:29.1.2-1~ubuntu.24.04~noble" -> 29
deb_major() { local v="${1#*:}"; echo "${v%%.*}"; }

m_installed_docker_pkgs() {
  local p
  for p in $DOCKER_PKGS; do dpkg -s "$p" >/dev/null 2>&1 && printf '%s ' "$p"; done
  return 0
}

M_HELD=""
m_hold_docker() {
  local p already
  already=" $(apt-mark showhold 2>/dev/null | tr '\n' ' ') "
  for p in $(m_installed_docker_pkgs); do
    [[ "$already" == *" $p "* ]] && continue
    apt-mark hold "$p" >/dev/null && M_HELD+=" $p"
  done
  [[ -z "$M_HELD" ]] || info "Holding Docker packages for this run:$M_HELD"
}
m_unhold_docker() {
  [[ -z "$M_HELD" ]] && return 0
  # shellcheck disable=SC2086 # list of package names
  apt-mark unhold $M_HELD >/dev/null 2>&1 || warn "could not unhold:$M_HELD (run: apt-mark unhold$M_HELD)"
  M_HELD=""
}

M_REPORT=()
report() { M_REPORT+=("$*"); }

notify() {
  local status="$1"
  [[ -n "${NOTIFY_URL:-}" ]] || return 0
  printf 'vps-setup maintain on %s: %s\n%s\n' "$(hostname)" "$status" "$(printf '%s\n' "${M_REPORT[@]}")" \
    | curl -fsS -m 15 --proto '=https' --data-binary @- "$NOTIFY_URL" >/dev/null 2>&1 \
    || warn "notification to NOTIFY_URL failed"
}

maintain_on_exit() {
  local code=$?
  m_unhold_docker
  if (( code != 0 )) && [[ "$DRY_RUN" != true ]]; then
    report "FAILED (exit $code) - log: ${MAINT_DIR:-?}"
    notify "FAILED"
    printf '\n❌ Maintenance stopped. Log and backups: %s\n' "${MAINT_DIR:-?}" >&2
    printf '   Docker packages were un-held. If the server is unhealthy, restore the provider snapshot.\n' >&2
  fi
}

maintain_preflight() {
  section "🔍 Preflight"
  [[ $EUID -eq 0 ]] || die "Run as root (sudo)"
  command -v apt-get >/dev/null || die "apt-get not found - only Debian/Ubuntu are supported"
  local free
  free="$(df --output=avail -BG / | tail -1 | tr -dc 0-9)"
  (( free >= 2 )) || die "Only ${free}G free on / - free at least 2G before upgrading"
  ok "${free}G free on /"

  if [[ "$M_DOCKER" == true ]]; then
    [[ "$RUNTIME" == docker ]] && dpkg -s docker-ce >/dev/null 2>&1 \
      || die "--docker: docker-ce from Docker's repo is not installed here"
  fi
  if [[ "$M_PLATFORM" == true ]]; then
    [[ "$PLATFORM" != none ]] || die "--platform-upgrade: no Coolify/Dokploy installed (platform: none)"
    platform_call installed || die "--platform-upgrade: $PLATFORM is not installed"
  fi
  if [[ "$PLATFORM" != none ]]; then
    platform_call preflight || true
    platform_call healthy || warn "$PLATFORM is not healthy BEFORE maintenance - investigate first"
  fi
  if [[ ! -f "$VPS_STATE_FILE" && -z "$M_CONFIG" ]]; then
    warn "No $VPS_STATE_FILE (servers set up before it existed) and no --config:"
    warn "verification uses defaults (SSH port $SSH_PORT, user $ADMIN_USER) and may report false failures."
  fi
  ok "Preflight passed"
}

maintain_plan() {
  section "🧭 vps-setup maintain"
  cat <<EOF
  Host:      $OS_ID $OS_VERSION ($ARCH${VIRT:+, $VIRT})
  Runtime:   $RUNTIME     Platform: $PLATFORM
  OS:        apt full-upgrade, Docker CE $([[ "$M_DOCKER" == true ]] && echo "INCLUDED (restarts all containers)" || echo "held")
  Platform:  $([[ "$M_PLATFORM" == true ]] && echo "upgrade $PLATFORM via its installer" || echo "not upgraded")
  Backup:    $([[ "$PLATFORM" == none ]] && echo "n/a" || { [[ "$M_BACKUP" == true ]] && echo "panel db + config" || echo SKIPPED; })
  Verify:    $MAINT_VERIFY
  Reboot:    $M_REBOOT (if required)
  Mode:      $([[ "$DRY_RUN" == true ]] && echo DRY-RUN || echo APPLY)
EOF
}

maintain_dry_run() {
  section "📋 Pending upgrades (from the current package lists; not refreshed in dry-run)"
  local sim
  sim="$(apt-get -s -o Debug::NoLocking=1 full-upgrade 2>/dev/null | awk '/^Inst /{ if ($3 ~ /^\[/) { gsub(/[][]/, "", $3); sub(/^\(/, "", $4); print "   " $2 ": " $3 " -> " $4 } else { sub(/^\(/, "", $3); print "   " $2 ": new " $3 } }' || true)"
  if [[ -n "$sim" ]]; then printf '%s\n' "$sim"; else info "nothing pending (or lists are stale)"; fi
  if [[ "$M_DOCKER" != true ]] && grep -qE '^   (docker-|containerd)' <<<"$sim"; then
    info "Docker packages above would be HELD (pass --docker to include them)"
  fi
  echo; ok "Dry run complete - nothing was changed"
}

m_snapshot_gate() {
  [[ "$M_DOCKER" == true || "$M_PLATFORM" == true ]] || return 0
  if [[ "$ASSUME_YES" == true ]]; then
    warn "--yes: assuming a provider snapshot was taken"
    return 0
  fi
  local a
  ask a "Upgrading Docker/the platform can break running apps. Did you take a provider snapshot? [y/N]" "n"
  [[ "$a" =~ ^[Yy] ]] || die "Take a snapshot in your provider's console first (it is the only full rollback)"
}

m_backup_platform() {
  [[ "$PLATFORM" == none || "$M_BACKUP" != true ]] && return 0
  section "💾 Backup: $PLATFORM panel"
  platform_call backup "$MAINT_DIR"
  chmod 600 "$MAINT_DIR"/*.dump "$MAINT_DIR"/*.tgz 2>/dev/null || true
  ok "Panel backup in $MAINT_DIR ($(du -sh "$MAINT_DIR" | cut -f1))"
  info "This is on the same disk: copy it off the server. Your apps' own volumes are NOT included."
  report "backup: $MAINT_DIR"
}

m_os_upgrade() {
  section "📦 OS upgrade"
  m_apt update
  [[ "$M_DOCKER" == true ]] || m_hold_docker
  local before after
  before="$(dpkg-query -W -f '${Package} ${Version}\n' | sort)"
  m_apt full-upgrade
  m_apt autoremove --purge
  m_unhold_docker
  after="$(dpkg-query -W -f '${Package} ${Version}\n' | sort)"
  local changed
  changed="$(comm -13 <(echo "$before") <(echo "$after") | wc -l)"
  ok "OS upgraded: $changed package(s) changed"
  report "os: $changed package(s) changed"
}

m_platform_upgrade() {
  [[ "$M_PLATFORM" == true ]] || return 0
  section "🚀 Upgrade: $PLATFORM"
  info "Read the release notes first: $([[ "$PLATFORM" == coolify ]] && echo https://github.com/coollabsio/coolify/releases || echo https://github.com/Dokploy/dokploy/releases)"
  platform_call upgrade
  wait_until 300 "$PLATFORM healthy after upgrade" "platform_${PLATFORM}_healthy" \
    || die "$PLATFORM is not healthy after its upgrade - stopping before Docker is touched"
  report "platform: $PLATFORM upgraded"
}

m_docker_upgrade() {
  [[ "$M_DOCKER" == true ]] || return 0
  section "🐳 Upgrade: Docker CE"
  local cur cand
  cur="$(dpkg-query -W -f '${Version}' docker-ce 2>/dev/null || true)"
  cand="$(apt-cache policy docker-ce | awk '/Candidate:/{print $2}')"
  if [[ "$cur" == "$cand" ]]; then
    ok "Docker CE already current ($cur)"
    return 0
  fi
  info "docker-ce $cur -> $cand"
  if [[ "$(deb_major "$cur")" != "$(deb_major "$cand")" ]]; then
    warn "MAJOR Docker upgrade ($(deb_major "$cur") -> $(deb_major "$cand")). Check that $PLATFORM supports it first."
    local a
    ask a "Continue with the major Docker upgrade? [y/N]" "$([[ "$ASSUME_YES" == true ]] && echo y || echo n)"
    [[ "$a" =~ ^[Yy] ]] || { warn "Docker upgrade skipped"; report "docker: major upgrade skipped"; return 0; }
  fi
  # shellcheck disable=SC2046 # list of package names
  m_apt install --only-upgrade $(m_installed_docker_pkgs)
  wait_until 60 "dockerd running" "systemctl is-active --quiet docker" || die "Docker did not come back"
  if [[ "$PLATFORM" != none ]]; then
    wait_until 300 "$PLATFORM healthy after the Docker upgrade" "platform_${PLATFORM}_healthy" || true
  fi
  report "docker: $cur -> $cand"
}

m_containers_back() {
  [[ -z "$M_CONTAINERS_BEFORE" ]] && return 0
  section "📦 Containers"
  local missing="" i
  for ((i = 0; i < 180; i += 10)); do
    missing="$(comm -23 <(echo "$M_CONTAINERS_BEFORE") <(running_containers) | tr '\n' ' ')"
    [[ -z "${missing// }" ]] && break
    sleep 10
  done
  if [[ -z "${missing// }" ]]; then
    ok "All $(wc -l <<<"$M_CONTAINERS_BEFORE") previously running containers are running"
  else
    warn "Not running any more: $missing"
    report "containers NOT running: $missing"
    VERIFY_FAILURES=$((VERIFY_FAILURES + 1)); VERIFY_LOG+=("containers down: $missing")
  fi
}

m_verify() {
  section "✅ Verification"
  local m
  for m in $MAINT_VERIFY; do "$(module_fn "$m")_verify"; done
  local failed
  failed="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ' || true)"
  [[ -z "${failed// }" ]] && printf '  ✅ no failed systemd units\n' || printf '  ⚠️  failed systemd units (review): %s\n' "$failed"
  if (( VERIFY_FAILURES > 0 )); then
    report "verify: $VERIFY_FAILURES failed: ${VERIFY_LOG[*]}"
    info "An installer may have changed hardened config. Re-apply with:"
    info "  sudo ./setup.sh --config <your.env> --only ssh,firewall,docker-firewall,docker --ufw-mode keep"
  else
    report "verify: all passed"
  fi
}

# Updates change files under /usr and /etc; refresh the baseline so tomorrow's
# report shows only what happened AFTER this run. The diff being absorbed is
# kept for review.
m_aide_refresh() {
  command -v aide >/dev/null 2>&1 && [[ -s /var/lib/aide/aide.db ]] || return 0
  section "📋 AIDE baseline refresh"
  if (( VERIFY_FAILURES > 0 )); then
    warn "Verification failed: NOT refreshing the AIDE baseline (fix first, then run aide --update)"
    return 0
  fi
  info "Comparing and rebuilding the baseline (several minutes)..."
  local rc=0
  aide --config=/etc/aide/aide.conf --update >"$MAINT_DIR/aide-update.log" 2>&1 || rc=$?
  # AIDE exits 1-7 when it found differences (expected here); >= 14 is an error.
  if (( rc > 7 )) || [[ ! -s /var/lib/aide/aide.db.new ]]; then
    warn "aide --update failed (exit $rc) - see $MAINT_DIR/aide-update.log"
    return 0
  fi
  mv -f /var/lib/aide/aide.db.new /var/lib/aide/aide.db
  chmod 600 /var/lib/aide/aide.db
  ok "AIDE baseline refreshed. Changes it absorbed: $MAINT_DIR/aide-update.log"
  info "Skim that log for anything the upgrade does not explain."
  report "aide: baseline refreshed"
}

m_reboot() {
  if [[ ! -f /var/run/reboot-required ]]; then
    ok "No reboot required"
    return 0
  fi
  local why="" a
  [[ -f /var/run/reboot-required.pkgs ]] && why="$(sort -u /var/run/reboot-required.pkgs | tr '\n' ' ')"
  warn "Reboot required${why:+ by: $why}"
  case "$M_REBOOT" in
    yes) a=y ;;
    no)  a=n ;;
    *)   ask a "Reboot now? Containers restart with it. [y/N]" "n" ;;
  esac
  if [[ "$a" =~ ^[Yy] ]]; then
    report "reboot: scheduled in 1 minute"
    notify "OK, rebooting"
    shutdown -r +1 "vps-setup maintain: reboot to load updated kernel/libraries" >/dev/null 2>&1
    ok "Rebooting in 1 minute (cancel: shutdown -c). Reconnect afterwards and check: sudo ./setup.sh maintain --dry-run"
    M_NOTIFIED=true
  else
    report "reboot: REQUIRED, not done"
    info "Reboot later with: sudo reboot"
  fi
}

maintain_main() {
  M_DOCKER=false; M_PLATFORM=false; M_REBOOT=ask; M_BACKUP=true; M_NOTIFIED=false; M_CONFIG=""
  set_defaults
  PLATFORM=""
  local have_state=false
  load_state && have_state=true
  local i
  for ((i = 1; i <= $#; i++)); do
    if [[ "${!i}" == "--config" ]]; then M_CONFIG=1; fi
  done
  load_config "$@"
  maintain_parse_args "$@"

  detect_host
  if [[ "$have_state" == false && -z "$M_CONFIG" ]]; then
    if command -v dockerd >/dev/null 2>&1; then RUNTIME=docker
    elif command -v podman >/dev/null 2>&1; then RUNTIME=podman
    else RUNTIME=none; fi
  fi
  # What is installed wins over what was recorded.
  local found
  found="$(detect_platform)"
  if [[ "$found" != none ]]; then PLATFORM="$found"; fi
  PLATFORM="${PLATFORM:-none}"
  "platform_${PLATFORM}_configure"
  # Without a state file, verify the default module set for this runtime.
  [[ -n "${SELECTED:-}" ]] || resolve_selection
  MAINT_VERIFY=""
  local m
  for m in $SELECTED; do [[ "$MAINT_NO_VERIFY" == *" $m "* ]] || MAINT_VERIFY+=" $m"; done
  MAINT_VERIFY="${MAINT_VERIFY# }"
  module_selected platform || PANEL_PORTS=""

  maintain_plan
  maintain_preflight
  [[ "$DRY_RUN" == true ]] && { maintain_dry_run; exit 0; }
  m_snapshot_gate

  MAINT_DIR="/root/vps-maintain-$(date +%Y%m%d-%H%M%S)"
  install -d -m 700 "$MAINT_DIR"
  BACKUP_DIR="$MAINT_DIR"
  exec > >(tee -a "$MAINT_DIR/maintain.log") 2>&1
  trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR
  trap maintain_on_exit EXIT

  M_CONTAINERS_BEFORE="$(running_containers)"
  m_backup_platform
  m_os_upgrade
  m_platform_upgrade
  m_docker_upgrade
  m_containers_back
  m_verify
  m_aide_refresh

  echo
  if (( VERIFY_FAILURES == 0 )); then ok "MAINTENANCE DONE - all checks passed"
  else printf '❌ %s CHECK(S) FAILED:\n' "$VERIFY_FAILURES"; printf '   - %s\n' "${VERIFY_LOG[@]}"; fi
  echo "Log and backups: $MAINT_DIR"
  m_reboot
  [[ "$M_NOTIFIED" == true ]] || notify "$( (( VERIFY_FAILURES == 0 )) && echo OK || echo "CHECKS FAILED")"
  trap - EXIT
  exit $(( VERIFY_FAILURES > 0 ? 1 : 0 ))
}
