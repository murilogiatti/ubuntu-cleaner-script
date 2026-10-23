#!/usr/bin/env bash

# ==============================================================================
# Title:        Ubuntu Cleaner & Maintainer (UCM)
# Description:  A dynamic script to keep Ubuntu systems updated and clean.
# Author:       Murilo Giatti
# License:      MIT
# ==============================================================================

# Load common utilities and modules
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/apt_maint.sh"
source "$SCRIPT_DIR/lib/snap_clean.sh"
source "$SCRIPT_DIR/lib/log_vacuum.sh"
source "$SCRIPT_DIR/lib/run_as_user.sh"
source "$SCRIPT_DIR/lib/browser_cache.sh"
source "$SCRIPT_DIR/lib/thumbnail.sh"
source "$SCRIPT_DIR/lib/dev_clean.sh"
source "$SCRIPT_DIR/lib/gpu_cache.sh"
source "$SCRIPT_DIR/lib/system_extra.sh"

# ---------------------------------------------------------------------------
# Global defaults (can be overridden by command‑line flags)
# ---------------------------------------------------------------------------
DRY_RUN=false
VERBOSE=false
SKIP_APT=false
SKIP_SNAP=false
SKIP_FLATPAK=false
SKIP_USER=false
SKIP_DEV=false
SKIP_GPU=false
SKIP_TRASH=false
ASSUME_YES=false
ALL_USERS=false
TARGET_USER=""
LOG_FILE="/var/log/ucm_maintenance.log"
REPORT_PATH=""

# ---------------------------------------------------------------------------
# Helper: print usage
# ---------------------------------------------------------------------------
usage() {
    cat <<'EOF'
Usage: ucm.sh [options]
Options:
  -d, --dry-run          Show what would be done without executing actions.
  -v, --verbose          Enable bash tracing (set -x).
  -u, --user USER        Specify the non‑root user for user‑level maintenance.
  --all-users            Run user‑level maintenance for all human users (UID 1000-59999).
  --log FILE             Write log to FILE (default /var/log/ucm_maintenance.log).
  --skip-apt             Skip APT maintenance.
  --skip-snap            Skip Snap maintenance.
  --skip-flatpak         Skip Flatpak maintenance.
  --skip-user            Skip user‑level maintenance entirely.
  --skip-dev             Skip developer caches cleanup (UV, Pip, Node, Rust, Go, Gradle, IDEs, Docker).
  --skip-gpu             Skip GPU shader caches cleanup (Mesa, RADV, NVIDIA).
  --skip-trash           Skip emptying user trash.
  -y, --yes              Run non-interactively, assuming yes for confirmations.
  --report FILE          Generate a summary report at FILE (.md or .txt).
  -h, --help             Show this help message.
EOF
}

# ---------------------------------------------------------------------------
# Parse command‑line options
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--dry-run) DRY_RUN=true; shift;;
        -v|--verbose) VERBOSE=true; shift;;
        -u|--user)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1"; usage; exit 1; }
            TARGET_USER="$2"; shift 2;;
        --all-users) ALL_USERS=true; shift;;
        --log)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1"; usage; exit 1; }
            LOG_FILE="$2"; shift 2;;
        --skip-apt) SKIP_APT=true; shift;;
        --skip-snap) SKIP_SNAP=true; shift;;
        --skip-flatpak) SKIP_FLATPAK=true; shift;;
        --skip-user) SKIP_USER=true; shift;;
        --skip-dev) SKIP_DEV=true; shift;;
        --skip-gpu) SKIP_GPU=true; shift;;
        --skip-trash) SKIP_TRASH=true; shift;;
        -y|--yes|--non-interactive) ASSUME_YES=true; shift;;
        --report)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1"; usage; exit 1; }
            REPORT_PATH="$2"; shift 2;;
        -h|--help) usage; exit 0;;
        *) echo "Unknown option: $1"; usage; exit 1;;
    esac
done

# Enable verbose mode if requested
if [[ "$VERBOSE" == true ]]; then
    set -x
fi

# Ensure we are root for operations that need it
require_root

# Prepare locale messages (populate associative array MSG)
set_locale_messages

# Acquire single-instance execution lock
acquire_ucm_lock

# Set up logging (tee to file while preserving console output)
tee_to_log

# Set up a trap for errors
trap 'echo "Error on line $LINENO. Exiting."' ERR

# Record initial available disk space
SPACE_BEFORE_KB="$(get_avail_kb)"

# Determine target user(s)
TARGET_USERS=()
if [[ "$ALL_USERS" == true ]]; then
    mapfile -t TARGET_USERS < <(awk -F: '$3 >= 1000 && $3 < 60000 && $1 != "nobody" { print $1 }' /etc/passwd 2>/dev/null)
