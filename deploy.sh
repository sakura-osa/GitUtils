#!/usr/bin/env bash
#
# Deploy project scripts over existing installations, with timestamped backups.
#
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./deploy.sh [options]

Options:
  --dry-run          Show discovered targets and backups without changing anything
  --yes              Confirm replacement without prompting
  --ghswitch-only    Deploy only ghswitch
  --gitwho-only      Deploy only gitwho
  --target-dir DIR   Add DIR as an extra deployment target directory
  --target-dir-only  Discover only in directories supplied with --target-dir
  --force           Replace matching copies even if they already contain the project version
  -h, --help         Show this help
EOF
}

DRY_RUN=0
DEPLOY_GHSWITCH=1
DEPLOY_GITWHO=1
FORCE=0
YES=0
TARGET_DIR_ONLY=0
EXTRA_DIRS=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --ghswitch-only) DEPLOY_GITWHO=0 ;;
    --gitwho-only) DEPLOY_GHSWITCH=0 ;;
    --force) FORCE=1 ;;
    --yes) YES=1 ;;
    --target-dir-only) TARGET_DIR_ONLY=1 ;;
    --target-dir)
      [ "$#" -ge 2 ] || { echo "deploy.sh: --target-dir requires a directory" >&2; exit 2; }
      EXTRA_DIRS="$EXTRA_DIRS
$2"
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "deploy.sh: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$TARGET_DIR_ONLY" -eq 1 ] && [ -z "$EXTRA_DIRS" ]; then
  echo "deploy.sh: --target-dir-only requires at least one --target-dir" >&2
  exit 2
fi

DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GHSWITCH_SOURCE="$DIR/ghswitch/bash/ghswitch"
GITWHO_SOURCE="$DIR/gitwho/gitwho.sh"
VERSION_SOURCE="$DIR/VERSION"

for source in "$GHSWITCH_SOURCE" "$GITWHO_SOURCE" "$VERSION_SOURCE"; do
  [ -f "$source" ] || { echo "deploy.sh: missing project source: $source" >&2; exit 1; }
done

IFS= read -r SOURCE_VERSION < "$VERSION_SOURCE" || true
case "$SOURCE_VERSION" in
  ''|*[!0-9A-Za-z._+-]*) echo "deploy.sh: invalid VERSION value: $SOURCE_VERSION" >&2; exit 1 ;;
esac
SOURCE_REVISION="$(git -C "$DIR" rev-parse --short HEAD 2>/dev/null || printf 'unknown')"

timestamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
RUN_ROOT="$HOME/.local/share/git-utils/deploy-history/$timestamp"
BACKUP_ROOT="$RUN_ROOT/backups"
MANIFEST="$RUN_ROOT/manifest.tsv"
CHANGES=0
BACKUPS=0

canonical() {
  if [ -d "$1" ]; then (cd "$1" 2>/dev/null && pwd -P); elif [ -e "$1" ]; then
    dir="$(dirname "$1")"; base="$(basename "$1")"; printf '%s/%s\n' "$(cd -P "$dir" 2>/dev/null && pwd -P)" "$base"
  else
    printf '%s\n' "$1"
  fi
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else cksum "$1" | awk '{print $1}'
  fi
}

same_file() {
  if cmp -s "$1" "$2" 2>/dev/null; then return 0; fi
  [ "$(sha256_file "$1")" = "$(sha256_file "$2")" ]
}

declare -a GHSWITCH_TARGETS=()
declare -a GITWHO_TARGETS=()
declare -a VERSION_TARGETS=()

add_unique() {
  local target="$1" list_name="$2" item
  target="$(canonical "$target")"
  case "$list_name" in
    GHSWITCH_TARGETS)
      for item in "${GHSWITCH_TARGETS[@]:-}"; do [ "$item" = "$target" ] && return 0; done
      GHSWITCH_TARGETS+=("$target")
      ;;
    GITWHO_TARGETS)
      for item in "${GITWHO_TARGETS[@]:-}"; do [ "$item" = "$target" ] && return 0; done
      GITWHO_TARGETS+=("$target")
      ;;
    VERSION_TARGETS)
      for item in "${VERSION_TARGETS[@]:-}"; do [ "$item" = "$target" ] && return 0; done
      VERSION_TARGETS+=("$target")
      ;;
    *) echo "deploy.sh: internal error: unknown target list $list_name" >&2; return 2 ;;
  esac
  return 0
}

