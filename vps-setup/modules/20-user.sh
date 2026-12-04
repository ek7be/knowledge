# shellcheck shell=bash
# user: admin account, passwordless sudo, SSH public key.

user_check() {
  [[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "Invalid --user '$ADMIN_USER'"
  [[ "$ADMIN_USER" != "root" ]] || die "--user root is not supported (root SSH login is disabled)"
  [[ -n "$SSH_PUBLIC_KEY_PATH" ]] || die "--ssh-key is required (prevents lockout once passwords are disabled)"
  [[ -f "$SSH_PUBLIC_KEY_PATH" ]] || die "SSH key file not found: $SSH_PUBLIC_KEY_PATH"

  # 'ssh-keygen -l' happily fingerprints a PRIVATE key too, so the original
  # validation would have appended a private key into authorized_keys.
  if grep -q "PRIVATE KEY" "$SSH_PUBLIC_KEY_PATH"; then
    die "$SSH_PUBLIC_KEY_PATH is a PRIVATE key. Pass the .pub file, and remove the private key from this server."
  fi
  ssh-keygen -l -f "$SSH_PUBLIC_KEY_PATH" >/dev/null 2>&1 || die "Not a valid SSH public key: $SSH_PUBLIC_KEY_PATH"
}

user_apply() {
  section "👤 user: admin account '$ADMIN_USER'"

  if id "$ADMIN_USER" &>/dev/null; then
    ok "User exists: $ADMIN_USER"
  else
    run adduser --disabled-password --gecos "" "$ADMIN_USER"
    ok "Created user: $ADMIN_USER"
  fi
  # Also for pre-existing users (the original only did this on creation).
  run usermod -aG sudo "$ADMIN_USER"

  # Validate the sudoers line BEFORE it lands in /etc/sudoers.d: an invalid
  # file there breaks sudo for everyone until it is removed.
  local sudoers="/etc/sudoers.d/90-${ADMIN_USER}-nopasswd" tmp
  tmp="$(mktemp)"
  printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$ADMIN_USER" >"$tmp"
  visudo -c -f "$tmp" >/dev/null || { rm -f "$tmp"; die "Generated sudoers line is invalid"; }
  if write_file "$sudoers" 0440 <"$tmp"; then ok "Passwordless sudo configured"; else ok "Passwordless sudo already configured"; fi
  rm -f "$tmp"

  # authorized_keys: append each key line that is not present yet.
  local home ssh_dir auth
  home="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
  [[ -n "$home" ]] || die "Cannot resolve home of $ADMIN_USER"
  ssh_dir="$home/.ssh"; auth="$ssh_dir/authorized_keys"
  run install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "$ssh_dir"
  [[ "${DRY_RUN:-false}" == "true" ]] && return 0

  backup_once "$auth"
  touch "$auth"
  # If the file does not end in a newline, '>>' would glue the new key onto
  # the last existing key and corrupt BOTH lines.
  if [[ -s "$auth" && "$(tail -c1 "$auth" | od -An -c | tr -d ' ')" != '\n' ]]; then
    printf '\n' >>"$auth"
  fi
  local added=0 line
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "${line// }" || "$line" == \#* ]] && continue   # blank lines would match anything with -x
    if ! grep -qxF -- "$line" "$auth"; then
      printf '%s\n' "$line" >>"$auth"
      added=$((added + 1))
    fi
  done <"$SSH_PUBLIC_KEY_PATH"
  chmod 600 "$auth"
  chown "$ADMIN_USER:$ADMIN_USER" "$auth"
  ok "authorized_keys: $added key(s) added, existing keys preserved"
  info "Fingerprint: $(ssh-keygen -lf "$SSH_PUBLIC_KEY_PATH" | awk '{print $2}')"
}

user_verify() {
  local auth
  auth="$(getent passwd "$ADMIN_USER" | cut -d: -f6)/.ssh/authorized_keys"
  check "admin user $ADMIN_USER exists"            "id '$ADMIN_USER'"
  check "$ADMIN_USER is in the sudo group"          "id -nG '$ADMIN_USER' | tr ' ' '\n' | grep -qx sudo"
  check "sudoers drop-in validates"                 "visudo -c -f '/etc/sudoers.d/90-${ADMIN_USER}-nopasswd'"
  check "authorized_keys mode 600, owned by user"   "[[ \$(stat -c '%a %U' '$auth') == '600 $ADMIN_USER' ]]"
  check "authorized_keys contains the supplied key" "grep -qxF -- \"\$(grep -v '^#' '$SSH_PUBLIC_KEY_PATH' | head -1)\" '$auth'"
}
