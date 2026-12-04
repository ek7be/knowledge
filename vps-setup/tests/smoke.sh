#!/usr/bin/env bash
# Smoke tests, run INSIDE a throwaway Ubuntu container by tests/run.sh.
# Exercises the risky parts against real tools (sshd, ufw/iptables, visudo,
# auditd syscall tables) without needing systemd or a real VPS.
set -uo pipefail
cd /src
PASS=0; FAIL=0
t() { local name="$1"; shift; if ( set +o pipefail; eval "$*" ) >/tmp/t.out 2>&1; then echo "  PASS  $name"; PASS=$((PASS+1)); else echo "  FAIL  $name"; sed 's/^/        /' /tmp/t.out | tail -8; FAIL=$((FAIL+1)); fi; }

echo "== CLI"
t "--list default runs dokploy, crowdsec off" "./setup.sh --list | grep -q '✔ platform' && ./setup.sh --list | grep -qE '^   crowdsec'"
t "--only implies base"                       "./setup.sh --only firewall --list | grep -q '✔ base' && ! ./setup.sh --only firewall --list | grep -q '✔ ssh'"
t "--skip removes module"                     "! ./setup.sh --skip aide,audit --list | grep -q '✔ aide'"
t "--with crowdsec enables it"                "./setup.sh --with crowdsec --list | grep -q '✔ crowdsec'"
t "unknown module rejected"                   "! ./setup.sh --skip nope --list"
t "base cannot be skipped"                    "! ./setup.sh --skip base --list"
t "flag without value rejected"               "! ./setup.sh --ssh-port --list"
t "unknown platform rejected"                 "! ./setup.sh --platform caprover --list"
t "bundle behaves like sources"               "diff <(./setup.sh --platform coolify --list) <(dist/vps-setup.sh --platform coolify --list)"

echo "== runtime selection"
t "--runtime podman: podman on, docker off, platform none" "out=\$(./setup.sh --runtime podman --list); grep -q '✔ podman' <<<\"\$out\" && ! grep -qE '✔ docker' <<<\"\$out\" && grep -q 'Platform: none' <<<\"\$out\""
t "--runtime none: no container modules"       "! ./setup.sh --runtime none --list | grep -qE '✔ (docker|podman)'"
t "dokploy refuses --runtime podman"           "! ./setup.sh --platform dokploy --runtime podman --list"
t "--only docker refused under podman"         "! ./setup.sh --runtime podman --only docker --list"
t "bad --runtime rejected"                     "! ./setup.sh --runtime containerd --list"
t "default stays docker + dokploy"             "./setup.sh --list | grep -q 'Platform: dokploy .*Runtime: docker'"

