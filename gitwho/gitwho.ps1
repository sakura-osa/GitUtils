# gitwho - are the git identity, the remote and the SSH login all the SAME GitHub account?
#
# Run it before committing or pushing. It only reads; it never changes any configuration.
#
#   . .\gitwho.ps1                 # once, e.g. from $PROFILE
#   gitwho                         # checks the remote that `git push` will use
#   gitwho upstream                # checks a specific remote
#   gitwho; if ($LASTEXITCODE -eq 0) { git push }     # push only if everything lines up
#   gpush                          # same thing as a one-word command (defined at the bottom)
#
# Windows PowerShell 5.1 and PowerShell 7+. Result: $LASTEXITCODE = 0 (PASS) or 1 (FAIL).
# The function writes nothing to the pipeline, so `if (gitwho)` is NOT a valid test: use $LASTEXITCODE.
#
# Rules: the repository owner (from the remote URL) is the expected account, and it must equal
#   - the author and committer name (your convention: user.name = GitHub login),
#   - the login of a users.noreply.github.com e-mail (GitHub credits commits by e-mail),
#   - the account GitHub reports for each SSH host that fetch/push use (the real credential check).

$script:GitwhoVersionFile = Join-Path $PSScriptRoot 'VERSION'
if (!(Test-Path -LiteralPath $script:GitwhoVersionFile -PathType Leaf)) {
    $script:GitwhoVersionFile = Join-Path $PSScriptRoot '..\VERSION'
}

