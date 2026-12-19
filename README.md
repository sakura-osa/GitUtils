# Git Utilities

This repository contains:

- Bash and PowerShell implementations of `ghswitch`
- Bash and PowerShell implementations of `gitwho`
- Cross-platform deployment scripts for replacing existing installations safely

The root [`VERSION`](./VERSION) file is the canonical release version. Deploy
copies it beside each installed utility so version commands also work after
deployment.

```sh
ghswitch version
source /path/to/gitwho.sh && gitwho --version
```

PowerShell supports `ghswitch version` and `gitwho --version` as well.

## Deploy from Bash or macOS/Linux

```sh
./deploy.sh --dry-run
./deploy.sh
```

Real deployments prompt for confirmation. Use `--yes` only for unattended,
previously reviewed runs:

```sh
./deploy.sh --yes
```

Useful options:

```sh
./deploy.sh --ghswitch-only
./deploy.sh --gitwho-only
./deploy.sh --target-dir /custom/bin
./deploy.sh --target-dir-only --target-dir /tmp/git-utils-test
./deploy.sh --force
```

The Bash deployer discovers:

- `ghswitch` from `PATH`
- Existing `ghswitch` copies under `PATH`, `~/bin`, `~/.local/bin`, and `/usr/local/bin`
- Existing `gitwho.sh` copies in executable/search directories and shell startup files
- Extra directories supplied with `--target-dir`

If no existing installation is found, it uses `~/bin` or `~/.local/bin` as a default.

## Deploy from Windows PowerShell

```powershell
.\deploy.ps1 -DryRun
.\deploy.ps1
```

Real deployments prompt for confirmation. Use `-Yes` only for unattended,
previously reviewed runs:

```powershell
.\deploy.ps1 -Yes
```

Useful options:

```powershell
.\deploy.ps1 -GhswitchOnly
.\deploy.ps1 -GitwhoOnly
.\deploy.ps1 -TargetDir C:\Tools\GitUtils -Force
.\deploy.ps1 -TargetDirOnly -TargetDir C:\Temp\GitUtils
```

The Windows deployer discovers:

- `ghswitch.ps1`, `ghswitch.cmd`, and `gitwho.ps1` in `PATH`
- Existing copies under the user `bin` and Windows Apps directories
- References in PowerShell profile files
- Extra directories supplied with `-TargetDir`

If no existing installation is found, it uses:

- `$HOME\bin\ghswitch\` for `ghswitch.ps1` and `ghswitch.cmd`
- `$HOME\bin\gitwho\` for `gitwho.ps1`

## Safety and deployment behavior

- `--dry-run` / `-DryRun` reports targets without modifying files.
- Real deployments require an interactive confirmation or explicit `--yes` / `-Yes`.
- `--target-dir-only` / `-TargetDirOnly` confines discovery to explicitly listed directories, useful for staging and testing.
- Existing files are backed up under `~/.local/share/git-utils/deploy-history/<run id>/backups/`.
- Each successful run writes a TSV manifest under `~/.local/share/git-utils/deploy-history/<run id>/manifest.tsv`, recording version, source/target paths, previous/deployed SHA-256, backup path, and status.
- Files are copied through an adjacent temporary file and moved into place.
- Every deployment is verified with SHA-256 before reporting success.
- A failed verification restores the backup.
- Matching existing files are skipped unless `--force` / `-Force` is supplied.
- The scripts never replace their own project source files.
- Installed hooks are not re-run or modified; run `ghswitch install` separately when hook configuration or account settings need updating.
- Deployment paths should be writable. On Unix, system directories may require elevated permissions; on Windows, paths in protected system directories may require an elevated shell.
