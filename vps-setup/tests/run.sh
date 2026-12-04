#!/usr/bin/env bash
# Run shellcheck and the smoke tests in throwaway containers (needs Docker).
#   tests/run.sh            -> Ubuntu 24.04
#   tests/run.sh 22.04      -> Ubuntu 22.04
set -euo pipefail
cd "$(dirname "$0")/.."
./build.sh
echo "== shellcheck"
docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:stable -s bash -e SC2329,SC2015 dist/vps-setup.sh
echo "   clean"
docker run --rm --cap-add NET_ADMIN -v "$PWD:/src:ro" "ubuntu:${1:-24.04}" bash -c '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq && apt-get install -y -qq openssh-server openssh-client ufw iptables iproute2 jq sudo adduser auditd >/dev/null
  bash /src/tests/smoke.sh'
