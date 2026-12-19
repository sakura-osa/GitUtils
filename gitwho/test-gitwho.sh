#!/usr/bin/env bash
# Cross-implementation test for gitwho.sh (bash, zsh) and gitwho.ps1 (PowerShell). No network:
# a fake `ssh` answers like GitHub. Usage: ./test-gitwho.sh   (needs git; zsh and pwsh are optional)
DIR="$(cd "$(dirname "$0")" && pwd)"
FAKEBIN="$(mktemp -d)"; trap 'rm -rf "$FAKEBIN"' EXIT
cat >"$FAKEBIN/ssh" <<'SSH'
#!/bin/sh
# FAKE_<HOST> (host upper-cased, . and - -> _) = the GitHub login that host's key belongs to.
if [ "${1:-}" = "-G" ]; then
    host="${2:-}"
    case "$host" in
        github-a|github-a2|github-b|github-nokey|github.com) printf 'hostname github.com\n' ;;
        *) printf 'hostname %s\n' "$host" ;;
    esac
    exit 0
fi
echo "$*" >>"${FAKE_LOG:-/dev/null}"
for a in "$@"; do last="$a"; done
host="${last#git@}"
var="FAKE_$(printf '%s' "$host" | tr 'a-z.-' 'A-Z__')"
val="$(eval "printf '%s' \"\${$var:-}\"")"
if [ -z "$val" ]; then echo "git@$host: Permission denied (publickey)." >&2; exit 255; fi
echo "Hi $val! You've successfully authenticated, but GitHub does not provide shell access." >&2
exit 1
SSH
chmod +x "$FAKEBIN/ssh"
export PATH="$FAKEBIN:$PATH" GIT_CONFIG_NOSYSTEM=1 DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 FAKE_LOG="$FAKEBIN/ssh.log"
export FAKE_GITHUB_A=a FAKE_GITHUB_A2=a FAKE_GITHUB_B=b FAKE_GITHUB_COM=wrongdefault
PWSH="$(command -v pwsh || true)"; [ -z "$PWSH" ] && [ -x /opt/pwsh/pwsh ] && PWSH=/opt/pwsh/pwsh
IMPLS="bash"; command -v zsh >/dev/null && IMPLS="$IMPLS zsh"; [ -n "$PWSH" ] && IMPLS="$IMPLS pwsh"

PASS=0; FAIL=0; SKIP=0
new() { # name email url   -> fresh repo in a throw-away HOME
  T="$(mktemp -d)"; export HOME="$T/h"; mkdir -p "$HOME" "$T/r"; cd "$T/r" || exit 1
  git init -q .; git config user.name "$1"; git config user.email "$2"
  [ -n "$3" ] && git remote add origin "$3"
  return 0
}
run_impl() { # impl [remote]
  case "$1" in
    bash) bash -c ". '$DIR/gitwho.sh'; gitwho $2; echo EXIT=\$?" 2>&1 ;;
    zsh)  zsh  -c ". '$DIR/gitwho.sh'; gitwho $2; echo EXIT=\$?" 2>&1 ;;
    pwsh) "$PWSH" -NoProfile -Command ". '$DIR/gitwho.ps1'; \$r = gitwho $2; if (\$null -ne \$r) { 'PIPELINE-OUTPUT=' + \$r }; 'EXIT=' + \$LASTEXITCODE" 2>&1 ;;
  esac | grep -v "sandbox ignores"
}
# check label want_exit needle [remote-arg]
check() {
  local label="$1" want="$2" needle="$3" arg="${4:-}" impl out got
  local pass_color="" fail_color="" off_color=""
  if [ -t 1 ]; then pass_color=$'\033[1;32m'; fail_color=$'\033[1;31m'; off_color=$'\033[0m'; fi
  for impl in $IMPLS; do
    out="$(run_impl "$impl" "$arg")"; got="$(printf '%s\n' "$out" | sed -n 's/^EXIT=//p' | tail -1)"
    if [ "$got" = "$want" ] && { [ -z "$needle" ] || printf '%s' "$out" | grep -qF -- "$needle"; }; then
      PASS=$((PASS + 1)); printf '  %sPASS%s  %-5s %s\n' "$pass_color" "$off_color" "$impl" "$label"
    else
      FAIL=$((FAIL + 1)); printf '  %sFAIL%s  %-5s %s  (exit %s, wanted %s, needle "%s")\n' "$fail_color" "$off_color" "$impl" "$label" "$got" "$want" "$needle"
      printf '%s\n' "$out" | sed 's/^/          | /' | head -14
    fi
  done
}
check_redacted() {
  local label="$1" needle="$2" impl out
  for impl in $IMPLS; do
    out="$(run_impl "$impl")"
    if printf '%s' "$out" | grep -qF -- "$needle" && ! printf '%s' "$out" | grep -qF 'redaction-test-value'; then
      PASS=$((PASS + 1)); printf '  PASS  %-5s %s\n' "$impl" "$label"
    else
      FAIL=$((FAIL + 1)); printf '  FAIL  %-5s %s\n' "$impl" "$label"
      printf '%s\n' "$out" | sed 's/^/          | /' | head -14
    fi
  done
}
skip() { SKIP=$((SKIP + 1)); printf '  SKIP  %s\n' "$1"; }

