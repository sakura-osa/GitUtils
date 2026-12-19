<#
.SYNOPSIS
Discover and replace installed Bash/PowerShell project scripts with timestamped backups.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$GhswitchOnly,
    [switch]$GitwhoOnly,
    [switch]$Force,
    [switch]$Yes,
    [switch]$TargetDirOnly,
    [string[]]$TargetDir
)

$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ghswitchSource = Join-Path $projectDir 'ghswitch\win\ghswitch.ps1'
$ghswitchCmdSource = Join-Path $projectDir 'ghswitch\win\ghswitch.cmd'
$gitwhoSource = Join-Path $projectDir 'gitwho\gitwho.ps1'
$versionSource = Join-Path $projectDir 'VERSION'

foreach ($source in @($ghswitchSource, $ghswitchCmdSource, $gitwhoSource, $versionSource)) {
    if (!(Test-Path -LiteralPath $source -PathType Leaf)) {
        throw "Missing project source: $source"
    }
}
$sourceVersion = (Get-Content -LiteralPath $versionSource -TotalCount 1).Trim()
if ($sourceVersion -notmatch '^[0-9A-Za-z._+-]+$') { throw "Invalid VERSION value: $sourceVersion" }
$sourceRevision = 'unknown'
$gitCommand = Get-Command git -ErrorAction SilentlyContinue
if ($gitCommand) {
    $revision = (& $gitCommand.Source -C $projectDir rev-parse --short HEAD 2>$null | Out-String).Trim()
    if ($LASTEXITCODE -eq 0 -and $revision) { $sourceRevision = $revision }
}