# Load the library for unit-level tests.
VPS_SETUP_BUNDLED=1
# shellcheck source=/dev/null
for f in lib/*.sh modules/*.sh platforms/*.sh; do source "$f"; done
SELECTED="base user ssh firewall"; module_selected() { [[ " $SELECTED " == *" $1 "* ]]; }
BACKUP_DIR="$(mktemp -d)"; DRY_RUN=false; ASSUME_YES=true
ADMIN_USER=deployadmin; SSH_PORT=2222; ALLOWED_SSH_IP=""; DISABLE_ROOT=true

echo "== check() helper"
t "pipeline inside check is evaluated as written" "VERIFY_FAILURES=0; check x 'printf \"a:2222 \" | grep -q \":2222 \"'; [[ \$VERIFY_FAILURES == 0 ]]"
t "failing check counts, does not abort"          "VERIFY_FAILURES=0; check x 'false'; [[ \$VERIFY_FAILURES == 1 ]]"

echo "== sshd"
ssh-keygen -q -t ed25519 -N '' -f /tmp/k
mkdir -p /run/sshd
printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/50-cloud-init.conf
ssh_render_config >/etc/ssh/sshd_config.d/00-hardening.conf
t "rendered config passes sshd -t"                "sshd -t"
t "00- file beats provider 50-cloud-init (pw off)" "sshd -T -C user=deployadmin,host=x,addr=1.2.3.4 | grep -qx 'passwordauthentication no'"
mv /etc/ssh/sshd_config.d/00-hardening.conf /etc/ssh/sshd_config.d/99-hardening.conf
t "a 99- drop-in would LOSE to 50-cloud-init"       "sshd -T -C user=deployadmin,host=x,addr=1.2.3.4 | grep -qx 'passwordauthentication yes'"
rm -f /etc/ssh/sshd_config.d/99-hardening.conf /etc/ssh/sshd_config.d/50-cloud-init.conf
SSH_ROOT_FROM_CIDRS="10.0.0.0/8 172.16.0.0/12" ssh_render_config >/etc/ssh/sshd_config.d/00-hardening.conf
t "coolify: root allowed from docker range"       "sshd -T -C user=root,host=x,addr=10.0.3.4 | grep -qx 'permitrootlogin without-password'"
t "coolify: config valid"                         "sshd -t"
rm -f /etc/ssh/sshd_config.d/00-hardening.conf

echo "== user"
SSH_PUBLIC_KEY_PATH=/tmp/k
t "private key is refused"                        "! ( user_check )"
SSH_PUBLIC_KEY_PATH=/tmp/k.pub
t "public key accepted"                           "( user_check )"
t "user_apply creates user + sudoers"             "user_apply && visudo -c -f /etc/sudoers.d/90-deployadmin-nopasswd"
printf 'ssh-ed25519 AAAAexisting old@key' >/home/deployadmin/.ssh/authorized_keys   # no trailing newline
t "no-newline authorized_keys not corrupted"      "user_apply && [[ \$(wc -l </home/deployadmin/.ssh/authorized_keys) == 2 ]] && grep -qx 'ssh-ed25519 AAAAexisting old@key' /home/deployadmin/.ssh/authorized_keys"
t "re-run adds no duplicate"                      "user_apply && [[ \$(wc -l </home/deployadmin/.ssh/authorized_keys) == 2 ]]"

echo "== write_file"
t "unchanged content returns 1 (no restart)"      "echo a | write_file /tmp/wf 0644; ! (echo a | write_file /tmp/wf 0644)"
t "changed content returns 0 and is backed up"    "echo b | write_file /tmp/wf 0644 && [[ -f \$BACKUP_DIR/tmp__wf ]]"

echo "== sysctl / podman helpers"
t "docker runtime keeps ip_forward=1"          "RUNTIME=docker sysctl_render | grep -qx 'net.ipv4.ip_forward=1'"
t "podman/none runtime omit ip_forward"        "! RUNTIME=podman sysctl_render | grep -q ip_forward && ! RUNTIME=none sysctl_render | grep -q ip_forward"
t "podman preflight: Ubuntu 22.04 refused"     "! ( OS_ID=ubuntu OS_VERSION=22.04 PODMAN_UNPRIVILEGED_PORT_START=80 podman_check )"
t "podman preflight: Ubuntu 24.04 accepted"    "( OS_ID=ubuntu OS_VERSION=24.04 PODMAN_UNPRIVILEGED_PORT_START=80 podman_check )"
t "podman preflight: Debian 13 accepted"       "( OS_ID=debian OS_VERSION=13 PODMAN_UNPRIVILEGED_PORT_START=80 podman_check )"
useradd -m subtest; sed -i '/^subtest:/d' /etc/subuid /etc/subgid
t "subuid/subgid range added, no overlap"      "podman_ensure_subids subtest && grep -q '^subtest:' /etc/subuid && grep -q '^subtest:' /etc/subgid && [[ \$(awk -F: '{print \$2}' /etc/subuid | sort | uniq -d) == '' ]]"
t "subuid assignment is idempotent"            "n=\$(wc -l </etc/subuid); podman_ensure_subids subtest; [[ \$(wc -l </etc/subuid) == \$n ]]"

echo "== audit rules"
ARCH=aarch64; audit_render >/tmp/a64.rules
ARCH=x86_64;  audit_render >/tmp/x64.rules
t "aarch64: no 'open'/'stime' syscalls"           "! grep -qE -- '-S (open|stime)( |$)' /tmp/a64.rules"
t "aarch64: every syscall known to ausyscall"     "for s in \$(grep -oE -- '-S [a-z_]+' /tmp/a64.rules | awk '{print \$2}' | sort -u); do ausyscall aarch64 \$s --exact >/dev/null || { echo unknown \$s; exit 1; }; done"
t "x86_64: b64 syscalls known"                    "for s in \$(grep 'arch=b64' /tmp/x64.rules | grep -oE -- '-S [a-z_]+' | awk '{print \$2}' | sort -u); do ausyscall x86_64 \$s --exact >/dev/null || { echo unknown \$s; exit 1; }; done"
t "x86_64: b32 syscalls known"                    "for s in \$(grep 'arch=b32' /tmp/x64.rules | grep -oE -- '-S [a-z_]+' | awk '{print \$2}' | sort -u); do ausyscall i386 \$s --exact >/dev/null || { echo unknown \$s; exit 1; }; done"
t "aarch64 really lacks 'open' (why rules differ)"    "! ausyscall aarch64 open --exact"

echo "== ufw + DOCKER-USER (real iptables)"
EXT_IF="$(ip -4 route show default | awk '{print $5; exit}')"
PUBLIC_CONTAINER_PORTS="80 443"; PUBLIC_HOST_PORTS="80/tcp 443/tcp"; SSH_ROOT_FROM_CIDRS=""
sed -i 's/^IPV6=.*/IPV6=no/' /etc/default/ufw
t "firewall_apply enables ufw"                    "UFW_MODE=keep firewall_apply && ufw_active"
t "docker_firewall_apply loads DOCKER-USER"       "docker_firewall_apply"
t "DOCKER-USER has accept 80/443 then DROP"       "iptables -S DOCKER-USER | grep -q 'ctorigdstport 443 -j ACCEPT' && iptables -S DOCKER-USER | grep -q -- '-i $EXT_IF -j DROP'"
t "re-apply is idempotent (one block)"            "docker_firewall_apply && [[ \$(grep -c 'BEGIN UFW AND DOCKER' /etc/ufw/after.rules) == 1 ]]"
PANEL_PORTS=3000; PLATFORM=dokploy
t "panel port route-deny applied + detected"      "platform_block_panel_ports && ufw_has '^3000/tcp[[:space:]]+DENY FWD'"
t "ssh port allowed, rate limited"                "ufw_has '^2222/tcp[[:space:]]+LIMIT'"

