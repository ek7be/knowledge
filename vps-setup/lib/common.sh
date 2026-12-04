# shellcheck shell=bash
# Shared helpers: logging, prompts, idempotent file writes, backups, checks.
# Sourced by setup.sh (or inlined by build.sh). Defines functions only.

#--------------------------------------------------------------------------
# Logging
#--------------------------------------------------------------------------
section() { printf '\n================================================\n%s\n================================================\n' "$*"; }
info()    { printf 'ℹ️  %s\n' "$*"; }
ok()      { printf '✅ %s\n' "$*"; }
warn()    { printf '⚠️  WARNING: %s\n' "$*" >&2; }
die()     { printf '❌ ERROR: %s\n' "$*" >&2; exit 1; }

# Run a command, or only print it in --dry-run mode.
run() {
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    printf '   [dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

#--------------------------------------------------------------------------
# Prompts
#
# The original script used bare 'read -p'. Run through 'curl | bash' that
# reads the next lines of the SCRIPT as the answer; run from automation it
# blocks forever. All prompts go through here: --yes answers them, and with
# no terminal attached the default is taken (or the run aborts if there is
# no safe default).
#--------------------------------------------------------------------------

# ask <var> <prompt> <default-or-empty>
ask() {
  local __var="$1" __prompt="$2" __default="${3:-}" __reply=""
  if [[ "${ASSUME_YES:-false}" == "true" ]]; then
    __reply="$__default"
  elif [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null; then
    read -r -p "$__prompt " __reply </dev/tty || true
    [[ -z "$__reply" ]] && __reply="$__default"
  else
    [[ -n "$__default" ]] || die "No terminal to answer: '$__prompt' (re-run with --yes or set the option explicitly)"
    __reply="$__default"
  fi
  printf -v "$__var" '%s' "$__reply"
}

# confirm_word <word> <prompt>: require the operator to type <word>.
# --yes satisfies it (that is what --yes means: you reviewed and accept).
confirm_word() {
  local word="$1" prompt="$2" reply=""
  [[ "${ASSUME_YES:-false}" == "true" ]] && return 0
  [[ -r /dev/tty ]] || die "Confirmation '$word' needed but no terminal is attached (use --yes or a pinned hash)"
  read -r -p "$prompt " reply </dev/tty || true
  [[ "$reply" == "$word" ]]
}

#--------------------------------------------------------------------------
# Files
#--------------------------------------------------------------------------

# backup_once <path>: copy to $BACKUP_DIR the first time this run sees it.
backup_once() {
  local src="$1" dst
  [[ -e "$src" ]] || return 0
  dst="$BACKUP_DIR/$(printf '%s' "$src" | sed 's|^/||; s|/|__|g')"
  [[ -e "$dst" ]] || cp -a "$src" "$dst"
}

# write_file <path> <mode> < content
# Writes stdin to <path> only if the content differs. Returns 0 if the file
# changed, 1 if it was already identical - so callers restart a service only
# when needed (the original restarted Docker, and with it every container,
# on every re-run).
write_file() {
  local path="$1" mode="$2" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$path" ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    return 1
  fi
  if [[ "${DRY_RUN:-false}" == "true" ]]; then
    printf '   [dry-run] would write %s\n' "$path"
    rm -f "$tmp"
    return 0
  fi
  backup_once "$path"
  mkdir -p "$(dirname "$path")"
  install -m "$mode" -o root -g root "$tmp" "$path"
  rm -f "$tmp"
  return 0
}

#--------------------------------------------------------------------------
# State probes
#
# Never 'cmd | grep -q' under pipefail: grep exits at the first match, cmd
# can die of SIGPIPE, and the pipeline then reports failure for a MATCH.
# Capture the output first, then test it.
#--------------------------------------------------------------------------
ufw_active()     { [[ "$(ufw status 2>/dev/null || true)" == *"Status: active"* ]]; }
ufw_has()        { grep -qE -- "$1" <<<"$(ufw status 2>/dev/null || true)"; }
port_listening() { [[ -n "$(ss -Htln "sport = :$1" 2>/dev/null || true)" ]]; }

#--------------------------------------------------------------------------
# apt
#--------------------------------------------------------------------------

# Non-interactive, keep locally modified config files. Without this,
# 'apt full-upgrade -y' on a provider image can stop at a dpkg conffile
# prompt (sshd_config is the classic one) and hang an unattended run.
apt_get() {
  DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
    apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

#--------------------------------------------------------------------------
# Verification
#
# check <label> <shell-condition-string>
#
# The original verify() took "label cmd args..." and callers wrote
#   verify "label" ss -tln | grep -q ":2222 "
# where the pipe applies to verify's OUTPUT, not to the command. grep then
# fails on the "✅ label" text and set -e aborted the whole script at the
# first such line, every run. Passing the condition as ONE string, evaluated
# inside a subshell, makes pipelines behave as written.
#--------------------------------------------------------------------------
VERIFY_FAILURES=0
VERIFY_LOG=()

check() {
  local label="$1" cond="$2"
  if ( set +o pipefail; eval "$cond" ) >/dev/null 2>&1; then
    printf '  ✅ %s\n' "$label"
  else
    printf '  ❌ %s\n' "$label"
    VERIFY_FAILURES=$((VERIFY_FAILURES + 1))
    VERIFY_LOG+=("$label")
  fi
}

#--------------------------------------------------------------------------
# Remote installers: download -> show hash -> verify or confirm -> run
#--------------------------------------------------------------------------

# run_installer <name> <url> <expected-sha256-or-empty> [args...]
run_installer() {
  local name="$1" url="$2" expected="$3"
  shift 3
  local file actual
  file="$(mktemp "/root/${name}-installer.XXXXXX.sh")"

  info "Downloading $name installer from $url"
  curl -fsSL --proto '=https' --tlsv1.2 "$url" -o "$file" || { rm -f "$file"; die "Download failed: $url"; }
  chmod 700 "$file"
  actual="$(sha256sum "$file" | awk '{print $1}')"
  info "$name installer: $(stat -c%s "$file") bytes, sha256 $actual"

  if [[ -n "$expected" ]]; then
    [[ "$actual" == "$expected" ]] || { rm -f "$file"; die "$name installer hash mismatch (expected $expected). Upstream changed or the download was tampered with."; }
    ok "$name installer hash verified"
  else
    warn "No pinned hash for the $name installer - this runs remote code as root."
    info "Review it now in another terminal:  less $file"
    info "Pin it for next time:  ${name^^}_EXPECTED_HASH=$actual"
    confirm_word "EXECUTE" "   Type 'EXECUTE' to run it:" || { rm -f "$file"; die "$name installation cancelled"; }
    printf '%s  %s\n' "$actual" "$url" >>"/root/installer-hashes.txt"
    chmod 600 /root/installer-hashes.txt
  fi

  if bash "$file" "$@"; then
    rm -f "$file"
    ok "$name installer finished"
  else
    die "$name installer failed (kept at $file)"
  fi
}
