#!/usr/bin/env bash

# browser_cache.sh – Clean Chromium-based and Firefox volatile caches for a given user.
# SAFETY GUARANTEE: Only targets volatile HTTP, Shader, and Crashpad caches inside
# known profile directories and top-level cache dirs. Skips any running browser
# (fails closed if process inspection is unavailable).

_is_known_chromium_profile() {
    local name="$1"
    case "$name" in
        Default|"Guest Profile"|"System Profile")
            return 0
            ;;
        *)
            [[ "$name" =~ ^Profile\ [0-9]+$ ]]
            return $?
            ;;
    esac
}

clean_browser_cache() {
    local user_home="$1"
    local failures=0
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    declare -gA MSG 2>/dev/null || true

    local chrome_msg="${MSG[chrome]:-Chrome cache cleaned.}"
    local brave_msg="${MSG[brave]:-Brave cache cleaned.}"
    local edge_msg="${MSG[edge]:-Edge cache cleaned.}"
    local vivaldi_msg="${MSG[vivaldi]:-Vivaldi cache cleaned.}"
    local opera_msg="${MSG[opera]:-Opera cache cleaned.}"
    local firefox_msg="${MSG[firefox]:-Firefox cache cleaned.}"

    local chromium_cache_subdirs=(
        "Cache"
        "Code Cache"
        "GPUCache"
        "DawnWebGPUCache"
        "DawnGraphiteCache"
        "component_crx_cache"
    )

    local chromium_config_top_subdirs=(
        "ShaderCache"
        "GrShaderCache"
        "GraphiteDawnCache"
        "GPUPersistentCache/GPUCache"
        "component_crx_cache"
        "Crashpad/completed"
        "Crashpad/pending"
    )
    local chromium_config_profile_subdirs=(
        "GPUCache"
        "DawnWebGPUCache"
        "DawnGraphiteCache"
    )

    _clean_chromium_family() {
        local label="$1"
        local proc_pattern="$2"
        local cache_base="$3"
        local config_base="$4"
        local targets=()
        local profile prof_name subdir

        if is_safe_dir_under "$user_home" "$cache_base"; then
            for profile in "$cache_base"/*; do
                prof_name="$(basename "$profile")"
                if _is_known_chromium_profile "$prof_name" && is_safe_dir_under "$user_home" "$profile"; then
                    for subdir in "${chromium_cache_subdirs[@]}"; do
                        if is_safe_dir_under "$user_home" "$profile/$subdir"; then
                            targets+=("$profile/$subdir")
                        fi
                    done
                fi
            done
        fi

        if [[ -n "$config_base" ]] && is_safe_dir_under "$user_home" "$config_base"; then
            for subdir in "${chromium_config_top_subdirs[@]}"; do
                if is_safe_dir_under "$user_home" "$config_base/$subdir"; then
                    targets+=("$config_base/$subdir")
                fi
            done
            for profile in "$config_base"/*; do
                prof_name="$(basename "$profile")"
                if _is_known_chromium_profile "$prof_name" && is_safe_dir_under "$user_home" "$profile"; then
                    for subdir in "${chromium_config_profile_subdirs[@]}"; do
                        if is_safe_dir_under "$user_home" "$profile/$subdir"; then
                            targets+=("$profile/$subdir")
                        fi
                    done
                fi
            done
        fi

        if [[ ${#targets[@]} -eq 0 ]]; then
            return 2
        fi

        local proc_rc=0
        if [[ -n "$proc_pattern" ]]; then
            process_is_running "$proc_pattern" || proc_rc=$?
            if (( proc_rc == 0 )); then
                local est
                est="$(estimate_dirs_human "${targets[@]}")"
                if [[ -n "$est" ]]; then
                    echo "Skipping $label cache cleanup (running; $est cached)."
                else
                    echo "Skipping $label cache cleanup (browser is currently running)."
                fi
                return 2
            elif (( proc_rc == 2 )); then
                echo "Skipping $label cache cleanup (process inspection unavailable)."
                return 2
            fi
        fi

        local rc=0
        batch_empty_dirs "${targets[@]}" || rc=$?
        return "$rc"
    }

    local rc

    rc=0; _clean_chromium_family "Chrome" "(^|/)chrome($| )|/opt/google/chrome/" "$user_home/.cache/google-chrome" "$user_home/.config/google-chrome" || rc=$?
    if (( rc == 0 )); then echo "$chrome_msg"; elif (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Brave" "(^|/)brave($| )|brave-browser" "$user_home/.cache/BraveSoftware/Brave-Browser" "$user_home/.config/BraveSoftware/Brave-Browser" || rc=$?
    if (( rc == 0 )); then echo "$brave_msg"; elif (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Edge" "(^|/)msedge($| )|microsoft-edge" "$user_home/.cache/microsoft-edge" "$user_home/.config/microsoft-edge" || rc=$?
    if (( rc == 0 )); then echo "$edge_msg"; elif (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Vivaldi" "(^|/)vivaldi" "$user_home/.cache/vivaldi" "$user_home/.config/vivaldi" || rc=$?
    if (( rc == 0 )); then echo "$vivaldi_msg"; elif (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Opera" "(^|/)opera($| )" "$user_home/.cache/opera" "$user_home/.config/opera" || rc=$?
    if (( rc == 0 )); then echo "$opera_msg"; elif (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Chromium" "(^|/)chromium" "$user_home/.cache/chromium" "$user_home/.config/chromium" || rc=$?
    if (( rc == 1 )); then ((failures++)); fi

    # Strict Snap browser cache paths: only stable common/.cache and the
    # same profile/cache allowlist as the native browser. Do not follow
    # current/revision symlinks, touch snap configuration or delete Snap data.
    rc=0; _clean_chromium_family "Chromium Snap" "(^|/)chromium|/snap/chromium/" "$user_home/snap/chromium/common/.cache/chromium" "" || rc=$?
    if (( rc == 1 )); then ((failures++)); fi

    rc=0; _clean_chromium_family "Brave Snap" "(^|/)brave($| )|brave-browser|/snap/brave/" "$user_home/snap/brave/common/.cache/BraveSoftware/Brave-Browser" "" || rc=$?
    if (( rc == 1 )); then ((failures++)); fi

    # Mozilla Firefox / LibreWolf (strictly known cache roots, NEVER profile data)
    local ff_targets=()
    local ff_base prof
    for ff_base in "$user_home/.cache/mozilla/firefox" "$user_home/.cache/librewolf" \
        "$user_home/snap/firefox/common/.cache/mozilla/firefox"; do
        if is_safe_dir_under "$user_home" "$ff_base"; then
            for prof in "$ff_base"/*; do
                if is_safe_dir_under "$user_home" "$prof"; then
                    is_safe_dir_under "$user_home" "$prof/cache2" && ff_targets+=("$prof/cache2")
                    is_safe_dir_under "$user_home" "$prof/startupCache" && ff_targets+=("$prof/startupCache")
                fi
            done
        fi
    done
    if [[ ${#ff_targets[@]} -gt 0 ]]; then
        local ff_rc=0
        process_is_running "(^|/)(firefox|firefox-esr|librewolf)($| )|/snap/firefox/" || ff_rc=$?
        if (( ff_rc == 0 )); then
            local est
            est="$(estimate_dirs_human "${ff_targets[@]}")"
            if [[ -n "$est" ]]; then
                echo "Skipping Firefox/LibreWolf cache cleanup (running; $est cached)."
            else
                echo "Skipping Firefox/LibreWolf cache cleanup (browser is currently running)."
            fi
        elif (( ff_rc == 2 )); then
            echo "Skipping Firefox/LibreWolf cache cleanup (process inspection unavailable)."
        else
            rc=0
            batch_empty_dirs "${ff_targets[@]}" || rc=$?
            if (( rc == 0 )); then
                echo "$firefox_msg"
            elif (( rc == 1 )); then
                ((failures++))
            fi
        fi
    fi

    (( failures == 0 ))
}
