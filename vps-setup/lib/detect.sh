# shellcheck shell=bash
# Read-only facts about the host, gathered once before any module runs.

detect_host() {
  OS_ID="unknown"; OS_VERSION="unknown"; OS_CODENAME=""
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    OS_ID="$(. /etc/os-release && echo "${ID:-unknown}")"
    # shellcheck disable=SC1091
    OS_VERSION="$(. /etc/os-release && echo "${VERSION_ID:-unknown}")"
    # shellcheck disable=SC1091
    OS_CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
  fi
  ARCH="$(uname -m)"                       # x86_64 | aarch64
  DPKG_ARCH="$(dpkg --print-architecture 2>/dev/null || echo unknown)"

  # Interface carrying the default route; used to scope DOCKER-USER.
  EXT_IF="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"

  # The SSH session we are running in, if any: "client_ip client_port server_ip server_port"
  ADMIN_CLIENT_IP=""
  CURRENT_SSH_PORT=""
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    ADMIN_CLIENT_IP="$(awk '{print $1}' <<<"$SSH_CONNECTION")"
    CURRENT_SSH_PORT="$(awk '{print $4}' <<<"$SSH_CONNECTION")"
  fi

  # LXC/OpenVZ "VPS" products cannot load kernel modules or set most sysctls.
  VIRT="$(systemd-detect-virt 2>/dev/null || true)"
}

is_container_virt() { [[ "$VIRT" == "lxc" || "$VIRT" == "openvz" || "$VIRT" == "docker" ]]; }

valid_ipv4() {
  local ip="$1" o
  [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]] || return 1
  local addr="${ip%%/*}"
  IFS=. read -r -a o <<<"$addr"
  for x in "${o[@]}"; do (( 10#$x <= 255 )) || return 1; done
  if [[ "$ip" == */* ]]; then (( ${ip##*/} <= 32 )) || return 1; fi
}

valid_ip() {
  valid_ipv4 "$1" && return 0
  # Loose IPv6 check (optionally with /prefix); ufw and sshd do the strict parse.
  [[ "$1" =~ ^[0-9A-Fa-f:]+(/[0-9]{1,3})?$ && "$1" == *:* ]]
}