discover_directory() {
  local dir="$1"
  [ -n "$dir" ] && [ -d "$dir" ] || return 0
  if [ "$DEPLOY_GHSWITCH" -eq 1 ] && [ -f "$dir/ghswitch" ]; then add_unique "$dir/ghswitch" GHSWITCH_TARGETS; fi
  if [ "$DEPLOY_GITWHO" -eq 1 ]; then
    [ -f "$dir/gitwho.sh" ] && add_unique "$dir/gitwho.sh" GITWHO_TARGETS
  fi
  return 0
}

while IFS= read -r dir; do
  [ -n "$dir" ] && discover_directory "$dir"
done <<< "$EXTRA_DIRS"

if [ "$TARGET_DIR_ONLY" -eq 0 ]; then
  if [ "$DEPLOY_GHSWITCH" -eq 1 ]; then
    found="$(command -v ghswitch 2>/dev/null || true)"
    [ -n "$found" ] && [ -f "$found" ] && add_unique "$found" GHSWITCH_TARGETS
  fi
  if [ "$DEPLOY_GITWHO" -eq 1 ]; then
    found="$(command -v gitwho.sh 2>/dev/null || true)"
    [ -n "$found" ] && [ -f "$found" ] && add_unique "$found" GITWHO_TARGETS
  fi

  IFS=':' read -ra path_dirs <<< "${PATH:-}"
  for dir in "${path_dirs[@]}"; do discover_directory "$dir"; done
  for dir in "$HOME/bin" "$HOME/.local/bin" "/usr/local/bin"; do discover_directory "$dir"; done

  # Discover sourced gitwho.sh paths in common shell startup/profile files.
  for profile in "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc" "$HOME/.profile"; do
    [ -f "$profile" ] || continue
    while IFS= read -r path; do
      path="${path//\$HOME/$HOME}"
      path="${path#source }"
      path="${path#. }"
      path="${path%\"}"
      path="${path#\"}"
      path="${path%\'}"
      path="${path#\'}"
      [ -n "$path" ] || continue
      case "$path" in "~/"*) path="$HOME/${path#~/}" ;; esac
      [ -f "$path" ] && add_unique "$path" GITWHO_TARGETS
    done < <(grep -E 'gitwho\.sh' "$profile" 2>/dev/null |
      awk '{ for (i=1;i<=NF;i++) if ($i ~ /gitwho\.sh/) print $i }' |
      sed 's/[;#).]*$//' || true)
  done
fi

target_version() {
  local version_file="$(dirname "$1")/VERSION" version=""
  if [ -r "$version_file" ]; then IFS= read -r version < "$version_file" || true; fi
  printf '%s' "${version:-unknown}"
}

record_event() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$SOURCE_VERSION" "$2" "$3" "$4" "$5" "$6" "$7" "$8" >> "$MANIFEST"
}

deploy_one() {
  local kind="$1" source="$2" target="$3" target_dir backup temp
  [ -n "$target" ] || return 0
  target_dir="$(dirname "$target")"
  if [ "$target" = "$(canonical "$source")" ]; then
    echo "SKIP  $kind source is already the target: $target"
    [ "$DRY_RUN" -eq 1 ] || record_event "$kind" "$source" "$target" "$(target_version "$target")" "$(sha256_file "$target")" "" "$(sha256_file "$target")" "SKIP_SOURCE"
    return 0
  fi
  if [ -f "$target" ] && same_file "$target" "$source" && [ "$FORCE" -eq 0 ]; then
    echo "OK    $kind already current (version $(target_version "$target"), sha256 $(sha256_file "$target")): $target"
    [ "$DRY_RUN" -eq 1 ] || record_event "$kind" "$source" "$target" "$(target_version "$target")" "$(sha256_file "$target")" "" "$(sha256_file "$target")" "CURRENT"
    return 0
  fi
  echo "$([ "$DRY_RUN" -eq 1 ] && echo 'PLAN' || echo 'DEPLOY') $kind version $SOURCE_VERSION -> $target (installed version $(target_version "$target"))"
  [ "$DRY_RUN" -eq 1 ] && return 0

  mkdir -p "$target_dir"
  backup="$BACKUP_ROOT/$(echo "$target" | tr '/:' '__')"
  local previous_version="$(target_version "$target")" previous_hash=""
  [ -f "$target" ] && previous_hash="$(sha256_file "$target")"
  if [ -f "$target" ]; then
    mkdir -p "$(dirname "$backup")"
    cp -p "$target" "$backup"
    echo "BACKUP $target -> $backup"
    BACKUPS=$((BACKUPS + 1))
  fi

  temp="$(mktemp "$target_dir/.git-utils-deploy.XXXXXX")"
  cp "$source" "$temp"
  chmod --reference="$source" "$temp" 2>/dev/null || chmod 755 "$temp"
  mv -f "$temp" "$target"

  if same_file "$target" "$source"; then
    local deployed_hash="$(sha256_file "$target")"
    echo "VERIFY $kind version $SOURCE_VERSION: $deployed_hash $target"
    record_event "$kind" "$source" "$target" "$previous_version" "$previous_hash" "$backup" "$deployed_hash" "DEPLOYED"
  else
    echo "deploy.sh: verification failed: $target" >&2
    if [ -f "$backup" ]; then cp -p "$backup" "$target"; fi
    record_event "$kind" "$source" "$target" "$previous_version" "$previous_hash" "$backup" "" "FAILED_RESTORED"
    return 1
  fi
  CHANGES=$((CHANGES + 1))
}

