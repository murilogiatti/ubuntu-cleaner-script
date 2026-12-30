#!/usr/bin/env bash

# Common utilities for Ubuntu Cleaner & Maintainer (UCM)

# Script version – keep in sync with README
# shellcheck disable=SC2034
UCM_VERSION="2.1.0"
export UCM_VERSION

# Default installation paths (fixed relative to root_prefix in install/uninstall).
UCM_LIB_REL="usr/local/lib/ucm"
UCM_BIN_REL="usr/local/sbin/ucm.sh"
UCM_POLICY_REL="usr/share/polkit-1/actions/org.giatti.ucm.prune.policy"
UCM_GUI_BIN_REL="usr/local/bin/ucm-gui"
UCM_GUI_DESKTOP_REL="usr/share/applications/org.giatti.UCM.desktop"
UCM_CRON_REL="etc/cron.weekly/ucm"
UCM_LEGACY_CRON_REL="etc/cron.weekly/manutencao-semanal"
UCM_LOGROTATE_REL="etc/logrotate.d/ucm"
UCM_SYSTEMD_REL="etc/systemd/system"
UCM_DEFAULT_LOG_REL="var/log/ucm_maintenance.log"
UCM_MARKER_FILE=".ucm-installed"

# Logging & runtime state
UCM_TMP_DIR=""
UCM_LOG_FIFO=""
UCM_TEE_PID=""
UCM_LOGGING_ACTIVE=false
CURRENT_RUN_LOG=""

# ---------------------------------------------------------------------------
# require_root: ensure script runs with root privileges.
# ---------------------------------------------------------------------------
require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        echo "This script must be run as root / Este script deve ser executado como root"
        exit 1
    fi
}