echo "== end-to-end dry run (whole entrypoint, changes nothing)"
t "dokploy dry-run completes"  "./setup.sh --ssh-key /tmp/k.pub --skip audit --dry-run --yes | grep -q 'Dry run complete'"
t "coolify dry-run completes"  "dist/vps-setup.sh --ssh-key /tmp/k.pub --platform coolify --skip audit --dry-run --yes | grep -q 'Dry run complete'"
if dpkg --compare-versions "$(. /etc/os-release; echo "$VERSION_ID")" ge 24.04; then
  t "podman dry-run completes"   "./setup.sh --ssh-key /tmp/k.pub --runtime podman --skip audit --dry-run --yes | grep -q 'Dry run complete'"
else
  t "podman refused on this release" "! ./setup.sh --ssh-key /tmp/k.pub --runtime podman --skip audit --dry-run --yes"
fi
t "runtime none dry-run completes" "./setup.sh --ssh-key /tmp/k.pub --runtime none --skip audit --dry-run --yes | grep -q 'Dry run complete'"
t "preflight refuses audit in a container"  "! ./setup.sh --ssh-key /tmp/k.pub --dry-run --yes"
t "dry-run left sshd untouched" "[[ ! -e /etc/ssh/sshd_config.d/00-hardening.conf ]]"

echo "== maintain"
t "maintain --help"                          "./setup.sh maintain --help | grep -q 'platform-upgrade'"
t "maintain rejects unknown option"          "! ./setup.sh maintain --frobnicate"
t "maintain dry-run completes"               "./setup.sh maintain --dry-run --yes | grep -q 'Dry run complete'"
t "bundled maintain dry-run completes"       "dist/vps-setup.sh maintain --dry-run --yes | grep -q 'Dry run complete'"
t "maintain dry-run left no run directory"   "! ls -d /root/vps-maintain-* 2>/dev/null"
t "--platform-upgrade refused without a PaaS" "! ./setup.sh maintain --platform-upgrade --dry-run --yes"
t "--docker refused without docker-ce"       "! ./setup.sh maintain --docker --dry-run --yes"
t "deb_major parses epoch + suffix"          "[[ \$(deb_major '5:29.1.2-1~ubuntu.24.04~noble') == 29 ]]"
VPS_STATE_FILE=/tmp/st/state.env
t "state: partial run keeps earlier modules" "SELECTED='base ssh aide'; write_state && SELECTED='base firewall'; write_state && grep -q '^SELECTED=.*ssh' \$VPS_STATE_FILE && grep -q '^SELECTED=.*firewall' \$VPS_STATE_FILE"
t "state: file is root-only"                 "[[ \$(stat -c %a \$VPS_STATE_FILE) == 600 ]]"
t "state: group-writable file refused"       "chmod 620 \$VPS_STATE_FILE; ! ( load_state ); chmod 600 \$VPS_STATE_FILE"

echo
echo "== $PASS passed, $FAIL failed"
exit $(( FAIL > 0 ))