# Add defaults only when discovery found no target for a script.
if [ "$TARGET_DIR_ONLY" -eq 0 ] && [ "$DEPLOY_GHSWITCH" -eq 1 ] && [ "${#GHSWITCH_TARGETS[@]}" -eq 0 ]; then
  if [ -d "$HOME/bin" ]; then add_unique "$HOME/bin/ghswitch" GHSWITCH_TARGETS
  else add_unique "$HOME/.local/bin/ghswitch" GHSWITCH_TARGETS
  fi
fi
if [ "$TARGET_DIR_ONLY" -eq 0 ] && [ "$DEPLOY_GITWHO" -eq 1 ] && [ "${#GITWHO_TARGETS[@]}" -eq 0 ]; then
  if [ -d "$HOME/bin" ]; then add_unique "$HOME/bin/gitwho.sh" GITWHO_TARGETS
  else add_unique "$HOME/.local/bin/gitwho.sh" GITWHO_TARGETS
  fi
fi

for target in "${GHSWITCH_TARGETS[@]:-}" "${GITWHO_TARGETS[@]:-}"; do
  case "$target" in "$DIR"|"$DIR"/*) continue ;; esac
  [ -n "$target" ] && add_unique "$(dirname "$target")/VERSION" VERSION_TARGETS
done

printf 'Discovering current installations\n'
printf '  project version: %s\n' "$SOURCE_VERSION"
printf '  ghswitch: %s\n' "${GHSWITCH_TARGETS[*]:-(none)}"
printf '  gitwho:   %s\n' "${GITWHO_TARGETS[*]:-(none)}"
for target in "${VERSION_TARGETS[@]:-}"; do
  printf '  installed version in %s: %s\n' "$(dirname "$target")" "$(target_version "$target")"
done

if [ "$DRY_RUN" -eq 0 ] && [ "$YES" -eq 0 ]; then
  if [ ! -t 0 ]; then
    echo "deploy.sh: refusing to modify files in non-interactive mode; re-run with --yes" >&2
    exit 2
  fi
  printf '\nThis will backup and replace the installations listed above.\n'
  read -r -p 'Proceed with backup and replacement? [y/N] ' reply
  case "$reply" in
    y|Y|yes|YES) ;;
    *) echo 'Deployment cancelled.'; exit 0 ;;
  esac
fi

if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p "$RUN_ROOT"
  {
    printf 'started_utc\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'project_version\t%s\n' "$SOURCE_VERSION"
    printf 'source_revision\t%s\n' "$SOURCE_REVISION"
    printf 'project_dir\t%s\n' "$DIR"
    printf 'user\t%s\n' "${USER:-unknown}"
    printf 'hostname\t%s\n' "$(hostname)"
    printf 'event_utc\tkind\tsource_version\tsource\ttarget\tprevious_version\tprevious_sha256\tbackup\tdeployed_sha256\tstatus\n'
  } > "$MANIFEST"
fi

failed=0
for target in "${GHSWITCH_TARGETS[@]:-}"; do deploy_one ghswitch "$GHSWITCH_SOURCE" "$target" || failed=1; done
for target in "${GITWHO_TARGETS[@]:-}"; do deploy_one gitwho "$GITWHO_SOURCE" "$target" || failed=1; done
for target in "${VERSION_TARGETS[@]:-}"; do deploy_one VERSION "$VERSION_SOURCE" "$target" || failed=1; done

if [ "$DRY_RUN" -eq 0 ]; then
  printf 'Deployment %s: version %s (%s), changed %d file(s), backed up %d file(s).\n' "$timestamp" "$SOURCE_VERSION" "$SOURCE_REVISION" "$CHANGES" "$BACKUPS"
  printf 'Manifest: %s\n' "$MANIFEST"
  [ "$BACKUPS" -gt 0 ] && printf 'Backups: %s\n' "$BACKUP_ROOT"
fi

exit "$failed"
