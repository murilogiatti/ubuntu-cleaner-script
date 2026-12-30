#!/usr/bin/env bash

# system_extra.sh – Clean user trash (by DeletionDate in .trashinfo), manage Flatpak, and check system orphans

clean_user_trash() {
    local user_home="$1"
    local max_age_days="${2:-${TRASH_MAX_AGE:-7}}"
    local failures=0
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    declare -gA MSG 2>/dev/null || true

    if ! validate_nonneg_int "$max_age_days" 36500; then
        echo "Error: invalid trash max age '$max_age_days' (expected base-10 integer 0..36500)." >&2
        return 1
    fi

    local trash_msg="--- Cleaning stale items from User Trash ---"
    if [[ -v MSG[trash] ]]; then trash_msg="${MSG[trash]}"; fi

    local trash_dir="$user_home/.local/share/Trash"
    if ! is_safe_dir_under "$user_home" "$trash_dir"; then
        return 0
    fi

    mount_safe "$user_home" "$trash_dir" || return 0
    local section
    for section in "$trash_dir"/{files,info,expunged}; do
        if [[ -e "$section" || -L "$section" ]]; then
            is_safe_dir_under "$user_home" "$section" || { echo "Skipping unsafe Trash layout." >&2; return 0; }
        fi
    done
    echo "$trash_msg"

    # Only explicit "0" empties the entire trash
    if [[ "$max_age_days" == "0" ]]; then
        local rc=0 UCM_BATCH_MODE=empty
        export UCM_BATCH_MODE
        if [[ -d "$trash_dir/files" || -d "$trash_dir/info" || -d "$trash_dir/expunged" ]]; then
            batch_empty_dirs "$trash_dir/files" "$trash_dir/info" "$trash_dir/expunged" || rc=$?
        else
            batch_empty_dirs "$trash_dir" || rc=$?
        fi
        (( rc != 1 ))
        return $?
    fi

    # Retention mode (max_age_days > 0): evaluate strict ISO DeletionDate from .trashinfo
    # so recently deleted files with old mtime are NEVER deleted prematurely.
    local info_dir="$trash_dir/info"
    local files_dir="$trash_dir/files"
    if ! is_safe_dir_under "$user_home" "$info_dir" || ! is_safe_dir_under "$user_home" "$files_dir"; then
        return 0
    fi

    local now_epoch cutoff_epoch
    now_epoch="$(date +%s)"
    cutoff_epoch=$(( now_epoch - (10#$max_age_days * 86400) ))

    local info_file del_line del_date del_epoch base_name item_name item_path
    while IFS= read -r -d '' info_file; do
        [[ -f "$info_file" && ! -L "$info_file" ]] || continue
        del_line="$(grep -m1 '^DeletionDate=' "$info_file" 2>/dev/null || true)"
        del_date="${del_line#DeletionDate=}"
        del_date="${del_date%$'\r'}"
        # Require strict FreeDesktop ISO-8601 timestamp (YYYY-MM-DDTHH:MM:SS)
        [[ "$del_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] || continue
        del_epoch="$(date -d "$del_date" +%s 2>/dev/null || true)"
        [[ "$del_epoch" =~ ^[0-9]+$ ]] || continue

        if (( del_epoch <= cutoff_epoch )); then
            base_name="$(basename "$info_file")"
            item_name="${base_name%.trashinfo}"
            item_path="$files_dir/$item_name"

            if [[ -n "$item_name" && "$item_name" != "." && "$item_name" != ".." ]]; then
                if [[ -L "$item_path" || -f "$item_path" ]]; then
                    confined_cleanup unlink "$user_home" "$item_path" || { ((failures++)); continue; }
                elif [[ -d "$item_path" ]]; then
                    if is_safe_dir_under "$files_dir" "$item_path"; then
                        confined_cleanup tree "$user_home" "$item_path" || { ((failures++)); continue; }
                    else
                        continue
                    fi
                fi
                confined_cleanup unlink "$user_home" "$info_file" || ((failures++))
            fi
        fi
    done < <(find "$info_dir" -xdev -mindepth 1 -maxdepth 1 -type f -name '*.trashinfo' -print0 2>/dev/null)

    (( failures == 0 ))
}

flatpak_maintenance() {
    if ! command -v flatpak &>/dev/null; then
        return 2
    fi
    local failures=0
    declare -gA MSG 2>/dev/null || true

    local flatpak_up="--- Updating Flatpak Packages ---"
    local flatpak_cln="--- Removing Unused Flatpak Runtimes ---"
    if [[ -v MSG[flatpak_up] ]]; then flatpak_up="${MSG[flatpak_up]}"; fi
    if [[ -v MSG[flatpak_cln] ]]; then flatpak_cln="${MSG[flatpak_cln]}"; fi

    echo "$flatpak_up"
    run_cmd flatpak update --system -y --noninteractive || ((failures++))

    echo "$flatpak_cln"
    run_cmd flatpak uninstall --system --unused -y --noninteractive || ((failures++))

    (( failures == 0 ))
}

flatpak_user_maintenance() {
    if ! command -v flatpak &>/dev/null; then
        return 0
    fi
    local failures=0
    run_cmd flatpak update --user -y --noninteractive || ((failures++))
    run_cmd flatpak uninstall --user --unused -y --noninteractive || ((failures++))
    (( failures == 0 ))
}

clean_flatpak_user_cache() {
    local user_home="$1"
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    local var_app="$user_home/.var/app"
    if is_safe_dir_under "$user_home" "$var_app"; then
        if [[ "${UCM_DRYRUN_UID_MISMATCH:-false}" == true ]]; then
            echo "Skipping Flatpak user cache cleanup (UID mismatch in dry-run; process check inconclusive)."
            return 0
        fi
        if ! command -v flatpak &>/dev/null; then
            echo "Skipping Flatpak user cache cleanup (flatpak binary unavailable to inspect running apps)."
            return 0
        fi
        local running_apps=""
        if ! running_apps="$(flatpak ps --columns=application 2>/dev/null)"; then
            echo "Skipping Flatpak user cache cleanup (unable to inspect running Flatpak apps)."
            return 0
        fi

        local cache_dirs=()
        local app_dir app_id
        for app_dir in "$var_app"/*; do
            app_id="$(basename "$app_dir")"
            if [[ -n "$running_apps" ]] && printf '%s\n' "$running_apps" | grep -Fxq "$app_id"; then
                echo "Skipping Flatpak cache for $app_id (running)."
                continue
            fi
            if is_safe_dir_under "$user_home" "$app_dir" && is_safe_dir_under "$user_home" "$app_dir/cache"; then
                cache_dirs+=("$app_dir/cache")
            fi
        done
        if [[ ${#cache_dirs[@]} -gt 0 ]]; then
            local rc=0
            batch_empty_dirs "${cache_dirs[@]}" || rc=$?
            (( rc != 1 ))
            return $?
        fi
    fi
    return 0
}

system_orphan_cleanup() {
    # Advisory check only; never delete /usr/local/lib/ollama or run groupdel automatically.
    if ! command -v ollama &>/dev/null && [[ ! -x /usr/local/bin/ollama ]]; then
        if [[ -d /usr/local/lib/ollama && ! -L /usr/local/lib/ollama ]]; then
            echo "Advisory: /usr/local/lib/ollama exists while ollama binary was not found in PATH. Remove manually if no longer needed."
        fi
    fi
    return 0
}
