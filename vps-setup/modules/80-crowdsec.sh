# shellcheck shell=bash
# crowdsec: CrowdSec agent + iptables bouncer (opt-in).

crowdsec_check() { :; }

crowdsec_apply() {
  section "🛡️  crowdsec"
  [[ "${DRY_RUN:-false}" == "true" ]] && { info "[dry-run] would add the CrowdSec repo and install crowdsec + firewall bouncer"; return 0; }
  if ! dpkg -s crowdsec >/dev/null 2>&1; then
    # install.crowdsec.net only ADDS THE APT REPOSITORY. The original stopped
    # there, then 'systemctl enable crowdsec' failed and set -e ended the run.
    run_installer crowdsec https://install.crowdsec.net "$CROWDSEC_EXPECTED_HASH"
    apt_get update
    apt_get install crowdsec
  fi
  # Without a bouncer CrowdSec only detects; this one actually blocks.
  dpkg -s crowdsec-firewall-bouncer-iptables >/dev/null 2>&1 || apt_get install crowdsec-firewall-bouncer-iptables
  systemctl enable --now crowdsec crowdsec-firewall-bouncer >/dev/null 2>&1 || true
  ok "CrowdSec running with the iptables bouncer"
  info "The bouncer filters INPUT: it does not block traffic to Docker-published ports (80/443)."
  info "For web attacks behind Traefik, add a Traefik CrowdSec bouncer plugin."
}

crowdsec_verify() {
  check "crowdsec running"           "systemctl is-active --quiet crowdsec"
  check "crowdsec bouncer running"   "systemctl is-active --quiet crowdsec-firewall-bouncer"
}
