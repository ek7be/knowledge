# shellcheck shell=bash
# aide: file integrity monitoring. Runs LAST so the baseline already contains
# the platform - the original initialised AIDE before Dokploy was installed,
# so the first daily report was guaranteed to be a wall of expected changes.

AIDE_EXCLUDES_FILE=/etc/aide/aide.conf.d/99_vps_setup_excludes

aide_check() { :; }

aide_render_excludes() {
  local p
  echo "# Managed by vps-setup (aide module): volatile paths only."
  for p in /var/lib/docker /var/lib/containerd /var/log /var/cache /var/tmp /tmp /run /proc /sys /dev \
           /var/lib/systemd /var/lib/dpkg /var/lib/apt /var/lib/unattended-upgrades /var/backups \
           /var/lib/aide /var/lib/fail2ban /var/lib/crowdsec/data /swapfile \
           /var/lib/containers '/home/[^/]+/\.local/share/containers' ${AIDE_PLATFORM_EXCLUDES:-}; do
    printf '!%s(/|$)\n' "$p"
  done
}

aide_apply() {
  section "📋 aide: file integrity baseline"
  run apt_get install aide
  [[ "${DRY_RUN:-false}" == "true" ]] && { aide_render_excludes | sed 's/^/   [dry-run] /'; return 0; }

  rm -f /etc/aide/aide.conf.d/99-docker-noise        # v3 file
  aide_render_excludes | write_file "$AIDE_EXCLUDES_FILE" 0644 || true

  # 'aide --config-check' can exit 0 while printing an error, so read the
  # output - from a file, not 'tee | grep -q', whose early exit could SIGPIPE
  # tee and flip the pipeline result under pipefail.
  local log="$BACKUP_DIR/aide-config-check.log"
  aide --config-check --config=/etc/aide/aide.conf >"$log" 2>&1 || true
  if grep -qi "error" "$log"; then
    rm -f "$AIDE_EXCLUDES_FILE"
    die "AIDE config invalid with our excludes - see $log"
  fi

  info "Building AIDE baseline (several minutes)..."
  # -y -f: never stop at "overwrite existing database?" on a re-run.
  aideinit -y -f >"$BACKUP_DIR/aideinit.log" 2>&1 || die "aideinit failed - see $BACKUP_DIR/aideinit.log"
  [[ -f /var/lib/aide/aide.db.new ]] && mv -f /var/lib/aide/aide.db.new /var/lib/aide/aide.db
  [[ -f /var/lib/aide/aide.db ]] || die "AIDE database missing after aideinit"
  chmod 600 /var/lib/aide/aide.db
  cp /var/lib/aide/aide.db "$BACKUP_DIR/aide.db.initial" && chmod 400 "$BACKUP_DIR/aide.db.initial"

  # Ubuntu's aide-common already ships a daily check (dailyaidecheck timer on
  # 24.04, cron on 22.04). Keep that one instead of adding a second runner.
  if systemctl cat dailyaidecheck.timer >/dev/null 2>&1; then
    systemctl enable --now dailyaidecheck.timer >/dev/null 2>&1 || true
    ok "Daily check: dailyaidecheck.timer (reports to root's mail / journal)"
  elif [[ -x /etc/cron.daily/dailyaidecheck ]]; then
    ok "Daily check: /etc/cron.daily/dailyaidecheck"
  else
    warn "No packaged daily AIDE check found - schedule 'aide --check' yourself"
  fi
  # Remove the v3 duplicates and its weekly job (which re-ran a full scan to
  # produce databases nobody applied).
  rm -f /etc/cron.daily/aide-check /etc/cron.weekly/aide-update
  ok "AIDE baseline ready. After a reviewed change:  aide --update && mv /var/lib/aide/aide.db.new /var/lib/aide/aide.db"
}

aide_verify() {
  check "AIDE database present"  "[[ -s /var/lib/aide/aide.db ]]"
  check "AIDE config valid"      "[[ \$(aide --config-check --config=/etc/aide/aide.conf 2>&1) != *[Ee][Rr][Rr][Oo][Rr]* ]]"
}
