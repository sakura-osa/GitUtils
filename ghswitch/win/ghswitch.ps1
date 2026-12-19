# ghswitch.ps1 - cross-platform PowerShell implementation of ghswitch
# Requires PowerShell 5.1+ (Windows) or PowerShell 7+ (Win/macOS/Linux), Git, and OpenSSH.
# Recommended prerequisite: GitHub CLI (gh).
[CmdletBinding()]
param(
    [Parameter(Position=0)][string]$Command = 'help',
    [Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments
)

$ErrorActionPreference = 'Stop'
$script:Version = 'unknown'
$versionFile = Join-Path $PSScriptRoot 'VERSION'
if (!(Test-Path -LiteralPath $versionFile -PathType Leaf)) { $versionFile = Join-Path $PSScriptRoot '..\..\VERSION' }
if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
    $script:Version = (Get-Content -LiteralPath $versionFile -TotalCount 1).Trim()
}
$script:Config = if ($env:GHSWITCH_CONFIG) { [Environment]::ExpandEnvironmentVariables($env:GHSWITCH_CONFIG) } else { Join-Path $HOME '.config/ghswitch/accounts' }
$script:StateDir = Split-Path -Parent $script:Config
$script:HooksDir = if ($env:GHSWITCH_HOOKS) { [Environment]::ExpandEnvironmentVariables($env:GHSWITCH_HOOKS) } else { Join-Path $script:StateDir 'hooks' }
$script:HookNames = @('applypatch-msg','pre-applypatch','post-applypatch','pre-commit','pre-merge-commit','prepare-commit-msg','commit-msg','post-commit','pre-rebase','post-checkout','post-merge','pre-push','pre-auto-gc','post-rewrite','sendemail-validate','post-index-change','fsmonitor-watchman')
$script:Failures = 0
$script:Warnings = 0

function Test-IsWindows {
    if ($env:OS -eq 'Windows_NT') { return $true }
    $v = Get-Variable -Name IsWindows -ValueOnly -ErrorAction SilentlyContinue
    return [bool]$v
}
function Test-IsMacOS {
    $v = Get-Variable -Name IsMacOS -ValueOnly -ErrorAction SilentlyContinue
    return [bool]$v
}
function Get-NullDevice { if (Test-IsWindows) { 'NUL' } else { '/dev/null' } }
function Write-Info([string]$Message) { Write-Host $Message }
function Write-Warn([string]$Message) { [Console]::Error.WriteLine("ghswitch: warning: $Message") }
function Stop-Gh([string]$Message, [int]$Code=1) { [Console]::Error.WriteLine("ghswitch: $Message"); exit $Code }

function Get-GitExe {
    $c = Get-Command git.exe -ErrorAction SilentlyContinue
    if (!$c) { $c = Get-Command git -ErrorAction SilentlyContinue }
    if ($c) { return $c.Source }
    if (Test-IsWindows) {
        foreach ($cand in @('C:\Program Files\Git\cmd\git.exe', 'C:\Program Files (x86)\Git\cmd\git.exe')) {
            if (Test-Path -LiteralPath $cand) { return $cand }
        }
    }
    return $null
}
function Get-GhExe {
    $c = Get-Command gh.exe -ErrorAction SilentlyContinue
    if (!$c) { $c = Get-Command gh -ErrorAction SilentlyContinue }
    if ($c) { return $c.Source }
    return $null
}
function Get-InstallHint([string]$Tool) {
    if (Test-IsWindows) {
        if ($Tool -eq 'git') { return 'Install Git for Windows: winget install --id Git.Git -e' }
        return 'Install GitHub CLI: winget install --id GitHub.cli -e'
    }
    if (Test-IsMacOS) {
        if ($Tool -eq 'git') { return 'Install Git: brew install git' }
        return 'Install GitHub CLI: brew install gh'
    }
    if ($Tool -eq 'git') { return 'Install Git via your package manager (e.g. sudo apt install git)' }
    return 'Install GitHub CLI (https://cli.github.com/ or your package manager)'
}
function Assert-Prerequisites([switch]$RequireGit) {
    $git = Get-GitExe
    if (!$git) {
        $msg = "git was not found on PATH. $(Get-InstallHint 'git')"
        if ($RequireGit) { Stop-Gh $msg 1 } else { Write-Warn $msg }
    }
    if (!(Get-GhExe)) {
        Write-Warn "gh (GitHub CLI) was not found on PATH; it is recommended as a prerequisite. $(Get-InstallHint 'gh')"
    }
}

