#!/usr/bin/env bash

# ==============================================================================
# Title:        Ubuntu Cleaner & Maintainer (UCM)
# Description:  A modular, safe script to keep Ubuntu systems updated and clean.
# Author:       Murilo Giatti
# License:      MIT
# ==============================================================================

set -uo pipefail
umask 027

# Locate the application before loading maintenance modules.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Audit must bypass root checks, maintenance modules, locks, logs and timers.
for _ucm_arg in "$@"; do
    if [[ "$_ucm_arg" == --prune-plan ]]; then
        if [[ $# != 1 ]]; then
            printf '%s\n' '{"error":"--prune-plan must be used alone"}'
            exit 2
        fi
        _ucm_real_script=$(readlink -f -- "${BASH_SOURCE[0]}") || exit 1
        exec python3 -I -B "${_ucm_real_script%/*}/prune/transaction.py" plan
    fi
    if [[ "$_ucm_arg" == --json-audit ]]; then
        if [[ $# != 1 ]]; then
            printf '%s\n' '{"error":"--json-audit must be used alone","execution_supported":false}'
            exit 2
        fi
        if ! command -v python3 >/dev/null 2>&1; then
            printf '%s\n' '{"error":"python3 is required for --json-audit","execution_supported":false}'
            exit 1
        fi
        # The installed wrapper points to ucm.sh; also support a direct symlink.
        if ! _ucm_real_script=$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null) ||
            [[ ! -r "${_ucm_real_script%/*}/prune/planner.py" ]]; then
            printf '%s\n' '{"error":"cannot locate pruning planner","execution_supported":false}'
            exit 1
        fi
        exec python3 -I -B "${_ucm_real_script%/*}/prune/planner.py"
    fi
done

# Load common utilities and modules.
for _ucm_mod in common.sh apt_maint.sh snap_clean.sh log_vacuum.sh run_as_user.sh system_extra.sh diagnostics.sh; do
    # shellcheck disable=SC1090
    source "$SCRIPT_DIR/lib/$_ucm_mod" || {
        echo "Error: failed to load module '$SCRIPT_DIR/lib/$_ucm_mod'." >&2
        exit 1
    }
done

# ---------------------------------------------------------------------------
# Global defaults (can be overridden by command-line flags)
# ---------------------------------------------------------------------------
DRY_RUN=false
VERBOSE=false
SKIP_APT=false
SKIP_SNAP=false
SKIP_FLATPAK=false
SKIP_LOGS=false
SKIP_USER=false
SKIP_DEV=false
SKIP_GPU=false
SKIP_TRASH=false
SKIP_DIAGNOSTICS=false
PURGE_RESIDUAL=false
UPDATE_TOOLS=false
DOCKER_PRUNE=false
PODMAN_PRUNE=false
PODMAN_PRUNE_CONTAINERS=false
VACUUM_AGENT_DBS=false
CLEAN_BROKEN_LINKS=false
ESTIMATE_SKIPPED=false
TRASH_MAX_AGE=7
ASSUME_YES=false
ALL_USERS=false
TARGET_USER=""
LOG_FILE="/var/log/ucm_maintenance.log"
LOG_FILE_EXPLICIT=false
REPORT_PATH=""

# ---------------------------------------------------------------------------
# Helper: print usage
# ---------------------------------------------------------------------------
usage() {
    cat <<'EOF'
Usage: ucm.sh [options]
Options:
  --json-audit                 Read-only pruning inventory (JSON; no root).
  --prune-plan                Read JSON selection from stdin; simulate only.
  -d, --dry-run                Show what would be done without executing actions (no root required).
  -v, --verbose                Enable bash tracing (set -x) and estimate skipped caches.
  -u, --user USER              Specify the non-root user for user-level maintenance.
  --all-users                  Run user-level maintenance for all human users (UID 1000-59999).
  --log FILE                   Write log to FILE (default /var/log/ucm_maintenance.log).
  --skip-apt                   Skip APT maintenance.
  --skip-snap                  Skip Snap maintenance.
  --skip-flatpak               Skip Flatpak maintenance (system and user).
  --skip-logs                  Skip system log and crash cleanup.
  --skip-user                  Skip user-level maintenance entirely.
  --skip-dev                   Skip developer caches cleanup.
  --skip-gpu                   Skip GPU shader caches cleanup.
  --skip-trash                 Skip user trash cleanup.
  --skip-diagnostics           Skip read-only system health diagnostics.
  --purge-residual             Opt-in: purge APT residual configs (~c) and old .bak/.curtin.orig files.
  --update-tools               Opt-in: update global npm packages, uv tools, and ~/.codex/skills git repos.
  --docker-prune               Opt-in: run 'docker system prune -f' for the target user.
  --podman-prune               Opt-in: run 'podman image prune -f' (dangling images only) for target user.
  --podman-prune-containers    Opt-in: remove exited Podman containers whose FinishedAt is older than 7 days.
  --vacuum-agent-dbs           Opt-in: run SQLite VACUUM on agent DBs when agents are not running.
  --clean-broken-links         Opt-in: remove broken symlinks in ~/.local/bin.
  --estimate-skipped           Estimate cached size (via du -skx) when skipping running browsers/apps.
  --trash-max-age DAYS         Only remove trash items older than DAYS (default: 7; 0 = empty all).
  -y, --yes                    Run non-interactively, assuming yes for confirmations.
  --report FILE                Generate a summary report at FILE (.md or .txt).
  -h, --help                   Show this help message.
EOF
}

# ---------------------------------------------------------------------------
# Parse command-line options
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case "$1" in
        -d|--dry-run) DRY_RUN=true; shift;;
        -v|--verbose) VERBOSE=true; ESTIMATE_SKIPPED=true; shift;;
        -u|--user)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1" >&2; usage; exit 1; }
            TARGET_USER="$2"; shift 2;;
        --all-users) ALL_USERS=true; shift;;
        --log)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1" >&2; usage; exit 1; }
            LOG_FILE="$2"; LOG_FILE_EXPLICIT=true; shift 2;;
        --skip-apt) SKIP_APT=true; shift;;
        --skip-snap) SKIP_SNAP=true; shift;;
        --skip-flatpak) SKIP_FLATPAK=true; shift;;
        --skip-logs) SKIP_LOGS=true; shift;;
        --skip-user) SKIP_USER=true; shift;;
        --skip-dev) SKIP_DEV=true; shift;;
        --skip-gpu) SKIP_GPU=true; shift;;
        --skip-trash) SKIP_TRASH=true; shift;;
        --skip-diagnostics) SKIP_DIAGNOSTICS=true; shift;;
        --purge-residual) PURGE_RESIDUAL=true; shift;;
        --update-tools) UPDATE_TOOLS=true; shift;;
        --docker-prune) DOCKER_PRUNE=true; shift;;
        --podman-prune) PODMAN_PRUNE=true; shift;;
        --podman-prune-containers) PODMAN_PRUNE_CONTAINERS=true; shift;;
        --vacuum-agent-dbs) VACUUM_AGENT_DBS=true; shift;;
        --clean-broken-links) CLEAN_BROKEN_LINKS=true; shift;;
        --estimate-skipped) ESTIMATE_SKIPPED=true; shift;;
        --trash-max-age)
            if [[ $# -lt 2 ]] || ! validate_nonneg_int "$2" 36500; then
                echo "Invalid value for $1 (expected base-10 integer 0..36500)" >&2
                usage
                exit 1
            fi
            TRASH_MAX_AGE="$2"; shift 2;;
        -y|--yes|--non-interactive)
            # shellcheck disable=SC2034
            ASSUME_YES=true; shift;;
        --report)
            [[ $# -ge 2 && "$2" != -* ]] || { echo "Missing value for $1" >&2; usage; exit 1; }
            REPORT_PATH="$2"; ESTIMATE_SKIPPED=true; shift 2;;
        -h|--help) usage; exit 0;;
        *) echo "Unknown option: $1" >&2; usage; exit 1;;
    esac
