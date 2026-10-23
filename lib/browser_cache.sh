#!/usr/bin/env bash

# browser_cache.sh – Clean Chromium-based and Firefox volatile caches for a given user.
# SAFETY GUARANTEE: This module ONLY targets volatile HTTP, Shader, Crashpad, and Service Worker caches.
# It NEVER touches user profile data such as History, Cookies, Bookmarks, Passwords, or Sessions.

clean_browser_cache() {
    local user_home="$1"
    declare -gA MSG 2>/dev/null || true

    local chrome_msg="${MSG[chrome]:-Chrome cache cleaned.}"
    local brave_msg="${MSG[brave]:-Brave cache cleaned.}"
    local edge_msg="${MSG[edge]:-Edge cache cleaned.}"
    local vivaldi_msg="${MSG[vivaldi]:-Vivaldi cache cleaned.}"
    local opera_msg="${MSG[opera]:-Opera cache cleaned.}"
    local firefox_msg="${MSG[firefox]:-Firefox cache cleaned.}"

    # Strictly volatile HTTP/Shader cache directories under ~/.cache/<browser>/<profile>
    local chromium_cache_subdirs=(
        "Cache"
        "Code Cache"
        "GPUCache"
        "DawnWebGPUCache"
        "DawnGraphiteCache"
        "component_crx_cache"
    )

    # Strictly volatile Shader/ServiceWorker/Crashpad caches under ~/.config/<browser>
    local chromium_config_top_subdirs=(
        "ShaderCache"
        "GrShaderCache"
        "GraphiteDawnCache"
        "Crashpad/completed"
        "Crashpad/pending"
    )
    local chromium_config_profile_subdirs=(
        "GPUCache"
        "DawnWebGPUCache"
        "DawnGraphiteCache"
        "Service Worker/CacheStorage"
        "Service Worker/ScriptCache"
    )

    _clean_chromium_family() {
        local cache_base="$1"
        local config_base="$2"
        local targets=()
        local profile subdir

        if [[ -d "$cache_base" ]]; then
            for profile in "$cache_base"/*; do
                if [[ -d "$profile" ]]; then
                    for subdir in "${chromium_cache_subdirs[@]}"; do
                        if [[ -d "$profile/$subdir" ]]; then
                            targets+=("$profile/$subdir")
                        fi
                    done
                fi
            done
        fi

        if [[ -n "$config_base" && -d "$config_base" ]]; then
            for subdir in "${chromium_config_top_subdirs[@]}"; do
                if [[ -d "$config_base/$subdir" ]]; then
                    targets+=("$config_base/$subdir")
                fi
            done
            for profile in "$config_base"/*; do
                if [[ -d "$profile" ]]; then
                    for subdir in "${chromium_config_profile_subdirs[@]}"; do
                        if [[ -d "$profile/$subdir" ]]; then
                            targets+=("$profile/$subdir")
                        fi
                    done
                fi
            done
        fi

        if [[ ${#targets[@]} -gt 0 ]]; then
            batch_empty_dirs "${targets[@]}"
            return 0
        fi
        return 1
    }

    # Google Chrome
    if _clean_chromium_family "$user_home/.cache/google-chrome" "$user_home/.config/google-chrome"; then
        echo "$chrome_msg"
    fi

    # Brave Browser
    if _clean_chromium_family "$user_home/.cache/BraveSoftware/Brave-Browser" "$user_home/.config/BraveSoftware/Brave-Browser"; then
        echo "$brave_msg"
    fi

    # Microsoft Edge
    if _clean_chromium_family "$user_home/.cache/microsoft-edge" "$user_home/.config/microsoft-edge"; then
        echo "$edge_msg"
    fi

    # Vivaldi
    if _clean_chromium_family "$user_home/.cache/vivaldi" "$user_home/.config/vivaldi"; then
        echo "$vivaldi_msg"
    fi

    # Opera
    if _clean_chromium_family "$user_home/.cache/opera" "$user_home/.config/opera"; then
        echo "$opera_msg"
    fi

    # Chromium
    _clean_chromium_family "$user_home/.cache/chromium" "$user_home/.config/chromium" || true

    # Mozilla Firefox / LibreWolf (Strictly ~/.cache/mozilla/firefox, NEVER ~/.mozilla)
    local ff_targets=()
    local ff_base prof
    for ff_base in "$user_home/.cache/mozilla/firefox" "$user_home/.cache/librewolf"; do
        if [[ -d "$ff_base" ]]; then
            for prof in "$ff_base"/*; do
                [[ -d "$prof/cache2" ]] && ff_targets+=("$prof/cache2")
                [[ -d "$prof/startupCache" ]] && ff_targets+=("$prof/startupCache")
            done
        fi
    done
    if [[ ${#ff_targets[@]} -gt 0 ]]; then
        batch_empty_dirs "${ff_targets[@]}"
        echo "$firefox_msg"
    fi
}