A='1+a@users.noreply.github.com'
VERSION="$(sed -n '1p' "$DIR/../VERSION")"
echo "implementations under test: $IMPLS"

echo; echo "== passing cases"
check "reports project version" 0 "gitwho $VERSION" --version
new a "$A" git@github-a:a/x.git;                 check "scp-style URL, everything is account a" 0 "GITWHO: PASS"
new a "$A" git@github-a:A/x.git;                 check "owner typed as A/x (logins are case-insensitive)" 0 "GITWHO: PASS"
new a "$A" ssh://git@github-a/a/x.git;           check "ssh:// URL" 0 "GITWHO: PASS"
new a "$A" ssh://git@github-a:22/a/x.git;        check "ssh:// URL with a port" 0 "GITWHO: PASS"
new a "a@example.com" git@github-a:a/x.git;      check "non-noreply e-mail: warning, not failure" 0 "cannot verify it"
new a "a@users.noreply.github.com" git@github-a:a/x.git; check "old-style noreply e-mail (no numeric id)" 0 "GITWHO: PASS"
new a "$A" git@github-a:a/x.git; git remote set-url --push origin git@github-a2:a/x.git
: >"$FAKE_LOG"; check "fetch and push via two aliases of the same account" 0 "ssh github-a2 logs in as: a"
for impl in $IMPLS; do
  new a "$A" git@github-a:a/x.git; : >"$FAKE_LOG"; run_impl "$impl" >/dev/null
  if [ "$(grep -c . "$FAKE_LOG")" = 1 ]; then PASS=$((PASS + 1)); printf '  PASS  %-5s same host for fetch and push: ssh is asked once\n' "$impl"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %-5s ssh asked %s times for one host\n' "$impl" "$(grep -c . "$FAKE_LOG")"; fi
  if grep -q -- "-o BatchMode=yes" "$FAKE_LOG" && grep -q -- "-o ConnectTimeout=8" "$FAKE_LOG"; then PASS=$((PASS + 1)); printf '  PASS  %-5s ssh never prompts and cannot hang (BatchMode, ConnectTimeout)\n' "$impl"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %-5s ssh options: %s\n' "$impl" "$(cat "$FAKE_LOG")"; fi
done
new a "$A" git@github-a:a/x.git; git checkout -q --detach 2>/dev/null || git -c advice.detachedHead=false checkout -q --detach 2>/dev/null
check "detached HEAD falls back to origin" 0 "GITWHO: PASS"

echo; echo "== identity problems"
new a "9+b@users.noreply.github.com" git@github-a:a/x.git;  check "name is a but the e-mail belongs to b" 1 "author e-mail login: b (expected a)"
new Alice "$A" git@github-a:a/x.git;             check "author name is not the account" 1 "author name: Alice (expected a)"
new a "$A" git@github-a:a/x.git; export GIT_COMMITTER_NAME=b; check "committer name from the environment" 1 "committer name: b (expected a)"; unset GIT_COMMITTER_NAME
new a "$A" git@github-a:a/x.git; export GIT_COMMITTER_EMAIL='5+b@users.noreply.github.com'; check "committer e-mail from the environment" 1 "committer e-mail login: b (expected a)"; unset GIT_COMMITTER_EMAIL

echo; echo "== remote problems"
new a "$A" git@github-a:a/x.git; git remote set-url --add --push origin git@github-a:a/x.git; git remote set-url --add --push origin git@github-b:b/y.git
check "two push URLs (second one goes to b/y)" 1 "several push URLs"
new a "$A" git@github-a:a/x.git; git remote set-url --add origin git@github-b:b/y.git
check "two fetch URLs" 1 "several fetch URLs"
new a "$A" git@github-a:a/x.git; git remote set-url --push origin git@github-a:a/z.git
check "fetch repo differs from push repo" 1 "fetch/push repository: a/z (expected a/x)"
new a "$A" https://github.com/a/x.git;          check "https remote is refused (SSH login cannot be verified)" 1 "not an SSH GitHub remote"
new a "$A" https://release-user:redaction-test-value@github.com/a/x.git
check_redacted "credential-bearing URL error is redacted" "fetch=https://<redacted>@github.com/a/x.git"
new a "$A" git@github-a:a/x.git; git remote set-url --add origin https://release-user:redaction-test-value@github.com/a/y.git
check_redacted "multiple-URL error redacts credentials" "https://<redacted>@github.com/a/y.git"
new a "$A" "";                                   check "no origin remote" 1 "not found"
new a "$A" git@github-a:a/x.git;                 check "named remote that does not exist" 1 "remote 'nope' not found" nope