function Invoke-Git([string[]]$GitArgs, [switch]$AllowFailure) {
    $git = Get-GitExe
    if (!$git) { throw "git not found on PATH. $(Get-InstallHint 'git')" }
    $result = @(& $git @GitArgs 2>$null)
    $code = $LASTEXITCODE
    if (!$AllowFailure -and $code -ne 0) { throw "git $($GitArgs -join ' ') failed (exit $code)" }
    return ,$result
}
function Get-Git([string[]]$GitArgs) { return ((Invoke-Git $GitArgs -AllowFailure) -join "`n").TrimEnd() }
function Expand-Home([string]$Path) {
    if ($Path -eq '~') { return $HOME }
    if ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) { return Join-Path $HOME $Path.Substring(2) }
    return [Environment]::ExpandEnvironmentVariables($Path)
}
function Convert-ToGitPath([string]$Path) {
    $expanded=(Expand-Home $Path)
    if (Test-Path -LiteralPath $expanded) {
        $expanded=(Resolve-Path -LiteralPath $expanded).ProviderPath
    }
    $p = [IO.Path]::GetFullPath($expanded).Replace('\','/')
    if ($p -notmatch '/$') { $p += '/' }
    return $p
}
function Read-Cfg([string]$Key, [switch]$All) {
    if (!(Test-Path -LiteralPath $script:Config)) { return @() }
    $args = @('config','--file',$script:Config)
    if ($All) { $args += '--get-all' } else { $args += '--get' }
    $args += $Key
    return @(Invoke-Git $args -AllowFailure | Where-Object { $_ -ne '' })
}
function Set-Cfg([string]$Key,[string]$Value,[switch]$All) {
    $args = @('config','--file',$script:Config)
    if ($All) { $args += '--add' } else { $args += '--replace-all' }
    $args += @($Key,$Value)
    Invoke-Git $args | Out-Null
}
function Remove-Cfg([string]$Key) { Invoke-Git @('config','--file',$script:Config,'--unset-all',$Key) -AllowFailure | Out-Null }
function Get-Accounts {
    if (!(Test-Path -LiteralPath $script:Config)) { return @() }
    $keys = Invoke-Git @('config','--file',$script:Config,'--name-only','--get-regexp','^account\..+\.host$') -AllowFailure
    return @($keys | ForEach-Object { $_ -replace '^account\.','' -replace '\.host$','' } | Sort-Object -Unique)
}
function Get-Account([string]$Name,[string]$Field) { return ((Read-Cfg "account.$Name.$Field" | Select-Object -First 1)) }
function Get-AccountAll([string]$Name,[string]$Field) { return @(Read-Cfg "account.$Name.$Field" -All) }
function Test-Account([string]$Name) { return ((Get-Accounts) -icontains $Name) }
function Require-Config {
    if (!(Test-Path -LiteralPath $script:Config) -or @(Get-Accounts).Count -eq 0) { Stop-Gh "no accounts configured. Run: ghswitch init" }
}
function Get-FirstEmail([string]$Name) { return (Get-AccountAll $Name 'email' | Select-Object -First 1) }
function Get-DefaultKey([string]$Name) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Name)).TrimEnd('=').Replace('+','-').Replace('/','_')
    return "~/.ssh/ghswitch/id_ed25519_$encoded"
}
function Get-AccountForHost([string]$HostName) {
    foreach ($a in Get-Accounts) { if ((Get-Account $a 'host') -ieq $HostName) { return $a } }
    return $null
}
function Get-AccountForEmail([string]$Email) {
    foreach ($a in Get-Accounts) { foreach ($e in Get-AccountAll $a 'email') { if ($e -ieq $Email) { return $a } } }
    return $null
}
function Test-OwnerAllowed([string]$Account,[string]$Owner) {
    if ((Get-Account $Account 'login') -ieq $Owner) { return $true }
    foreach ($o in Get-AccountAll $Account 'owner') { if ($o -ieq $Owner) { return $true } }
    return $false
}
function Parse-Remote([string]$Url) {
    $m = [regex]::Match($Url,'^(?:ssh|https?)://(?:[^@/]+@)?([^/:]+)(?::\d+)?/(.+)$','IgnoreCase')
    $kind = ''
    if ($m.Success) { $kind = if ($Url -match '^ssh://') {'ssh'} else {'https'}; $hostName=$m.Groups[1].Value; $path=$m.Groups[2].Value }
    else {
        $m = [regex]::Match($Url,'^(?:[^@/:]+@)?([A-Za-z0-9._-]+):(.+)$')
        if (!$m.Success) { return $null }
        $kind='scp'; $hostName=$m.Groups[1].Value; $path=$m.Groups[2].Value
    }
    $path=$path.Trim('/'); if ($path.EndsWith('.git')) { $path=$path.Substring(0,$path.Length-4) }
    $parts=$path.Split('/',2)
    if ($parts.Count -lt 2 -or !$parts[0] -or !$parts[1]) { return $null }
    return [pscustomobject]@{ Kind=$kind; Host=$hostName; Owner=$parts[0]; Repo=$parts[1] }
}
function Protect-RemoteUrl([string]$Url) {
    return [regex]::Replace($Url,'^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@','${scheme}<redacted>@')
}
function Test-BareGithub([string]$HostName) { return $HostName -match '^(github\.com|www\.github\.com|ssh\.github\.com)$' }
function Get-Remotes {
    $lines = Invoke-Git @('remote','-v') -AllowFailure
    foreach ($line in $lines) {
        if ($line -match '^(\S+)\s+(.+?)\s+\((fetch|push)\)$') {
            [pscustomobject]@{ Name=$Matches[1]; Url=$Matches[2]; Direction=$Matches[3] }
        }
    }
}
function Get-RepoPin { return (Get-Git @('config','--local','--get','ghswitch.account')) }
function Get-PinnedAccount {
    $p=Get-RepoPin
    if ($p) { return $p }
    return $env:GHSWITCH_ACCOUNT
}
function Test-InRepo { $g = Get-Git @('rev-parse','--git-dir'); return ($null -ne $g -and $g -ne '') }
function Get-IdentityEmail([string]$Which) {
    $v=Get-Git @('var',"GIT_${Which}_IDENT")
    if ($v -match '<([^>]+)>') { return $Matches[1] }
    return ''
}
function Write-Result([string]$State,[string]$Message) {
    switch ($State) {
        'ok' { Write-Host "  [ ok ] $Message" -ForegroundColor Green }
        'warn' { $script:Warnings++; Write-Host "  [warn] $Message" -ForegroundColor Yellow }
        'fail' { $script:Failures++; Write-Host "  [FAIL] $Message" -ForegroundColor Red }
    }
}
function Get-IdentityFile([string]$Account) { return Join-Path $script:StateDir "identity-$Account.gitconfig" }
function Get-SshExe {
    $c=Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (!$c) { $c=Get-Command ssh -ErrorAction SilentlyContinue }
    if (!$c) { return $null }
    return $c.Source
}
function Get-SshKeygenExe {
    $c=Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue
    if (!$c) { $c=Get-Command ssh-keygen -ErrorAction SilentlyContinue }
    if (!$c) { return $null }
    return $c.Source
}
function Invoke-Ssh([string[]]$SshArgs) {
    $ssh=Get-SshExe
    if (!$ssh) { return @() }
    $args=@()
    if ($env:GHSWITCH_SSH_CONFIG) {
        $args += @('-F',(Expand-Home $env:GHSWITCH_SSH_CONFIG))
    }
    $args += $SshArgs
    return @( & $ssh @args 2>&1 | ForEach-Object { "$_" } )
}
function Test-Pins {
    $repo=Get-RepoPin; $shell=$env:GHSWITCH_ACCOUNT
    foreach ($x in @($repo,$shell)) { if ($x -and !(Test-Account $x)) { throw "unknown account '$x'." } }
    if ($repo -and $shell -and $repo -ine $shell) { throw "shell acts as '$shell' but repository belongs to '$repo'." }
}
function Assert-HookConfig {
    if (!(Test-Path -LiteralPath $script:Config) -or @(Get-Accounts).Count -eq 0) { throw "the account guard is installed but $script:Config is missing. Run 'ghswitch init' or 'ghswitch uninstall'." }
}
function Assert-PreCommit {
    if ($env:GHSWITCH_BYPASS -eq '1') { return }
    Assert-HookConfig
    $ae=Get-IdentityEmail 'AUTHOR'; $ce=Get-IdentityEmail 'COMMITTER'
    if (!$ae -or !$ce) { throw 'git has no identity for this repository. Run: ghswitch use <account>' }
    Test-Pins
    $aa=Get-AccountForEmail $ae; $ca=Get-AccountForEmail $ce; $pin=Get-PinnedAccount
    $remoteAccounts=@(Get-Remotes | ForEach-Object { $u=Parse-Remote $_.Url; if ($u) { Get-AccountForHost $u.Host } } | Where-Object { $_ } | Sort-Object -Unique)
    if ($remoteAccounts.Count -gt 1) { throw "repository has remotes for different accounts: $($remoteAccounts -join ', ')" }
    if ($pin -and $remoteAccounts.Count -gt 0 -and $remoteAccounts[0] -ine $pin) { throw "selected account '$pin' does not match remote account '$($remoteAccounts[0])'." }
    $expected=$pin
    if (!$expected -and $remoteAccounts.Count -eq 1) { $expected=$remoteAccounts[0] }
    if ($expected) {
        if ($aa -ine $expected) { throw "author <$ae> does not belong to repository account '$expected'." }
        if ($ca -ine $expected) { throw "committer <$ce> does not belong to repository account '$expected'." }
    } elseif (!$aa) { Write-Warn "<$ae> is not tied to a configured account; run ghswitch use <account>." }
}
function Assert-PrePush([string]$InputText,[string]$Remote,[string]$Url) {
    if ($env:GHSWITCH_BYPASS -eq '1') { return }
    Assert-HookConfig
    $u=Parse-Remote $Url
    if (!$u) { return }
    $safeUrl=Protect-RemoteUrl $Url
    if (Test-BareGithub $u.Host) { throw "push to $safeUrl does not use an account alias. Run: ghswitch use <account>." }
    $a=Get-AccountForHost $u.Host
    if (!$a) { return }
    if ($u.Kind -eq 'https') { throw "push to $safeUrl uses HTTPS and bypasses SSH key of '$a'." }
    if (!(Test-OwnerAllowed $a $u.Owner)) { throw "'$($u.Owner)' is not an allowed namespace for account '$a'. Configure account.$a.owner if this is an organisation." }
    Test-Pins
    $rp=Get-RepoPin
    if ($rp -and $rp -ine $a) { throw "repository is bound to '$rp' but remote uses '$a'." }
    if ($env:GHSWITCH_ACCOUNT -and $env:GHSWITCH_ACCOUNT -ine $a) { throw "shell acts as '$env:GHSWITCH_ACCOUNT' but remote uses '$a'." }
    $strict=(Get-Git @('config','--get','ghswitch.strict')) -eq 'true' -or $env:GHSWITCH_STRICT -eq '1'
    $bad=New-Object System.Collections.Generic.List[string]; $unknown=New-Object System.Collections.Generic.List[string]
    foreach ($line in ($InputText -split "`r?`n")) {
        $f=$line -split '\s+'
        if ($f.Count -lt 4 -or $f[1] -notmatch '^[0-9a-fA-F]+$' -or $f[1] -match '^0+$') { continue }
        $local=$f[1]; $remoteSha=$f[3]
        if ((Get-Git @('remote')) -contains $Remote) { $revArgs = @($local, '--not', "--remotes=$Remote") }
        elseif ($remoteSha -and $remoteSha -notmatch '^0+$') {
            & (Get-GitExe) cat-file -e "$remoteSha^{commit}" 2>$null
            if ($LASTEXITCODE -eq 0) { $revArgs = @("$remoteSha..$local") } else { $revArgs = @($local) }
        }
        else { $revArgs = @($local) }
        $commits = Invoke-Git (@('log','--format=%h|%ae|%ce') + $revArgs) -AllowFailure
        foreach ($commit in $commits) {
            $v=$commit -split '\|',3
            if ($v.Count -lt 3) { continue }
            foreach ($email in @($v[1],$v[2])) {
                $who=Get-AccountForEmail $email
                if ($who -and $who -ine $a) { $bad.Add("$($v[0]) <$email> belongs to account '$who'") }
                elseif (!$who -and $email -ne 'noreply@github.com') { $unknown.Add($email) }
            }
        }
    }
    if ($bad.Count) { throw "outgoing commits contain another account's identity:`n  $($bad -join "`n  ")" }
    if ($unknown.Count) {
        if ($strict) { throw "$($unknown.Count) outgoing identity(ies), e.g. <$($unknown[0])>, are unknown (strict mode)." }
        Write-Warn "$($unknown.Count) outgoing identity(ies), e.g. <$($unknown[0])>, are not tied to a configured account."
    }
}
function Set-AccountBinding([string]$Account,[bool]$Force) {
    $email=Get-FirstEmail $Account
    if (!$email -or $email -match 'REPLACE_ME') { throw "account '$Account' has no real e-mail. Edit $script:Config." }
    $name=Get-Account $Account 'name'; if (!$name) { $name=Get-Account $Account 'login' }
    $hostName=Get-Account $Account 'host'
    $changes=@(); $problems=@()
    foreach ($r in Get-Remotes) {
        $u=Parse-Remote $r.Url
        if ($u -and ((Test-BareGithub $u.Host) -or (Get-AccountForHost $u.Host))) {
            if (!(Test-OwnerAllowed $Account $u.Owner)) { $problems += "$($r.Name) -> $(Protect-RemoteUrl $r.Url) (owner '$($u.Owner)')"; continue }
            $new="git@${hostName}:$($u.Owner)/$($u.Repo).git"
            if ($new -ne $r.Url) { $changes += [pscustomobject]@{Remote=$r.Name;Direction=$r.Direction;Url=$new} }
        }
    }
    if ($problems.Count -and !$Force) { throw "refusing to bind account '$Account'; foreign-owned remotes:`n  $($problems -join "`n  ")`nUse owning account or configure account.$Account.owner." }
    foreach ($c in $changes) {
        if ($c.Direction -eq 'fetch') { Invoke-Git @('remote','set-url',$c.Remote,$c.Url) | Out-Null }
        elseif ((Get-Git @('config','--get',"remote.$($c.Remote).pushurl"))) { Invoke-Git @('remote','set-url','--push',$c.Remote,$c.Url) | Out-Null }
    }
    Invoke-Git @('config','--local','user.name',$name) | Out-Null
    Invoke-Git @('config','--local','user.email',$email) | Out-Null
    Invoke-Git @('config','--local','ghswitch.account',$Account) | Out-Null
    Write-Host "This repository now belongs to account '$Account': $name <$email>"
    if ($problems.Count) { Write-Warn 'forced: foreign-owned remotes were left unchanged; pushes remain blocked.' }
}
function Set-PrivateAcl([string]$Path) {
    if (!(Test-Path -LiteralPath $Path)) { return }
    if (Test-IsWindows) {
        try {
            $identity=[Security.Principal.WindowsIdentity]::GetCurrent().Name
            & icacls.exe $Path '/inheritance:r' '/grant:r' "$($identity):(OI)(CI)F" | Out-Null
        } catch { Write-Warn "could not restrict ACL on ${Path}: $_" }
    } elseif (Get-Command chmod -ErrorAction SilentlyContinue) {
        & chmod 700 $Path 2>$null
    }
}
function Write-HookStubs {
    New-Item -ItemType Directory -Force -Path $script:HooksDir | Out-Null
    $psPath=$PSCommandPath.Replace('\','/')
    $psPath=$psPath.Replace("'","'\''")
    foreach ($h in $script:HookNames) {
        $body=@"
#!/bin/sh
# Managed by ghswitch. Preserve pre-push stdin for both guard and local hook.
GHSWITCH_PS1='$psPath'
HOOK_NAME='$h'
if command -v pwsh >/dev/null 2>&1; then PS_BIN=pwsh
elif command -v powershell.exe >/dev/null 2>&1; then PS_BIN=powershell.exe
else PS_BIN=powershell
fi
if [ "`$HOOK_NAME" = pre-push ]; then
  TMP=`$(mktemp) || exit 1
  cat >"`$TMP"
  "`$PS_BIN" -NoProfile -ExecutionPolicy Bypass -File "`$GHSWITCH_PS1" hook pre-push "`$@" --stdin-file "`$TMP"
  RC=`$?
  if [ `$RC -eq 0 ]; then
    GD=`$(git rev-parse --git-common-dir 2>/dev/null)
    case "`$GD" in /*) ;; *) GD="`$PWD/`$GD" ;; esac
    LOCAL="`$GD/hooks/`$HOOK_NAME"
    if [ -x "`$LOCAL" ]; then "`$LOCAL" "`$@" <"`$TMP"; RC=`$?`; fi
  fi
  rm -f "`$TMP"
  exit `$RC
fi
"`$PS_BIN" -NoProfile -ExecutionPolicy Bypass -File "`$GHSWITCH_PS1" hook "`$HOOK_NAME" "`$@"
RC=`$?
if [ `$RC -ne 0 ]; then exit `$RC; fi
GD=`$(git rev-parse --git-common-dir 2>/dev/null)
case "`$GD" in /*) ;; *) GD="`$PWD/`$GD" ;; esac
LOCAL="`$GD/hooks/`$HOOK_NAME"
if [ -x "`$LOCAL" ]; then exec "`$LOCAL" "`$@"; fi
exit 0
"@
        $hookPath = Join-Path $script:HooksDir $h
        [IO.File]::WriteAllText($hookPath,$body,(New-Object Text.UTF8Encoding($false)))
        if (!(Test-IsWindows) -and (Get-Command chmod -ErrorAction SilentlyContinue)) { & chmod 755 $hookPath 2>$null }
    }
}
function Cmd-Init {
    Assert-Prerequisites -RequireGit
    New-Item -ItemType Directory -Force -Path $script:StateDir | Out-Null
    if (!(Test-Path -LiteralPath $script:Config)) { New-Item -ItemType File -Force -Path $script:Config | Out-Null }
    $accounts=@(Get-Accounts)
    if (!$accounts.Count) { $accounts=@('account') }
    foreach ($a in $accounts) {
        Write-Host "`nAccount '$a'"
        $login=Read-Host "  GitHub login [$(if(Get-Account $a login){Get-Account $a login}else{$a})]"; if(!$login){$login=Get-Account $a 'login';if(!$login){$login=$a}}
        $hostName=Read-Host "  SSH host alias [$(if(Get-Account $a host){Get-Account $a host}else{"github-$a"})]"; if(!$hostName){$hostName=Get-Account $a 'host';if(!$hostName){$hostName="github-$a"}}
        $defaultKey=Get-DefaultKey $a
        $key=Read-Host "  SSH private key [$(if(Get-Account $a key){Get-Account $a key}else{$defaultKey})]"; if(!$key){$key=Get-Account $a 'key';if(!$key){$key=$defaultKey}}
        $defaultName=Get-Account $a 'name'; if(!$defaultName){$defaultName=$login}
        $name=Read-Host "  Commit name [$defaultName]"; if(!$name){$name=$defaultName}
        $defaultEmail=Get-FirstEmail $a; if(!$defaultEmail){$defaultEmail="REPLACE_ME+$login@users.noreply.github.com"}
        $email=Read-Host "  Commit e-mail [$defaultEmail]"; if(!$email){$email=$defaultEmail}
        $dir=Read-Host "  Account repository directory (optional) [$(Get-Account $a dir)]"; if(!$dir){$dir=Get-Account $a 'dir'}
        foreach ($pair in @(@('login',$login),@('host',$hostName),@('key',$key),@('name',$name),@('email',$email))) { Set-Cfg "account.$a.$($pair[0])" $pair[1] }
        if ($dir) { Set-Cfg "account.$a.dir" $dir } else { Remove-Cfg "account.$a.dir" }
        if ($email -match 'REPLACE_ME') { Write-Warn "replace placeholder e-mail in $script:Config" }
    }
    Set-PrivateAcl $script:Config
    Write-Host "`nSaved. Next: ghswitch install; ghswitch ssh-snippet --append; ghswitch doctor"
}
function Cmd-Install([string[]]$ArgsList) {
    Assert-Prerequisites -RequireGit
    Require-Config
    $force=$ArgsList -contains '--force'
    $current=Get-Git @('config','--global','--get','core.hooksPath')
    if ($current -and (Expand-Home $current) -ne $script:HooksDir -and !$force) { throw "core.hooksPath is already '$current'. Use install --force to replace it." }
    Write-HookStubs
    Invoke-Git @('config','--global','core.hooksPath',$script:HooksDir) | Out-Null
    Invoke-Git @('config','--global','user.useConfigOnly','true') | Out-Null
    foreach ($a in Get-Accounts) {
        $dir=Get-Account $a 'dir'
        if (!$dir) { continue }
        $path=Get-IdentityFile $a
        $name=Get-Account $a 'name'; if(!$name){$name=Get-Account $a 'login'}
        $email=Get-FirstEmail $a
        $data="[user]`n`tname = $name`n`temail = $email`n[ghswitch]`n`taccount = $a`n"
        [IO.File]::WriteAllText($path,$data,(New-Object Text.UTF8Encoding($false)))
        $gitDir=Convert-ToGitPath $dir
        Invoke-Git @('config','--global',"includeIf.gitdir/i:$gitDir.path",$path) | Out-Null
        Write-Host "Repositories under $gitDir use account '$a'."
    }
    Set-PrivateAcl $script:StateDir
    Write-Host "Installed: hooks in $script:HooksDir; user.useConfigOnly=true."
    if (Get-Git @('config','--global','--get','user.email')) { Write-Warn 'global user.email is set; unbound repositories may fall back to it.' }
}
function Cmd-Uninstall {
    $current=Get-Git @('config','--global','--get','core.hooksPath')
    if ($current -and (Expand-Home $current) -eq $script:HooksDir) { Invoke-Git @('config','--global','--unset','core.hooksPath') -AllowFailure | Out-Null; Write-Host 'Removed core.hooksPath.' }
    $keys=Invoke-Git @('config','--global','--name-only','--get-regexp','^includeif\..*\.path$') -AllowFailure
    foreach ($k in $keys) { $v=Get-Git @('config','--global','--get',$k); if ($v -like (Join-Path $script:StateDir 'identity-*')) { Invoke-Git @('config','--global','--unset-all',$k) -AllowFailure | Out-Null; Write-Host "Removed $k" } }
    Get-ChildItem $script:StateDir -Filter 'identity-*.gitconfig' -ErrorAction SilentlyContinue | Remove-Item -Force
    Write-Host "Uninstalled. Account configuration was kept; user.useConfigOnly was left unchanged."
}
function Cmd-Use([string[]]$ArgsList) {
    Assert-Prerequisites -RequireGit
    $force=$ArgsList -contains '--force'; $a=$ArgsList | Where-Object {$_ -notlike '-*'} | Select-Object -First 1
    if (!$a) { throw "usage: ghswitch use <account> [--force]" }
    Require-Config
    if (!(Test-Account $a)) { throw "unknown account '$a'." }
    if (!(Test-InRepo)) { throw 'not inside a Git repository.' }
    Set-AccountBinding $a $force
}
function Cmd-Env([string[]]$ArgsList) {
    Require-Config
    $a=$ArgsList | Select-Object -First 1
    if ($a -eq '--off') {
        @('$env:GHSWITCH_ACCOUNT = $null','$env:GIT_AUTHOR_NAME = $null','$env:GIT_AUTHOR_EMAIL = $null','$env:GIT_COMMITTER_NAME = $null','$env:GIT_COMMITTER_EMAIL = $null','$env:GIT_SSH_COMMAND = $null') -join "`n"; return
    }
    if (!$a -or !(Test-Account $a)) { throw 'usage: Invoke-Expression (& .\ghswitch.ps1 env <account>) or env --off' }
    $key=(Expand-Home (Get-Account $a 'key')).Replace("'","''")
    $name=(Get-Account $a 'name'); if(!$name){$name=Get-Account $a 'login'}
    $email=Get-FirstEmail $a
    $vals=@{GHSWITCH_ACCOUNT=$a;GIT_AUTHOR_NAME=$name;GIT_COMMITTER_NAME=$name;GIT_AUTHOR_EMAIL=$email;GIT_COMMITTER_EMAIL=$email;GIT_SSH_COMMAND="ssh -i `"$key`" -o IdentitiesOnly=yes -o IdentityAgent=none"}
    foreach ($k in $vals.Keys) { $v=([string]$vals[$k]).Replace("'","''"); "`$env:$k = '$v'" }
}
function Cmd-Clone([string[]]$ArgsList) {
    Assert-Prerequisites -RequireGit
    Require-Config
    if ($ArgsList.Count -lt 2) { throw 'usage: ghswitch clone <account> <owner/repo|url> [dir]' }
    $a=$ArgsList[0]; $spec=$ArgsList[1]; $dest=if($ArgsList.Count -gt 2){$ArgsList[2]}else{$null}
    if (!(Test-Account $a)) { throw "unknown account '$a'." }
    $u=Parse-Remote $spec
    if (!$u) { $p=$spec.Split('/',2); if($p.Count -ne 2){throw "cannot parse '$spec'"}; $owner=$p[0];$repo=$p[1].TrimEnd('/');if($repo.EndsWith('.git')){$repo=$repo.Substring(0,$repo.Length-4)} }
    else {$owner=$u.Owner;$repo=$u.Repo}
    $url="git@$((Get-Account $a 'host')):$owner/$repo.git"
    if (!(Test-OwnerAllowed $a $owner)) { Write-Warn "'$owner' is not owned by '$a'; pushes will be blocked." }
    if (!$dest) {$dest=$repo}
    $git = Get-GitExe
    & $git clone $url $dest
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Push-Location $dest
    try { Set-AccountBinding $a $true } finally { Pop-Location }
}
function Cmd-Status {
    Assert-Prerequisites -RequireGit
    Require-Config
    if (!(Test-InRepo)) { throw 'not inside a Git repository.' }
    $pin=Get-RepoPin; $email=Get-IdentityEmail 'AUTHOR'; $acct=Get-AccountForEmail $email
    Write-Host "Repository : $(Get-Git @('rev-parse','--show-toplevel'))"
    Write-Host "Bound to   : $(if($pin){$pin}else{'<none> (run ghswitch use <account>)'})"
    if ($env:GHSWITCH_ACCOUNT) { Write-Host "Shell acts : $env:GHSWITCH_ACCOUNT (ghswitch env)" }
    Write-Host "Identity   : <$email> -> account: $(if($acct){$acct}else{'<none>'})"
    Write-Host 'Remotes    :'
    foreach ($r in Get-Remotes) {
        $u=Parse-Remote $r.Url
        $safeUrl=Protect-RemoteUrl $r.Url
        if (!$u) { Write-Host "  $($r.Name) $safeUrl ($($r.Direction))"; continue }
        if (Test-BareGithub $u.Host) { Write-Host "  $($r.Name) $safeUrl ($($r.Direction)) [BARE github.com: push blocked]"; continue }
        $a=Get-AccountForHost $u.Host
        if ($a -and !(Test-OwnerAllowed $a $u.Owner)) { Write-Host "  $($r.Name) $safeUrl ($($r.Direction)) [foreign owner: push blocked]" }
        else { Write-Host "  $($r.Name) $safeUrl ($($r.Direction)) $(if($a){"[account $a]"})" }
    }
    try { Assert-PreCommit; Write-Host 'Commit guard: OK' -ForegroundColor Green -BackgroundColor DarkGreen } catch { Write-Host "Commit guard: WOULD BLOCK`n$_" -ForegroundColor White -BackgroundColor DarkRed; exit 1 }
}
function Cmd-Doctor([string[]]$ArgsList) {
    $fix=$ArgsList -contains '--fix'
    if (@($ArgsList | Where-Object { $_ -and $_ -ne '--fix' }).Count) { throw 'usage: ghswitch doctor [--fix]' }
    Require-Config
    if ($fix) {
        foreach ($a in Get-Accounts) {
            $rawKey=Get-Account $a 'key'
            $cleanKey=if($null -ne $rawKey){$rawKey.Trim()}else{''}
            if ($null -ne $rawKey -and $rawKey -cne $cleanKey) {
                Set-Cfg "account.$a.key" $cleanKey
                Write-Host "  [fix] trimmed whitespace from account $a SSH key path"
            }
        }
        if ((Get-SshExe) -and !(Test-BareSshFailClosed)) {
            $sshConfig=Write-SshFailClosedConfig
            Write-Host "  [fix] added fail-closed github.com stanza to $sshConfig"
        }
    }
    Write-Host 'Prerequisites'
    if (Get-GitExe) { Write-Result ok "git found ($(Get-GitExe))" } else { Write-Result fail "git missing. $(Get-InstallHint 'git')" }
    if (Get-GhExe) { Write-Result ok "gh found ($(Get-GhExe))" } else { Write-Result warn "gh missing (recommended). $(Get-InstallHint 'gh')" }
    Write-Host '`nGlobal git'
    $hp=Get-Git @('config','--global','--get','core.hooksPath')
    if ($hp -and (Expand-Home $hp) -eq $script:HooksDir -and (Test-Path -LiteralPath (Join-Path $script:HooksDir 'pre-push'))) { Write-Result ok "guard hooks installed ($hp)" } else { Write-Result fail "guard hooks not installed (run ghswitch install)" }
    if ((Get-Git @('config','--global','--get','user.useConfigOnly')) -eq 'true') { Write-Result ok 'user.useConfigOnly=true' } else { Write-Result fail 'user.useConfigOnly is not true; run ghswitch install' }
    if (!(Get-Git @('config','--global','--get','user.email'))) { Write-Result ok 'no global user.email fallback' } else { Write-Result warn 'global user.email is set; unbound repositories may fall back to it' }
    $seenHosts=@();$seenEmails=@();$seenKeys=@();$ssh=Get-SshExe
    foreach ($a in Get-Accounts) {
        Write-Host "`nAccount $a"
        $hostName=Get-Account $a 'host'
        $rawKey=Get-Account $a 'key'
        $cleanKey=if($null -ne $rawKey){$rawKey.Trim()}else{''}
        if ($null -ne $rawKey -and $rawKey -cne $cleanKey) { Write-Result fail "key path for account '$a' has surrounding whitespace; run: ghswitch doctor --fix" }
        $key=Expand-Home $cleanKey
        if (!$hostName -or !(Get-Account $a 'login')) { Write-Result fail 'host/login missing' }
        if (Test-Path -LiteralPath $key) { Write-Result ok "key exists: $key" } else { Write-Result fail "key not found: $key" }
        foreach ($e in Get-AccountAll $a 'email') {
            if ($e -match 'REPLACE_ME') { Write-Result fail "placeholder e-mail: $e" } else { Write-Result ok "e-mail $e" }
            if ($seenEmails -icontains $e) { Write-Result fail "e-mail $e is used by multiple accounts" };$seenEmails += $e
        }
        if ($seenHosts -icontains $hostName) { Write-Result fail "SSH alias $hostName is duplicated" };$seenHosts += $hostName
        if ($seenKeys -icontains $key) { Write-Result fail "key $key is shared by multiple accounts" };$seenKeys += $key
        if ($ssh) {
            $ids=Invoke-Ssh @('-G',$hostName)
            if ($ids -match '(?im)^hostname github\.com$') { Write-Result ok "SSH alias $hostName -> github.com" } else { Write-Result fail "SSH alias $hostName missing or not mapped to github.com" }
            if ($ids -match '(?im)^identitiesonly yes$') { Write-Result ok 'IdentitiesOnly yes' } else { Write-Result fail "alias $hostName needs IdentitiesOnly yes" }
            if ($ids -match '(?im)^identityagent none$') { Write-Result ok 'IdentityAgent none' } else { Write-Result warn "alias $hostName lacks IdentityAgent none" }
            $identityFiles=@($ids | Where-Object {$_ -match '^identityfile ' } | ForEach-Object { ($_ -split '\s+',2)[1] } | Where-Object { $_ -notmatch '(?i)^((none)|(nul)|(/dev/null))$' })
            if ($identityFiles | Where-Object { (Expand-Home $_) -ieq $key }) { Write-Result ok "alias uses $key" } else { Write-Result fail "alias does not use $key" }
            if ($identityFiles.Count -eq 1) { Write-Result ok 'alias offers only one key' } else { Write-Result warn "alias has $($identityFiles.Count) identity files" }
        }
        $dir=Get-Account $a 'dir'
        if ($dir) {
            $gitDir=Convert-ToGitPath $dir
            if ((Get-Git @('config','--global','--get',"includeIf.gitdir/i:$gitDir.path")) -eq (Get-IdentityFile $a)) { Write-Result ok "directory rule for $gitDir installed" } else { Write-Result fail "directory rule for $gitDir missing; run ghswitch install" }
        }
    }
    Write-Host "`nFallbacks"
    if ($ssh) {
        $bare=Invoke-Ssh @('-G','github.com')
        $ids=@($bare | Where-Object {$_ -match '^identityfile '})
        $normal=@($ids | Where-Object { $_ -match '^identityfile ' } | ForEach-Object { ($_ -split '\s+',2)[1] } | Where-Object { $_ -notmatch '(?i)^((none)|(nul)|(/dev/null))$' })
        $sentinel=@($ids | Where-Object { $_ -match '(?i)^identityfile\s+(none|nul|/dev/null)$' })
        if ($normal.Count -eq 0 -and $sentinel.Count -gt 0) { Write-Result ok 'bare github.com is configured fail-closed' }
        else { Write-Result fail 'bare github.com may try default keys; configure the fail-closed stanza from ghswitch ssh-snippet' }
    } else { Write-Result warn 'ssh not found; SSH checks skipped' }
    if ($script:Failures) { Write-Host "`n$($script:Failures) problem(s), $($script:Warnings) warning(s)" -ForegroundColor Red -BackgroundColor DarkRed }
    elseif ($script:Warnings) { Write-Host "`n$($script:Failures) problem(s), $($script:Warnings) warning(s)" -ForegroundColor Black -BackgroundColor Yellow }
    else { Write-Host "`n$($script:Failures) problem(s), $($script:Warnings) warning(s)" -ForegroundColor White -BackgroundColor DarkGreen }
    if ($script:Failures) { exit 1 }
}
function Cmd-Verify {
    Require-Config
    $ssh=Get-SshExe; if (!$ssh) { throw 'ssh not found on PATH' }
    $bad=0
    foreach ($a in Get-Accounts) {
        $hostName=Get-Account $a 'host'
        $out=Invoke-Ssh @('-T','-o','BatchMode=yes','-o','ConnectTimeout=10',"git@$hostName")
        $login=($out -join "`n") -replace '(?s).*Hi ([^!]+)!.*','$1'
        if ($login -ieq (Get-Account $a 'login')) { Write-Result ok "$hostName authenticates as $login" } else { Write-Result fail "$hostName did not authenticate as expected '$((Get-Account $a 'login'))': $($out | Select-Object -First 1)";$bad++ }
    }
    $out=Invoke-Ssh @('-T','-o','BatchMode=yes','-o','ConnectTimeout=10','git@github.com')
    if (($out -join "`n") -match 'Hi ([^!]+)!') { Write-Result fail "bare github.com authenticates as $($Matches[1])";$bad++ } else { Write-Result ok 'bare github.com is rejected' }
    if ($bad) { Write-Host 'GHSWITCH VERIFY: FAIL' -ForegroundColor White -BackgroundColor DarkRed; exit 1 }
    Write-Host 'GHSWITCH VERIFY: PASS' -ForegroundColor White -BackgroundColor DarkGreen
}
function Cmd-Audit {
    Assert-Prerequisites -RequireGit
    Require-Config
    if (!(Test-InRepo)) { throw 'not inside a Git repository.' }
    $pin=Get-PinnedAccount
    $remoteAccounts=@(Get-Remotes | ForEach-Object {$u=Parse-Remote $_.Url;if($u){Get-AccountForHost $u.Host}} | Where-Object {$_} | Sort-Object -Unique)
    if (!$pin -and $remoteAccounts.Count -eq 1) {$pin=$remoteAccounts[0]}
    if (!$pin) {throw 'repository is not bound to an account; run ghswitch use <account>'}
    $found=0;$total=0
    foreach ($line in Invoke-Git @('log','--all','--format=%h|%ae|%ce') -AllowFailure) {
        $p=$line -split '\|',3;if($p.Count -lt 3){continue};$total++
        foreach($e in @($p[1],$p[2])){$a=Get-AccountForEmail $e;if($a -and $a -ine $pin){Write-Host "  $($p[0]) <$e> belongs to account $a";$found++}}
    }
    if ($found) { Write-Host "Checked $total commit(s) for account '$pin': $found foreign identity use(s)." -ForegroundColor White -BackgroundColor DarkRed }
    else { Write-Host "Checked $total commit(s) for account '$pin': $found foreign identity use(s)." -ForegroundColor White -BackgroundColor DarkGreen }
    if($found){exit 1}
}
function Cmd-List([string[]]$ArgsList) {
    Require-Config
    if (@($ArgsList | Where-Object { $_ -and $_ -ne '--details' }).Count -or $ArgsList.Count -gt 1) { throw 'usage: ghswitch list [--details]' }
    if ($ArgsList -notcontains '--details') {
        $accounts = @(Get-Accounts)
        $count = $accounts.Count
        Write-Host "Configured accounts: $count"
        Write-Host ''
        foreach ($a in $accounts) { Write-Host $a }
        Write-Host 'Use "ghswitch list --details" to display account identifiers and key paths.'
        return
    }
    foreach ($a in Get-Accounts) { Write-Host ('{0,-10} login={1} host={2} email={3} key={4}{5}' -f $a,(Get-Account $a 'login'),(Get-Account $a 'host'),(Get-FirstEmail $a),(Get-Account $a 'key'),$(if(Get-Account $a 'dir'){" dir=$(Get-Account $a 'dir')"}else{''})) }
}
function Cmd-SshSnippet([string[]]$ArgsList) {
    $append=$ArgsList -contains '--append'
    if (@($ArgsList | Where-Object { $_ -and $_ -ne '--append' }).Count) { throw 'usage: ghswitch ssh-snippet [--append]' }
    $block=Get-SshFailClosedBlock
    if (!$append) { Write-Output $block; return }
    $sshConfig=Write-SshFailClosedConfig $block
    Write-Host "SSH config updated: $sshConfig"
}
function Get-SshFailClosedBlock {
    $nullDev = Get-NullDevice
@"
# BEGIN ghswitch github.com
# Add to ~/.ssh/config. Bare github.com must never fall back to a default key.
# Verify with: ssh -G github.com
Host github.com
    IdentityFile $nullDev
    IdentitiesOnly yes
    IdentityAgent none
# END ghswitch github.com
"@
}
function Get-SshConfigPath {
    if ($env:GHSWITCH_SSH_CONFIG) { return Expand-Home $env:GHSWITCH_SSH_CONFIG }
    return Join-Path $HOME '.ssh/config'
}
function Write-SshFailClosedConfig([string]$Block) {
    $sshConfig=Get-SshConfigPath
    if (!$Block) { $Block=Get-SshFailClosedBlock }
    Set-SshManagedBlock $sshConfig 'github.com' $Block
    Add-SshWildcardExclusions $sshConfig @('github.com')
    return $sshConfig
}
function Test-BareSshFailClosed {
    $effective=Invoke-Ssh @('-G','github.com')
    $ids=@($effective | Where-Object {$_ -match '^identityfile '})
    $normal=@($ids | ForEach-Object { ($_ -split '\s+',2)[1] } | Where-Object { $_ -notmatch '(?i)^((none)|(nul)|(/dev/null))$' })
    $sentinel=@($ids | Where-Object { $_ -match '(?i)^identityfile\s+(none|nul|/dev/null)$' })
    return ($normal.Count -eq 0 -and $sentinel.Count -gt 0)
}
function Set-SshManagedBlock([string]$ConfigPath,[string]$Marker,[string]$Block) {
    $dir=Split-Path -Parent $ConfigPath
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    if (!(Test-Path -LiteralPath $ConfigPath)) { [IO.File]::WriteAllText($ConfigPath,'',(New-Object Text.UTF8Encoding($false))) }
    $text=[IO.File]::ReadAllText($ConfigPath)
    $escaped=[regex]::Escape($Marker)
    $pattern="(?ms)^# BEGIN ghswitch $escaped\r?\n.*?^# END ghswitch $escaped\r?\n?"
    $text=[regex]::Replace($text,$pattern,'')
    $hostPattern="(?ms)^Host[ \t]+$escaped[ \t]*\r?\n(?:.*?\r?\n)*?(?=^Host[ \t]|\z)"
    $text=[regex]::Replace($text,$hostPattern,'')
    $text=$text.TrimEnd()+"`r`n`r`n$Block`r`n"
    [IO.File]::WriteAllText($ConfigPath,$text,(New-Object Text.UTF8Encoding($false)))
}
function Add-SshWildcardExclusions([string]$ConfigPath,[string[]]$Hosts) {
    if (!(Test-Path -LiteralPath $ConfigPath)) { return }
    $lines=[IO.File]::ReadAllLines($ConfigPath)
    $output=New-Object System.Collections.Generic.List[string]
    $changed=$false
    $excludePatterns=@($Hosts | Where-Object { $_ } | ForEach-Object { "!$_" })
    foreach ($line in $lines) {
        $head=$line; $comment=''
        if ($line -match '^(?<head>.*?)(?<comment>\s+#.*)$') { $head=$Matches.head; $comment=$Matches.comment }
        $tokens=@($head.Trim() -split '\s+')
        if ($tokens.Count -ge 2 -and $tokens[0] -ieq 'Host' -and @($tokens | Select-Object -Skip 1) -contains '*') {
            $missing=@($excludePatterns | Where-Object { $tokens -notcontains $_ })
            if ($missing.Count) {
                $head=$head.TrimEnd() + ' ' + ($missing -join ' ')
                $line=$head+$comment
                $changed=$true
            }
        }
        $output.Add($line)
    }
    if ($changed) { [IO.File]::WriteAllLines($ConfigPath,$output,(New-Object Text.UTF8Encoding($false))) }
}
function Cmd-SetupSsh([string[]]$ArgsList) {
    Require-Config
    $force=$ArgsList -contains '--force'
    if (@($ArgsList | Where-Object { $_ -and $_ -ne '--force' }).Count) { throw 'usage: ghswitch setup-ssh [--force]' }
    $keygen=Get-SshKeygenExe
    if (!$keygen) { throw 'ssh-keygen was not found on PATH' }
    $sshConfig=if($env:GHSWITCH_SSH_CONFIG){Expand-Home $env:GHSWITCH_SSH_CONFIG}else{Join-Path $HOME '.ssh/config'}
    $dir=Split-Path -Parent $sshConfig
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-PrivateAcl $dir
    $publicKeys=@()
    $wildcardHosts=New-Object System.Collections.Generic.List[string]
    $wildcardHosts.Add('github.com')
    foreach ($a in Get-Accounts) {
        $hostName=Get-Account $a 'host'; if(!$hostName){$hostName="github-$a"}
        $configuredKey=Get-Account $a 'key'
        $key=if($configuredKey){Expand-Home $configuredKey}else{Expand-Home (Get-DefaultKey $a)}
        if(!$configuredKey){
            $configuredKey=Get-DefaultKey $a
            $key=Expand-Home $configuredKey
            Set-Cfg "account.$a.key" $configuredKey
        }
        $email=Get-FirstEmail $a
        $keyDir=Split-Path -Parent $key
        New-Item -ItemType Directory -Force -Path $keyDir | Out-Null
        Set-PrivateAcl $keyDir
        if ((Test-Path -LiteralPath $key) -and !$force) {
            Write-Host "Kept existing SSH key: $key"
        } else {
            if ($force) {
                Remove-Item -LiteralPath $key -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath "$key.pub" -Force -ErrorAction SilentlyContinue
            }
            $comment=if($email){$email}else{"ghswitch-$a"}
            & $keygen -q -t ed25519 -N '' -C $comment -f $key
            if ($LASTEXITCODE -ne 0) { throw "failed to generate SSH key for account '$a'" }
            Set-PrivateAcl $key
            Write-Host "Generated SSH key: $key"
        }
        Set-Cfg "account.$a.host" $hostName
        Set-Cfg "account.$a.key" $configuredKey
        $wildcardHosts.Add($hostName)
        $publicKeys += "$key.pub"
        $sshKey=$key.Replace('\','/')
        $block=@"
# BEGIN ghswitch $hostName
Host $hostName
    HostName github.com
    User git
    IdentityFile none
    IdentityFile $sshKey
    IdentitiesOnly yes
    IdentityAgent none
# END ghswitch $hostName
"@
        Set-SshManagedBlock $sshConfig $hostName $block
        $lastPublic="$key.pub"
    }
    $nullDev=Get-NullDevice
    $bare=@"
# BEGIN ghswitch github.com
Host github.com
    IdentityFile none
    IdentityFile $nullDev
    IdentitiesOnly yes
    IdentityAgent none
# END ghswitch github.com
"@
    Set-SshManagedBlock $sshConfig 'github.com' $bare
    Add-SshWildcardExclusions $sshConfig $wildcardHosts.ToArray()
    Set-PrivateAcl $sshConfig
    Write-Host "SSH config updated: $sshConfig"
    Write-Host 'Public keys are ready to add to GitHub:'
    foreach ($publicKey in $publicKeys) { Write-Host "  $publicKey" }
}
function Cmd-Hook([string[]]$ArgsList) {
    if (!$ArgsList -or !$ArgsList.Count) { throw 'usage: ghswitch hook <hook-name> [args...]' }
    $name=$ArgsList[0]
    if ($name -eq 'pre-commit') { try { Assert-PreCommit } catch { [Console]::Error.WriteLine("`nghswitch: BLOCKED - $_`n  One-off override: GHSWITCH_BYPASS=1`n"); exit 1 } }
    elseif ($name -eq 'pre-push') {
        $fileIndex=[Array]::IndexOf($ArgsList,'--stdin-file')
        $inputText=''
        if($fileIndex -ge 0 -and $fileIndex+1 -lt $ArgsList.Count){$inputText=[IO.File]::ReadAllText($ArgsList[$fileIndex+1])}
        try { if($ArgsList.Count -ge 3){Assert-PrePush $inputText $ArgsList[1] $ArgsList[2]} } catch { [Console]::Error.WriteLine("`nghswitch: BLOCKED - $_`n  One-off override: GHSWITCH_BYPASS=1`n"); exit 1 }
    }
}
function Show-Help {
@"
ghswitch $script:Version - keep GitHub accounts apart (Windows / macOS / Linux)
Prerequisites: git (required), gh (recommended)

Setup:
  ghswitch init
  ghswitch install [--force]
  ghswitch ssh-snippet [--append]
  ghswitch setup-ssh [--force]
  ghswitch doctor [--fix]
  ghswitch verify

Daily:
  ghswitch use <account> [--force]
  ghswitch clone <account> <owner/repo|url> [dir]
  ghswitch status
  Invoke-Expression (& ghswitch.ps1 env <account>)
  Invoke-Expression (& ghswitch.ps1 env --off)

Other:
  ghswitch audit
  ghswitch list [--details]
  ghswitch uninstall

Bypass: `$env:GHSWITCH_BYPASS='1'; git push
Config: $script:Config
"@
}
try {
    switch ($Command.ToLowerInvariant()) {
        'init' { Cmd-Init }
        'install' { Cmd-Install $Arguments }
        'uninstall' { Cmd-Uninstall }
        {$_ -in 'use','switch'} { Cmd-Use $Arguments }
        'env' { Cmd-Env $Arguments }
        'clone' { Cmd-Clone $Arguments }
        {$_ -in 'status','st'} { Cmd-Status }
        'doctor' { Cmd-Doctor $Arguments }
        'verify' { Cmd-Verify }
        'audit' { Cmd-Audit }
        {$_ -in 'list','ls'} { Cmd-List $Arguments }
        'ssh-snippet' { Cmd-SshSnippet $Arguments }
        {$_ -in 'setup-ssh','ssh-setup'} { Cmd-SetupSsh $Arguments }
        'hook' { Cmd-Hook $Arguments }
        {$_ -in 'version','--version','-v'} { Write-Host "ghswitch $script:Version"; $global:LASTEXITCODE = 0 }
        default { Show-Help }
    }
    if ($null -eq $global:LASTEXITCODE -or $global:LASTEXITCODE -eq 0) { exit 0 }
} catch { [Console]::Error.WriteLine("ghswitch: $($_.Exception.Message)"); exit 1 }