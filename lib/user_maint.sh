#!/usr/bin/env bash

# user_maint.sh – Fixed entry point for per-user maintenance (executed via run_as_user).
# Receives all configuration via positional arguments; refuses to execute as root (UID 0).

set -uo pipefail

if [[ "$EUID" -eq 0 ]]; then
    echo "Error: user_maint.sh must not be executed as root (UID 0)." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for _um_mod in common.sh browser_cache.sh thumbnail.sh dev_clean.sh gpu_cache.sh system_extra.sh; do
    # shellcheck disable=SC1090
    source "$SCRIPT_DIR/$_um_mod" || {
        echo "Error: failed to load module '$SCRIPT_DIR/$_um_mod'." >&2
        exit 1
    }
done

TARGET_HOME=""
DRY_RUN=false
SKIP_DEV=false
SKIP_GPU=false
SKIP_TRASH=false
SKIP_FLATPAK=false
UPDATE_TOOLS=false
DOCKER_PRUNE=false
PODMAN_PRUNE=false
PODMAN_PRUNE_CONTAINERS=false
VACUUM_AGENT_DBS=false
CLEAN_BROKEN_LINKS=false
UCM_ESTIMATE_SKIPPED=false
TRASH_MAX_AGE=7
USER_LANG="${LANG:-en_US.UTF-8}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --home)
            [[ $# -ge 2 && -n "$2" ]] || { echo "Missing value for --home" >&2; exit 1; }
            TARGET_HOME="$2"; shift 2;;
        --lang)
            [[ $# -ge 2 && -n "$2" ]] || { echo "Missing value for --lang" >&2; exit 1; }
            USER_LANG="$2"; shift 2;;
        --dry-run) DRY_RUN=true; shift;;
        --skip-dev) SKIP_DEV=true; shift;;
        --skip-gpu) SKIP_GPU=true; shift;;
        --skip-trash) SKIP_TRASH=true; shift;;
        --skip-flatpak) SKIP_FLATPAK=true; shift;;
        --update-tools) UPDATE_TOOLS=true; shift;;
        --docker-prune) DOCKER_PRUNE=true; shift;;
        --podman-prune) PODMAN_PRUNE=true; shift;;
        --podman-prune-containers) PODMAN_PRUNE_CONTAINERS=true; shift;;
        --vacuum-agent-dbs) VACUUM_AGENT_DBS=true; shift;;
        --clean-broken-links) CLEAN_BROKEN_LINKS=true; shift;;
        --estimate-skipped) UCM_ESTIMATE_SKIPPED=true; shift;;
        --trash-max-age)
            if [[ $# -lt 2 ]] || ! validate_nonneg_int "$2" 36500; then
                echo "Invalid --trash-max-age value" >&2
                exit 1
            fi
            TRASH_MAX_AGE="$2"; shift 2;;
        *) echo "Unknown user_maint option: $1" >&2; exit 1;;
    esac
done

if [[ -z "$TARGET_HOME" || "$TARGET_HOME" == "/" || ! -d "$TARGET_HOME" || -L "$TARGET_HOME" ]]; then
    echo "Error: invalid user home directory '$TARGET_HOME'." >&2
    exit 1
fi

export HOME="$TARGET_HOME"
export LANG="$USER_LANG"
export DRY_RUN DOCKER_PRUNE PODMAN_PRUNE PODMAN_PRUNE_CONTAINERS VACUUM_AGENT_DBS CLEAN_BROKEN_LINKS UCM_ESTIMATE_SKIPPED TRASH_MAX_AGE

set_locale_messages

failures=0
dev_partial=false

# Optional tool & skill updates (explicit opt-in via --update-tools)
if [[ "$UPDATE_TOOLS" == true ]]; then
    if command -v npm &>/dev/null; then
        if [[ "$DRY_RUN" == true ]]; then
            echo "${MSG[npm]}"
            run_cmd npm update -g
        else
            npm_p="$(npm config get prefix 2>/dev/null || echo '/usr')"
            if [[ -w "$npm_p" || -w "$npm_p/lib" ]]; then
                echo "${MSG[npm]}"
                run_cmd npm update -g || ((failures++))
            fi
        fi
    fi

    if command -v uv &>/dev/null; then
        echo "${MSG[uv]}"
        run_cmd uv self update || ((failures++))
        run_cmd uv tool upgrade --all || ((failures++))
    fi

    if command -v git &>/dev/null && is_safe_dir_under "$TARGET_HOME" "$TARGET_HOME/.codex/skills"; then
        for skill_repo in "$TARGET_HOME/.codex/skills"/*; do
            if is_safe_dir_under "$TARGET_HOME" "$skill_repo" && [[ -d "$skill_repo/.git" ]]; then
                run_cmd git -C "$skill_repo" pull --ff-only -q || ((failures++))
            fi
        done
    fi
fi

# Developer Caches
if [[ "$SKIP_DEV" != true ]]; then
    clean_dev_cache "$TARGET_HOME" || dev_partial=true
fi

# Browser Caches (skips families with running browser processes)
clean_browser_cache "$TARGET_HOME" || ((failures++))

# GPU Shader Caches
if [[ "$SKIP_GPU" != true ]]; then
    clean_gpu_cache "$TARGET_HOME" || ((failures++))
fi

# Flatpak User Maintenance & App Caches (respects --skip-flatpak and skips running apps)
if [[ "$SKIP_FLATPAK" != true ]]; then
    flatpak_user_maintenance || ((failures++))
    clean_flatpak_user_cache "$TARGET_HOME" || ((failures++))
fi

# Thumbnail Cache
clean_thumbnail "$TARGET_HOME" || ((failures++))

# User Trash (retains items based on .trashinfo DeletionDate)
if [[ "$SKIP_TRASH" != true ]]; then
    clean_user_trash "$TARGET_HOME" "$TRASH_MAX_AGE" || ((failures++))
fi

if (( failures > 0 )); then
    exit 1
fi
[[ "$dev_partial" == false ]] || exit 3
exit 0