done

if [[ "$ALL_USERS" == true && -n "$TARGET_USER" ]]; then
    echo "Error: --all-users and --user cannot be combined." >&2
    exit 1
fi

export DRY_RUN PURGE_RESIDUAL

# Enable verbose mode if requested
if [[ "$VERBOSE" == true ]]; then
    set -x
fi

# Require root for real executions (dry-run is allowed without root)
if [[ "$DRY_RUN" != true ]]; then
    require_root
fi

# Prepare locale messages (populate associative array MSG)
set_locale_messages

# Validate report path upfront (prevent symlink attacks and log/report collision)
if [[ -n "$REPORT_PATH" ]]; then
    validate_output_path "$REPORT_PATH" "report" || exit 1
    if [[ "$DRY_RUN" == true && -e "$REPORT_PATH" ]]; then
        echo "Error: refusing to overwrite existing report '$REPORT_PATH' in --dry-run mode." >&2
        exit 1
    fi
fi

# Register EXIT cleanup for private runtime temp directory and FIFO
trap cleanup_runtime EXIT

# Acquire single-instance execution lock (fails closed in real mode)
acquire_ucm_lock || exit 1

# Set up logging (in dry-run without explicit --log or --report, stay on stdout only)
if [[ "$DRY_RUN" != true || "$LOG_FILE_EXPLICIT" == true || -n "$REPORT_PATH" ]]; then
    if [[ "$DRY_RUN" == true && "$LOG_FILE_EXPLICIT" != true ]]; then
        LOG_FILE="/dev/null"
    fi
    if [[ "$LOG_FILE" != "/dev/null" && -n "$REPORT_PATH" ]]; then
        if [[ "$(readlink -m "$LOG_FILE")" == "$(readlink -m "$REPORT_PATH")" ]]; then
            echo "Error: --log and --report must not point to the same file." >&2
            exit 1
        fi
    fi
    if [[ "$LOG_FILE" == "/dev/null" ]]; then
        UCM_TMP_DIR="$(mktemp -d -t ucm_runtime_XXXXXX)" || exit 1
        chmod 0700 "$UCM_TMP_DIR"
        UCM_LOG_FIFO="$UCM_TMP_DIR/log.fifo"
        mkfifo -m 0600 "$UCM_LOG_FIFO" || exit 1
        CURRENT_RUN_LOG="$UCM_TMP_DIR/current_run.log"
        install -m 0600 /dev/null "$CURRENT_RUN_LOG" || exit 1
        exec 3>&1 4>&2
        tee -a "$CURRENT_RUN_LOG" < "$UCM_LOG_FIFO" >&3 &
        # shellcheck disable=SC2034
        UCM_TEE_PID=$!
        exec >"$UCM_LOG_FIFO" 2>&1
        UCM_LOGGING_ACTIVE=true
    else
        tee_to_log || exit 1
    fi
