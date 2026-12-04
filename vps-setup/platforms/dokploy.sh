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