function gitwho {
    param([string]$Remote)

    if ($Remote -in @('--version','-v')) {
        $version = if (Test-Path -LiteralPath $script:GitwhoVersionFile -PathType Leaf) { (Get-Content -LiteralPath $script:GitwhoVersionFile -TotalCount 1).Trim() } else { 'unknown' }
        Write-Host "gitwho $version"
        $global:LASTEXITCODE = 0
        return
    }

    # Under 'Stop', Windows PowerShell 5.1 turns any native stderr output into a terminating error.
    $ErrorActionPreference = 'Continue'
    $st = @{ Fail = $false }

    function Ok([string]$Text)   { Write-Host "  [ ok ] $Text" -ForegroundColor Green -BackgroundColor DarkGreen }
    function Warn([string]$Text) { Write-Host "  [warn] $Text" -ForegroundColor Black -BackgroundColor Yellow }
    function Bad([string]$Text)  { Write-Host "  [FAIL] $Text" -ForegroundColor White -BackgroundColor DarkRed; $st.Fail = $true }

    # label expected actual : case-insensitive (GitHub logins are)
    function Check([string]$Label, [string]$Expected, [string]$Actual) {
        if ($Actual -ieq $Expected) { Ok "${Label}: $Actual" }
        else { Bad "${Label}: $Actual (expected $Expected)" }
    }

    function RedactUrl([string]$Url) {
        return [regex]::Replace($Url,'^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@','${scheme}<redacted>@')
    }

    # Runs git, returns exit code and the non-empty output lines.
    function RunGit {
        $out = @(& git @args 2>&1)
        $code = $LASTEXITCODE
        [pscustomobject]@{ Code = $code; Lines = @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ }) }
    }

    # git@host:owner/repo.git | ssh://git@host[:port]/owner/repo  ->  Host/Owner/Repo (or nothing)
    function ParseUrl([string]$Url) {
        if ($Url -match '^(ssh://)?git@(?<h>[^:/]+)(:\d+)?[:/](?<o>[^/]+)/(?<r>[^/]+)$') {
            [pscustomobject]@{ Host = $Matches.h; Owner = $Matches.o; Repo = ($Matches.r -replace '\.git$', '') }
        }
    }

    # host expected_owner : ask GitHub who this SSH key belongs to ("Hi <login>!")
    function CheckSsh([string]$HostName, [string]$Owner) {
        $resolved = $HostName
        if ($HostName -ine 'github.com') {
            $config = (@(& ssh -G $HostName 2>$null) | ForEach-Object { "$_" }) -join "`n"
            $match = [regex]::Match($config, '(?m)^hostname\s+(.+?)\s*$')
            $resolved = if ($match.Success) { $match.Groups[1].Value.Trim() } else { '' }
        }
        if ($resolved -ine 'github.com') {
            Bad "ssh ${HostName}: host is not resolved to github.com"
            return
        }
        $out = (@(& ssh -T -o BatchMode=yes -o ConnectTimeout=8 "git@$HostName" 2>&1) | ForEach-Object { "$_" }) -join "`n"
        if ($out -match '(?m)^Hi (?<a>[^!\r\n]+)!') { Check "ssh $HostName logs in as" $Owner $Matches.a }
        else { Bad "ssh ${HostName}: no GitHub login ($(($out -split "`n")[0]))" }
    }

    function Finish([bool]$Failed, [string]$Summary) {
        if ($Failed) { Write-Host 'GITWHO: FAIL' -ForegroundColor White -BackgroundColor DarkRed; $global:LASTEXITCODE = 1 }
        else { Write-Host "GITWHO: PASS  $Summary" -ForegroundColor White -BackgroundColor DarkGreen; $global:LASTEXITCODE = 0 }
    }

    if ((RunGit rev-parse --is-inside-work-tree).Code -ne 0) {
        Write-Host 'gitwho: not inside a git repository'
        $global:LASTEXITCODE = 1
        return
    }

    # The remote `git push` really uses: branch.<b>.pushRemote > remote.pushDefault > branch.<b>.remote > origin
    if (-not $Remote) {
        $branch = (RunGit symbolic-ref --quiet --short HEAD).Lines | Select-Object -First 1
        $keys = @('remote.pushDefault', "branch.$branch.remote")
        if ($branch) { $keys = @("branch.$branch.pushRemote") + $keys }
        foreach ($key in $keys) {
            $r = RunGit config --get $key
            if ($r.Code -eq 0 -and $r.Lines) { $Remote = $r.Lines[0]; break }
        }
        if (-not $Remote) { $Remote = 'origin' }
    }

    Write-Host '== Identity'
    $ident = @{}
    foreach ($kind in 'author', 'committer') {
        $r = RunGit var ('GIT_' + $kind.ToUpper() + '_IDENT')
        if ($r.Code -ne 0 -or $r.Lines[0] -notmatch '^(?<n>.*?)\s*<(?<m>[^<>]*)>\s+\d+\s+[+-]\d{4}$') {
            Bad 'no usable git identity (set user.name and user.email)'
            Finish $true ''
            return
        }
        $ident[$kind] = [pscustomobject]@{ Name = $Matches.n; Mail = $Matches.m }
    }

    Write-Host "== Remote `"$Remote`""
    $f = RunGit remote get-url --all $Remote
    $p = RunGit remote get-url --push --all $Remote
    if ($f.Code -ne 0 -or $p.Code -ne 0 -or -not $f.Lines -or -not $p.Lines) {
        Bad "remote '$Remote' not found"
        Finish $true ''
        return
    }
    # `git remote get-url` prints only the first URL unless --all is given; a second push URL would go unchecked.
    foreach ($pair in @(@('fetch', $f.Lines), @('push', $p.Lines))) {
        if (@($pair[1]).Count -ne 1) {
            Bad "remote '$Remote' has several $($pair[0]) URLs; exactly one is required:"
            $pair[1] | ForEach-Object { Write-Host "         $(RedactUrl $_)" }
            Finish $true ''
            return
        }
    }

    $fi = ParseUrl $f.Lines[0]
    $pi = ParseUrl $p.Lines[0]
    if (-not $fi -or -not $pi) {
        Bad "not an SSH GitHub remote (expected git@host:owner/repo.git): fetch=$(RedactUrl $f.Lines[0]) push=$(RedactUrl $p.Lines[0])"
        Finish $true ''
        return
    }
    Write-Host "  fetch $(RedactUrl $f.Lines[0])"
    Write-Host "  push  $(RedactUrl $p.Lines[0])"

    Check 'fetch/push repository' "$($fi.Owner)/$($fi.Repo)" "$($pi.Owner)/$($pi.Repo)"

    Write-Host "== Commit identity (expected account: $($fi.Owner))"
    foreach ($kind in 'author', 'committer') {
        $id = $ident[$kind]
        Check "$kind name" $fi.Owner $id.Name
        if ($id.Mail -match '^(\d+\+)?(?<l>[^@+]+)@users\.noreply\.github\.com$') {
            Check "$kind e-mail login" $fi.Owner $Matches.l
        } else {
            Warn "$kind e-mail <$($id.Mail)> is not a users.noreply.github.com address; cannot verify it"
        }
    }

    Write-Host '== SSH login'
    CheckSsh $fi.Host $fi.Owner
    if ($pi.Host -ne $fi.Host) { CheckSsh $pi.Host $pi.Owner }

    Finish $st.Fail "$($fi.Owner)/$($fi.Repo) as $($fi.Owner)"
}

# Optional: one-word "check, then push".
function gpush {
    gitwho
    if ($LASTEXITCODE -eq 0) { git push @args }
}