fi

# Record initial available disk space
SPACE_BEFORE_KB="$(get_avail_kb /)"

# ---------------------------------------------------------------------------
# Resolve and validate target user(s) — strictly refuse UID 0 (root)
# ---------------------------------------------------------------------------
_validate_non_root_user() {
    local candidate="$1"
    local resolved_name="$candidate"
    if [[ "$candidate" =~ ^[0-9]+$ ]]; then
        resolved_name="$(id -nu "$candidate" 2>/dev/null || true)"
        if [[ -z "$resolved_name" ]]; then
            echo "Error: UID '$candidate' does not exist." >&2
            return 1
        fi
    fi
    local uid
    uid="$(id -u "$resolved_name" 2>/dev/null || true)"
    if [[ -z "$uid" ]]; then
        echo "Error: user '$resolved_name' does not exist." >&2
        return 1
    fi
    if [[ "$uid" -eq 0 ]]; then
        echo "Error: refusing to run user-level maintenance for root (UID 0)." >&2
        return 1
    fi
    echo "$resolved_name"
    return 0
}

TARGET_USERS=()
if [[ "$ALL_USERS" == true ]]; then
    mapfile -t TARGET_USERS < <(getent passwd | awk -F: '$3 >= 1000 && $3 < 60000 && $1 != "nobody" { print $1 }')
