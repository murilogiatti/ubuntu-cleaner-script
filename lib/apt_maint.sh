#!/usr/bin/env bash

# apt_maint.sh – APT maintenance functions for UCM

apt_maintenance() {
    echo "${MSG[apt_up]}"
    export DEBIAN_FRONTEND=noninteractive
    run_cmd apt-get update -q
    run_cmd apt-get upgrade -yq

    echo "${MSG[apt_cln]}"
    run_cmd apt-get autoremove --purge -yq
    run_cmd apt-get clean -q
    run_cmd apt-get autoclean -q

    echo "${MSG[rc]}"
    run_cmd apt-get purge -yq '~c'

    # Remove leftover backup files in /etc/apt/sources.list.d/
    if [[ -d /etc/apt/sources.list.d ]]; then
        run_cmd find /etc/apt/sources.list.d -maxdepth 1 -type f \( -name "*.bak" -o -name "*.curtin.orig" \) -delete
    fi

    # Remove empty /usr/lib/i386-linux-gnu directory if i386 architecture is not active
    if ! dpkg --print-foreign-architectures 2>/dev/null | grep -qx "i386"; then
        if [[ -d /usr/lib/i386-linux-gnu ]] && [[ -z "$(ls -A /usr/lib/i386-linux-gnu 2>/dev/null)" ]]; then
            run_cmd rmdir /usr/lib/i386-linux-gnu
        fi
    fi
}
