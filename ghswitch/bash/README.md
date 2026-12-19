# ghswitch

Keep two (or more) GitHub accounts apart on one machine, so that one account can never become a
contributor to the other account's repositories by accident.

It is one bash script (bash 3.2+, i.e. the macOS default, Linux, Git Bash) with no dependencies.

## Why accounts end up contributing to each other's repos

| Failure | Cause | What ghswitch does |
|---|---|---|
| Wrong **push credentials** | `git@github.com:...` or an `https://` remote ignores your `Host github-xxx` aliases, so ssh tries *default* keys. A plain `github.com` URL may silently use a local account key. | Refuses pushes that do not go through an account alias; refuses pushes where the repo owner is not that account's namespace; `ssh-snippet` makes a bare `github.com` fail instead of picking a key. |
| Wrong **commit identity** | GitHub credits contributors by author e-mail. One wrong `user.email` and the other account is a contributor. | `pre-commit` blocks a commit if author *or* committer e-mail does not belong to the repo's account. `pre-push` blocks pushing commits that carry the other account's e-mail. `user.useConfigOnly` stops git from guessing an identity. |
| **Forgetting to switch** | Root cause of both. | Each repo is bound to one account (`ghswitch use`), or automatically by directory. A shell switched with `ghswitch env` must agree with the repo, it can never override it. |

Remote URL userinfo is redacted in status and hook diagnostics. Avoid embedding credentials in remote URLs; use a Git credential helper.

## Install

```bash
chmod +x ghswitch ghswitch-selftest.sh      # only needed if your unzip/download dropped the executable bit
mkdir -p ~/bin && cp ghswitch ~/bin/        # ~/bin must be on PATH
ghswitch init            # asks for login, ssh alias, key, name, e-mail, directory per account
ghswitch install         # guard hooks, no fallback identity, per-directory identity
ghswitch ssh-snippet --append             # install fail-closed stanza for a bare github.com
ghswitch setup-ssh                         # generate account ed25519 keys and managed ~/.ssh/config blocks
ghswitch doctor          # offline checks
ghswitch doctor --fix    # safely trim key-path whitespace and install the fail-closed SSH stanza
ghswitch verify          # online: does each alias really log in as the expected user?
ghswitch version         # print the version deployed beside the script
```

`setup-ssh` adds `github.com` and all configured account aliases as exclusions to matching `Host *` patterns.
This keeps wildcard `IdentityFile` settings available for other hosts without leaking them into GitHub SSH
connections. It does not remove those wildcard settings. When an account has no configured key path,
`setup-ssh` generates a separate key under `~/.ssh/ghswitch/` for that account.

`ssh-snippet` prints the stanza by default; `ssh-snippet --append` installs or updates its managed block
in `~/.ssh/config` (or `GHSWITCH_SSH_CONFIG`) and excludes `github.com` from wildcard `Host *` patterns.
`doctor --fix` only applies these known-safe repairs: it trims surrounding whitespace from configured SSH
key paths and installs the fail-closed bare-host stanza if it is missing. Other findings remain manual.

`init` creates a neutral first account named `account`; replace that name and complete the prompted login,
SSH alias, key, name, e-mail, and optional directory values. Use each account's own noreply address,
`<id>+<login>@users.noreply.github.com` (Settings -> Emails shows the id), and never reuse an e-mail across accounts.
If you give each account a directory (for example `~/code/<account-name>`), every repo below it automatically
uses the right identity.

## Everyday use

```bash
ghswitch clone <account-name> <login>/some-repo  # clone through the alias and bind it
ghswitch use <account-name>                      # bind the current repo: identity + remotes rewritten to the alias
ghswitch status                                # who is this repo, what would the guards say
ghswitch audit                                 # does this repo's history contain the other account's commits?

eval "$(ghswitch env <account-name>)"             # switch the current shell (identity + key)
eval "$(ghswitch env --off)"                   # switch back
```

`ghswitch list` displays the number and names of configured accounts by default.
It hides their logins, email addresses, SSH hosts and key paths, and directories.
Use `ghswitch list --details` when you explicitly need to see those details.

`ghswitch use` refuses to bind a repo to an account that does not own it, and changes nothing in that case.
To allow an organisation an account really belongs to:

```bash
git config -f ~/.config/ghswitch/accounts --add account.<account-name>.owner my-org
```

## How the guard works

`ghswitch install` sets a global `core.hooksPath`. Every hook is a small stub that runs `ghswitch hook <name>`;
`pre-commit` and `pre-push` do the checks, and all hooks then run the repository's own hook, if it has one, so
tools such as git-lfs keep working. A one-off override is `GHSWITCH_BYPASS=1 git push ...`.
Set `ghswitch.strict=true` (git config) to also block commits whose e-mail is not tied to any account.

## What it cannot do (important)

This is a client-side guard. It makes the mistake very unlikely; it cannot be a guarantee.

* `git commit --no-verify` and `git push --no-verify` skip hooks. So does `GHSWITCH_BYPASS=1`, on purpose.
* A repository that sets its **own** `core.hooksPath` (for example husky) disables the global guard there.
  `ghswitch status` warns about it.
* Only SSH remotes through your aliases are accepted for GitHub; other hosts are left alone.
* The hard guarantee is on GitHub, which no local script can enforce. Check it once for both accounts:
  * every repo, Settings -> Collaborators: the *other* account must not be listed (also check organisation teams
    and pending invitations); `gh api repos/OWNER/REPO/collaborators` lists them;
  * Settings -> Emails: "Keep my email addresses private" and "Block command line pushes that expose my email";
  * for repos you care about, protect the default branch so only the owner can push.

## Files

* `~/.config/ghswitch/accounts` - the accounts (git-config format; edit it by hand if you like)
* `~/.config/ghswitch/hooks/` - the generated hook stubs
* `~/.config/ghswitch/identity-<account>.gitconfig` - included for each account's directory

`ghswitch uninstall` removes the hooks and directory rules and keeps your accounts file.

## Self-test

```bash
./ghswitch-selftest.sh      # throw-away HOME, no network, never touches your real git or ssh config
```

On a normal machine it runs end-to-end with real `git commit` and `git push` against local bare repositories
(through a fake `ssh` that logs which host alias was used). If the local git does not run hooks it falls back to
calling the guard exactly the way git would, and says so on the first line.
