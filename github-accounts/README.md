# github-accounts

Use several GitHub accounts over SSH on one macOS or Linux machine. Each
account gets its own key, an SSH alias (`work.github.com`), and a commit
identity that follows the alias. This automates
[SETUP-GUIDE.md](SETUP-GUIDE.md), which explains the steps in detail and how
to do them by hand.

## Quick start

It is a single file. Run it from here, or put it on your `PATH`:

```bash
mkdir -p ~/.local/bin && cp github-accounts/github-accounts ~/.local/bin/
```

Then:

```bash
github-accounts add personal --dry-run    # show what would change
github-accounts add personal              # key, config, agent, GitHub login
github-accounts add work
github-accounts status                    # who does GitHub say I am?
```

`add` pauses while you paste the public key into GitHub. It is safe to
re-run: an existing `~/.ssh/id_ed25519_github_<label>` key is reused, never
overwritten. Any label works, such as `add client-x`.

## Commands

| Command | Does |
|---|---|
| `add LABEL` | set up an account, or repair or update its configuration |
| `status` | keys, identities and logins, plus the current repository |
| `clone LABEL OWNER/REPO [DIR]` | clone with that account; also takes a GitHub URL |
| `use LABEL` | switch the current repository's remote to that account |
| `doctor` | check permissions, agent, aliases, identity and logins; exits 1 on problems |
| `remove LABEL` | remove the configuration; deletes the key pair only if you confirm it |

`--help` lists the options.

## What it changes

| File | Change |
|---|---|
| `~/.ssh/id_ed25519_github_<label>` | the key pair |
| `~/.ssh/github-accounts.conf` | generated aliases; do not edit |
| `~/.ssh/config` | one `Include` line at the top |
| `~/.gitconfig` | two `includeIf` rules per account |
| `~/.config/github-accounts/` | one `<label>.gitconfig` per account, and `backups/` of every file before a change |

## Good to know

- **Passphrases** are typed into `ssh-keygen` and `ssh-add`, never into this
  script. On macOS they are saved in Keychain unless you pass `--no-keychain`.
- **The identity follows the remote.** A new repository uses your default
  identity until it has a remote, so add the remote before the first commit.
- **Git older than 2.36** (such as Ubuntu 22.04's) cannot do that. There,
  `clone` and `use` set the identity in each repository instead.
- **A repository's own `user.email` wins.** `use` offers to remove it.

## Tests

```bash
github-accounts/tests/test.sh    # this machine, in a throwaway home folder
github-accounts/tests/run.sh     # the same, plus shellcheck and Ubuntu 22.04/24.04 (Docker)
```

The tests never contact GitHub or touch your real `~/.ssh`, agent or Keychain.
