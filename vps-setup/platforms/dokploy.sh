# shellcheck shell=bash
# Dokploy - https://dokploy.com  (Docker Swarm + Traefik, panel on :3000)

platform_dokploy_configure() {
  PUBLIC_CONTAINER_PORTS="${PUBLIC_CONTAINER_PORTS:-80 443}"
  PANEL_PORTS="3000"
  # Dokploy keeps app/compose sources, logs and Traefik dynamic config under
  # /etc/dokploy; these change on every deploy. traefik.yml stays monitored.
  AIDE_PLATFORM_EXCLUDES="/etc/dokploy/applications /etc/dokploy/compose /etc/dokploy/logs /etc/dokploy/traefik/dynamic /etc/dokploy/monitoring"
}

platform_dokploy_installed() {
  docker service inspect dokploy >/dev/null 2>&1
}

platform_dokploy_install() {
  run_installer dokploy https://dokploy.com/install.sh "${DOKPLOY_EXPECTED_HASH:-}"
}

platform_dokploy_verify() {
  check "dokploy swarm service running" "docker service ls --filter name=dokploy --format '{{.Replicas}}' | grep -q '^1/1'"
}

platform_dokploy_notes() {
  cat <<EOF
Dokploy admin panel (port 3000 is blocked from the internet):
  ssh -p $SSH_PORT -L 3000:localhost:3000 $ADMIN_USER@SERVER_IP
  then open http://localhost:3000 and create the admin account immediately.
For production, give the panel a domain + HTTPS in Dokploy (Settings -> Server domain).
EOF
}

#--- maintenance hooks (setup.sh maintain) ---------------------------------

platform_dokploy_healthy() {
  [[ "$(docker service ls --filter name=dokploy --format '{{.Name}} {{.Replicas}}' 2>/dev/null || true)" == *"dokploy 1/1"* ]]
}

# The panel's own state: its Postgres database and /etc/dokploy (Traefik
# config, certificates). Per-deploy sources and logs are left out, and your
# applications' volumes are NOT included.
platform_dokploy_backup() {
  local dir="$1" cid
  tar -C / -czf "$dir/dokploy-files.tgz" \
    --exclude=etc/dokploy/applications --exclude=etc/dokploy/compose \
    --exclude=etc/dokploy/logs --exclude=etc/dokploy/monitoring etc/dokploy
  cid="$(docker ps -q --filter label=com.docker.swarm.service.name=dokploy-postgres 2>/dev/null | head -1 || true)"
  [[ -n "$cid" ]] || die "dokploy-postgres container not found - cannot back up the Dokploy database"
  docker exec "$cid" pg_dump -U dokploy -d dokploy --format=custom >"$dir/dokploy-db.dump"
  [[ -s "$dir/dokploy-db.dump" ]] || die "Dokploy database dump is empty"
}

# Dokploy's documented manual upgrade: its installer with the 'update' argument.
platform_dokploy_upgrade() {
  run_installer dokploy https://dokploy.com/install.sh "${DOKPLOY_EXPECTED_HASH:-}" update
}