else
    if [[ -z "$TARGET_USER" ]]; then
        TARGET_USER="$(who am i 2>/dev/null | awk '{print $1}')"
        if [[ -z "$TARGET_USER" && -n "${SUDO_USER:-}" ]]; then
            TARGET_USER="$SUDO_USER"
        fi
        if [[ -z "$TARGET_USER" ]]; then
            TARGET_USER="$(awk -F: '$3 >= 1000 && $3 < 60000 && $1 != "nobody" { print $1; exit }' /etc/passwd 2>/dev/null)"
        fi
    fi

    # If target user was provided as a numeric UID, resolve to login name
    if [[ "$TARGET_USER" =~ ^[0-9]+$ ]]; then
        RESOLVED_USER="$(id -nu "$TARGET_USER" 2>/dev/null || true)"
        if [[ -n "$RESOLVED_USER" ]]; then
            TARGET_USER="$RESOLVED_USER"
        fi
    fi
    [[ -n "$TARGET_USER" ]] && TARGET_USERS=("$TARGET_USER")
fi

# Begin report summary collection
REPORT_SUMMARY=()

# ---------------------------------------------------------------------------
# Header output
# ---------------------------------------------------------------------------
echo "========================================"
echo "${MSG[start]}: $(date)"
echo "${MSG[user]}: ${TARGET_USERS[*]:-<none>}"
echo "========================================"

# ---------------------------------------------------------------------------
# 1. APT maintenance (skip if requested)
# ---------------------------------------------------------------------------
if [[ "$SKIP_APT" != true ]]; then
    if confirm_action "Proceed with APT maintenance?"; then
        apt_maintenance
        if [[ "$DRY_RUN" == true ]]; then
            REPORT_SUMMARY+=("APT maintenance simulated")
        else
            REPORT_SUMMARY+=("APT maintenance completed")
        fi
    else
        echo "APT maintenance skipped by user."
        REPORT_SUMMARY+=("APT maintenance skipped")
    fi
else
    echo "--skip-apt flag provided – APT maintenance omitted."
    REPORT_SUMMARY+=("APT maintenance omitted via flag")
fi

# ---------------------------------------------------------------------------
# 2. Snap maintenance (skip if requested)
# ---------------------------------------------------------------------------
if [[ "$SKIP_SNAP" != true ]]; then
    if confirm_action "Proceed with Snap maintenance?"; then
        snap_maintenance
        if [[ "$DRY_RUN" == true ]]; then
            REPORT_SUMMARY+=("Snap maintenance simulated")
        else
            REPORT_SUMMARY+=("Snap maintenance completed")
        fi
    else
        echo "Snap maintenance skipped by user."
        REPORT_SUMMARY+=("Snap maintenance skipped")
    fi
else
    echo "--skip-snap flag provided – Snap maintenance omitted."
    REPORT_SUMMARY+=("Snap maintenance omitted via flag")
fi

# ---------------------------------------------------------------------------
# 3. Flatpak maintenance (skip if requested)
# ---------------------------------------------------------------------------
if [[ "$SKIP_FLATPAK" != true ]]; then
    if command -v flatpak &>/dev/null; then
        if confirm_action "Proceed with Flatpak maintenance?"; then
            flatpak_maintenance
            if [[ "$DRY_RUN" == true ]]; then
                REPORT_SUMMARY+=("Flatpak maintenance simulated")
            else
                REPORT_SUMMARY+=("Flatpak maintenance completed")
            fi
        else
            echo "Flatpak maintenance skipped by user."
            REPORT_SUMMARY+=("Flatpak maintenance skipped")
        fi
    fi
else
    echo "--skip-flatpak flag provided – Flatpak maintenance omitted."
    REPORT_SUMMARY+=("Flatpak maintenance omitted via flag")
fi

# ---------------------------------------------------------------------------
# 4. System logs, crash & orphan cleanup
# ---------------------------------------------------------------------------
log_vacuum
system_orphan_cleanup
if [[ "$DRY_RUN" == true ]]; then
    REPORT_SUMMARY+=("System logs and crash cleanup simulated")
else
    REPORT_SUMMARY+=("System logs and crash reports cleaned")
fi

