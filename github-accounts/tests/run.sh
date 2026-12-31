#!/usr/bin/env bash
# Run the tests on this machine and (with Docker) shellcheck and the same tests
# on Ubuntu 22.04 (Git 2.34, the older-Git path) and 24.04, all in parallel.
# shellcheck disable=SC2329  # functions are called through start()
set -euo pipefail
cd "$(dirname "$0")/.."

lint() { docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:stable -s bash github-accounts tests/test.sh tests/run.sh; }
ubuntu() {
  docker run --rm -v "$PWD:/src:ro" "ubuntu:$1" bash -c '
    set -e
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq && apt-get install -y -qq git openssh-client >/dev/null 2>&1
    useradd -m tester
    su tester -c /src/tests/test.sh
    echo "== with the real ssh and home folder"
    su - tester -c "eval \"\$(ssh-agent -s)\" >/dev/null
      /src/github-accounts add work --name T --email t@example.com --no-passphrase --yes >/dev/null 2>&1
      /src/github-accounts doctor --offline; rc=\$?; ssh-agent -k >/dev/null; exit \$rc"'
}

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT
names=(); pids=()
start() { local name="$1"; shift; "$@" >"$logs/$name" 2>&1 & names+=("$name"); pids+=("$!"); }

start this-machine tests/test.sh
if docker info >/dev/null 2>&1; then
  start shellcheck lint
  start ubuntu-22.04 ubuntu 22.04
  start ubuntu-24.04 ubuntu 24.04
else
  echo "Docker is not running: skipping shellcheck and the Linux tests"
fi

failed=0
for i in "${!pids[@]}"; do
  result=passed
  wait "${pids[$i]}" || { result=FAILED; failed=1; }
  printf '\n######## %s: %s\n' "${names[$i]}" "$result"
  cat "$logs/${names[$i]}"
done
exit "$failed"
