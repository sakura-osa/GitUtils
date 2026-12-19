# gitwho - are the git identity, the remote and the SSH login all the SAME GitHub account?
#
# Run it before committing or pushing. It only reads; it never changes any configuration.
#
#   source gitwho.sh          # once, e.g. from ~/.zshrc or ~/.bashrc
#   gitwho                    # checks the remote that `git push` will use
#   gitwho upstream           # checks a specific remote
#   gitwho && git push        # push only if everything lines up
#
# Works in bash 3.2+ and zsh (the macOS default). Exit status: 0 = PASS, 1 = FAIL.
#
# Rules: the repository owner (from the remote URL) is the expected account, and it must equal
#   - the author and committer name (your convention: user.name = GitHub login),
#   - the login of a users.noreply.github.com e-mail (GitHub credits commits by e-mail),
#   - the account GitHub reports for each SSH host that fetch/push use (the real credential check).

_gitwho_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

_gitwho_source_path="${BASH_SOURCE[0]:-}"

_gitwho_version() {
    local version_file version
    version_file="$(dirname "$_gitwho_source_path")/VERSION"
    if [ ! -r "$version_file" ]; then version_file="$(dirname "$_gitwho_source_path")/../VERSION"; fi
    if [ -r "$version_file" ]; then
        IFS= read -r version < "$version_file" || true
        [ -n "$version" ] && { printf '%s\n' "$version"; return; }
    fi
    printf 'unknown\n'
}

if [ -z "$_gitwho_source_path" ] && [ -n "${ZSH_VERSION:-}" ]; then
    _gitwho_source_path="${functions_source[_gitwho_version]:-}"
fi
if [ -n "$_gitwho_source_path" ]; then
    case "$_gitwho_source_path" in
        /*) ;;
        *) _gitwho_source_path="$PWD/$_gitwho_source_path" ;;
    esac
fi

if [ -t 1 ]; then
    gw_red=$'\033[1;31m'
    gw_green=$'\033[1;32m'
    gw_yellow=$'\033[1;33m'
    gw_bold=$'\033[1m'
    gw_off=$'\033[0m'
else
    gw_red="" gw_green="" gw_yellow="" gw_bold="" gw_off=""
fi

# git@host:owner/repo.git | ssh://git@host[:port]/owner/repo  ->  host|owner|repo   (empty if unsupported)
_gitwho_parse() {
    printf '%s\n' "$1" |
        sed -nE 's#^(ssh://)?git@([^:/]+)(:[0-9]+)?[:/]([^/]+)/([^/]+)$#\2|\4|\5#p' |
        sed 's/\.git$//'
}

_gitwho_redact_url() {
    printf '%s\n' "$1" | sed -E 's#^([[:alpha:]][[:alnum:].+-]*://)[^/@]*@#\1<redacted>@#'
}

# label expected actual : case-insensitive (GitHub logins are), prints one line, returns 1 on mismatch
_gitwho_eq() {
    if [ "$(_gitwho_lc "$2")" = "$(_gitwho_lc "$3")" ]; then
        printf '  %s[ ok ]%s %s: %s\n' "$gw_green" "$gw_off" "$1" "$3"
    else
        printf '  %s[FAIL]%s %s: %s (expected %s)\n' "$gw_red" "$gw_off" "$1" "$3" "$2"
        return 1
    fi
}

# host expected_owner : ask GitHub who this SSH key belongs to ("Hi <login>!")
_gitwho_ssh() {
    local out who
    local resolved
    if [ "$(_gitwho_lc "$1")" = "github.com" ]; then
        resolved="github.com"
    else
        resolved=$(ssh -G "$1" 2>/dev/null | awk 'tolower($1)=="hostname"{print tolower($2); exit}')
    fi
    if [ "$resolved" != "github.com" ]; then
        printf '  %s[FAIL]%s ssh %s: host is not resolved to github.com\n' "$gw_red" "$gw_off" "$1"
        return 1
    fi
    out=$(ssh -T -o BatchMode=yes -o ConnectTimeout=8 "git@$1" 2>&1)
    who=$(printf '%s\n' "$out" | sed -nE 's/^Hi ([^!]+)!.*/\1/p' | head -n 1)
    if [ -z "$who" ]; then
        printf '  %s[FAIL]%s ssh %s: no GitHub login (%s)\n' "$gw_red" "$gw_off" "$1" "$(printf '%s\n' "$out" | head -n 1)"
        return 1
    fi
    _gitwho_eq "ssh $1 logs in as" "$2" "$who"
}

