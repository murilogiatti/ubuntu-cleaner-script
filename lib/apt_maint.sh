#!/usr/bin/env bash

# apt_maint.sh – APT maintenance functions for UCM

apt_maintenance() {
    local failures=0
    local sources_dir="${UCM_APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
    echo "${MSG[apt_up]:---- Updating APT Packages ---}"
    export DEBIAN_FRONTEND=noninteractive

    # Error-Mode=any ensures partial repository index failures abort dependent steps
    if ! run_cmd apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=2 update -q; then
        echo "Error: apt-get update failed; aborting dependent APT steps." >&2
        return 1
    fi

    if ! run_cmd apt-get upgrade -yq; then
        echo "Error: apt-get upgrade failed; skipping autoremove and purge." >&2
        return 1
    fi

    echo "${MSG[apt_cln]:---- Cleaning APT Caches & Orphans ---}"
    run_cmd apt-get autoremove -yq || ((failures++))
    run_cmd apt-get clean -q || ((failures++))

    if [[ "${PURGE_RESIDUAL:-false}" == true ]]; then
        echo "${MSG[rc]:---- Purging Residual Configs (rc status) ---}"
        run_cmd apt-get purge -yq '~c' || ((failures++))

        if [[ -d "$sources_dir" && ! -L "$sources_dir" ]]; then
            run_cmd find "$sources_dir" -xdev -maxdepth 1 -type f \( -name "*.bak" -o -name "*.curtin.orig" \) -delete || ((failures++))
        fi
    fi

    # Remove empty /usr/lib/i386-linux-gnu directory if i386 architecture is not active
    local foreign_arches
    if foreign_arches="$(dpkg --print-foreign-architectures 2>/dev/null)"; then
        if ! printf '%s\n' "$foreign_arches" | grep -qx "i386"; then
            if [[ -d /usr/lib/i386-linux-gnu && ! -L /usr/lib/i386-linux-gnu ]] && [[ -z "$(ls -A /usr/lib/i386-linux-gnu 2>/dev/null)" ]]; then
                run_cmd rmdir /usr/lib/i386-linux-gnu || ((failures++))
            fi
        fi
    fi

    (( failures == 0 ))
}
