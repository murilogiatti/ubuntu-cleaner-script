#!/usr/bin/env bash

# system_extra.sh – Clean user trash, manage Flatpak packages, and clean system orphans

clean_user_trash() {
    local user_home="$1"
    declare -gA MSG 2>/dev/null || true

    local trash_msg="--- Emptying User Trash ---"
    if [[ -v MSG[trash] ]]; then trash_msg="${MSG[trash]}"; fi

    local trash_dir="$user_home/.local/share/Trash"
    if [[ -d "$trash_dir" ]]; then
        echo "$trash_msg"
        if [[ -d "$trash_dir/files" || -d "$trash_dir/info" || -d "$trash_dir/expunged" ]]; then
            batch_empty_dirs "$trash_dir/files" "$trash_dir/info" "$trash_dir/expunged" || true
        else
            batch_empty_dirs "$trash_dir" || true
        fi
    fi
}

flatpak_maintenance() {
    if ! command -v flatpak &>/dev/null; then
        return 0
    fi
    declare -gA MSG 2>/dev/null || true

    local flatpak_up="--- Updating Flatpak Packages ---"
    local flatpak_cln="--- Removing Unused Flatpak Runtimes ---"
    if [[ -v MSG[flatpak_up] ]]; then flatpak_up="${MSG[flatpak_up]}"; fi
    if [[ -v MSG[flatpak_cln] ]]; then flatpak_cln="${MSG[flatpak_cln]}"; fi

    echo "$flatpak_up"
    run_cmd flatpak update -y --noninteractive 2>/dev/null || true

    echo "$flatpak_cln"
    run_cmd flatpak uninstall --unused -y --noninteractive 2>/dev/null || true
}

clean_flatpak_user_cache() {
    local user_home="$1"
    local var_app="$user_home/.var/app"
    if [[ -d "$var_app" ]]; then
        local cache_dirs=()
        local app_dir
        for app_dir in "$var_app"/*; do
            if [[ -d "$app_dir/cache" ]]; then
                cache_dirs+=("$app_dir/cache")
            fi
        done
        if [[ ${#cache_dirs[@]} -gt 0 ]]; then
            batch_empty_dirs "${cache_dirs[@]}" || true
        fi
    fi
}

system_orphan_cleanup() {
    # Remove orphaned /usr/local/lib/ollama if ollama binary is not installed
    if ! command -v ollama &>/dev/null && [[ ! -x /usr/local/bin/ollama ]]; then
        if [[ -d /usr/local/lib/ollama ]]; then
            run_cmd rm -rf -- /usr/local/lib/ollama
        fi
        if getent group ollama &>/dev/null && ! getent passwd ollama &>/dev/null; then
            run_cmd groupdel ollama 2>/dev/null || true
        fi
    fi
}