echo; echo "== SSH login problems"
new a "$A" git@evil.example:a/x.git;          check "arbitrary SSH host is rejected" 1 "host is not resolved to github.com"
new a "$A" git@github.com:a/x.git;               check "bare github.com: default key belongs to another account" 1 "ssh github.com logs in as: wrongdefault (expected a)"
new a "$A" git@github-b:a/x.git;                 check "alias key belongs to b, repo owned by a" 1 "ssh github-b logs in as: b (expected a)"
new a "$A" git@github-nokey:a/x.git;             check "host that cannot authenticate" 1 "no GitHub login"
new a "$A" git@github-a:a/x.git; git remote set-url --push origin git@github-b:a/x.git
check "push goes through a key of another account" 1 "ssh github-b logs in as: b (expected a)"

echo; echo "== which remote does git push use?"
new a "$A" git@github-a:a/x.git; git remote add fork git@github-b:b/y.git
git config --global remote.pushDefault fork
check "remote.pushDefault=fork is what gets checked" 1 "== Remote \"fork\""
check "...an explicit argument overrides it" 0 "== Remote \"origin\"" origin
new a "$A" git@github-a:a/x.git; git remote add fork git@github-b:b/y.git; git config branch.master.pushRemote fork; git config branch.main.pushRemote fork
if [ "$(git config --local --get branch.master.pushRemote 2>/dev/null)" = fork ]; then check "branch.<name>.pushRemote=fork is what gets checked" 1 "== Remote \"fork\""
else skip "branch.<name>.pushRemote (this git does not read custom repo-local keys)"; fi

new a "$A" git@github-a:a/x.git; git remote add fork git@github-b:b/y.git; git config branch.master.remote fork; git config branch.main.remote fork
if [ "$(git config --local --get branch.master.remote 2>/dev/null)" = fork ]; then check "branch.<name>.remote=fork (no pushRemote/pushDefault) is what gets checked" 1 "== Remote \"fork\""
else skip "branch.<name>.remote (this git does not read custom repo-local keys)"; fi

echo; echo "== outside a repository / output hygiene"
T="$(mktemp -d)"; export HOME="$T/h"; mkdir -p "$HOME" "$T/plain"; cd "$T/plain" || exit 1
check "not a git repository" 1 "not inside a git repository"
new a "$A" git@github-a:a/x.git
out="$(run_impl bash)"; if printf '%s' "$out" | grep -q $'\033'; then FAIL=$((FAIL + 1)); echo "  FAIL  ANSI colour codes written to a pipe"; else PASS=$((PASS + 1)); echo "  PASS  no ANSI colour codes when output is piped"; fi
if [ -n "$PWSH" ]; then
  out="$(run_impl pwsh)"
  if printf '%s' "$out" | grep -q "PIPELINE-OUTPUT"; then FAIL=$((FAIL + 1)); echo "  FAIL  PowerShell function leaks a value into the pipeline"; else PASS=$((PASS + 1)); echo "  PASS  PowerShell function writes nothing to the pipeline"; fi
  out="$("$PWSH" -NoProfile -Command ". '$DIR/gitwho.ps1'; \$ErrorActionPreference = 'Stop'; gitwho | Out-Null; 'EXIT=' + \$LASTEXITCODE" 2>&1)"
  if printf '%s' "$out" | grep -q "EXIT=0"; then PASS=$((PASS + 1)); echo "  PASS  works when the caller has \$ErrorActionPreference='Stop'"; else FAIL=$((FAIL + 1)); echo "  FAIL  with \$ErrorActionPreference='Stop': $out"; fi
fi

if [ "$FAIL" -eq 0 ]; then
  if [ -t 1 ]; then printf '\n\033[1;32m%d passed, %d failed, %d skipped\033[0m\n' "$PASS" "$FAIL" "$SKIP"; else printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"; fi
else
  if [ -t 1 ]; then printf '\n\033[1;31m%d passed, %d failed, %d skipped\033[0m\n' "$PASS" "$FAIL" "$SKIP"; else printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"; fi
fi
[ "$FAIL" -eq 0 ]