elif [[ -n "$TARGET_USER" ]]; then
    VALID_USER="$(_validate_non_root_user "$TARGET_USER")" || exit 1
    TARGET_USERS=("$VALID_USER")
else
    DETECTED_USER=""
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]]; then
        DETECTED_USER="$SUDO_USER"
    else
        tty_user="$(who am i 2>/dev/null | awk '{print $1}' || true)"
        if [[ -n "$tty_user" && "$tty_user" != "root" ]]; then
            DETECTED_USER="$tty_user"
        elif [[ "$EUID" -ne 0 ]]; then
            DETECTED_USER="$(id -un 2>/dev/null || true)"
        fi
    fi
    if [[ -n "$DETECTED_USER" ]]; then
        if VALID_USER="$(_validate_non_root_user "$DETECTED_USER" 2>/dev/null)"; then
            TARGET_USERS=("$VALID_USER")
        fi
    fi
fi

# Begin report summary, per-stage deltas, and failure tracking
REPORT_SUMMARY=()
STAGE_DELTAS=()
STEP_FAILURES=0
PARTIALS=0

_record_stage_delta() {
    local stage_label="$1"
    local before_kb="$2"
    local status_tag="$3"
    if [[ "$DRY_RUN" == true ]]; then
        STAGE_DELTAS+=("$(printf '%-20s %14s (%s)' "$stage_label" "dry-run" "$status_tag")")
        return 0
    fi
    local after_kb delta_str
    after_kb="$(get_avail_kb /)"
    delta_str="$(format_signed_delta_kb "$before_kb" "$after_kb")"
    STAGE_DELTAS+=("$(printf '%-20s %14s (%s)' "$stage_label" "$delta_str" "$status_tag")")
}

# ---------------------------------------------------------------------------
# Header output
# ---------------------------------------------------------------------------
echo "========================================"
echo "${MSG[start]}: $(date)"
echo "${MSG[user]}: ${TARGET_USERS[*]:-<none>}"
echo "========================================"

# ---------------------------------------------------------------------------
# 1. APT maintenance
# ---------------------------------------------------------------------------
if [[ "$SKIP_APT" != true ]]; then
    if confirm_action "Proceed with APT maintenance?"; then
        _stage_before="$(get_avail_kb /)"
        if apt_maintenance; then
            if [[ "$DRY_RUN" == true ]]; then
                REPORT_SUMMARY+=("APT maintenance simulated")
                _record_stage_delta "APT" "$_stage_before" "simulated"
            else
                REPORT_SUMMARY+=("APT maintenance completed")
                _record_stage_delta "APT" "$_stage_before" "ok"
            fi
        else
            echo "Error: APT maintenance encountered failures." >&2
            REPORT_SUMMARY+=("APT maintenance FAILED")
            _record_stage_delta "APT" "$_stage_before" "FAILED"
            ((STEP_FAILURES++))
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
# 2. Snap maintenance
# ---------------------------------------------------------------------------
if [[ "$SKIP_SNAP" != true ]]; then
    if command -v snap &>/dev/null; then
        if confirm_action "Proceed with Snap maintenance?"; then
            _stage_before="$(get_avail_kb /)"
            snap_rc=0
            snap_maintenance || snap_rc=$?
            if (( snap_rc == 0 )); then
                if [[ "$DRY_RUN" == true ]]; then
                    REPORT_SUMMARY+=("Snap maintenance simulated")
                    _record_stage_delta "Snap" "$_stage_before" "simulated"
                else
                    REPORT_SUMMARY+=("Snap maintenance completed")
                    _record_stage_delta "Snap" "$_stage_before" "ok"
                fi
            elif (( snap_rc == 2 )); then
                REPORT_SUMMARY+=("Snap not installed (skipped)")
            else
                echo "Error: Snap maintenance encountered failures." >&2
                REPORT_SUMMARY+=("Snap maintenance FAILED")
                _record_stage_delta "Snap" "$_stage_before" "FAILED"
                ((STEP_FAILURES++))
            fi
        else
            echo "Snap maintenance skipped by user."
            REPORT_SUMMARY+=("Snap maintenance skipped")
        fi
    else
        REPORT_SUMMARY+=("Snap not installed (skipped)")
    fi