# ---------------------------------------------------------------------------
# validate_nonneg_int: validate strict base-10 non-negative integer (no leading
# zeros like 08 that trigger Bash octal errors, and bounded to prevent overflow).
# ---------------------------------------------------------------------------
validate_nonneg_int() {
    local val="$1"
    local max="${2:-36500}"
    if [[ ! "$val" =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
        return 1
    fi
    if (( 10#$val > max )); then
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# path_has_symlink_component: return 0 if path or any ancestor under an
# optional base contains a symlink component, 1 if clean.
# ---------------------------------------------------------------------------
path_has_symlink_component() {
    local path="$1"
    local stop_at="${2:-/}"
    local cur="${path%/}"
    stop_at="${stop_at%/}"
    [[ -z "$cur" ]] && return 1

    while [[ -n "$cur" && "$cur" != "$stop_at" && "$cur" != "/" && "$cur" != "." ]]; do
        if [[ -L "$cur" ]]; then
            return 0
        fi
        local parent
        parent="$(dirname "$cur")"
        [[ "$parent" == "$cur" ]] && break
        cur="$parent"
    done
    return 1
}

# ---------------------------------------------------------------------------
# is_safe_dir_under: verify target is an existing non-symlink directory with
# no symlink components below base, and canonical path stays inside base.
# ---------------------------------------------------------------------------
is_safe_dir_under() {
    local base="$1"
    local target="$2"
    [[ -d "$target" && ! -L "$target" ]] || return 1
    if [[ -n "$base" ]]; then
        if path_has_symlink_component "$target" "$base"; then
            return 1
        fi
        local canon_base canon_target
        canon_base="$(readlink -f "$base" 2>/dev/null || true)"
        canon_target="$(readlink -f "$target" 2>/dev/null || true)"
        [[ -n "$canon_base" && -n "$canon_target" ]] || return 1
        if [[ "$canon_target" != "$canon_base"/* ]]; then
            return 1
        fi
    else
        if path_has_symlink_component "$target" "/"; then
            return 1
        fi
    fi
    return 0
}

# ---------------------------------------------------------------------------
# acquire_ucm_lock: prevent concurrent UCM executions via flock.
# Fails closed when DRY_RUN != true if flock or lock file cannot be acquired.
# ---------------------------------------------------------------------------
acquire_ucm_lock() {
    if [[ "${DRY_RUN:-false}" == true ]]; then
        return 0
    fi
    if ! command -v flock &>/dev/null; then
        echo "Error: 'flock' is required for safe single-instance execution." >&2
        return 1
    fi
    local lock_file="${1:-/run/ucm.lock}"
    if [[ -L "$lock_file" ]] || path_has_symlink_component "$lock_file" "/"; then
        echo "Error: lock path '$lock_file' must not contain symlinks." >&2
        return 1
    fi
    local inherited="${UCM_INHERITED_LOCK_FD:-}" path_meta fd_meta owner group mode links
    if [[ -n "$inherited" ]]; then
        # The protected helper passes its already-locked file description. Never
        # skip flock or trust a descriptor just because an env variable exists.
        [[ "$EUID" == 0 && "$inherited" =~ ^[0-9]+$ && "$inherited" -ge 3 && "$inherited" -le 1024 ]] || return 1
        [[ "$lock_file" == /run/ucm.lock ]] || return 1
        if ! { exec 9>&"$inherited"; } 2>/dev/null; then
            echo "Error: invalid inherited maintenance lock." >&2
            return 1
        fi
        if [[ "$inherited" != 9 ]]; then
            exec {inherited}>&-
        fi
        unset UCM_INHERITED_LOCK_FD
    elif ! { exec 9>>"$lock_file"; } 2>/dev/null; then
        echo "Error: unable to open lock file '$lock_file'." >&2
        return 1
    fi
    # Bind this descriptor to the exact protected inode and validate its type.
    if [[ ! -f "$lock_file" || -L "$lock_file" ]] ||
        ! path_meta=$(stat -c '%d:%i:%u:%g:%a:%h' -- "$lock_file") ||
        ! fd_meta=$(stat -Lc '%d:%i:%u:%g:%a:%h' -- "/proc/$$/fd/9") ||
        [[ "$path_meta" != "$fd_meta" ]]; then
        echo "Error: lock inode differs or is unsafe." >&2
        exec 9>&-
        return 1
    fi
    IFS=: read -r _ _ owner group mode links <<< "$path_meta"
    if [[ "$owner" != 0 || "$group" != 0 || "$links" != 1 || ! "$mode" =~ ^[0-7]{3,4}$ ]] ||
        (( (8#$mode & 0022) != 0 )); then
        echo "Error: lock must be protected root-owned regular file." >&2
        exec 9>&-
        return 1
    fi
    if ! flock -n 9; then
        echo "${MSG[lock_busy]:-Another UCM instance is already running.}" >&2
        exec 9>&-
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# set_locale_messages: populate associative array MSG[] with bilingual strings.
# ---------------------------------------------------------------------------
set_locale_messages() {
    # shellcheck disable=SC2034
    declare -gA MSG
    local lang_code
    lang_code=$(echo "${LANG:-en}" | cut -d'_' -f1)
    if [[ "$lang_code" == "pt" ]]; then
        MSG[start]="Iniciando manutenção do sistema"
        MSG[user]="Usuário alvo"
        MSG[apt_up]="--- Atualizando pacotes APT ---"
        MSG[apt_cln]="--- Limpando caches e órfãos APT ---"
        MSG[rc]="--- Purgando configurações residuais (status rc) ---"
        MSG[snap_up]="--- Atualizando Snaps ---"
        MSG[snap_cln]="--- Removendo revisões antigas do Snap ---"
        MSG[flatpak_up]="--- Atualizando pacotes Flatpak ---"
        MSG[flatpak_cln]="--- Removendo runtimes Flatpak órfãos ---"
        MSG[logs]="--- Limpando logs do Journalctl (mantendo 3 dias / 200M) ---"
        MSG[crash]="--- Limpando relatórios de erro (crash) e temporários antigos ---"
        MSG[user_lvl]="--- Executando manutenção de nível de usuário para"
        MSG[npm]="--- Atualizando pacotes NPM globais ---"
        MSG[uv]="--- Atualizando UV e ferramentas ---"
        MSG[browser]="--- Limpando caches de navegadores ---"
        MSG[chrome]="Cache do Chrome limpo."
        MSG[brave]="Cache do Brave limpo."
        MSG[edge]="Cache do Edge limpo."
        MSG[vivaldi]="Cache do Vivaldi limpo."
        MSG[opera]="Cache do Opera limpo."
        MSG[firefox]="Cache do Firefox limpo."
        MSG[dev_clean]="--- Limpando caches de desenvolvimento (UV, Pip, Node, Rust, Go, Gradle, IDEs, Codex) ---"
        MSG[docker_clean]="--- Limpando objetos não utilizados do Docker ---"
        MSG[gpu_clean]="--- Limpando caches de Shaders de GPU (Mesa, RADV, NVIDIA) ---"
        MSG[thumb]="--- Limpando cache de miniaturas ---"
        MSG[trash]="--- Limpando itens antigos da lixeira do usuário ---"
        MSG[freed]="Variação líquida estimada de espaço livre"
        MSG[lock_busy]="Outra instância do UCM já está em execução. Abortando."
        MSG[end]="Manutenção concluída"
        MSG[log_save]="Log salvo em"
    else
        MSG[start]="Starting system maintenance"
        MSG[user]="Targeting User"
        MSG[apt_up]="--- Updating APT Packages ---"
        MSG[apt_cln]="--- Cleaning APT Caches & Orphans ---"
        MSG[rc]="--- Purging Residual Configs (rc status) ---"
        MSG[snap_up]="--- Updating Snaps ---"
        MSG[snap_cln]="--- Removing Old Snap Revisions ---"
        MSG[flatpak_up]="--- Updating Flatpak Packages ---"
        MSG[flatpak_cln]="--- Removing Unused Flatpak Runtimes ---"
        MSG[logs]="--- Cleaning Journalctl Logs (keeping 3 days / 200M) ---"
        MSG[crash]="--- Cleaning Crash Reports & Stale Temporary Files ---"
        MSG[user_lvl]="--- Executing User-Level Maintenance for"
        MSG[npm]="--- Updating Global NPM Packages ---"
        MSG[uv]="--- Updating UV & Tools ---"
        MSG[browser]="--- Cleaning Browser Caches ---"
        MSG[chrome]="Chrome cache cleaned."
        MSG[brave]="Brave cache cleaned."
        MSG[edge]="Edge cache cleaned."
        MSG[vivaldi]="Vivaldi cache cleaned."
        MSG[opera]="Opera cache cleaned."
        MSG[firefox]="Firefox cache cleaned."
        MSG[dev_clean]="--- Cleaning Developer Caches (UV, Pip, Node, Rust, Go, Gradle, IDEs, Codex) ---"
        MSG[docker_clean]="--- Cleaning Docker unused objects ---"
        MSG[gpu_clean]="--- Cleaning GPU Shader Caches (Mesa, RADV, NVIDIA) ---"
        MSG[thumb]="--- Cleaning Thumbnail Cache ---"
        MSG[trash]="--- Cleaning stale items from User Trash ---"
        MSG[freed]="Estimated net free space delta"
        MSG[lock_busy]="Another UCM instance is already running. Exiting."
        MSG[end]="Maintenance completed"
        MSG[log_save]="Log saved at"
    fi
}

# ---------------------------------------------------------------------------
# validate_output_path: reject symlinks (target or any ancestor) and
# non-regular existing targets (FIFOs, devices, directories, sockets).
# ---------------------------------------------------------------------------
validate_output_path() {
    local target="$1"
    local label="${2:-output}"
    if [[ -z "$target" ]]; then
        echo "Error: empty $label path." >&2
        return 1
    fi
    if [[ "$target" != /* ]]; then
        target="$PWD/$target"
    fi
    if [[ -L "$target" ]] || path_has_symlink_component "$target" "/"; then
        echo "Error: $label path '$target' must not contain symlinks." >&2
        return 1
    fi
    if [[ -e "$target" && ! -f "$target" ]]; then
        echo "Error: $label path '$target' exists and is not a regular file." >&2
        return 1
    fi
    if [[ "$EUID" -eq 0 ]]; then
        _is_safe_group_write() {
            local path_checked="$1"
            local gid="$2"
            [[ "$gid" -eq 0 ]] && return 0
            # On Ubuntu/Debian, /var/log is 0775 root:syslog; allow ONLY /var/log
            # when group is 'syslog', has no supplementary members, and no human UID uses it as primary GID.
            if [[ "$path_checked" == "/var/log" ]]; then
                local grp_entry grp_name grp_members
                grp_entry="$(getent group "$gid" 2>/dev/null)" || return 1
                grp_name="$(printf '%s\n' "$grp_entry" | cut -d: -f1)"
                grp_members="$(printf '%s\n' "$grp_entry" | cut -d: -f4)"
                if [[ "$grp_name" == "syslog" && -z "$grp_members" ]]; then
                    local passwd_out
                    passwd_out="$(getent passwd 2>/dev/null)" || return 1
                    if printf '%s\n' "$passwd_out" | awk -F: -v g="$gid" '$3 >= 1000 && $4 == g { found=1 } END { exit found + 0 }'; then
                        return 0
                    fi
                fi
            fi
            return 1
        }

        if [[ -e "$target" ]]; then
            local file_uid file_gid file_perm
            file_uid="$(stat -c '%u' "$target" 2>/dev/null || echo 1)"
            file_gid="$(stat -c '%g' "$target" 2>/dev/null || echo 65534)"
            file_perm="$(stat -c '%a' "$target" 2>/dev/null || echo 777)"
            if [[ "$file_uid" -ne 0 ]] || (( (8#$file_perm & 0002) != 0 )) || { (( (8#$file_perm & 0020) != 0 )) && [[ "$file_gid" -ne 0 ]]; }; then
                echo "Error: as root, existing $label file '$target' has unsafe ownership or permissions." >&2
                return 1
            fi
        fi

        # Walk every existing ancestor up to '/' and require root ownership,
        # no world-write, and no non-root group-write (with strict exception for /var/log).
        local anc
        anc="$(dirname "$target")"
        while [[ -n "$anc" && "$anc" != "." ]]; do
            if [[ -e "$anc" ]]; then
                if [[ -L "$anc" || ! -d "$anc" ]]; then
                    echo "Error: ancestor '$anc' of $label path '$target' is not a safe directory." >&2
                    return 1
                fi
                local anc_uid anc_gid anc_perm
                anc_uid="$(stat -c '%u' "$anc" 2>/dev/null || echo 1)"
                anc_gid="$(stat -c '%g' "$anc" 2>/dev/null || echo 65534)"
                anc_perm="$(stat -c '%a' "$anc" 2>/dev/null || echo 777)"
                if [[ "$anc_uid" -ne 0 ]] || (( (8#$anc_perm & 0002) != 0 )) || { (( (8#$anc_perm & 0020) != 0 )) && ! _is_safe_group_write "$anc" "$anc_gid"; }; then
                    echo "Error: as root, ancestor '$anc' of $label path must be owned by root without unsafe group/world write." >&2
                    return 1
                fi
            fi
            [[ "$anc" == "/" ]] && break
            anc="$(dirname "$anc")"
        done
    fi
    return 0
}

# ---------------------------------------------------------------------------
# tee_to_log: redirect stdout/stderr via a private FIFO to tee, avoiding
# process-substitution races and /tmp leaks.
# ---------------------------------------------------------------------------
tee_to_log() {
    LOG_FILE="${LOG_FILE:-/var/log/ucm_maintenance.log}"
    validate_output_path "$LOG_FILE" "log" || return 1

    local log_dir
    log_dir="$(dirname "$LOG_FILE")"
    mkdir -p "$log_dir" || return 1
    validate_output_path "$LOG_FILE" "log" || return 1

    if [[ ! -e "$LOG_FILE" ]]; then
        if [[ "$EUID" -eq 0 ]]; then
            install -m 0640 /dev/null "$LOG_FILE" || return 1
        else
            install -m 0600 /dev/null "$LOG_FILE" || return 1
        fi
    fi

    UCM_TMP_DIR="$(mktemp -d -t ucm_runtime_XXXXXX)" || {
        echo "Error: mktemp failed to create private runtime directory." >&2
        return 1
    }
    chmod 0700 "$UCM_TMP_DIR"

    UCM_LOG_FIFO="$UCM_TMP_DIR/log.fifo"
    mkfifo -m 0600 "$UCM_LOG_FIFO" || return 1

    local tee_targets=("$LOG_FILE")
    if [[ -n "${REPORT_PATH:-}" ]]; then
        CURRENT_RUN_LOG="$UCM_TMP_DIR/current_run.log"
        install -m 0600 /dev/null "$CURRENT_RUN_LOG" || return 1
        tee_targets+=("$CURRENT_RUN_LOG")
    else
        CURRENT_RUN_LOG=""
    fi

    exec 3>&1 4>&2
    tee -a "${tee_targets[@]}" < "$UCM_LOG_FIFO" >&3 &
    UCM_TEE_PID=$!
    exec >"$UCM_LOG_FIFO" 2>&1
    UCM_LOGGING_ACTIVE=true
    return 0
}

# ---------------------------------------------------------------------------
# finalize_logging: close FIFO writer, restore stdout/stderr, and wait for tee.
# IMPORTANT: Never wrap a call to this function in a redirection (e.g. 2>/dev/null),
# because Bash saves the old fd pointing to the FIFO until the function returns,
# which prevents EOF and deadlocks `wait`.
# ---------------------------------------------------------------------------
finalize_logging() {
    local tee_rc=0
    if [[ "${UCM_LOGGING_ACTIVE:-false}" == true ]]; then
        UCM_LOGGING_ACTIVE=false
        exec 1>&3 2>&4 3>&- 4>&-
        if [[ -n "${UCM_TEE_PID:-}" ]]; then
            wait "$UCM_TEE_PID" || tee_rc=$?
            UCM_TEE_PID=""
        fi
    fi
    return "$tee_rc"
}

# ---------------------------------------------------------------------------
# cleanup_runtime: safe EXIT cleanup for temporary FIFO/runtime directory.
# ---------------------------------------------------------------------------
cleanup_runtime() {
    finalize_logging || true
    if [[ -n "${UCM_TMP_DIR:-}" && -d "$UCM_TMP_DIR" ]]; then
        rm -rf -- "$UCM_TMP_DIR"
        UCM_TMP_DIR=""
    fi
}

# ---------------------------------------------------------------------------
# run_cmd: execute a command, or only print it when DRY_RUN=true.
# ---------------------------------------------------------------------------
run_cmd() {
    if [[ "${DRY_RUN:-false}" == true ]]; then
        printf '[DRY-RUN] '
        printf '%q ' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

# ---------------------------------------------------------------------------
# run_cmd_quiet: like run_cmd, but silences output ONLY when actually executing,
# so DRY_RUN always displays the command clearly.
# ---------------------------------------------------------------------------
run_cmd_quiet() {
    if [[ "${DRY_RUN:-false}" == true ]]; then
        run_cmd "$@"
        return 0
    fi
    "$@" &>/dev/null
}

# ---------------------------------------------------------------------------
# batch_empty_dirs: Data-Oriented vectorized directory contents cleanup.
# Filters existing non-symlink directories (with confinement check if
# UCM_CONFINEMENT_BASE is set) and executes `find -xdev -mindepth 1 -delete`,
# which enforces -xdev across the entire subtree without invoking rm -rf.
# Return codes:
#   0 = at least one directory existed and cleanup succeeded
#   2 = no target directories existed (nothing to do, not an error)
#   1 = cleanup failed
# ---------------------------------------------------------------------------
batch_empty_dirs() {
    local base="${UCM_CONFINEMENT_BASE:-}"
    local existing=()
    local d
    for d in "$@"; do
        if is_safe_dir_under "$base" "$d"; then
            existing+=("$d")
        fi
    done
    if [[ ${#existing[@]} -eq 0 ]]; then
        return 2
    fi
    if run_cmd find "${existing[@]}" -xdev -mindepth 1 -delete; then
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# get_avail_kb: return available space in KiB on the given path (default /).
# ---------------------------------------------------------------------------
get_avail_kb() {
    local target="${1:-/}"
    local val
    val="$(df -Pk "$target" 2>/dev/null | awk 'NR==2 {print $4}')"
    if [[ "$val" =~ ^[0-9]+$ ]]; then
        echo "$val"
    else
        echo ""
    fi
}

# ---------------------------------------------------------------------------
# process_is_running: check if a process matching pattern is running for the
# current effective UID.
# Return codes:
#   0 = matching process is running
#   1 = confirmed NO matching process is running (safe to clean)
#   2 = inspection unavailable or inconclusive (fail closed: skip cleanup)
# ---------------------------------------------------------------------------
process_is_running() {
    local pattern="$1"
    if [[ "${UCM_DRYRUN_UID_MISMATCH:-false}" == true ]]; then
        return 2
    fi
    if ! command -v pgrep &>/dev/null; then
        return 2
    fi
    local rc=0
    pgrep -u "$(id -u)" -f "$pattern" &>/dev/null || rc=$?
    if (( rc == 0 )); then
        return 0
    elif (( rc == 1 )); then
        return 1
    fi
    return 2
}

# ---------------------------------------------------------------------------
# estimate_dirs_human: estimate total disk usage of already-validated dirs
# using du -skx (no symlink traversal). Prints "~1.2 GiB" / "~45.0 MiB" or empty.
# ---------------------------------------------------------------------------
estimate_dirs_human() {
    if [[ "${UCM_ESTIMATE_SKIPPED:-false}" != true ]] || [[ $# -eq 0 ]]; then
        return 0
    fi
    if ! command -v du &>/dev/null; then
        return 0
    fi
    local total_kb
    total_kb="$(du -skx "$@" 2>/dev/null | awk '{s+=$1} END {if (NR>0) print s}')"
    if [[ ! "$total_kb" =~ ^[0-9]+$ ]] || (( total_kb == 0 )); then
        return 0
    fi
    if (( total_kb >= 1048576 )); then
        LC_ALL=C awk -v kb="$total_kb" 'BEGIN { printf "~%.1f GiB", kb/1048576 }'
    elif (( total_kb >= 1024 )); then
        LC_ALL=C awk -v kb="$total_kb" 'BEGIN { printf "~%.1f MiB", kb/1024 }'
    else
        printf '~%d KiB' "$total_kb"
    fi
}

# ---------------------------------------------------------------------------
# format_signed_delta_kb: format signed KiB delta for per-stage telemetry.
# ---------------------------------------------------------------------------
format_signed_delta_kb() {
    local before_kb="${1:-}"
    local after_kb="${2:-}"
    if [[ ! "$before_kb" =~ ^[0-9]+$ || ! "$after_kb" =~ ^[0-9]+$ ]]; then
        echo "N/A"
        return 0
    fi
    local diff_kb=$(( 10#$after_kb - 10#$before_kb ))
    if (( diff_kb == 0 )); then
        echo "0.0 MiB"
        return 0
    fi
    local sign="+"
    local abs_kb="$diff_kb"
    if (( diff_kb < 0 )); then
        sign="-"
        abs_kb=$(( -diff_kb ))
    fi
    if (( abs_kb >= 1048576 )); then
        LC_ALL=C awk -v s="$sign" -v kb="$abs_kb" 'BEGIN { printf "%s%.2f GiB\n", s, kb/1048576 }'
    else
        LC_ALL=C awk -v s="$sign" -v kb="$abs_kb" 'BEGIN { printf "%s%.1f MiB\n", s, kb/1024 }'
    fi
}

# ---------------------------------------------------------------------------
# format_reclaimed_space: format KiB delta into human-readable MB/GB.
# ---------------------------------------------------------------------------
format_reclaimed_space() {
    local before_kb="${1:-}"
    local after_kb="${2:-}"
    if [[ ! "$before_kb" =~ ^[0-9]+$ || ! "$after_kb" =~ ^[0-9]+$ ]]; then
        echo "N/A"
        return 0
    fi
    local diff_kb=$(( 10#$after_kb - 10#$before_kb ))
    if (( diff_kb == 0 )); then
        echo "0 MB"
        return 0
    fi
    if (( diff_kb < 0 )); then
        local abs_kb=$(( -diff_kb ))
        LC_ALL=C awk -v kb="$abs_kb" 'BEGIN { printf "0 MB (net change: -%.1f MB)\n", kb/1024 }'
        return 0
    fi
    if (( diff_kb >= 1048576 )); then
        LC_ALL=C awk -v kb="$diff_kb" 'BEGIN { printf "%.2f GB (%d MB)\n", kb/1048576, kb/1024 }'
    else
        LC_ALL=C awk -v kb="$diff_kb" 'BEGIN { printf "%.1f MB\n", kb/1024 }'
    fi
}

# ---------------------------------------------------------------------------
# _ucm_resolve_prefix: normalize root prefix ("" for /, or absolute dir).
# ---------------------------------------------------------------------------
_ucm_resolve_prefix() {
    local prefix="${1:-/}"
    if [[ "$prefix" == "/" ]]; then
        echo ""
    else
        echo "${prefix%/}"
    fi
}

# ---------------------------------------------------------------------------
# _validate_install_tree: ensure no target or intermediate directory inside
# root_prefix is a symlink before touching any file.
# ---------------------------------------------------------------------------
_validate_install_tree() {
    local root_prefix="$1"
    local stop_at="${root_prefix:-/}"
    if [[ -n "$root_prefix" ]]; then
        if [[ -L "$root_prefix" ]] || path_has_symlink_component "$root_prefix" "/"; then
            echo "Error: installation root '$root_prefix' must not contain symlinks." >&2
            return 1
        fi
    fi
    local rel
    for rel in "var/lib/ucm" "var/lib/ucm/prune" "var/lib/ucm/prune/runs" "var/lib/ucm/prune/used-authorizations" "$UCM_LIB_REL/lib/maintenance_bridge.py" "$UCM_LIB_REL/gui/maintenance.py" "$UCM_LIB_REL/lib/prune_ops.sh" "$UCM_LIB_REL/lib/prune_audit.sh" "$UCM_LIB_REL/lib/gpu_health.sh" "$UCM_LIB_REL" "$UCM_LIB_REL/lib" "$UCM_LIB_REL/prune" "$UCM_LIB_REL/prune/catalog.json" "$UCM_LIB_REL/prune/planner.py" "$UCM_LIB_REL/prune/transaction.py" "$UCM_LIB_REL/prune/helper.sh" "$UCM_POLICY_REL" "$UCM_LIB_REL/gui" "$UCM_LIB_REL/gui/app.py" "$UCM_LIB_REL/gui/controller.py" "$UCM_GUI_BIN_REL" "$UCM_GUI_DESKTOP_REL" "$UCM_LIB_REL/$UCM_MARKER_FILE" "$UCM_BIN_REL" "$UCM_CRON_REL" "$UCM_LEGACY_CRON_REL" "$UCM_LOGROTATE_REL" "$UCM_SYSTEMD_REL" "$UCM_DEFAULT_LOG_REL"; do
        local full="${root_prefix}/${rel}"
        if [[ -L "$full" ]] || path_has_symlink_component "$full" "$stop_at"; then
            echo "Error: installation path '$full' contains a symlink component." >&2
            return 1
        fi
    done
    return 0
}

# GUI dependencies (standard Ubuntu package names only).
gui_missing_dependencies() {
    local package
    for package in python3-gi gir1.2-gtk-4.0 gir1.2-adw-1; do
        if [[ "$(/usr/bin/dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" != "install ok installed" ]]; then
            printf '%s\n' "$package"
        fi
    done
}

gui_confirm_dependencies() {
    local answer
    [[ -t 0 ]] || { echo "GUI dependencies missing; interactive confirmation required." >&2; return 1; }
    read -r -p "Install ONLY the missing GUI packages and required dependencies? [y/N]: " answer || return 1
    case "${answer,,}" in y|yes|s|sim) return 0;; *) return 1;; esac
}

gui_install_dependencies() {
    /usr/bin/apt-get install -y --no-install-recommends --no-remove -- "$@"
}

gui_import_ready() {
    /usr/bin/python3 -I -B -c 'import gi; gi.require_version("Gtk","4.0"); gi.require_version("Adw","1"); from gi.repository import Gtk, Adw'
}

ensure_gui_dependencies() {
    local -a missing=()
    mapfile -t missing < <(gui_missing_dependencies)
    if (( ${#missing[@]} )); then
        printf 'Missing GUI packages: %s\n' "${missing[*]}"
        gui_confirm_dependencies || { echo "GUI installation cancelled; no packages installed." >&2; return 1; }
        gui_install_dependencies "${missing[@]}" || return 1
        mapfile -t missing < <(gui_missing_dependencies)
        (( ${#missing[@]} == 0 )) || return 1
    fi
    gui_import_ready || { echo "GTK4/libadwaita could not be loaded; GUI not installed." >&2; return 1; }
}

# ---------------------------------------------------------------------------
# install_ucm: install UCM into fixed paths under root_prefix (default /).
# ---------------------------------------------------------------------------
install_ucm() {
    local src="$1"
    local root_prefix
    root_prefix="$(_ucm_resolve_prefix "${2:-/}")"
    local project_dir
    project_dir="$(cd "$(dirname "$src")" && pwd)"

    _validate_install_tree "$root_prefix" || return 1

    local lib_dir="${root_prefix}/${UCM_LIB_REL}"
    local bin_path="${root_prefix}/${UCM_BIN_REL}"
    local cron_path="${root_prefix}/${UCM_CRON_REL}"
    local legacy_cron="${root_prefix}/${UCM_LEGACY_CRON_REL}"
    local logrotate_path="${root_prefix}/${UCM_LOGROTATE_REL}"
    local systemd_dir="${root_prefix}/${UCM_SYSTEMD_REL}"

    # GUI is opt-in on a new install; preserve an existing GUI on upgrades.
    local gui=false
    if [[ "${3:-}" == --with-gui || -f "$root_prefix/$UCM_GUI_DESKTOP_REL" ]]; then
        gui=true

    fi

    # Production destinations must already be trusted, or not yet exist.
    # Test prefixes are isolated fixtures; never chown outside a real install.
    local -a ownership=()
    local target meta owner group mode
    if [[ -z "$root_prefix" ]]; then
        [[ "$EUID" -eq 0 ]] || return 1
        ownership=(-o root -g root)
        local -a gui_targets=()
        if [[ "$gui" == true ]]; then
            gui_targets=(/usr/local/bin /usr/share/applications "$lib_dir/gui")
        fi
        for target in / /usr /usr/local /usr/local/lib "$lib_dir" "$lib_dir/lib" "$lib_dir/prune" "${gui_targets[@]}" \
            /usr/share /usr/share/polkit-1 /usr/share/polkit-1/actions /var /var/lib \
            /var/lib/ucm /var/lib/ucm/prune /var/lib/ucm/prune/runs /var/lib/ucm/prune/used-authorizations; do
            [[ ! -L "$target" ]] || return 1
            [[ -e "$target" ]] || continue
            [[ -d "$target" ]] || return 1
            meta=$(stat -c '%u %g %a' -- "$target") || return 1
            read -r owner group mode <<< "$meta"
            [[ "$owner" == 0 && "$group" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
            (( (8#$mode & 0022) == 0 )) || return 1
        done
        # History is never made accessible to other users, even for upgrades.
        for target in /var/lib/ucm /var/lib/ucm/prune /var/lib/ucm/prune/runs /var/lib/ucm/prune/used-authorizations; do
            [[ ! -e "$target" ]] || [[ "$(stat -c %a -- "$target")" == 700 ]] || return 1
        done
    fi
    if [[ "$gui" == true && -z "$root_prefix" ]]; then
        ensure_gui_dependencies || return 1
    fi
    install -d "${ownership[@]}" -m 700 "$root_prefix/var/lib/ucm" "$root_prefix/var/lib/ucm/prune" \
        "$root_prefix/var/lib/ucm/prune/runs" "$root_prefix/var/lib/ucm/prune/used-authorizations" || return 1

    echo "Installing UCM application to $lib_dir..."
    mkdir -p "$(dirname "$lib_dir")" "$(dirname "$bin_path")" "$(dirname "$logrotate_path")" "$systemd_dir"
    install -d "${ownership[@]}" -m 755 "$lib_dir" "$lib_dir/lib" || return 1
    install -m 755 "${ownership[@]}" "$project_dir/ucm.sh" "$lib_dir/ucm.sh" || return 1
    install -m 644 "${ownership[@]}" "$project_dir"/lib/*.sh "$project_dir/lib/maintenance_bridge.py" "$lib_dir/lib/" || return 1
    install -d "${ownership[@]}" -m 755 "$lib_dir/prune" || return 1
    install -m 644 "${ownership[@]}" "$project_dir/prune/catalog.json" "$project_dir/prune/planner.py" "$project_dir/prune/transaction.py" "$lib_dir/prune/" || return 1
    install -m 755 "${ownership[@]}" "$project_dir/prune/helper.sh" "$lib_dir/prune/helper.sh" || return 1
    install -d "${ownership[@]}" -m 755 "$root_prefix/usr/share/polkit-1/actions" || return 1
    install -m 644 "${ownership[@]}" "$project_dir/polkit/org.giatti.ucm.prune.policy" "$root_prefix/$UCM_POLICY_REL" || return 1
    if [[ "$gui" == true ]]; then
        install -d "${ownership[@]}" -m 755 "$lib_dir/gui" "$root_prefix/usr/local/bin" "$root_prefix/usr/share/applications" || return 1
        install -m 644 "${ownership[@]}" "$project_dir/gui/app.py" "$project_dir/gui/controller.py" "$project_dir/gui/maintenance.py" "$lib_dir/gui/" || return 1
        install -m 755 "${ownership[@]}" "$project_dir/gui/ucm-gui" "$root_prefix/$UCM_GUI_BIN_REL" || return 1
        install -m 644 "${ownership[@]}" "$project_dir/gui/ucm.desktop" "$root_prefix/$UCM_GUI_DESKTOP_REL" || return 1
    fi
    if [[ -f "$lib_dir/lib/user_maint.sh" ]]; then
        chmod 755 "$lib_dir/lib/user_maint.sh"
    fi
    printf 'version=%s\n' "$UCM_VERSION" > "$lib_dir/$UCM_MARKER_FILE"
    chmod 644 "$lib_dir/$UCM_MARKER_FILE"

    if [[ -f "$project_dir/logrotate_ucm" ]]; then
        install -m 644 "$project_dir/logrotate_ucm" "$logrotate_path"
    fi

    cat > "$bin_path" <<'EOF'
#!/usr/bin/env bash
exec /usr/local/lib/ucm/ucm.sh "$@"
EOF
    chmod 755 "$bin_path"

    local use_systemd=false
    if [[ -f "$project_dir/systemd/ucm.service" && -f "$project_dir/systemd/ucm.timer" ]]; then
        install -m 644 "$project_dir/systemd/ucm.service" "$systemd_dir/ucm.service"
        install -m 644 "$project_dir/systemd/ucm.timer" "$systemd_dir/ucm.timer"
        if [[ -z "$root_prefix" && -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
            if systemctl daemon-reload && systemctl enable --now ucm.timer; then
                use_systemd=true
                echo "Systemd timer (ucm.timer) enabled and started successfully."
            else
                echo "Warning: failed to enable systemd timer; falling back to cron." >&2
            fi
        fi
    fi

    # Install cron fallback ONLY when systemd timer was not enabled
    rm -f "$legacy_cron" 2>/dev/null || true
    if [[ "$use_systemd" == true ]]; then
        rm -f "$cron_path" 2>/dev/null || true
    else
        mkdir -p "$(dirname "$cron_path")"
        cat > "$cron_path" <<'EOF'
#!/usr/bin/env bash
if [[ -d /run/systemd/system ]] && command -v systemctl &>/dev/null && systemctl is-active --quiet ucm.timer; then
    exit 0
fi
exec /usr/local/sbin/ucm.sh --yes --log /var/log/ucm_maintenance.log
EOF
        chmod 755 "$cron_path"
    fi

    if [[ -z "$root_prefix" && "$EUID" -eq 0 ]]; then
        chown root:root "$lib_dir/$UCM_MARKER_FILE"
        chown root:root "$bin_path" "$root_prefix/$UCM_POLICY_REL"
        [[ -f "$logrotate_path" ]] && chown root:root "$logrotate_path"
        [[ -f "$systemd_dir/ucm.service" ]] && chown root:root "$systemd_dir/ucm.service" "$systemd_dir/ucm.timer"
        [[ -f "$cron_path" ]] && chown root:root "$cron_path"
    fi

    echo "Installation complete!"
}

# ---------------------------------------------------------------------------
# uninstall_ucm: safely remove installed UCM files under root_prefix.
# Validates symlinks and the installation marker BEFORE deleting anything.
# ---------------------------------------------------------------------------
uninstall_ucm() {
    local root_prefix
    root_prefix="$(_ucm_resolve_prefix "${1:-/}")"

    _validate_install_tree "$root_prefix" || return 1

    local lib_dir="${root_prefix}/${UCM_LIB_REL}"
    local bin_path="${root_prefix}/${UCM_BIN_REL}"
    local cron_path="${root_prefix}/${UCM_CRON_REL}"
    local legacy_cron="${root_prefix}/${UCM_LEGACY_CRON_REL}"
    local logrotate_path="${root_prefix}/${UCM_LOGROTATE_REL}"
    local systemd_dir="${root_prefix}/${UCM_SYSTEMD_REL}"
    local default_log="${root_prefix}/${UCM_DEFAULT_LOG_REL}"

    # Verify installation marker (must be a regular non-symlink file) BEFORE removing any file
    if [[ -d "$lib_dir" && ( ! -f "$lib_dir/$UCM_MARKER_FILE" || -L "$lib_dir/$UCM_MARKER_FILE" ) ]]; then
        echo "Error: refusing to uninstall; '$lib_dir' exists without valid UCM installation marker ($UCM_MARKER_FILE)." >&2
        return 1
    fi

    echo "Uninstalling UCM..."

    if [[ -z "$root_prefix" && -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
        systemctl disable --now ucm.timer 2>/dev/null || true
    fi
    rm -f "$systemd_dir/ucm.timer" "$systemd_dir/ucm.service"
    if [[ -z "$root_prefix" && -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
        systemctl daemon-reload 2>/dev/null || true
    fi

    rm -f "$cron_path" "$legacy_cron" "$bin_path" "$logrotate_path" "$root_prefix/$UCM_POLICY_REL" "$root_prefix/$UCM_GUI_BIN_REL" "$root_prefix/$UCM_GUI_DESKTOP_REL"
    if [[ -f "$default_log" && ! -L "$default_log" ]]; then
        rm -f "$default_log" 2>/dev/null || true
    fi

    if [[ -d "$lib_dir" && ! -L "$lib_dir" && -f "$lib_dir/$UCM_MARKER_FILE" ]]; then
        rm -rf -- "$lib_dir"
    fi

    echo "Uninstallation complete. Logs, systemd units, and cron script removed."
}

# ---------------------------------------------------------------------------
# confirm_action: prompt the user for confirmation unless dry-run or -y.
# ---------------------------------------------------------------------------
confirm_action() {
    local prompt_msg="$1"
    if [[ "${DRY_RUN:-false}" == true ]]; then
        echo "[DRY-RUN] $prompt_msg"
        return 0
    fi
    if [[ "${ASSUME_YES:-false}" == true ]]; then
        echo "$prompt_msg yes"
        return 0
    fi
    local answer=""
    read -rp "$prompt_msg (y/N): " answer || return 1
    [[ "$answer" == "y" || "$answer" == "Y" ]]
}

# Export functions for subscripts that source this file
export -f require_root validate_nonneg_int path_has_symlink_component is_safe_dir_under process_is_running estimate_dirs_human acquire_ucm_lock set_locale_messages validate_output_path tee_to_log finalize_logging cleanup_runtime run_cmd run_cmd_quiet batch_empty_dirs get_avail_kb format_signed_delta_kb format_reclaimed_space _ucm_resolve_prefix _validate_install_tree install_ucm uninstall_ucm confirm_action
