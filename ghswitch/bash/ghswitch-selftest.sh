#!/usr/bin/env bash
# Self-test for ghswitch. Runs in a throw-away HOME, needs no network, and never touches your real
# ~/.gitconfig or ~/.ssh. A fake "ssh" serves local bare repositories and logs which host alias was used.
#
#   ./ghswitch-selftest.sh [path/to/ghswitch]
#
# Mode is detected automatically:
#   end-to-end  real `git commit` / `git push` trigger the guard (normal machines)
#   direct      this git does not run hooks (some sandboxes), so the guard is called exactly the way git
#               would call it: `ghswitch hook pre-commit` / `ghswitch hook pre-push <remote> <url>` + stdin.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
G="${1:-$HERE/ghswitch}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GHSWITCH_ACCOUNT GHSWITCH_BYPASS GHSWITCH_STRICT GIT_SSH_COMMAND
mkdir -p "$HOME/.ssh" "$HOME/code/account-a" "$HOME/code/account-b" "$HOME/elsewhere" "$T/remote"
EMAIL_G="1+account-a@users.noreply.github.com"
EMAIL_S="2+account-b@users.noreply.github.com"
ACCOUNTS="$HOME/.config/ghswitch/accounts"

PASS=0; FAIL=0; SKIP=0
if [ -t 1 ]; then C_PASS=$'\033[1;32m'; C_FAIL=$'\033[1;31m'; C_OFF=$'\033[0m'; else C_PASS="" C_FAIL="" C_OFF=""; fi
ok()      { PASS=$((PASS + 1)); printf '  %sPASS%s  %s\n' "$C_PASS" "$C_OFF" "$1"; }
bad()     { FAIL=$((FAIL + 1)); printf '  %sFAIL%s  %s\n' "$C_FAIL" "$C_OFF" "$1"; if [ -n "${2:-}" ]; then printf '        %s\n' "$2" | head -8; fi; }
skip()    { SKIP=$((SKIP + 1)); printf '  SKIP  %s\n' "$1"; }
section() { printf '\n== %s\n' "$1"; }

OUT=""; RC=0
run() { OUT="$("$@" 2>&1)"; RC=$?; }
expect_ok()    { local label="$1"; shift; run "$@"; if [ "$RC" -eq 0 ]; then ok "$label"; else bad "$label (exit $RC)" "$OUT"; fi; }
expect_block() { local label="$1" needle="$2"; shift 2; run "$@"
  if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -qF -- "$needle"; then ok "$label"; else bad "$label (exit $RC, wanted '$needle')" "$OUT"; fi; }
assert_eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }

# --- does this git run hooks at all?
mkdir -p "$T/probe/hooks" "$T/probe/r"
printf '#!/bin/sh\necho ran >"%s/probe.ran"\n' "$T" >"$T/probe/hooks/pre-commit"; chmod +x "$T/probe/hooks/pre-commit"
git init -q "$T/probe/r"
git -C "$T/probe/r" -c core.hooksPath="$T/probe/hooks" -c user.name=p -c user.email=p@example.com commit -q --allow-empty -m probe >/dev/null 2>&1
if [ -f "$T/probe.ran" ]; then E2E=1; MODE="end-to-end (real git commit / git push)"; else E2E=0; MODE="direct (this git does not run hooks; the guard is called exactly as git would call it)"; fi
git -C "$T/probe/r" config --local ghswitch.probe yes
if [ "$(git -C "$T/probe/r" config --local --get ghswitch.probe 2>/dev/null)" = yes ]; then LOCAL_KEYS=1; else LOCAL_KEYS=0; fi
printf 'ghswitch self-test, mode: %s\n' "$MODE"
if [ "$LOCAL_KEYS" = 0 ]; then printf 'note: this git ignores custom keys in a repository config, so checks that need ghswitch.account there are skipped\n'; fi

# --- fake ssh: behaves like `ssh host "git-receive-pack 'owner/repo.git'"` against $T/remote and logs the host
cat >"$T/fakessh" <<'SSH'
#!/bin/sh
if [ "${1:-}" = "-G" ]; then
  printf 'hostname github.com\nuser git\n'
  exit 0
fi
for a in "$@"; do last="$a"; done
host=""
for a in "$@"; do
  case "$a" in
    git@github-*) host="${a#git@}" ;;
  esac
done
echo "$host" >>"$FAKESSH_LOG"
cd "$FAKESSH_ROOT" || exit 1
exec sh -c "$last"
SSH
chmod +x "$T/fakessh"
export FAKESSH_LOG="$T/ssh.log" FAKESSH_ROOT="$T/remote" GIT_SSH_COMMAND="$T/fakessh"

