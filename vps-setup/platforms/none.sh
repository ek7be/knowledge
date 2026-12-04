# shellcheck shell=bash
# none - hardened Docker host without a PaaS (bring your own compose/Traefik).

platform_none_configure() {
  PUBLIC_CONTAINER_PORTS="${PUBLIC_CONTAINER_PORTS:-80 443}"
  PANEL_PORTS=""
  AIDE_PLATFORM_EXCLUDES=""
}

platform_none_notes() {
  case "$RUNTIME" in
    docker) echo "No PaaS installed. Containers may publish only: $PUBLIC_CONTAINER_PORTS (others are dropped by DOCKER-USER)." ;;
    podman) echo "No PaaS installed. Rootless Podman: see the Podman section below." ;;
    *)      echo "No PaaS and no container runtime installed: a plain hardened server." ;;
  esac
}
