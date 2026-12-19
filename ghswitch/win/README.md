# ghswitch for Windows

Keep multiple GitHub accounts separate on one Windows machine. Each repository is bound to one account. Global Git hooks enforce the account boundary before commits and pushes.

This is a native PowerShell port of `ghswitch` 1.0.0. It uses the same Git-config account format as the Bash implementation.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1 or PowerShell 7
- Git for Windows (Git must be on `PATH`; the hook bridge uses Git for Windows' `sh.exe`)
- Windows OpenSSH Client (`ssh.exe`) for SSH diagnostics and authentication

WSL and GitHub CLI are not required.

## Install

Place `ghswitch.ps1` and `ghswitch.cmd` in a stable directory, for example:

```text
C:\Users\<you>\bin\ghswitch\
    ghswitch.ps1
    ghswitch.cmd
```

Add that directory to your user `PATH`, then open a new PowerShell session:

```powershell
ghswitch version
ghswitch init
```

Alternatively, invoke the script directly:

```powershell
& "$HOME\bin\ghswitch\ghswitch.ps1" init
```

`ghswitch.cmd` is a command-line shim. For PowerShell, `ghswitch.ps1` can also be called directly with `&`.

## Configure SSH

Create or edit `$HOME\.ssh\config`. Define one alias per account, with a dedicated key:

```sshconfig
Host github-account
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    IdentityAgent none
```

The aliases must match the `host` values in the ghswitch account configuration.

After `ghswitch init`, edit the generated account file if necessary:

```powershell
notepad "$HOME\.config\ghswitch\accounts"
```

The file uses Git config syntax:

```ini
[account "account"]
    host = github-account
    login = <your-github-login>
    key = ~/.ssh/id_ed25519
    name = Your Name
    email = REPLACE_ME+<your-github-login>@users.noreply.github.com
    dir = ~/code/<account-name>
```

`owner` can be repeated to allow an account to push to an organization namespace:

```ini
[account "account-a"]
    owner = your-organization
```

Use the exact GitHub noreply address associated with each account. Replace any `REPLACE_ME` placeholder.

## Install the guards

```powershell
ghswitch setup-ssh             # generate ed25519 keys and update ~/.ssh/config
ghswitch install
ghswitch ssh-snippet --append  # install the fail-closed stanza directly
ghswitch doctor --fix          # trim key-path whitespace and install the fail-closed stanza if missing
```

`setup-ssh` keeps existing private keys unless `--force` is supplied. Use `setup-ssh --force`
to replace keys and managed SSH blocks for every configured account. It also excludes `github.com`
and all configured account aliases from matching `Host *` patterns, while preserving wildcard
settings for other hosts.

`ghswitch ssh-snippet` prints the fail-closed stanza; `--append` installs or updates a managed block in
`$HOME\.ssh\config` (or `GHSWITCH_SSH_CONFIG`) and excludes `github.com` from wildcard `Host *` patterns.
`ghswitch doctor --fix` applies only these recognized repairs: trims surrounding whitespace from configured
SSH key paths and installs the fail-closed stanza if missing. Other findings remain manual.

The stanza is:

```sshconfig
Host github.com
    IdentityFile NUL
    IdentitiesOnly yes
    IdentityAgent none
```

The intent is to make a remote that uses bare `github.com` fail instead of silently authenticating with a default key. **Validate this on the installed Windows OpenSSH build**:

```powershell
ssh -G github.com | Select-String '^(hostname|identityfile|identitiesonly|identityagent) '
ghswitch doctor
ghswitch verify
```

The bare-host `NUL` behavior is Windows-specific and must be confirmed on the target machine. If `doctor` does not report the bare host as fail-closed, do not treat the fallback protection as installed.

`install` configures:

- Global `core.hooksPath` to the ghswitch hook directory.
- `user.useConfigOnly=true`, preventing Git from guessing an identity.
- `includeIf.gitdir/i:` rules for configured account directories.
- Hook launchers for Git's client-side hooks.

If another global `core.hooksPath` is already configured, installation stops unless `--force` is supplied. `--force` replaces that hook path.

## Daily use

Bind the current repository to an account:

```powershell
cd C:\Users\<you>\code\my-repo
ghswitch use <account-name>
```

This sets the local Git author name, email and `ghswitch.account`, and rewrites GitHub remotes that use bare GitHub or another configured account alias to the selected account's SSH alias. Foreign-owned remotes are refused unless `--force` is used; forced foreign remotes remain blocked by the push guard.

Clone and bind in one step:

```powershell
ghswitch clone <account-name> owner/repo
ghswitch clone <account-name> https://github.com/owner/repo.git C:\src\repo
```

Inspect and verify:

```powershell
ghswitch list
ghswitch status
ghswitch doctor
ghswitch verify
ghswitch audit
```

## Switch the current PowerShell session

`env` prints PowerShell statements. Evaluate them in the current session:

```powershell
Invoke-Expression (& ghswitch.ps1 env <account-name>)
```

Clear the shell override:

```powershell
Invoke-Expression (& ghswitch.ps1 env --off)
```

If `ghswitch.ps1` is not directly resolvable by command name, use its full path:

```powershell
Invoke-Expression (& "$HOME\bin\ghswitch\ghswitch.ps1" env <account-name>)
```

This changes only the current PowerShell process environment. It does not persist user or machine environment variables. A repository's explicit `ghswitch.account` binding always takes precedence; a conflicting shell account blocks the guarded operation.

## Enforcement rules

- A repository is bound to one configured account.
- Author and committer emails must belong to that account.
- A push must use that account's SSH host alias.
- Pushes to bare `github.com` and HTTPS remotes are blocked.
- The remote owner must equal the account's GitHub login or be an explicitly configured `owner`.
- Outgoing commits carrying another configured account's email are blocked.
- Unknown outgoing commit emails warn by default; set `ghswitch.strict=true` in the repository to block them.
- `GHSWITCH_STRICT=1` enables strict mode for the current process.
- `GHSWITCH_BYPASS=1` bypasses the ghswitch guard for a deliberate one-off operation.
- `git --no-verify` can bypass Git hooks and is outside ghswitch's control.
- Remote URL userinfo is redacted in status and hook diagnostics. Avoid embedding credentials in remote URLs; use a Git credential helper.

The guard is installed through global Git hooks. The hook bridge invokes PowerShell for the ghswitch checks and then invokes the repository's original hook when one exists.

## Commands

| Command | Purpose |
|---|---|
| `ghswitch init` | Create or update account configuration |
| `ghswitch install [--force]` | Install global hooks and directory identity rules |
| `ghswitch uninstall` | Remove ghswitch hook-path and generated identity includes |
| `ghswitch use <account> [--force]` | Bind the current repository |
| `ghswitch clone <account> <owner/repo\|url> [dir]` | Clone and bind |
| `ghswitch env <account>` | Print PowerShell statements to select an account in the current shell |
| `ghswitch env --off` | Print statements to clear the shell override |
| `ghswitch status` | Show repository binding, remotes and commit guard result |
| `ghswitch doctor [--fix]` | Offline diagnostics; `--fix` applies recognized safe repairs |
| `ghswitch verify` | Test the GitHub login returned by each SSH alias |
| `ghswitch audit` | Find commits authored or committed by another configured account |
| `ghswitch list [--details]` | Show configured account names; `--details` explicitly shows their identifiers and key paths |
| `ghswitch ssh-snippet [--append]` | Print or install the bare-host fail-closed SSH stanza |
| `ghswitch setup-ssh [--force]` | Generate account keys and update SSH config |
| `ghswitch version` | Print version |

## Configuration locations

Default account file:

```text
%USERPROFILE%\.config\ghswitch\accounts
```

Default state and hooks directory:

```text
%USERPROFILE%\.config\ghswitch\
%USERPROFILE%\.config\ghswitch\hooks\
```

Override them with process environment variables before invoking ghswitch:

```powershell
$env:GHSWITCH_CONFIG = 'D:\config\ghswitch\accounts'
$env:GHSWITCH_HOOKS = 'D:\config\ghswitch\hooks'
```

`GHSWITCH_SSH_CONFIG` optionally selects a custom OpenSSH config file for `ghswitch doctor` and `ghswitch verify`.

## Important Windows notes and current limitations

- The global hooks use Git for Windows' POSIX shell launcher, then call `powershell.exe`. Git for Windows is therefore required for installed hooks.
- Hook chaining targets the repository's common Git directory `hooks` folder. Hooks must be executable to Git for Windows. The pre-push bridge buffers stdin in a temporary file so the ghswitch check and original hook both receive the ref-update data.
- PowerShell 5.1 and PowerShell 7 are supported for interactive commands; the hook launcher currently calls `powershell.exe` (Windows PowerShell 5.1) to maximize compatibility.
- SSH `IdentityFile NUL` is a Windows OpenSSH-specific fail-closed mechanism. Confirm its effective configuration and rejection behavior with `ghswitch doctor` and `ghswitch verify` before relying on it.
- Git worktrees, custom per-repository `core.hooksPath`, complex hook managers, and hooks that depend on unusual stdin or executable semantics need explicit validation in the target environment.
- `GHSWITCH_SSH_CONFIG` override from the Bash implementation is not included in this initial PowerShell port.
- This package has not been executed on a Windows host in this delivery environment. Run the validation commands below before using it to protect production repositories.

## Uninstall

```powershell
ghswitch uninstall
```

This removes ghswitch's global `core.hooksPath` setting when it points to the managed hooks directory, removes generated `includeIf` entries and identity files, and retains the account file. It intentionally leaves `user.useConfigOnly` unchanged.

## Validation checklist

Run on Windows PowerShell 5.1 and PowerShell 7:

```powershell
ghswitch init
ghswitch install
ghswitch doctor
ghswitch verify
```

Then test in disposable repositories:

1. Correct account commit and push pass.
2. Foreign author or committer email blocks commit.
3. Push through another account's alias blocks.
4. Bare `github.com` and HTTPS push URLs block.
5. Foreign owner blocks unless explicitly configured.
6. A shell account conflicting with the repository binding blocks.
7. Foreign outgoing commit identities block.
8. Strict mode blocks unknown outgoing identities.
9. `GHSWITCH_BYPASS=1` bypasses the guard.
10. Existing repository `pre-commit` and `pre-push` hooks still run; for pre-push, confirm stdin is preserved.

Do not enable the guards on important repositories until the SSH fallback and hook-chain tests pass.
