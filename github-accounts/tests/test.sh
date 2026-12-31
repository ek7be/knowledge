#!/usr/bin/env bash
# Tests for github-accounts. Everything happens in a throwaway home folder with
# its own SSH agent; the network, browser, clipboard and Keychain are stubbed.
# shellcheck disable=SC2016,SC2034  # stubs and checks are expanded later on purpose
set -uo pipefail
SCRIPT="$(cd "$(dirname "$0")/.." && pwd)/github-accounts"
BASH_BIN="${TEST_BASH:-/bin/bash}"

T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"
REAL_SSH="$(command -v ssh)"; REAL_SSH_ADD="$(command -v ssh-add)"
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p') XDG_CONFIG_HOME DISPLAY WAYLAND_DISPLAY; do unset "$v"; done
export HOME="$T/home" STUB_LOG="$T/log" SERVER="$T/server" REAL_SSH REAL_SSH_ADD
export GIT_CONFIG_NOSYSTEM=1 GITHUB_ACCOUNTS_ALLOW_ROOT=1
mkdir -p "$HOME" "$T/bin" "$SERVER"; : >"$STUB_LOG"
unset SSH_AUTH_SOCK SSH_AGENT_PID
eval "$(ssh-agent -s -a "$T/agent")" >/dev/null
trap 'kill "$SSH_AGENT_PID" 2>/dev/null; rm -rf "$T"' EXIT

# ssh finds ~ through the user database, not $HOME, so the stub rewrites it.
cat >"$T/bin/ssh" <<'EOF'
#!/usr/bin/env bash
last="${!#}"
case " $* " in
  *" -G "*)
    [ -f "$HOME/.ssh/config" ] || exec "$REAL_SSH" -F /dev/null "$@"
    mkdir -p "$HOME/.flat"
    for f in config github-accounts.conf; do
      [ -f "$HOME/.ssh/$f" ] && sed "s#~/.ssh/github-accounts.conf#$HOME/.flat/github-accounts.conf#; s#~/#$HOME/#" "$HOME/.ssh/$f" >"$HOME/.flat/$f"
    done
    exec "$REAL_SSH" -F "$HOME/.flat/config" "$@" ;;
  *" -T "*)
    label="${last#git@}"; label="${label%.github.com}"
    if [ -f "$SERVER/login-$label" ]; then echo "Hi $(cat "$SERVER/login-$label")! You've successfully authenticated." >&2; exit 1; fi
    echo "git@github.com: Permission denied (publickey)." >&2; exit 255 ;;
esac
case "$last" in
  "git-upload-pack "*) p="${last#git-upload-pack }"; p="${p//\'/}"; exec git-upload-pack "$SERVER/${p#/}" ;;
esac
echo "unexpected ssh call: $*" >&2; exit 99
EOF
cat >"$T/bin/ssh-add" <<'EOF'
#!/usr/bin/env bash
echo "ssh-add $*" >>"$STUB_LOG"
[ "${1:-}" = --apple-use-keychain ] && shift
exec "$REAL_SSH_ADD" "$@"
EOF
for c in open xdg-open pbcopy; do
  printf '#!/bin/sh\necho "%s $*" >>"$STUB_LOG"\n' "$c" >"$T/bin/$c"
done
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"

PASS=0; FAIL=0; OUT=""; RC=0
ga() { OUT="$("$BASH_BIN" "$SCRIPT" "$@" 2>&1 </dev/null)"; RC=$?; }
t() { # t <description> <condition>
  if eval "$2"; then PASS=$((PASS + 1)); echo "  ok    $1"
  else FAIL=$((FAIL + 1)); echo "  FAIL  $1"; printf '%s\n' "--- rc=$RC" "$OUT" "---" | sed 's/^/        /'; fi
}
has() { [[ "$OUT" == *"$1"* ]]; }
snapshot() { (cd "$HOME" && find . -type f ! -path './.flat/*' -exec cksum {} + | sort -k3); }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
add() { ga add "$1" --name "Test User" --email "$2" --no-passphrase --yes; }
ver="$(git --version | awk '{print $3}')"
MODERN=true; case "$ver" in 2.[0-9].*|2.[12][0-9].*|2.3[0-5].*) MODERN=false ;; esac
echo "bash: $("$BASH_BIN" -c 'echo $BASH_VERSION'), git: $ver"

echo "== starting state"
ga;                       t "no command prints help" '[[ $RC -eq 0 ]] && has Usage'
ga status;                t "status with no accounts" '[[ $RC -eq 0 ]] && has "No accounts yet"'
ga use work;              t "unknown account is refused" '[[ $RC -ne 0 ]] && has "No account"'
ga add 'a/../b' --yes;    t "bad label is refused" '[[ $RC -ne 0 ]] && has "Invalid account label"'
ga add gist --yes;        t "real GitHub host is refused as a label" '[[ $RC -ne 0 ]] && has "real GitHub host"'
ga add work --bogus;      t "unknown option is refused" '[[ $RC -ne 0 ]] && has "Unknown option"'
ga add work --name N --email nope --yes; t "bad email is refused" '[[ $RC -ne 0 && ! -d "$HOME/.ssh" ]]'