# ---------------------------------------------------------------------------
# 5. User‑level maintenance (single unified session per user)
# ---------------------------------------------------------------------------
if [[ "$SKIP_USER" != true && ${#TARGET_USERS[@]} -gt 0 ]]; then
    for curr_user in "${TARGET_USERS[@]}"; do
        if confirm_action "Proceed with user‑level maintenance for $curr_user?"; then
            TARGET_HOME=$(getent passwd "$curr_user" | cut -d: -f6)
            if [[ -z "$TARGET_HOME" || ! -d "$TARGET_HOME" ]]; then
                TARGET_HOME="/home/$curr_user"
            fi

            # Execute all user-level maintenance tasks in a single subshell/session
            run_as_user "$curr_user" "
                export LANG='${LANG:-en_US.UTF-8}'
                export DRY_RUN='$DRY_RUN'
                export HOME='$TARGET_HOME'
                source '$SCRIPT_DIR/lib/common.sh'
                source '$SCRIPT_DIR/lib/browser_cache.sh'
                source '$SCRIPT_DIR/lib/thumbnail.sh'
                source '$SCRIPT_DIR/lib/dev_clean.sh'
                source '$SCRIPT_DIR/lib/gpu_cache.sh'
                source '$SCRIPT_DIR/lib/system_extra.sh'
                set_locale_messages

                # NPM global update (only if prefix is writable by user)
                if [[ \"\$DRY_RUN\" == true ]]; then
                    echo '[DRY-RUN] npm update -g'
                elif command -v npm &>/dev/null; then
                    npm_p=\$(npm config get prefix 2>/dev/null || echo '/usr')
                    if [[ -w \"\$npm_p\" || -w \"\$npm_p/lib\" ]]; then
                        echo \"\${MSG[npm]}\"
                        npm update -g
                    fi
                fi

                # UV update
                if [[ \"\$DRY_RUN\" == true ]]; then
                    echo '[DRY-RUN] uv self update && uv tool upgrade --all'
                elif command -v uv &>/dev/null; then
                    echo \"\${MSG[uv]}\"
                    uv self update &>/dev/null || true
                    uv tool upgrade --all || true
                fi

                # Git-backed AI skills update (e.g. ~/.codex/skills/humanizer)
                if command -v git &>/dev/null && [[ -d '$TARGET_HOME/.codex/skills' ]]; then
                    for skill_repo in '$TARGET_HOME/.codex/skills'/*; do
                        if [[ -d \"\$skill_repo/.git\" ]]; then
                            if [[ \"\$DRY_RUN\" == true ]]; then
                                echo \"[DRY-RUN] git -C \$skill_repo pull --ff-only -q\"
                            else
                                git -C \"\$skill_repo\" pull --ff-only -q 2>/dev/null || true
                            fi
                        fi
                    done
                fi

                # Developer Caches
                if [[ '$SKIP_DEV' != true ]]; then
                    clean_dev_cache '$TARGET_HOME'
                fi

                # Browser Caches
                clean_browser_cache '$TARGET_HOME'

                # GPU Shader Caches
                if [[ '$SKIP_GPU' != true ]]; then
                    clean_gpu_cache '$TARGET_HOME'
                fi

                # Flatpak User App Caches
                clean_flatpak_user_cache '$TARGET_HOME'

                # Thumbnail Cache
                clean_thumbnail '$TARGET_HOME'

                # User Trash
                if [[ '$SKIP_TRASH' != true ]]; then
                    clean_user_trash '$TARGET_HOME'
                fi
            "

            if [[ "$DRY_RUN" == true ]]; then
                REPORT_SUMMARY+=("User‑level maintenance for $curr_user simulated")
            else
                REPORT_SUMMARY+=("User‑level maintenance for $curr_user completed")
            fi
        else
            echo "User‑level maintenance skipped by user."
            REPORT_SUMMARY+=("User‑level maintenance for $curr_user skipped")
        fi
    done
else
    echo "--skip-user flag provided or no target user – user‑level maintenance omitted."
    REPORT_SUMMARY+=("User‑level maintenance omitted via flag or missing user")
fi

# ---------------------------------------------------------------------------
# Footer output & Reclaimed Space Telemetry
# ---------------------------------------------------------------------------
sync 2>/dev/null || true
SPACE_AFTER_KB="$(get_avail_kb)"
RECLAIMED_SPACE="$(format_reclaimed_space "$SPACE_BEFORE_KB" "$SPACE_AFTER_KB")"

echo "========================================"
echo "${MSG[freed]}: $RECLAIMED_SPACE"
echo "${MSG[end]}: $(date)"
echo "${MSG[log_save]}: $LOG_FILE"
if [[ -n "$REPORT_PATH" ]]; then
    echo "Generating report at $REPORT_PATH"
    mkdir -p "$(dirname "$REPORT_PATH")"
    sync 2>/dev/null || true

    {
        echo "# UCM Maintenance Report"
        echo ""
        echo "- **Date:** $(date)"
        echo "- **Version:** ${UCM_VERSION:-1.7.0}"
        echo "- **User:** ${TARGET_USERS[*]:-<none>}"
        echo "- **Reclaimed Space:** $RECLAIMED_SPACE"
        echo "- **Log Path:** $LOG_FILE"
        echo ""
        echo "## Summary"
        echo ""
        for item in "${REPORT_SUMMARY[@]}"; do
            echo "- $item"
        done
        echo ""
        echo "## Execution Log"
        echo ""
        echo '```text'
        if [[ -n "${CURRENT_RUN_LOG:-}" && -f "$CURRENT_RUN_LOG" ]]; then
            cat "$CURRENT_RUN_LOG"
            rm -f "$CURRENT_RUN_LOG"
        elif [[ -f "$LOG_FILE" ]]; then
            cat "$LOG_FILE"
        fi
        echo '```'
    } > "$REPORT_PATH"
    echo "Report generated."
    REPORT_SUMMARY+=("Report generated at $REPORT_PATH")
fi

echo "========================================"