else
    echo "--skip-snap flag provided – Snap maintenance omitted."
    REPORT_SUMMARY+=("Snap maintenance omitted via flag")
fi

# ---------------------------------------------------------------------------
# 3. Flatpak system maintenance
# ---------------------------------------------------------------------------
if [[ "$SKIP_FLATPAK" != true ]]; then
    if command -v flatpak &>/dev/null; then
        if confirm_action "Proceed with Flatpak maintenance?"; then
            _stage_before="$(get_avail_kb /)"
            fp_rc=0
            flatpak_maintenance || fp_rc=$?
            if (( fp_rc == 0 )); then
                if [[ "$DRY_RUN" == true ]]; then
                    REPORT_SUMMARY+=("Flatpak maintenance simulated")
                    _record_stage_delta "Flatpak" "$_stage_before" "simulated"
                else
                    REPORT_SUMMARY+=("Flatpak maintenance completed")
                    _record_stage_delta "Flatpak" "$_stage_before" "ok"
                fi
            elif (( fp_rc == 2 )); then
                REPORT_SUMMARY+=("Flatpak not installed (skipped)")
            else
                echo "Error: Flatpak maintenance encountered failures." >&2
                REPORT_SUMMARY+=("Flatpak maintenance FAILED")
                _record_stage_delta "Flatpak" "$_stage_before" "FAILED"
                ((STEP_FAILURES++))
            fi
        else
            echo "Flatpak maintenance skipped by user."
            REPORT_SUMMARY+=("Flatpak maintenance skipped")
        fi
    else
        REPORT_SUMMARY+=("Flatpak not installed (skipped)")
    fi
else
    echo "--skip-flatpak flag provided – Flatpak maintenance omitted."
    REPORT_SUMMARY+=("Flatpak maintenance omitted via flag")
fi

# ---------------------------------------------------------------------------
# 4. System logs, stale crash reports & advisory orphan check
# ---------------------------------------------------------------------------
if [[ "$SKIP_LOGS" != true ]]; then
    if confirm_action "Proceed with system logs and crash cleanup?"; then
        _stage_before="$(get_avail_kb /)"
        if log_vacuum; then
            system_orphan_cleanup
            if [[ "$DRY_RUN" == true ]]; then
                REPORT_SUMMARY+=("System logs and crash cleanup simulated")
                _record_stage_delta "Logs/Crash" "$_stage_before" "simulated"
            else
                REPORT_SUMMARY+=("System logs and crash reports cleaned")
                _record_stage_delta "Logs/Crash" "$_stage_before" "ok"
            fi
        else
            echo "Error: System logs and crash cleanup encountered failures." >&2
            REPORT_SUMMARY+=("System logs and crash cleanup FAILED")
            _record_stage_delta "Logs/Crash" "$_stage_before" "FAILED"
            ((STEP_FAILURES++))
        fi
    else
        echo "System logs and crash cleanup skipped by user."
        REPORT_SUMMARY+=("System logs and crash cleanup skipped")
    fi
else
    echo "--skip-logs flag provided – system logs cleanup omitted."
    REPORT_SUMMARY+=("System logs cleanup omitted via flag")
fi

