#!/usr/bin/env bash
# vps-setup - modular hardening for a fresh Ubuntu/Debian VPS, with an
# optional PaaS (Dokploy, Coolify, or none). See README.md.
set -Eeuo pipefail

VPS_SETUP_VERSION="1.0.0"

if [[ -z "${VPS_SETUP_BUNDLED:-}" ]]; then
  SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  for f in "$SELF_DIR"/lib/*.sh "$SELF_DIR"/modules/*.sh "$SELF_DIR"/platforms/*.sh; do
    # shellcheck source=/dev/null
    source "$f"
  done
fi

#--------------------------------------------------------------------------
# Modules, in execution order
#--------------------------------------------------------------------------
ALL_MODULES=(base user ssh firewall docker-firewall fail2ban sysctl swap fs-blacklist
             auto-updates docker podman audit apparmor crowdsec platform aide)
DEFAULT_OFF=" crowdsec "
REQUIRED=" base "

module_desc() {
  case "$1" in
    base)            echo "apt full-upgrade, core packages, timezone (always runs)" ;;
    user)            echo "admin user, passwordless sudo, SSH public key" ;;
    ssh)             echo "key-only sshd on custom port, ssh.socket masked" ;;
    firewall)        echo "UFW: deny incoming, allow SSH + public ports" ;;
    docker-firewall) echo "DOCKER-USER default-deny for published container ports  [--runtime docker]" ;;
    fail2ban)        echo "sshd brute-force jail (operator IP whitelisted)" ;;
    sysctl)          echo "kernel/network hardening sysctls" ;;
    swap)            echo "swapfile if none exists (SWAP_SIZE)" ;;
    fs-blacklist)    echo "disable unused filesystem modules" ;;
    auto-updates)    echo "unattended security upgrades" ;;
    docker)          echo "Docker CE + daemon.json (log rotation, no-new-privileges)  [--runtime docker]" ;;
    podman)          echo "rootless Podman + Quadlet for the admin user  [--runtime podman]" ;;
    audit)           echo "auditd rules (identity, sudoers, ssh, docker, time)" ;;
    apparmor)        echo "AppArmor enabled, Docker profile check" ;;
    crowdsec)        echo "CrowdSec agent + iptables bouncer (off by default)" ;;
    platform)        echo "PaaS installer: --platform dokploy|coolify|none" ;;
    aide)            echo "AIDE file-integrity baseline (runs last)" ;;
  esac
}

module_fn()       { printf '%s' "${1//-/_}"; }

# Container runtime each module needs; empty = any (including none).
module_runtime() {
  case "$1" in
    docker|docker-firewall) echo docker ;;
    podman)                 echo podman ;;
  esac
}
module_selected() { [[ " $SELECTED " == *" $1 "* ]]; }
available_platforms() { declare -F | awk '{print $3}' | sed -n 's/^platform_\(.*\)_configure$/\1/p' | tr '\n' ' '; }

#--------------------------------------------------------------------------
# Settings (env < --config file < flags)
#--------------------------------------------------------------------------
set_defaults() {
  ADMIN_USER="${ADMIN_USER:-deployadmin}"
  SSH_PORT="${SSH_PORT:-2222}"
  SSH_PUBLIC_KEY_PATH="${SSH_PUBLIC_KEY_PATH:-}"
  ALLOWED_SSH_IP="${ALLOWED_SSH_IP:-}"
  TIMEZONE="${TIMEZONE:-UTC}"
  DISABLE_ROOT="${DISABLE_ROOT:-true}"
  PLATFORM="${PLATFORM:-}"                        # default: dokploy with docker, else none
  RUNTIME="${RUNTIME:-docker}"                    # docker | podman | none
  UFW_MODE="${UFW_MODE:-ask}"                     # ask | keep | reset
  PUBLIC_HOST_PORTS="${PUBLIC_HOST_PORTS:-80/tcp 443/tcp 443/udp}"
  SWAP_SIZE="${SWAP_SIZE:-2G}"
  FS_BLACKLIST="${FS_BLACKLIST:-cramfs freevxfs jffs2 hfs hfsplus}"
  AUTO_REBOOT="${AUTO_REBOOT:-false}"
  AUTO_REBOOT_TIME="${AUTO_REBOOT_TIME:-04:00}"
  DOCKER_AUTO_UPDATE="${DOCKER_AUTO_UPDATE:-false}"
  DOCKER_NO_NEW_PRIVILEGES="${DOCKER_NO_NEW_PRIVILEGES:-true}"
  DOCKER_GROUP_FOR_ADMIN="${DOCKER_GROUP_FOR_ADMIN:-true}"
  PODMAN_UNPRIVILEGED_PORT_START="${PODMAN_UNPRIVILEGED_PORT_START:-80}"
  DOKPLOY_EXPECTED_HASH="${DOKPLOY_EXPECTED_HASH:-}"
  COOLIFY_EXPECTED_HASH="${COOLIFY_EXPECTED_HASH:-}"
  CROWDSEC_EXPECTED_HASH="${CROWDSEC_EXPECTED_HASH:-}"
  NOTIFY_URL="${NOTIFY_URL:-}"                    # maintain: POST the result here
  ASSUME_YES="${ASSUME_YES:-false}"
  DRY_RUN="${DRY_RUN:-false}"
  ONLY=""; SKIP=""; WITH=""
  return 0
}

usage() {
  cat <<EOF
vps-setup $VPS_SETUP_VERSION - harden a fresh Ubuntu/Debian VPS and install a PaaS

Usage: sudo ./setup.sh --ssh-key /root/id_ed25519.pub [options]
       sudo ./setup.sh maintain [options]      periodic upgrade (see: maintain --help)

Identity & access
  --ssh-key PATH          public key for the admin user (required by 'user')
  --user NAME             admin username (default: deployadmin)
  --ssh-port N            new SSH port, 1024-65535 (default: 2222)
  --allowed-ssh-ip IP     only this IP/CIDR may SSH in (default: any, rate-limited)
  --keep-root-password    do not lock root's password

Components
  --platform NAME         dokploy | coolify | none   (default: dokploy; none if --runtime is not docker)
  --runtime NAME          docker | podman | none     (default: docker; PaaS platforms need docker)
  --only a,b,c            run only these modules (+ base)
  --skip a,b,c            run everything except these
  --with a,b,c            add default-off modules (e.g. crowdsec)
  --list                  show modules and what would run, then exit

Behaviour
  --config FILE           KEY=VALUE settings file (see config.example.env)
  --ufw-mode MODE         ask | keep | reset, when UFW is already active (default: ask)
  --swap-size SIZE        e.g. 2G, 512M (default: 2G)
  --timezone TZ           e.g. Europe/Berlin (default: UTC)
  --yes                   non-interactive: accept defaults, run installers without prompting
  --dry-run               run preflight checks and print planned changes; change nothing

Examples
  sudo ./setup.sh --ssh-key ~/key.pub                              # Dokploy, everything on
  sudo ./setup.sh --ssh-key ~/key.pub --platform coolify
  sudo ./setup.sh --ssh-key ~/key.pub --platform none --skip aide,audit
  sudo ./setup.sh --only firewall,docker-firewall --ufw-mode keep  # re-apply firewall only
  sudo ./setup.sh maintain --platform-upgrade --docker            # monthly upgrade
EOF
}

parse_args() {
  local need
  while [[ $# -gt 0 ]]; do
    need="$1"
    case "$1" in
      --ssh-key|--user|--ssh-port|--allowed-ssh-ip|--timezone|--platform|--runtime|--only|--skip|--with|--config|--ufw-mode|--swap-size)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "$need needs a value" ;;
    esac
    case "$1" in
      --ssh-key)          SSH_PUBLIC_KEY_PATH="$2"; shift 2 ;;
      --user)             ADMIN_USER="$2"; shift 2 ;;
      --ssh-port)         SSH_PORT="$2"; shift 2 ;;
      --allowed-ssh-ip)   ALLOWED_SSH_IP="$2"; shift 2 ;;
      --timezone)         TIMEZONE="$2"; shift 2 ;;
      --platform)         PLATFORM="$2"; shift 2 ;;
      --runtime)          RUNTIME="$2"; shift 2 ;;
      --only)             ONLY="${2//,/ }"; shift 2 ;;
      --skip)             SKIP="${2//,/ }"; shift 2 ;;
      --with)             WITH="$WITH ${2//,/ }"; shift 2 ;;
      --config)           shift 2 ;;            # handled in load_config
      --ufw-mode)         UFW_MODE="$2"; shift 2 ;;
      --swap-size)        SWAP_SIZE="$2"; shift 2 ;;
      --keep-root-password) DISABLE_ROOT=false; shift ;;
      --yes|-y)           ASSUME_YES=true; shift ;;
      --dry-run)          DRY_RUN=true; shift ;;
      --list)             LIST_ONLY=true; shift ;;
      -h|--help)          usage; exit 0 ;;
      *)                  usage >&2; die "Unknown option: $1" ;;
    esac
  done
}

load_config() {
  local i
  for ((i = 1; i <= $#; i++)); do
    if [[ "${!i}" == "--config" ]]; then
      local j=$((i + 1)) file
      file="${!j:-}"
      [[ -f "$file" ]] || die "--config file not found: $file"
      # The file is sourced: it is code, so it must be root-owned and private.
      [[ "$(stat -c '%u %a' "$file" 2>/dev/null)" =~ ^0\ [0-7][0-5]0$ ]] \
        || warn "$file should be owned by root and not world-writable"
      # shellcheck source=/dev/null
      source "$file"
    fi
  done
}

resolve_selection() {
  local m known=" ${ALL_MODULES[*]} "
  for m in $ONLY $SKIP $WITH; do
    [[ "$known" == *" $m "* ]] || die "Unknown module '$m' (see --list)"
  done
  case "$RUNTIME" in docker|podman|none) ;; *) die "--runtime must be docker|podman|none" ;; esac
  SELECTED=""
  for m in "${ALL_MODULES[@]}"; do
    local need
    need="$(module_runtime "$m")"
    if [[ -n "$need" && "$need" != "$RUNTIME" ]]; then
      [[ " $ONLY $WITH " == *" $m "* ]] && die "Module '$m' needs --runtime $need (current: $RUNTIME)"
      continue
    fi
    if [[ -n "$ONLY" ]]; then
      [[ " $ONLY " == *" $m "* || "$REQUIRED" == *" $m "* ]] || continue
    else
      [[ "$DEFAULT_OFF" == *" $m "* && " $WITH " != *" $m "* ]] && continue
    fi
    [[ " $SKIP " == *" $m "* ]] && { [[ "$REQUIRED" == *" $m "* ]] && die "'$m' cannot be skipped"; continue; }
    SELECTED+=" $m"
  done
  SELECTED="${SELECTED# }"
}

list_modules() {
  local m mark
  printf 'Platform: %s   (available: %s)   Runtime: %s\n\n' "$PLATFORM" "$(available_platforms)" "$RUNTIME"
  for m in "${ALL_MODULES[@]}"; do
    mark="  "; module_selected "$m" && mark="✔ "
    printf ' %s%-16s %s\n' "$mark" "$m" "$(module_desc "$m")"
  done
  printf '\n✔ = will run with the current flags\n'
}

#--------------------------------------------------------------------------
# Run
#--------------------------------------------------------------------------
on_error() {
  local code=$? line="$1" cmd="$2"
  printf '\n❌ FAILED (exit %s) at line %s: %s\n' "$code" "$line" "$cmd" >&2
  [[ -n "${BACKUP_DIR:-}" ]] && printf '   Backups and log: %s\n' "$BACKUP_DIR" >&2
  printf '   Your current SSH session is still open - do not close it until access is verified.\n' >&2
}

summary() {
  section "🔒 vps-setup $VPS_SETUP_VERSION"
  cat <<EOF
  Host:        $OS_ID $OS_VERSION ($ARCH${VIRT:+, $VIRT}) iface=${EXT_IF:-?}
  Admin user:  $ADMIN_USER     SSH port: $SSH_PORT     key: ${SSH_PUBLIC_KEY_PATH:-<none>}
  SSH from:    ${ALLOWED_SSH_IP:-any (rate limited)}
  Runtime:     $RUNTIME
  Platform:    $PLATFORM   public container ports: ${PUBLIC_CONTAINER_PORTS:-}   panel: ${PANEL_PORTS:-none}
  Modules:     $SELECTED
  Mode:        $([[ "$DRY_RUN" == true ]] && echo DRY-RUN || echo APPLY)$([[ "$ASSUME_YES" == true ]] && echo ', non-interactive')
EOF
}

write_notes() {
  local notes=/root/VPS_SETUP_NOTES.txt status="PASSED"
  (( VERIFY_FAILURES == 0 )) || status="FAILED ($VERIFY_FAILURES): ${VERIFY_LOG[*]}"
  {
    echo "vps-setup $VPS_SETUP_VERSION - $(date -Is)"
    echo "Verification: $status"
    echo "Modules: $SELECTED"
    echo "Platform: $PLATFORM    Runtime: $RUNTIME"
    echo "Backups + full log: $BACKUP_DIR"
    echo
    echo "TEST SSH IN A NEW TERMINAL BEFORE CLOSING THIS ONE:"
    echo "  ssh -p $SSH_PORT $ADMIN_USER@SERVER_IP    then: sudo whoami"
    echo
    platform_call notes || true
    echo
    if [[ "$RUNTIME" == docker ]]; then
      echo "Expose another container port (DOCKER-USER default-deny):"
      echo "  ufw route allow proto tcp to any port <container-port>"
      echo
    elif [[ "$RUNTIME" == podman ]]; then
      podman_notes
      echo
    fi
    echo "Rollback (from the VPS console if locked out):"
    echo "  rm /etc/ssh/sshd_config.d/00-hardening.conf /etc/systemd/system/ssh.socket.d/port.conf"
    echo "  cp $BACKUP_DIR/etc__ssh__sshd_config /etc/ssh/sshd_config && systemctl daemon-reload && systemctl restart ssh"
    echo "  ufw disable                         # or restore $BACKUP_DIR/etc__ufw__*"
    echo "  Every file this run changed has its original in $BACKUP_DIR (path with / -> __)."
  } >"$notes"
  chmod 600 "$notes"
}

main() {
  if [[ "${1:-}" == maintain ]]; then shift; maintain_main "$@"; fi
  LIST_ONLY=false
  set_defaults
  load_config "$@"
  parse_args "$@"
  if [[ -z "$PLATFORM" ]]; then
    if [[ "$RUNTIME" == docker ]]; then PLATFORM=dokploy; else PLATFORM=none; fi
  fi
  resolve_selection

  # Platform settings first: they shape ssh, firewall and aide.
  declare -F "platform_${PLATFORM}_configure" >/dev/null || die "Unknown --platform '$PLATFORM' (available: $(available_platforms))"
  "platform_${PLATFORM}_configure"
  module_selected platform || PANEL_PORTS=""
  # Dokploy (Swarm) and Coolify drive Docker Engine directly; no substitute.
  if [[ "$PLATFORM" != none && "$RUNTIME" != docker ]] && module_selected platform; then
    die "--platform $PLATFORM requires --runtime docker (use --platform none with --runtime $RUNTIME)"
  fi

  if [[ "$LIST_ONLY" == true ]]; then list_modules; exit 0; fi
  [[ $EUID -eq 0 ]] || die "Run as root (sudo)"
  case "$UFW_MODE" in ask|keep|reset) ;; *) die "--ufw-mode must be ask|keep|reset" ;; esac

  detect_host
  summary

  # 1) Preflight EVERY selected module before touching anything, so a bad
  #    flag for module 12 does not leave a half-hardened server.
  local m
  section "🔍 Preflight"
  for m in $SELECTED; do "$(module_fn "$m")_check"; done
  ok "All preflight checks passed"
  [[ "$DRY_RUN" == true ]] || [[ "$ASSUME_YES" == true ]] || {
    echo "Applying in 10 seconds - Ctrl+C to cancel. Keep this SSH session open throughout."
    sleep 10
  }

  if [[ "$DRY_RUN" == true ]]; then
    BACKUP_DIR="$(mktemp -d)"
  else
    BACKUP_DIR="/root/vps-setup-backup-$(date +%Y%m%d-%H%M%S)"
    install -d -m 700 "$BACKUP_DIR"
    exec > >(tee -a "$BACKUP_DIR/setup.log") 2>&1
  fi
  trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

  # 2) Apply
  for m in $SELECTED; do "$(module_fn "$m")_apply"; done
  [[ "$DRY_RUN" == true ]] && { echo; ok "Dry run complete - nothing was changed"; exit 0; }

  # 3) Verify what was applied (effective state, not files written)
  section "✅ Verification"
  for m in $SELECTED; do "$(module_fn "$m")_verify"; done
  local failed
  failed="$(systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ' || true)"
  [[ -z "${failed// }" ]] && printf '  ✅ no failed systemd units\n' || printf '  ⚠️  failed systemd units (review): %s\n' "$failed"

  write_notes
  write_state
  echo
  if (( VERIFY_FAILURES == 0 )); then
    ok "ALL CHECKS PASSED"
  else
    printf '❌ %s CHECK(S) FAILED - server is NOT verified ready:\n' "$VERIFY_FAILURES"
    printf '   - %s\n' "${VERIFY_LOG[@]}"
  fi
  echo "Notes: /root/VPS_SETUP_NOTES.txt    Backups/log: $BACKUP_DIR"
  echo "⚠️  Test in a NEW terminal now:  ssh -p $SSH_PORT $ADMIN_USER@SERVER_IP"
  [[ -f /var/run/reboot-required ]] && echo "🔁 Reboot required to load the new kernel/libraries."
  echo "Monthly upkeep:  sudo ./setup.sh maintain --platform-upgrade --docker   (see --help)"
  exit $(( VERIFY_FAILURES > 0 ? 1 : 0 ))
}

main "$@"
