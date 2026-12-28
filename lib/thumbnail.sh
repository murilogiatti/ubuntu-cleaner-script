#!/usr/bin/env bash

# thumbnail.sh – Clean thumbnail cache for a given user.

clean_thumbnail() {
    local user_home="$1"
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    declare -gA MSG 2>/dev/null || true

    local thumb_msg="--- Cleaning Thumbnail Cache ---"
    if [[ -v MSG[thumb] ]]; then
        thumb_msg="${MSG[thumb]}"
    fi
    local thumb_dir="$user_home/.cache/thumbnails"
    if is_safe_dir_under "$user_home" "$thumb_dir"; then
        echo "$thumb_msg"
        local rc=0
        batch_empty_dirs "$thumb_dir" || rc=$?
        (( rc != 1 ))
        return $?
    fi
    return 0
}
