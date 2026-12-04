# shellcheck shell=bash
# Coolify v4 - https://coolify.io  (panel :8000, realtime :6001, terminal :6002)
#
# Coolify manages its own host ("localhost" server) by SSHing in AS ROOT from
# its container, using a key it adds to /root/.ssh/authorized_keys. A plain
# 'PermitRootLogin no' + 'AllowUsers <admin>' therefore breaks Coolify. This
# platform allows root, key-only, and ONLY from Docker's private ranges; UFW
# gets matching rules. After install, set the localhost server's SSH port to
# $SSH_PORT in the Coolify UI (Servers -> localhost).

platform_coolify_configure() {
  PUBLIC_CONTAINER_PORTS="${PUBLIC_CONTAINER_PORTS:-80 443}"
  PANEL_PORTS="8000 6001 6002"
  SSH_ROOT_FROM_CIDRS="${COOLIFY_DOCKER_CIDRS:-10.0.0.0/8 172.16.0.0/12}"
  AIDE_PLATFORM_EXCLUDES="/data/coolify/applications /data/coolify/databases /data/coolify/services /data/coolify/backups /data/coolify/proxy /data/coolify/logs /data/coolify/metrics"
}

platform_coolify_installed() {
  docker inspect coolify >/dev/null 2>&1
}

platform_coolify_install() {
  run_installer coolify https://cdn.coollabs.io/coolify/install.sh "${COOLIFY_EXPECTED_HASH:-}"
}

platform_coolify_verify() {
  check "coolify container running"     "[[ \$(docker inspect -f '{{.State.Running}}' coolify) == true ]]"
  check "root SSH key present for Coolify" "[[ -s /root/.ssh/authorized_keys ]]"
}

platform_coolify_notes() {
  cat <<EOF
Coolify panel (8000/6001/6002 are blocked from the internet):
  ssh -p $SSH_PORT -L 8000:localhost:8000 -L 6001:localhost:6001 -L 6002:localhost:6002 $ADMIN_USER@SERVER_IP
  then open http://localhost:8000 and register the admin account immediately.
REQUIRED: Servers -> localhost -> set Port to $SSH_PORT (Coolify assumes 22), then Validate.
Root SSH is allowed key-only and only from: $SSH_ROOT_FROM_CIDRS
For production, set an instance domain in Settings so the panel is served via the proxy on 443.
EOF
}

#--- maintenance hooks (setup.sh maintain) ---------------------------------

platform_coolify_healthy() {
  local s
  s="$(docker inspect -f '{{.State.Running}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' coolify 2>/dev/null || true)"
  [[ "$s" == "true healthy" || "$s" == "true none" ]]
}

# The panel's own state: .env (APP_KEY decrypts every stored secret - lose
# it and the database backup is useless), its SSH keys, and its database.
# Your applications' volumes are NOT included.
platform_coolify_backup() {
  local dir="$1" envf=/data/coolify/source/.env user=coolify db=coolify
  tar -C / -czf "$dir/coolify-files.tgz" data/coolify/source data/coolify/ssh
  if [[ -r "$envf" ]]; then
    user="$(sed -n 's/^DB_USERNAME=//p' "$envf" | tail -1)"; user="${user:-coolify}"
    db="$(sed -n 's/^DB_DATABASE=//p' "$envf" | tail -1)"; db="${db:-coolify}"
  fi
  docker exec coolify-db pg_dump -U "$user" -d "$db" --format=custom >"$dir/coolify-db.dump"
  [[ -s "$dir/coolify-db.dump" ]] || die "Coolify database dump is empty"
}

# Coolify's documented manual upgrade is re-running its installer.
platform_coolify_upgrade() {
  run_installer coolify https://cdn.coollabs.io/coolify/install.sh "${COOLIFY_EXPECTED_HASH:-}"
}

# Coolify upgrades ITSELF by default (Settings -> Auto Update). That bypasses
# the snapshot/backup routine, so say so when it is on.
platform_coolify_preflight() {
  local on
  on="$(docker exec coolify-db psql -U coolify -d coolify -tAc 'select is_auto_update_enabled from instance_settings limit 1' 2>/dev/null || true)"
  [[ "$on" == t* ]] && warn "Coolify auto-update is ON: it upgrades itself without a snapshot. Turn it off in Settings -> Auto Update."
  return 0
}
