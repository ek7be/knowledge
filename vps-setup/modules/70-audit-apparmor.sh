# shellcheck shell=bash
# audit: auditd rules (architecture-aware)
# apparmor: make sure AppArmor is on and Docker's profile is in use

AUDIT_RULES=/etc/audit/rules.d/60-vps-setup.rules

audit_check() {
  is_container_virt && die "auditd cannot run inside $VIRT - skip it with --skip audit"
  return 0
}

# Rules are generated per architecture. The original hardcoded x86 syscalls:
# on arm64 (Hetzner CAX, Oracle Ampere...) there is no 'open' syscall and no
# 'stime', auditctl rejects the file, and the script exited at this phase.
audit_render() {
  local arches=(b64) a sc_open="-S openat" bin
  [[ "$ARCH" == "x86_64" ]] && arches+=(b32)
  [[ "$ARCH" == "x86_64" ]] && sc_open="-S open -S openat"

  echo "# Managed by vps-setup (audit module) - arch: $ARCH"
  echo "-w /etc/docker/ -p wa -k docker_config"
  echo "-w /etc/ssh/sshd_config -p wa -k ssh_config"
  echo "-w /etc/ssh/sshd_config.d/ -p wa -k ssh_config"
  for f in /etc/passwd /etc/group /etc/shadow /etc/gshadow; do echo "-w $f -p wa -k identity"; done
  echo "-w /etc/sudoers -p wa -k sudoers"
  echo "-w /etc/sudoers.d/ -p wa -k sudoers"
  echo "-w /etc/localtime -p wa -k time_change"

  # Container CLI execution (the docker group is root-equivalent). Only
  # binaries that exist: a missing exe= path makes auditctl reject the rule.
  for bin in /usr/bin/docker /usr/libexec/docker/cli-plugins/docker-compose /usr/bin/podman; do
    [[ -x "$bin" ]] && echo "-a always,exit -F arch=b64 -S execve -F exe=$bin -k container_exec"
  done

  for a in "${arches[@]}"; do
    if [[ "$a" == b32 ]]; then
      echo "-a always,exit -F arch=b32 -S adjtimex -S settimeofday -S stime -k time_change"
    else
      echo "-a always,exit -F arch=b64 -S adjtimex -S settimeofday -k time_change"
    fi
    echo "-a always,exit -F arch=$a -S clock_settime -k time_change"
    echo "-a always,exit -F arch=$a -S init_module -S finit_module -S delete_module -k modules"
    # Failed access to secrets, path-scoped ('dir=' is for directory trees).
    for e in EACCES EPERM; do
      echo "-a always,exit -F arch=$a $sc_open -F path=/etc/shadow -F exit=-$e -k access_denied"
      echo "-a always,exit -F arch=$a $sc_open -F dir=/etc/sudoers.d -F exit=-$e -k access_denied"
    done
    # Privilege changes by LOGGED-IN users only. Unscoped, setuid/capset fire
    # for every cron job, sshd session and container start on a Docker host.
    echo "-a always,exit -F arch=$a -S setuid -S setgid -S capset -F auid>=1000 -F auid!=unset -k privilege_change"
  done
  # '-e 2' (immutable) intentionally not set: rules could then only change by reboot.
}

audit_apply() {
  section "📊 audit: auditd rules"
  run apt_get install auditd
  [[ "${DRY_RUN:-false}" == "true" ]] && { audit_render | sed 's/^/   [dry-run] /'; return 0; }
  # Remove the v3 file (it contained the arm64-incompatible and no-op rules).
  rm -f /etc/audit/rules.d/99-security.rules
  audit_render | write_file "$AUDIT_RULES" 0640 || true
  systemctl enable --now auditd >/dev/null 2>&1 || true
  local log="$BACKUP_DIR/augenrules.log"
  augenrules --load >"$log" 2>&1 || die "augenrules --load failed - see $log"
  grep -qi "error" "$log" && die "auditctl reported errors - see $log"
  [[ "$(auditctl -l 2>/dev/null || true)" == *key=identity* ]] || die "audit rules are not live in the kernel (check for a 'never,task' rule)"
  ok "Audit rules live ($(auditctl -l | grep -c '^-') rules)"
}

audit_verify() {
  check "auditd running"                  "systemctl is-active --quiet auditd"
  check "audit rules live in kernel"      "auditctl -l | grep -q 'key=identity'"
  check "no 'never,task' rule suppressing audit" "! auditctl -l | grep -q 'never,task'"
}

#==========================================================================
# apparmor
#==========================================================================
apparmor_check() { :; }

apparmor_apply() {
  section "🛡️  apparmor"
  run apt_get install apparmor apparmor-utils
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0
  if ! aa-enabled >/dev/null 2>&1; then
    systemctl enable --now apparmor >/dev/null 2>&1 || true
  fi
  if ! aa-enabled >/dev/null 2>&1; then
    warn "AppArmor is not enabled in this kernel - continuing without it"
    return 0
  fi
  ok "AppArmor enabled"
  # docker-ce compiles 'docker-default' into dockerd; there is no file in
  # /etc/apparmor.d to manage. Just report. ('|| true': in the original an
  # empty grep here tripped set -e and silently ended the script.)
  local status
  status="$(aa-status 2>/dev/null || true)"
  if grep -qE '^[[:space:]]*docker-default' <<<"$status"; then
    ok "Docker's docker-default profile is loaded"
  else
    info "docker-default loads with the first container (check: aa-status | grep docker-default)"
  fi
}

apparmor_verify() {
  check "AppArmor enabled" "aa-enabled"
}
