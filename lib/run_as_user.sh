#!/usr/bin/env bash

# run_as_user.sh – Execute a fixed script with positional arguments as a non-root user.
# Eliminates shell string interpolation and bash -c command injection.

run_as_user() {
    local username="$1"
    local script_path="$2"
    shift 2

    if [[ -z "$username" || -z "$script_path" ]]; then
        echo "Error: run_as_user requires username and script_path." >&2
        return 1
    fi
    if [[ ! -f "$script_path" ]]; then
        echo "Error: user maintenance script not found: $script_path" >&2
        return 1
    fi

    local target_uid
    target_uid="$(id -u "$username" 2>/dev/null || true)"
    if [[ -z "$target_uid" || "$target_uid" -eq 0 ]]; then
        echo "Error: refusing to run user-level maintenance for invalid or root user '$username'." >&2
        return 1
    fi

    if [[ "$EUID" -ne 0 ]]; then
        if [[ "$target_uid" -ne "$EUID" ]]; then
            if [[ "${DRY_RUN:-false}" != true ]]; then
                echo "Error: cannot run maintenance for user '$username' (UID $target_uid) without root privileges." >&2
                return 1
            fi
            echo "Warning: running dry-run without root for target user '$username' (UID $target_uid != current UID $EUID); process and permission checks are inconclusive." >&2
            UCM_DRYRUN_UID_MISMATCH=true /usr/bin/env bash "$script_path" "$@" 9>&-
            return $?
        fi
        /usr/bin/env bash "$script_path" "$@" 9>&-
        return $?
    fi

    if command -v runuser &>/dev/null; then
        runuser -u "$username" -- /usr/bin/env bash "$script_path" "$@" 9>&-
    else
        su -s /bin/bash "$username" -- "$script_path" "$@" 9>&-
    fi
}