# ---------------------------------------------------------------------------
# 5. User-level maintenance (single unified session via fixed user_maint.sh)
# ---------------------------------------------------------------------------
if [[ "$SKIP_USER" != true && ${#TARGET_USERS[@]} -gt 0 ]]; then
    for curr_user in "${TARGET_USERS[@]}"; do
        if confirm_action "Proceed with user-level maintenance for $curr_user?"; then
            TARGET_HOME="$(getent passwd "$curr_user" | cut -d: -f6)"
            if [[ -z "$TARGET_HOME" || "$TARGET_HOME" == "/" || ! -d "$TARGET_HOME" || -L "$TARGET_HOME" ]]; then
                echo "Error: invalid home directory '$TARGET_HOME' for user '$curr_user'; skipping." >&2
                REPORT_SUMMARY+=("User-level maintenance for $curr_user FAILED (invalid home)")
                ((STEP_FAILURES++))
                continue
            fi

            _stage_before="$(get_avail_kb /)"
            user_args=(
                --home "$TARGET_HOME"
                --lang "${LANG:-en_US.UTF-8}"
                --trash-max-age "$TRASH_MAX_AGE"
            )
            [[ "$DRY_RUN" == true ]] && user_args+=(--dry-run)
            [[ "$SKIP_DEV" == true ]] && user_args+=(--skip-dev)
            [[ "$SKIP_GPU" == true ]] && user_args+=(--skip-gpu)
            [[ "$SKIP_TRASH" == true ]] && user_args+=(--skip-trash)
            [[ "$SKIP_FLATPAK" == true ]] && user_args+=(--skip-flatpak)
            [[ "$UPDATE_TOOLS" == true ]] && user_args+=(--update-tools)
            [[ "$DOCKER_PRUNE" == true ]] && user_args+=(--docker-prune)
            [[ "$PODMAN_PRUNE" == true ]] && user_args+=(--podman-prune)
            [[ "$PODMAN_PRUNE_CONTAINERS" == true ]] && user_args+=(--podman-prune-containers)
            [[ "$VACUUM_AGENT_DBS" == true ]] && user_args+=(--vacuum-agent-dbs)
            [[ "$CLEAN_BROKEN_LINKS" == true ]] && user_args+=(--clean-broken-links)
            [[ "$ESTIMATE_SKIPPED" == true ]] && user_args+=(--estimate-skipped)

            if run_as_user "$curr_user" "$SCRIPT_DIR/lib/user_maint.sh" "${user_args[@]}"; then
                if [[ "$DRY_RUN" == true ]]; then
                    REPORT_SUMMARY+=("User-level maintenance for $curr_user simulated")
                    _record_stage_delta "User ($curr_user)" "$_stage_before" "simulated"
                else
                    REPORT_SUMMARY+=("User-level maintenance for $curr_user completed")
                    _record_stage_delta "User ($curr_user)" "$_stage_before" "ok"
                fi
            else
                if [[ $? == 3 ]]; then
                    echo "Partial maintenance / Manutenção parcial: $curr_user" >&2
                    REPORT_SUMMARY+=("User-level maintenance for $curr_user PARTIAL (developer tools)")
                    _record_stage_delta "User ($curr_user)" "$_stage_before" "partial"
                    ((STEP_FAILURES++))
                    ((PARTIALS++))
                    continue
                fi
                echo "Error: User-level maintenance for $curr_user encountered failures." >&2
                REPORT_SUMMARY+=("User-level maintenance for $curr_user FAILED")
                _record_stage_delta "User ($curr_user)" "$_stage_before" "FAILED"
                ((STEP_FAILURES++))
            fi
        else
            echo "User-level maintenance skipped by user."
            REPORT_SUMMARY+=("User-level maintenance for $curr_user skipped")
        fi
    done
else
    if [[ "$SKIP_USER" == true ]]; then
        echo "--skip-user flag provided – user-level maintenance omitted."
        REPORT_SUMMARY+=("User-level maintenance omitted via flag")
    else
        echo "No target user specified or detected – user-level maintenance omitted (use -u USER or --all-users)."
        REPORT_SUMMARY+=("User-level maintenance omitted (no target user)")
    fi
fi

# ---------------------------------------------------------------------------
# 6. Preventive Health Diagnostics (read-only)
# ---------------------------------------------------------------------------
if [[ "$SKIP_DIAGNOSTICS" != true ]]; then
    system_health_diagnostics
fi

# ---------------------------------------------------------------------------
# Footer output & Per-Stage / Overall Space Telemetry
# ---------------------------------------------------------------------------
if [[ "$DRY_RUN" != true ]]; then
    sync 2>/dev/null || true
fi
SPACE_AFTER_KB="$(get_avail_kb /)"
RECLAIMED_SPACE="$(format_reclaimed_space "$SPACE_BEFORE_KB" "$SPACE_AFTER_KB")"

echo "========================================"
if (( ${#STAGE_DELTAS[@]} > 0 )); then
    echo "Per-stage estimated free space delta (/):"
    for _delta_line in "${STAGE_DELTAS[@]}"; do
        echo "  $_delta_line"
    done
    echo "----------------------------------------"
fi
echo "${MSG[freed]}: $RECLAIMED_SPACE"
echo "${MSG[end]}: $(date)"
if [[ "$UCM_LOGGING_ACTIVE" == true && "$LOG_FILE" != "/dev/null" ]]; then
    echo "${MSG[log_save]}: $LOG_FILE"
fi
echo "========================================"

# Flush and wait for tee BEFORE assembling report (eliminates race condition)
if ! finalize_logging; then
    echo "Error: logging tee process exited with an error." >&2
    ((STEP_FAILURES++))
fi

if [[ -n "$REPORT_PATH" ]]; then
    echo "Generating report at $REPORT_PATH"
    report_ok=true
    report_tmp=""
    if ! mkdir -p "$(dirname "$REPORT_PATH")"; then
        report_ok=false
    fi
    if [[ "$report_ok" == true ]] && ! validate_output_path "$REPORT_PATH" "report"; then
        report_ok=false
    fi
    if [[ "$report_ok" == true ]]; then
        report_tmp="$(mktemp "$(dirname "$REPORT_PATH")/.ucm_report_XXXXXX")" || report_ok=false
    fi
    if [[ "$report_ok" == true ]]; then
        if [[ "$EUID" -eq 0 ]]; then
            chmod 0640 "$report_tmp" || report_ok=false
        else
            chmod 0600 "$report_tmp" || report_ok=false
        fi
    fi
    if [[ "$report_ok" == true ]]; then
        {
            echo "# UCM Maintenance Report"
            echo ""
            echo "- **Date:** $(date)"
            echo "- **Version:** ${UCM_VERSION:-2.2.1}"
            echo "- **User:** ${TARGET_USERS[*]:-<none>}"
            echo "- **Estimated Net Space Delta (/):** $RECLAIMED_SPACE"
            echo "- **Log Path:** $LOG_FILE"
            echo "- **Failures:** $STEP_FAILURES"
            echo ""
            echo "## Summary"
            echo ""
            for item in "${REPORT_SUMMARY[@]}"; do
                echo "- $item"
            done
            if (( ${#STAGE_DELTAS[@]} > 0 )); then
                echo ""
                echo "## Per-Stage Free Space Delta (/)"
                echo ""
                echo '```text'
                for _delta_line in "${STAGE_DELTAS[@]}"; do
                    echo "$_delta_line"
                done
                echo '```'
            fi
            echo ""
            echo "## Execution Log"
            echo ""
            echo '```text'
            if [[ -n "${CURRENT_RUN_LOG:-}" && -f "$CURRENT_RUN_LOG" ]]; then
                cat "$CURRENT_RUN_LOG"
            fi
            echo '```'
        } > "$report_tmp" || report_ok=false
    fi
    if [[ "$report_ok" == true ]]; then
        if [[ -L "$REPORT_PATH" ]] || path_has_symlink_component "$REPORT_PATH" "/"; then
            report_ok=false
        elif [[ "$DRY_RUN" == true ]]; then
            if ln "$report_tmp" "$REPORT_PATH" 2>/dev/null; then
                rm -f "$report_tmp"
            else
                echo "Error: refusing to overwrite '$REPORT_PATH' in --dry-run mode." >&2
                report_ok=false
            fi
        else
            mv -f "$report_tmp" "$REPORT_PATH" || report_ok=false
        fi
    fi
    if [[ "$report_ok" == true ]]; then
        echo "Report generated."
    else
        [[ -n "${report_tmp:-}" ]] && rm -f "$report_tmp"
        echo "Error: failed to publish report at '$REPORT_PATH'." >&2
        ((STEP_FAILURES++))
    fi
fi

if (( STEP_FAILURES > 0 )); then
    (( PARTIALS == STEP_FAILURES )) && exit 3
    exit 1
fi
exit 0