mkbare() { git init --bare -q "$T/remote/$1"; }
mkbare account-a/app.git; mkbare account-b/lib.git; mkbare account-a/app2.git; mkbare account-a/app3.git
ref_in() { git --git-dir="$T/remote/$1" rev-parse -q --verify refs/heads/main >/dev/null 2>&1; }
commit() { git commit -q --allow-empty -m "$1"; }
ZERO=0000000000000000000000000000000000000000

# check_commit label ok|block needle [VAR=value ...]  -> what `git commit` would do
check_commit() {
  local label="$1" want="$2" needle="$3"; shift 3
  if [ "$E2E" = 1 ]; then run env "$@" git commit -q --allow-empty -m t; else run env "$@" "$G" hook pre-commit; fi
  if [ "$want" = ok ]; then
    if [ "$RC" -eq 0 ]; then ok "$label"; else bad "$label (exit $RC)" "$OUT"; fi
  elif [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -qF -- "$needle"; then ok "$label"; else bad "$label (exit $RC, wanted '$needle')" "$OUT"; fi
}
# check_push label ok|block needle  -> what `git push origin HEAD:refs/heads/main` would do
check_push() {
  local label="$1" want="$2" needle="$3" sha url
  if [ "$E2E" = 1 ]; then
    run git push -q origin HEAD:refs/heads/main
  else
    sha="$(git rev-parse HEAD)"; url="$(git remote get-url origin)"
    run bash -c "printf '%s\n' 'refs/heads/main $sha refs/heads/main $ZERO' | '$G' hook pre-push origin '$url'"
  fi
  if [ "$want" = ok ]; then
    if [ "$RC" -eq 0 ]; then ok "$label"; else bad "$label (exit $RC)" "$OUT"; fi
  elif [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -qF -- "$needle"; then ok "$label"; else bad "$label (exit $RC, wanted '$needle')" "$OUT"; fi
}
only_e2e() { [ "$E2E" = 1 ]; }

# --- ~/.ssh/config like the real one, plus key files
export GHSWITCH_SSH_CONFIG="$HOME/.ssh/config"   # ssh finds ~/.ssh/config via the passwd entry, not $HOME
cat >"$HOME/.ssh/config" <<SSHCFG
Host github-account-a
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
    IdentityAgent none

Host github-account-b
    HostName github.com
    User git
    IdentityFile ~/.ssh/id_ed25519_account-b
    IdentitiesOnly yes
    IdentityAgent none

Host *
    IdentityFile ~/.ssh/id_rsa
    ForwardX11 yes
SSHCFG

section "init (non-interactive) and doctor before install"
run "$G" version
if [ "$RC" -eq 0 ] && [ "$OUT" = "ghswitch $(sed -n '1p' "$HERE/../../VERSION")" ]; then
  ok "version command reports project version"
else
  bad "version command reports project version" "$OUT"
fi
run "$G" init </dev/null
if [ -f "$ACCOUNTS" ]; then ok "config written"; else bad "config written" "$OUT"; fi
assert_eq "placeholder e-mail until edited" "$(git config -f "$ACCOUNTS" account.account.email | cut -c1-10)" "REPLACE_ME"
assert_eq "new account gets a neutral dedicated SSH key path" "$(git config -f "$ACCOUNTS" account.account.key)" "~/.ssh/ghswitch/id_ed25519_YWNjb3VudA"
expect_block "doctor rejects placeholder e-mails" "placeholder" "$G" doctor
git config -f "$ACCOUNTS" --remove-section account.account 2>/dev/null || true
git config -f "$ACCOUNTS" account.account-a.host github-account-a
git config -f "$ACCOUNTS" account.account-a.login account-a
git config -f "$ACCOUNTS" account.account-a.name "Account A"
git config -f "$ACCOUNTS" account.account-b.host github-account-b
git config -f "$ACCOUNTS" account.account-b.login account-b
git config -f "$ACCOUNTS" account.account-b.name "Account B"
git config -f "$ACCOUNTS" account.account-a.email "$EMAIL_G"
git config -f "$ACCOUNTS" account.account-b.email "$EMAIL_S"
git config -f "$ACCOUNTS" account.account-a.dir "$HOME/code/account-a"
git config -f "$ACCOUNTS" account.account-b.dir "$HOME/code/account-b"
run "$G" list
EXPECTED_LIST="$(printf 'Configured accounts: 2\n\naccount-a\naccount-b\nUse "ghswitch list --details" to display account identifiers and key paths.')"
if [ "$RC" -eq 0 ] && [ "$OUT" = "$EXPECTED_LIST" ]; then
  ok "list shows account names without other identifying details"
else
  bad "list shows account names without other identifying details" "$OUT"
fi
run "$G" list --details
if [ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -qF 'account-a' &&
   printf '%s' "$OUT" | grep -qF "$EMAIL_G" &&
   printf '%s' "$OUT" | grep -qF "$HOME/code/account-a"; then
  ok "list --details explicitly shows configured account details"
else
  bad "list --details explicitly shows configured account details" "$OUT"
fi
expect_block "list rejects unsupported options" "usage: ghswitch list [--details]" "$G" list --unknown
expect_block "doctor: guard not installed yet" "not installed" "$G" doctor
expect_block "doctor: bare github.com is a hole without the stanza" "bare github.com would try default keys" "$G" doctor
git config -f "$ACCOUNTS" account.account-a.key " ~/.ssh/id_ed25519 "
expect_block "doctor detects surrounding key-path whitespace" "surrounding whitespace" "$G" doctor
run "$G" doctor --fix
assert_eq "doctor --fix trims key-path whitespace" "$(git config -f "$ACCOUNTS" account.account-a.key)" "~/.ssh/id_ed25519"
if grep -q '^# BEGIN ghswitch github.com$' "$HOME/.ssh/config" &&
   grep -q '^Host \* !github.com$' "$HOME/.ssh/config"; then
  ok "doctor --fix installs fail-closed stanza and excludes wildcard identities"
else
  bad "doctor --fix installs fail-closed stanza and excludes wildcard identities" "$OUT"
fi
expect_ok "ssh-snippet --append updates config idempotently" "$G" ssh-snippet --append
if [ "$(grep -c '^# BEGIN ghswitch github.com$' "$HOME/.ssh/config")" -eq 1 ]; then ok "ssh-snippet --append does not duplicate its managed block"; else bad "ssh-snippet --append does not duplicate its managed block"; fi
if ssh -F "$HOME/.ssh/config" -G github.com 2>/dev/null | grep -q '^identityfile ~/.ssh/id_rsa$'; then
  bad "appended stanza excludes wildcard identity"
else
  ok "appended stanza excludes wildcard identity"
fi

section "install + ssh stanza"
git config --global user.name "Somebody"; git config --global user.email "global@example.com"
expect_ok "setup-ssh creates managed aliases and fail-closed stanza" "$G" setup-ssh
if [ "$(grep -c '^Host github-account-a$' "$HOME/.ssh/config")" -eq 1 ] && [ "$(grep -c '^Host github-account-b$' "$HOME/.ssh/config")" -eq 1 ] && [ "$(grep -c '^Host github.com$' "$HOME/.ssh/config")" -eq 1 ]; then ok "SSH config has one host block per account"; else bad "SSH config host blocks"; fi
assert_eq "configured and default account keys remain distinct" "$(git config -f "$ACCOUNTS" account.account-a.key):$(git config -f "$ACCOUNTS" account.account-b.key)" "~/.ssh/id_ed25519:~/.ssh/ghswitch/id_ed25519_YWNjb3VudC1i"
if [ "$(grep -Fxc 'Host * !github.com !github-account-a !github-account-b' "$HOME/.ssh/config")" -eq 1 ] && grep -q 'IdentityFile ~/.ssh/id_rsa' "$HOME/.ssh/config"; then
  ok "wildcard excludes GitHub hosts while preserving its identity for other hosts"
else
  bad "wildcard excludes GitHub hosts and preserves other-host identity" "$(cat "$HOME/.ssh/config")"
fi
expect_ok "setup-ssh wildcard exclusions are idempotent" "$G" setup-ssh
if [ "$(grep -Fxc 'Host * !github.com !github-account-a !github-account-b' "$HOME/.ssh/config")" -eq 1 ]; then ok "wildcard exclusions are not duplicated"; else bad "wildcard exclusions are not duplicated"; fi
if ssh -F "$HOME/.ssh/config" -G github-account-a 2>/dev/null | grep -q '^identityfile ~/.ssh/id_rsa$'; then bad "wildcard identity is excluded from account aliases"; else ok "wildcard identity is excluded from account aliases"; fi
if ssh -F "$HOME/.ssh/config" -G github.com 2>/dev/null | grep -q '^identityfile ~/.ssh/id_rsa$'; then bad "wildcard identity is excluded from bare github.com"; else ok "wildcard identity is excluded from bare github.com"; fi
if ssh -F "$HOME/.ssh/config" -G gitlab.com 2>/dev/null | grep -q '^identityfile ~/.ssh/id_rsa$'; then ok "wildcard identity remains available to other hosts"; else bad "wildcard identity remains available to other hosts"; fi
run "$G" install
if [ "$RC" -eq 0 ]; then ok "install"; else bad "install" "$OUT"; fi
if printf '%s' "$OUT" | grep -q "global user.email is set"; then ok "warns about the global e-mail fallback"; else bad "warns about the global e-mail fallback" "$OUT"; fi
git config --global --unset user.email; git config --global --unset user.name
expect_ok "doctor passes once installed and the stanza is present" "$G" doctor

section "identity comes from the directory, with no silent fallback"
git init -q "$HOME/code/account-a/r1"; git init -q "$HOME/code/account-b/r2"; git init -q "$HOME/elsewhere/r3"
assert_eq "account-a dir -> account-a e-mail" "$(git -C "$HOME/code/account-a/r1" config user.email)" "$EMAIL_G"
assert_eq "account-b dir   -> account-b e-mail" "$(git -C "$HOME/code/account-b/r2" config user.email)" "$EMAIL_S"
assert_eq "dir rule pins the account" "$(git -C "$HOME/code/account-b/r2" config ghswitch.account)" "account-b"
run git -C "$HOME/elsewhere/r3" commit -q --allow-empty -m x
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -qi "identity"; then ok "unbound repo cannot commit (useConfigOnly)"; else bad "unbound repo cannot commit" "$OUT"; fi

section "commit guard (pre-commit)"
cd "$HOME/code/account-a/r1" || exit 1
check_commit "own identity commits" ok ""
check_commit "foreign author e-mail is blocked" block "belongs to account 'account-b'" GIT_AUTHOR_EMAIL="$EMAIL_S"
check_commit "foreign committer e-mail is blocked" block "committer <$EMAIL_S>" GIT_COMMITTER_EMAIL="$EMAIL_S"
check_commit "unknown e-mail in a bound repo is blocked" block "not an e-mail of account 'account-a'" GIT_AUTHOR_EMAIL=random@example.com GIT_COMMITTER_EMAIL=random@example.com
expect_ok "GHSWITCH_BYPASS=1 is an explicit one-off override" env GHSWITCH_BYPASS=1 GIT_AUTHOR_EMAIL=random@example.com "$G" hook pre-commit
commit base

section "use: bind a repo, rewrite remotes, refuse foreign owners"
cd "$HOME/elsewhere/r3" || exit 1
git remote add origin https://github.com/account-a/app.git
expect_ok "use account-a" "$G" use account-a
assert_eq "https remote rewritten to the alias" "$(git remote get-url origin)" "git@github-account-a:account-a/app.git"
git remote set-url origin https://release-user:redaction-test-value@github.com/account-a/app.git
run "$G" status
if printf '%s' "$OUT" | grep -qF 'https://<redacted>@github.com/account-a/app.git' &&
   ! printf '%s' "$OUT" | grep -qF 'redaction-test-value'; then
  ok "status redacts credentials in remote URLs"
else
  bad "status redacts credentials in remote URLs" "$OUT"
fi
git remote set-url origin git@github-account-a:account-a/app.git
assert_eq "identity set" "$(git config user.email)" "$EMAIL_G"
expect_ok "status: OK" "$G" status
expect_block "use account-b on a account-a-owned repo is refused" "refusing to bind" "$G" use account-b
assert_eq "...and the remote was left alone" "$(git remote get-url origin)" "git@github-account-a:account-a/app.git"
assert_eq "...and so was the identity" "$(git config user.email)" "$EMAIL_G"

section "push guard (pre-push)"
: >"$FAKESSH_LOG"
commit first
check_push "own repo, own alias: allowed" ok ""
if only_e2e; then
  if ref_in account-a/app.git; then ok "ref arrived in the remote"; else bad "ref arrived in the remote"; fi
  assert_eq "...through the account-a alias" "$(sort -u "$FAKESSH_LOG")" "github-account-a"
fi
git remote set-url origin git@github.com:account-a/app2.git
check_push "bare github.com is refused" block "does not use an account alias"
if only_e2e; then if ref_in account-a/app2.git; then bad "bare github.com push must not arrive"; else ok "nothing arrived in the remote"; fi; fi
git remote set-url origin git@github-account-b:account-a/app3.git
check_push "other account's key on account-a's repo is refused" block "not a namespace of account 'account-b'"
if only_e2e; then if ref_in account-a/app3.git; then bad "cross-account push must not arrive"; else ok "nothing arrived in the remote"; fi; fi
git remote set-url origin git@github-account-a:account-a/app3.git
if [ "$LOCAL_KEYS" = 1 ]; then
  git config ghswitch.account account-b
  check_push "repo bound to account-b but remote is account-a" block "bound to 'account-b'"
  git config ghswitch.account account-a
else
  skip "repo bound to account-b but remote is account-a (needs repo-local ghswitch.account)"
fi

section "a shell switched with 'ghswitch env' must agree with the repository"
export GHSWITCH_ACCOUNT=account-b
check_commit "account-b shell + account-b identity in a account-a repo: blocked" block "'account-b'" GIT_AUTHOR_EMAIL="$EMAIL_S" GIT_COMMITTER_EMAIL="$EMAIL_S"
check_push "account-b shell pushing to a account-a remote: blocked" block "this shell acts as 'account-b'"
unset GHSWITCH_ACCOUNT
check_commit "after switching back, the repository's own identity works again" ok ""

section "outgoing commits are checked for the other account's e-mail"
GHSWITCH_BYPASS=1 GIT_AUTHOR_EMAIL="$EMAIL_S" GIT_COMMITTER_EMAIL="$EMAIL_S" git commit -q --allow-empty -m "made with the wrong identity"
check_push "push with a foreign-identity commit is blocked" block "carry the identity of another account"
if only_e2e; then if ref_in account-a/app3.git; then bad "tainted push must not arrive"; else ok "nothing arrived in the remote"; fi; fi
run "$G" audit
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -q "belongs to account account-b"; then ok "audit lists the commit and fails"; else bad "audit lists the commit" "$OUT"; fi
git reset -q --hard HEAD~1
expect_ok "audit passes after the commit is removed" "$G" audit
check_push "after removing it the push is fine" ok ""
if only_e2e; then if ref_in account-a/app3.git; then ok "ref arrived"; else bad "ref arrived"; fi; fi

section "non-GitHub remotes are left alone"
git remote add local "$T/remote/account-a/app.git"
if only_e2e; then expect_ok "push to a local path is not our business" git push -q local HEAD:refs/heads/other
else expect_ok "a local path is not our business" bash -c "printf '%s\n' 'refs/heads/main $(git rev-parse HEAD) refs/heads/main $ZERO' | '$G' hook pre-push local '$T/remote/account-a/app.git'"; fi

section "hook URL parsing (direct hook calls)"
mkdir -p "$T/p"; git init -q "$T/p/r"; cd "$T/p/r" || exit 1
git config user.email "$EMAIL_G"; git config user.name x; git config ghswitch.account account-a
SHA="$(git commit-tree "$(git hash-object -t tree /dev/null)" -m x </dev/null)"
LINE="refs/heads/main $SHA refs/heads/main $ZERO"
hookpush() { printf '%s\n' "$LINE" | "$G" hook pre-push origin "$1"; }
expect_block "https is refused" "bare github.com URL" hookpush "https://github.com/account-a/x.git"
run hookpush "https://release-user:redaction-test-value@github.com/account-a/x.git"
if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -qF 'https://<redacted>@github.com/account-a/x.git' &&
   ! printf '%s' "$OUT" | grep -qF 'redaction-test-value'; then
  ok "pre-push error redacts credentials in remote URLs"
else
  bad "pre-push error redacts credentials in remote URLs" "$OUT"
fi
expect_block "ssh://git@github.com is refused" "bare github.com URL" hookpush "ssh://git@github.com/account-a/x.git"
expect_block "alias + wrong owner (ssh:// form)" "not a namespace" hookpush "ssh://git@github-account-a/account-b/x.git"
expect_ok "alias + right owner (ssh:// form)" hookpush "ssh://git@github-account-a/account-a/x.git"
expect_ok "owner match is case-insensitive" hookpush "git@github-account-a:Account-A/x.git"
expect_ok "other hosts are untouched" hookpush "git@gitlab.com:someone/x.git"
git config -f "$ACCOUNTS" --add account.account-a.owner my-org
expect_ok "an organisation added to the account is allowed" hookpush "git@github-account-a:my-org/x.git"
expect_block "https even with an allowed owner is refused" "bare github.com URL" hookpush "https://github.com/my-org/x.git"

section "repository's own hooks still run (the global core.hooksPath must not disable them)"
git init -q "$T/chain"; cd "$T/chain" || exit 1
git config user.email "$EMAIL_G"; git config user.name x; git config ghswitch.account account-a
printf '#!/bin/sh\necho ran >"%s/pre-commit.ran"\n' "$T" >.git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
printf '#!/bin/sh\ncat >"%s/pre-push.stdin"\necho "$@" >"%s/pre-push.args"\n' "$T" "$T" >.git/hooks/pre-push; chmod +x .git/hooks/pre-push
printf '#!/bin/sh\necho ran >"%s/post-commit.ran"\n' "$T" >.git/hooks/post-commit; chmod +x .git/hooks/post-commit
expect_ok "pre-commit guard passes" "$G" hook pre-commit
if [ -f "$T/pre-commit.ran" ]; then ok "repo pre-commit ran after the guard"; else bad "repo pre-commit ran"; fi
expect_ok "a hook ghswitch does not guard is chained too" "$G" hook post-commit
if [ -f "$T/post-commit.ran" ]; then ok "repo post-commit ran"; else bad "repo post-commit ran"; fi
printf '#!/bin/sh\nexit 1\n' >.git/hooks/pre-commit
run "$G" hook pre-commit
if [ "$RC" -ne 0 ]; then ok "a failing repo hook still blocks"; else bad "a failing repo hook still blocks"; fi
printf '%s\n' "$LINE" | "$G" hook pre-push origin "git@github-account-a:account-a/x.git"
if [ "$(cat "$T/pre-push.stdin" 2>/dev/null)" = "$LINE" ]; then ok "repo pre-push received the original stdin"; else bad "repo pre-push stdin" "$(cat "$T/pre-push.stdin" 2>/dev/null)"; fi
assert_eq "...and its arguments" "$(cat "$T/pre-push.args" 2>/dev/null)" "origin git@github-account-a:account-a/x.git"

section "shell switch (env) and clone"
cd "$HOME/elsewhere" || exit 1
git init -q r4; cd r4 || exit 1; git remote add origin git@github-account-b:account-b/lib.git
eval "$("$G" env account-b)"
assert_eq "env sets the account" "$GHSWITCH_ACCOUNT" "account-b"
case "$GIT_SSH_COMMAND" in *id_ed25519_YWNjb3VudC1i*) ok "env selects the account-b key" ;; *) bad "env selects the account-b key" "$GIT_SSH_COMMAND" ;; esac
check_commit "commit as account-b in a account-b repo" ok ""
cd "$HOME/code/account-a/r1" || exit 1
check_commit "same shell, account-a repo: blocked" block "this shell acts as 'account-b'"
eval "$("$G" env --off)"
export GIT_SSH_COMMAND="$T/fakessh"

git config --global url."$T/remote/".insteadOf "git@github-account-a:"
cd "$T" || exit 1
expect_ok "clone own repo" "$G" clone account-a account-a/app app-clone
if [ "$LOCAL_KEYS" = 1 ]; then assert_eq "clone is bound" "$(git -C app-clone config ghswitch.account)" "account-a"; else skip "clone is bound (needs repo-local ghswitch.account)"; fi
assert_eq "clone identity" "$(git -C app-clone config user.email)" "$EMAIL_G"
mkbare other/thing.git
run "$G" clone account-a other/thing thing-clone
if printf '%s' "$OUT" | grep -q "read-only in practice"; then ok "cloning a foreign repo warns it is read-only"; else bad "cloning a foreign repo warns" "$OUT"; fi
git config --global --unset url."$T/remote/".insteadOf

section "uninstall"
run "$G" uninstall
if [ "$RC" -eq 0 ]; then ok "uninstall"; else bad "uninstall" "$OUT"; fi
assert_eq "core.hooksPath removed" "$(git config --global --get core.hooksPath || true)" ""
assert_eq "directory rules removed" "$(git config --global --name-only --get-regexp '^includeif' | wc -l | tr -d ' ')" "0"

if [ "$FAIL" -eq 0 ]; then
  printf '\n%s%d passed, %d failed, %d skipped  (mode: %s)%s\n' "$C_PASS" "$PASS" "$FAIL" "$SKIP" "$MODE" "$C_OFF"
else
  printf '\n%s%d passed, %d failed, %d skipped  (mode: %s)%s\n' "$C_FAIL" "$PASS" "$FAIL" "$SKIP" "$MODE" "$C_OFF"
fi
[ "$FAIL" -eq 0 ]