echo "== add"
mkdir -m 700 "$HOME/.ssh"
printf 'IgnoreUnknown Foo\n\nHost example\n    HostName example.org\n    Foo bar\n\nHost *\n    ServerAliveInterval 42\n' >"$HOME/.ssh/config"
chmod 600 "$HOME/.ssh/config"; cp "$HOME/.ssh/config" "$T/config.orig"
git config --global user.name "Default"; git config --global user.email default@example.com
cp "$HOME/.gitconfig" "$T/gitconfig.orig"
before="$(snapshot)"
ga add personal --name N --email p@example.com --yes --no-passphrase --dry-run
t "dry run changes nothing" '[[ $RC -eq 0 && "$(snapshot)" == "$before" && ! -d "$HOME/.config" ]]'
t "dry run shows the alias" 'has "Host personal.github.com"'
add personal me@example.com
t "add succeeds" '[[ $RC -eq 0 ]]'
t "prints the public key" 'has "$(cat "$HOME/.ssh/id_ed25519_github_personal.pub")"'
t "does not open a browser with --yes" '! grep -qE "^(open|xdg-open)" "$STUB_LOG"'
t "private key and config are private" '[[ "$(mode "$HOME/.ssh/id_ed25519_github_personal")$(mode "$HOME/.ssh/config")$(mode "$HOME/.ssh/github-accounts.conf")" == 600600600 ]]'
t "key is in the agent" 'ssh-add -l | grep -q "$(ssh-keygen -lf "$HOME/.ssh/id_ed25519_github_personal.pub" | cut -d" " -f2)"'
t "original SSH config is backed up" 'find "$HOME/.config/github-accounts/backups" -type f -exec cmp -s {} "$T/config.orig" \; -print | grep -q .'
t "original gitconfig is backed up" 'find "$HOME/.config/github-accounts/backups" -type f -exec cmp -s {} "$T/gitconfig.orig" \; -print | grep -q .'
echo octo-me >"$SERVER/login-personal"; echo octo-work >"$SERVER/login-work"
add work me@work.example
key_sum="$(cksum "$HOME/.ssh/id_ed25519_github_personal")"
add personal me@example.com
t "re-run logs in instead of asking for the key again" '[[ $RC -eq 0 ]] && has "as: octo-me" && ! has "Public key for"'
t "re-run keeps the key" '[[ "$(cksum "$HOME/.ssh/id_ed25519_github_personal")" == "$key_sum" ]]'
before="$(snapshot)"; add personal me@example.com
t "another re-run changes nothing" '[[ "$(snapshot)" == "$before" ]]'
t "Include appears once" '[[ "$(grep -c "^Include" "$HOME/.ssh/config")" == 1 ]]'
rm "$HOME/.ssh/id_ed25519_github_personal.pub"; add personal me@example.com
t "missing public key is recreated" '[[ $RC -eq 0 && -s "$HOME/.ssh/id_ed25519_github_personal.pub" ]]'
g="$(ssh -G work.github.com 2>&1)"
t "work alias selects the work key" '[[ "$g" == *"hostname github.com"* && "$g" == *id_ed25519_github_work* && "$g" != *id_ed25519_github_personal* ]]'
g="$(ssh -G example 2>&1)"
t "existing SSH settings still apply" '[[ "$g" == *"hostname example.org"* && "$g" == *"serveraliveinterval 42"* ]]'

echo "== clone and use"
git init -q "$T/seed"
git -C "$T/seed" -c user.name=s -c user.email=s@s commit -q --allow-empty -m seed
for r in acme/app me/site; do git clone -q --bare "$T/seed" "$SERVER/$r.git"; done
cd "$T" || exit 1
ga clone work acme/app;   t "clone OWNER/REPO" '[[ $RC -eq 0 && "$(git -C app remote get-url origin)" == git@work.github.com:acme/app.git ]]'
t "clone commits as work" '[[ "$(git -C app config user.email)" == me@work.example ]]'
git -C app commit -q --allow-empty -m x
t "a real commit has the work author" '[[ "$(git -C app log -1 --format=%ae)" == me@work.example ]]'
ga clone personal https://github.com/me/site.git "my site"
t "clone a URL into a folder with a space" '[[ $RC -eq 0 && "$(git -C "my site" config user.email)" == me@example.com ]]'
ga clone work not-a-repo; t "bad repository is refused" '[[ $RC -ne 0 ]] && has "is not OWNER/REPO"'
ga clone work https://gitlab.com/a/b; t "other hosts are refused" '[[ $RC -ne 0 ]]'

git init -q "$T/repo"; cd "$T/repo" || exit 1
t "repository without an alias keeps the default identity" '[[ "$(git config user.email)" == default@example.com ]]'
git remote add origin x
for u in git@github.com:acme/app.git git@github.com:acme/app ssh://git@github.com/acme/app.git \
         ssh://git@ssh.github.com:443/acme/app.git https://github.com/acme/app/ git@personal.github.com:acme/app.git; do
  git remote set-url origin "$u"; ga use work
  t "use converts $u" '[[ $RC -eq 0 && "$(git remote get-url origin)" == git@work.github.com:acme/app.git ]]'