gitwho() {
    local remote="$1" branch furl purl finfo pinfo
    local f_host f_owner f_repo p_host p_owner p_repo rest
    local author committer urls kind ident name mail login
    local fail=0 red="" green="" off=""

    if [ "$remote" = "--version" ] || [ "$remote" = "-v" ]; then
        printf 'gitwho %s\n' "$(_gitwho_version)"
        return 0
    fi

    if [ -t 1 ]; then red=$'\033[31m'; green=$'\033[32m'; off=$'\033[0m'; fi

    git rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
        printf '%sgitwho: not inside a git repository%s\n' "$gw_red" "$gw_off"
        return 1
    }

    # The remote `git push` really uses: branch.<b>.pushRemote > remote.pushDefault > branch.<b>.remote > origin
    if [ -z "$remote" ]; then
        branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null)
        remote=$(git config --get "branch.$branch.pushRemote" 2>/dev/null) ||
            remote=$(git config --get remote.pushDefault 2>/dev/null) ||
            remote=$(git config --get "branch.$branch.remote" 2>/dev/null) ||
            remote=origin
    fi

    printf '== Identity\n'
    author=$(git var GIT_AUTHOR_IDENT 2>/dev/null)
    committer=$(git var GIT_COMMITTER_IDENT 2>/dev/null)
    if [ -z "$author" ] || [ -z "$committer" ]; then
        printf '  %s[FAIL]%s no usable git identity (set user.name and user.email)\n' "$gw_red" "$gw_off"
        printf '%sGITWHO: FAIL%s\n' "$gw_red" "$gw_off"
        return 1
    fi

    printf '== Remote "%s"\n' "$remote"
    furl=$(git remote get-url --all "$remote" 2>/dev/null)
    purl=$(git remote get-url --push --all "$remote" 2>/dev/null)
    if [ -z "$furl" ] || [ -z "$purl" ]; then
        printf '  %s[FAIL]%s remote '"'"'%s'"'"' not found\n' "$gw_red" "$gw_off" "$remote"
        printf '%sGITWHO: FAIL%s\n' "$gw_red" "$gw_off"
        return 1
    fi
    # `git remote get-url` prints only the first URL unless --all is given; a second push URL would go unchecked.
    for kind in fetch push; do
        if [ "$kind" = fetch ]; then urls="$furl"; else urls="$purl"; fi
        if [ "$(printf '%s\n' "$urls" | grep -c .)" -ne 1 ]; then
            printf '  %s[FAIL]%s remote '"'"'%s'"'"' has several %s URLs; exactly one is required:\n' "$gw_red" "$gw_off" "$remote" "$kind"
            while IFS= read -r url_line; do
                [ -n "$url_line" ] && printf '         %s\n' "$(_gitwho_redact_url "$url_line")"
            done <<EOF
$urls
EOF
            printf '%sGITWHO: FAIL%s\n' "$gw_red" "$gw_off"
            return 1
        fi
    done

    finfo=$(_gitwho_parse "$furl")
    pinfo=$(_gitwho_parse "$purl")
    if [ -z "$finfo" ] || [ -z "$pinfo" ]; then
        printf '  %s[FAIL]%s not an SSH GitHub remote (expected git@host:owner/repo.git): fetch=%s push=%s\n' "$gw_red" "$gw_off" "$(_gitwho_redact_url "$furl")" "$(_gitwho_redact_url "$purl")"
        printf '%sGITWHO: FAIL%s\n' "$gw_red" "$gw_off"
        return 1
    fi
    f_host="${finfo%%|*}"; rest="${finfo#*|}"; f_owner="${rest%%|*}"; f_repo="${rest#*|}"
    p_host="${pinfo%%|*}"; rest="${pinfo#*|}"; p_owner="${rest%%|*}"; p_repo="${rest#*|}"
    printf '  fetch %s\n  push  %s\n' "$(_gitwho_redact_url "$furl")" "$(_gitwho_redact_url "$purl")"

    _gitwho_eq "fetch/push repository" "$f_owner/$f_repo" "$p_owner/$p_repo" || fail=1
    printf '== Commit identity (expected account: %s)\n' "$f_owner"
    for kind in author committer; do
        if [ "$kind" = author ]; then ident="$author"; else ident="$committer"; fi
        name=$(printf '%s' "$ident" | sed -E 's/[[:space:]]*<.*$//')
        mail=$(printf '%s' "$ident" | sed -E 's/^[^<]*<([^>]*)>.*$/\1/')
        _gitwho_eq "$kind name" "$f_owner" "$name" || fail=1
        login=$(printf '%s' "$mail" | sed -nE 's/^([0-9]+\+)?([^@+]+)@users\.noreply\.github\.com$/\2/p')
        if [ -n "$login" ]; then
            _gitwho_eq "$kind e-mail login" "$f_owner" "$login" || fail=1
        else
            printf '  %s[warn]%s %s e-mail <%s> is not a users.noreply.github.com address; cannot verify it\n' "$gw_yellow" "$gw_off" "$kind" "$mail"
        fi
    done

    printf '== SSH login\n'
    _gitwho_ssh "$f_host" "$f_owner" || fail=1
    [ "$p_host" = "$f_host" ] || _gitwho_ssh "$p_host" "$p_owner" || fail=1

    if [ "$fail" -ne 0 ]; then
        printf '%sGITWHO: FAIL%s\n' "$gw_red" "$gw_off"
        return 1
    fi
    printf '%sGITWHO: PASS%s  %s/%s as %s\n' "$gw_green" "$gw_off" "$f_owner" "$f_repo" "$f_owner"
    return 0
}
