#!/usr/bin/env bash

# run_as_user.sh – Helper to execute a block of commands as a given non‑root user.

run_as_user() {
    local username="$1"
    shift
    local commands="$*"
    if [[ "${UCM_TEST_EUID:-$EUID}" -ne 0 || "$EUID" -ne 0 ]]; then
        bash -c "$commands"
        return $?
    fi
    if command -v runuser &>/dev/null; then
        runuser -u "$username" -- /bin/bash -c "$commands"
    else
        su - "$username" -s /bin/bash -c "$commands"
    fi
}
