# gitwho

Run it before you commit or push. It checks that these all name the **same GitHub account**:

* the repository owner in the remote URL (this is the expected account)
* the git author and committer (name, and the login in a `users.noreply.github.com` e-mail)
* the account GitHub says the SSH key belongs to (`ssh -T`, the real credential check)

It only reads. It changes no configuration and installs nothing.

Remote URL userinfo is redacted in diagnostics. Avoid embedding credentials in remote URLs; use a Git credential helper.

## macOS / Linux (`gitwho.sh`, bash 3.2+ and zsh)

```sh
echo 'source ~/path/to/gitwho.sh' >> ~/.zshrc      # or ~/.bashrc
gitwho                 # checks the remote that `git push` will use
gitwho upstream        # checks a specific remote
gitwho --version       # prints the deployed version
gitwho && git push     # push only if everything lines up
```

## Windows (`gitwho.ps1`, Windows PowerShell 5.1 and PowerShell 7)

```powershell
Add-Content $PROFILE '. C:\path\to\gitwho.ps1'
gitwho
gitwho --version
gitwho; if ($LASTEXITCODE -eq 0) { git push }       # or simply: gpush
```

The PowerShell function writes nothing to the pipeline and reports through `$LASTEXITCODE` (0 = PASS, 1 = FAIL),
so `if (gitwho) { ... }` is **not** a valid test.

## Rules

| Check | FAIL when |
|---|---|
| remote | there is not exactly one fetch URL and one push URL, or the URL is not `git@host:owner/repo` / `ssh://git@host/owner/repo` |
| fetch/push | fetch and push point at different `owner/repo` |
| author / committer name | not equal to the repo owner (your convention: `user.name` = GitHub login) |
| author / committer e-mail | a `users.noreply.github.com` address whose login is not the owner (any other e-mail only warns) |
| ssh | GitHub does not answer `Hi <owner>!` for the fetch host and the push host (a bare `github.com` that falls back to a default key shows up here) |

Comparisons ignore case, as GitHub logins do. Output is `[ ok ]`, `[warn]`, `[FAIL]` per check and `GITWHO: PASS|FAIL`.

## Known limits

* Repositories owned by an **organisation** fail by design (owner is not your login).
* It is a manual check: a plain `git push` does not run it. Use `gitwho && git push` / `gpush`.
* The e-mail check can only verify noreply addresses. Use each account's own
  `<id>+<login>@users.noreply.github.com`.

## Tests

```sh
./test-gitwho.sh      # bash, plus zsh and pwsh if installed; fake ssh, no network, no real config touched
```