$deployGhswitch = -not $GitwhoOnly
$deployGitwho = -not $GhswitchOnly
if ($TargetDirOnly -and !$TargetDir) { throw '-TargetDirOnly requires at least one -TargetDir.' }
$timestamp = '{0}-{1}' -f (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssfffZ'), $PID
$runRoot = Join-Path $HOME ".local\share\git-utils\deploy-history\$timestamp"
$backupRoot = Join-Path $runRoot 'backups'
$manifest = Join-Path $runRoot 'manifest.tsv'
$ghswitchTargets = New-Object System.Collections.Generic.List[string]
$gitwhoTargets = New-Object System.Collections.Generic.List[string]
$versionTargets = New-Object System.Collections.Generic.List[string]
$changes = 0
$backups = 0

function Add-UniqueTarget([System.Collections.Generic.List[string]]$List, [string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    try {
        $resolved = [IO.Path]::GetFullPath($Path)
    } catch {
        $resolved = $Path
    }
    if ($List -notcontains $resolved) { $List.Add($resolved) }
}

function Discover-Directory([string]$Directory) {
    if ([string]::IsNullOrWhiteSpace($Directory) -or !(Test-Path -LiteralPath $Directory -PathType Container)) { return }
    if ($deployGhswitch) {
        foreach ($name in @('ghswitch.ps1', 'ghswitch.cmd')) {
            $candidate = Join-Path $Directory $name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { Add-UniqueTarget $ghswitchTargets $candidate }
        }
    }
    if ($deployGitwho) {
        foreach ($name in @('gitwho.ps1', 'gitwho')) {
            $candidate = Join-Path $Directory $name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { Add-UniqueTarget $gitwhoTargets $candidate }
        }
    }
}

if (!$TargetDirOnly) {
    if ($deployGhswitch) {
        foreach ($name in @('ghswitch', 'ghswitch.ps1', 'ghswitch.cmd')) {
            $command = Get-Command $name -ErrorAction SilentlyContinue
            if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
                if ($command.Source -match '\.ps1$|\.cmd$') { Add-UniqueTarget $ghswitchTargets $command.Source }
            }
        }
    }
    if ($deployGitwho) {
        foreach ($name in @('gitwho.ps1')) {
            $command = Get-Command $name -ErrorAction SilentlyContinue
            if ($command -and $command.Source -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) {
                Add-UniqueTarget $gitwhoTargets $command.Source
            }
        }
    }

    foreach ($directory in ($env:PATH -split ';')) { Discover-Directory $directory }
    foreach ($directory in @((Join-Path $HOME 'bin'), (Join-Path $HOME 'bin\ghswitch'), (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'))) {
        Discover-Directory $directory
    }

    # Discover profile/source references for gitwho.ps1 and direct ghswitch.ps1 references.
    foreach ($profile in @($PROFILE, $PROFILE.AllUsersAllHosts, $PROFILE.AllUsersCurrentHost, $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost) | Select-Object -Unique) {
        if ($profile -and (Test-Path -LiteralPath $profile -PathType Leaf)) {
            foreach ($line in Get-Content -LiteralPath $profile) {
                foreach ($match in [regex]::Matches($line, '(?<path>[A-Za-z]:\\[^''"\r\n]+?(?:gitwho\.ps1|ghswitch\.ps1|ghswitch\.cmd))')) {
                    $candidate = [Environment]::ExpandEnvironmentVariables($match.Groups['path'].Value.Trim())
                    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                        if ($candidate -match 'gitwho\.ps1$') { Add-UniqueTarget $gitwhoTargets $candidate }
                        else { Add-UniqueTarget $ghswitchTargets $candidate }
                    }
                }
            }
        }
    }
}
foreach ($directory in $TargetDir) { Discover-Directory $directory }

if (!$TargetDirOnly -and $deployGhswitch -and $ghswitchTargets.Count -eq 0) {
    Add-UniqueTarget $ghswitchTargets (Join-Path $HOME 'bin\ghswitch\ghswitch.ps1')
}
if (!$TargetDirOnly -and $deployGitwho -and $gitwhoTargets.Count -eq 0) {
    Add-UniqueTarget $gitwhoTargets (Join-Path $HOME 'bin\gitwho\gitwho.ps1')
}

foreach ($target in @($ghswitchTargets) + @($gitwhoTargets)) {
    $targetFull = [IO.Path]::GetFullPath($target)
    if (!$targetFull.StartsWith($projectDir.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        Add-UniqueTarget $versionTargets (Join-Path (Split-Path -Parent $target) 'VERSION')
    }
}

Write-Host 'Discovering current installations'
Write-Host "  project version: $sourceVersion"
Write-Host "  ghswitch: $($ghswitchTargets -join ', ')"
Write-Host "  gitwho:   $($gitwhoTargets -join ', ')"
foreach ($target in $versionTargets) {
    $currentVersion = if (Test-Path -LiteralPath $target -PathType Leaf) { (Get-Content -LiteralPath $target -TotalCount 1).Trim() } else { 'unknown' }
    Write-Host "  installed version in $(Split-Path -Parent $target): $currentVersion"
}

if (!$DryRun -and !$Yes) {
    if (![Environment]::UserInteractive) {
        throw 'Refusing to modify files in non-interactive mode; re-run with -Yes.'
    }
    Write-Host ''
    Write-Host 'This will backup and replace the installations listed above.'
    $reply = Read-Host 'Proceed with backup and replacement? [y/N]'
    if ($reply -notmatch '^(?i:y|yes)$') {
        Write-Host 'Deployment cancelled.'
        return
    }
}

function Deploy-One([string]$Kind, [string]$Source, [string]$Target) {
    $targetFull = [IO.Path]::GetFullPath($Target)
    $sourceFull = [IO.Path]::GetFullPath($Source)
    if ($targetFull -ieq $sourceFull) {
        Write-Host "SKIP  $Kind source is already the target: $Target" -ForegroundColor Yellow
        if (!$DryRun) { Add-ManifestEvent $Kind $Source $Target 'unknown' '' '' (Get-FileHash -LiteralPath $targetFull -Algorithm SHA256).Hash 'SKIP_SOURCE' }
        return
    }

    $targetExists = Test-Path -LiteralPath $targetFull -PathType Leaf
    $sourceHash = (Get-FileHash -LiteralPath $sourceFull -Algorithm SHA256).Hash
    $previousVersionFile = Join-Path (Split-Path -Parent $targetFull) 'VERSION'
    $previousVersion = if (Test-Path -LiteralPath $previousVersionFile -PathType Leaf) { (Get-Content -LiteralPath $previousVersionFile -TotalCount 1).Trim() } else { 'unknown' }
    $previousHash = if ($targetExists) { (Get-FileHash -LiteralPath $targetFull -Algorithm SHA256).Hash } else { '' }
    if ($targetExists -and !$Force -and ((Get-FileHash -LiteralPath $targetFull -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $sourceFull -Algorithm SHA256).Hash)) {
        Write-Host "OK    $Kind already current (version $previousVersion, sha256 $previousHash): $Target" -ForegroundColor Green
        if (!$DryRun) { Add-ManifestEvent $Kind $Source $Target $previousVersion $previousHash '' $previousHash 'CURRENT' }
        return
    }

    $prefix = if ($DryRun) { 'PLAN' } else { 'DEPLOY' }
    Write-Host "$prefix $Kind version $sourceVersion -> $Target (installed version $previousVersion)"
    if ($DryRun) { return }

    $targetDirectory = Split-Path -Parent $targetFull
    New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null
    $backup = $null
    if ($targetExists) {
        $safeName = ($targetFull -replace '[:/\\]', '_')
        $backup = Join-Path $backupRoot $safeName
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backup) | Out-Null
        Copy-Item -LiteralPath $targetFull -Destination $backup -Force
        Write-Host "BACKUP $Target -> $backup"
        $script:backups++
    }

    $temp = Join-Path $targetDirectory ([IO.Path]::GetRandomFileName())
    Copy-Item -LiteralPath $sourceFull -Destination $temp -Force
    try {
        Move-Item -LiteralPath $temp -Destination $targetFull -Force
    } catch {
        if ($backup -and (Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $backup -Destination $targetFull -Force }
        throw "Deployment failed for $Target`: $_"
    }

    $hash = (Get-FileHash -LiteralPath $targetFull -Algorithm SHA256).Hash
    if ($hash -ne $sourceHash) {
        if ($backup -and (Test-Path -LiteralPath $backup)) { Copy-Item -LiteralPath $backup -Destination $targetFull -Force }
        Add-ManifestEvent $Kind $Source $Target $previousVersion $previousHash $backup '' 'FAILED_RESTORED'
        throw "Verification failed for $Target"
    }
    Write-Host "VERIFY $Kind version $sourceVersion`: $hash $Target" -ForegroundColor Green
    Add-ManifestEvent $Kind $Source $Target $previousVersion $previousHash $backup $hash 'DEPLOYED'
    $script:changes++
}

function Add-ManifestEvent([string]$Kind, [string]$Source, [string]$Target, [string]$PreviousVersion, [string]$PreviousHash, [string]$Backup, [string]$DeployedHash, [string]$Status) {
    $row = @(
        (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'),
        $Kind,
        $sourceVersion,
        $Source,
        $Target,
        $PreviousVersion,
        $PreviousHash,
        $Backup,
        $DeployedHash,
        $Status
    ) -join "`t"
    Add-Content -LiteralPath $manifest -Value $row
}

if (!$DryRun) {
    New-Item -ItemType Directory -Force -Path $runRoot | Out-Null
    @(
        "started_utc`t$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))",
        "project_version`t$sourceVersion",
        "source_revision`t$sourceRevision",
        "project_dir`t$projectDir",
        "user`t$env:USERNAME",
        "hostname`t$env:COMPUTERNAME",
        "event_utc`tKind`tsource_version`tsource`ttarget`tprevious_version`tprevious_sha256`tbackup`tdeployed_sha256`tstatus"
    ) | Set-Content -LiteralPath $manifest
}

$failed = $false
foreach ($target in $ghswitchTargets) {
    if ($target -like '*.cmd') { Deploy-One 'ghswitch.cmd' $ghswitchCmdSource $target }
    else { Deploy-One 'ghswitch.ps1' $ghswitchSource $target }
}
foreach ($target in $gitwhoTargets) {
    Deploy-One 'gitwho.ps1' $gitwhoSource $target
}
foreach ($target in $versionTargets) {
    Deploy-One 'VERSION' $versionSource $target
}

if (!$DryRun) {
    Write-Host "Deployment $timestamp`: version $sourceVersion ($sourceRevision), changed $changes file(s), backed up $backups file(s)."
    Write-Host "Manifest: $manifest"
    if ($backups -gt 0) { Write-Host "Backups: $backupRoot" }
}