done
git remote set-url origin https://user:s3cret@github.com/acme/app.git; ga use work
t "token in the old URL is not printed" '[[ $RC -eq 0 ]] && ! has s3cret'
printf '\nHost old-alias\n    HostName github.com\n' >>"$HOME/.ssh/config"
git remote set-url origin git@old-alias:acme/app.git; ga use work
t "older SSH alias is recognized" '[[ $RC -eq 0 && "$(git remote get-url origin)" == git@work.github.com:acme/app.git ]]'
git remote set-url origin git@gitlab.com:a/b.git; ga use work
t "non-GitHub remote is left alone" '[[ $RC -ne 0 && "$(git remote get-url origin)" == git@gitlab.com:a/b.git ]]'
git remote set-url origin git@github.com:acme/app.git; ga use work --dry-run
t "use --dry-run changes nothing" '[[ "$(git remote get-url origin)" == git@github.com:acme/app.git ]]'
git remote set-url origin ssh://git@work.github.com/acme/app.git
if $MODERN; then
  t "ssh:// remotes also select the identity" '[[ "$(git config user.email)" == me@work.example ]]'
  git config user.email stale@example.com; ga doctor
  t "doctor finds a repository override" '[[ $RC -ne 0 ]] && has "commits use '\''stale@example.com"'
  ga use work --yes
  t "use --yes removes the override" '[[ "$(git config user.email)" == me@work.example ]]'
else
  ga use work
fi

echo "== status and doctor"
ga status;                t "status shows both logins" 'has "logs in as octo-me" && has "logs in as octo-work"'
t "status shows this repository" 'has "account   work" && has me@work.example'
ga doctor;                t "doctor passes on a good setup" '[[ $RC -eq 0 ]] && has "No problems found"'
chmod 644 "$HOME/.ssh/id_ed25519_github_work"; ga doctor --offline
t "doctor finds an exposed key" '[[ $RC -ne 0 ]] && has "chmod 600 ~/.ssh/id_ed25519_github_work"'
chmod 600 "$HOME/.ssh/id_ed25519_github_work"
echo octo-me >"$SERVER/login-work"
ga doctor;                t "doctor finds two accounts sharing a login" '[[ $RC -ne 0 ]] && has "Another account also logs in as octo-me"'
echo octo-work >"$SERVER/login-work"; add work me@work.example; echo octo-me >"$SERVER/login-work"
ga doctor;                t "doctor notices a changed login" '[[ $RC -ne 0 ]] && has "but it was octo-work"'
add work me@work.example; t "add warns when two accounts share a login" 'has "also logs in as octo-me"'
echo octo-work >"$SERVER/login-work"
cp "$HOME/.ssh/config" "$T/good"; { printf 'Host *\n    User x\n'; cat "$T/good"; } >"$HOME/.ssh/config"
ga doctor --offline;      t "doctor finds a misplaced Include" '[[ $RC -ne 0 ]] && has "above its first Host block"'
add work me@work.example; ga doctor
t "add repairs the Include" '[[ $RC -eq 0 && "$(grep -c "^Include" "$HOME/.ssh/config")" == 1 ]]'
cp "$T/good" "$HOME/.ssh/config"
(unset SSH_AUTH_SOCK; ga doctor --offline; [[ $RC -ne 0 ]] && has "No SSH agent")
rc=$?;                    t "doctor reports a missing agent" '[[ $rc -eq 0 ]]'

echo "== remove"
before="$(snapshot)"
ga remove work --dry-run --yes; t "remove --dry-run changes nothing" '[[ "$(snapshot)" == "$before" ]]'
ga remove work --yes;     t "remove keeps the key by default" '[[ $RC -eq 0 && -f "$HOME/.ssh/id_ed25519_github_work" ]]'
t "work alias is gone, personal stays" '! grep -q work.github "$HOME/.ssh/github-accounts.conf" && grep -q personal.github "$HOME/.ssh/github-accounts.conf"'
t "Git rules are gone" '! grep -q work.github "$HOME/.gitconfig"'
ga remove personal --yes --delete-keys
t "remove --delete-keys deletes the pair" '[[ $RC -eq 0 && ! -e "$HOME/.ssh/id_ed25519_github_personal" && ! -e "$HOME/.ssh/id_ed25519_github_personal.pub" ]]'
printf '\nHost old-alias\n    HostName github.com\n' >>"$T/config.orig"
t "SSH config is back to the original" 'cmp -s "$HOME/.ssh/config" "$T/config.orig" && [[ ! -e "$HOME/.ssh/github-accounts.conf" ]]'
t "gitconfig is back to the original" 'cmp -s "$HOME/.gitconfig" "$T/gitconfig.orig"'

echo; echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
