# shellcheck shell=bash
# docker: Docker CE from Docker's apt repo + daemon.json hardening.

docker_check() {
  [[ "$DOCKER_NO_NEW_PRIVILEGES" == "true" || "$DOCKER_NO_NEW_PRIVILEGES" == "false" ]] \
    || die "DOCKER_NO_NEW_PRIVILEGES must be true|false"
}

docker_repo_present() {
  grep -rqsE 'download\.docker\.com/linux/(ubuntu|debian)' /etc/apt/sources.list /etc/apt/sources.list.d/ >/dev/null 2>&1
}

docker_apply() {
  section "🐳 docker: Docker CE"
  [[ "${DRY_RUN:-false}" == "true" ]] && { info "[dry-run] would install docker-ce and merge /etc/docker/daemon.json"; return 0; }

  if command -v dockerd >/dev/null 2>&1 && dpkg -s docker-ce >/dev/null 2>&1; then
    ok "docker-ce already installed ($(docker --version 2>/dev/null))"
  else
    # Distro packages conflict with docker-ce (Docker's documented list).
    # Removing them stops running containers, so that is the operator's call.
    local pkg conflicts=""
    for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
      if dpkg -s "$pkg" >/dev/null 2>&1; then conflicts+=" $pkg"; fi
    done
    [[ -z "$conflicts" ]] || die "Conflicting packages installed:$conflicts. Remove them (apt-get remove$conflicts) or skip the docker module."
    # Reuse an existing Docker repo entry. Adding a second one with a
    # different signed-by key (e.g. get.docker.com uses docker.asc) makes
    # every 'apt-get update' fail with "Conflicting values set for Signed-By".
    if ! docker_repo_present; then
      local distro="$OS_ID"; [[ "$distro" == "debian" ]] || distro="ubuntu"
      install -m 0755 -d /etc/apt/keyrings
      curl -fsSL --proto '=https' "https://download.docker.com/linux/$distro/gpg" -o /etc/apt/keyrings/docker.asc
      chmod a+r /etc/apt/keyrings/docker.asc
      printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
        "$DPKG_ARCH" "$distro" "$OS_CODENAME" >/etc/apt/sources.list.d/docker.list
    fi
    apt_get update
    apt_get install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    ok "Docker installed: $(docker --version)"
  fi

  # Merge our keys into daemon.json instead of overwriting it: platforms
  # (Coolify) write their own settings such as default-address-pools.
  local cur new
  cur="$( [[ -s /etc/docker/daemon.json ]] && cat /etc/docker/daemon.json || echo '{}' )"
  jq -e . >/dev/null 2>&1 <<<"$cur" || die "/etc/docker/daemon.json is not valid JSON - fix it first"
  new="$(jq --argjson nnp "$DOCKER_NO_NEW_PRIVILEGES" '
      . + {"log-driver": (."log-driver" // "json-file")}
        + {"log-opts": ((."log-opts" // {}) + {"max-size": "10m", "max-file": "5"})}
        + (if $nnp then {"no-new-privileges": true} else {} end)' <<<"$cur")"
  if jq --sort-keys . <<<"$new" | write_file /etc/docker/daemon.json 0644; then
    systemctl restart docker
    ok "daemon.json updated, Docker restarted"
  else
    ok "daemon.json already up to date (no restart)"
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true

  if [[ "$DOCKER_GROUP_FOR_ADMIN" == "true" ]]; then
    usermod -aG docker "$ADMIN_USER"
    warn "'$ADMIN_USER' is in the docker group = ROOT-EQUIVALENT (mount /, privileged containers, no sudo log)."
  fi
}

docker_verify() {
  check "docker running"                 "systemctl is-active --quiet docker"
  check "daemon.json valid JSON"         "jq -e . /etc/docker/daemon.json"
  check "container log rotation set"     "docker info --format '{{.LoggingDriver}}' | grep -q json-file"
  if [[ "$DOCKER_NO_NEW_PRIVILEGES" == "true" ]]; then
    check "no-new-privileges default on" "jq -e '.\"no-new-privileges\" == true' /etc/docker/daemon.json"
  fi
}
