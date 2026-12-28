#!/usr/bin/env bash

# log_vacuum.sh – System log and stale crash/coredump cleanup for UCM
# Retains recent crash/coredump files (<= 7 days) and defers /var/tmp policy
# to systemd-tmpfiles-clean.timer instead of indiscriminate deletion.

log_vacuum() {
    local failures=0
    echo "${MSG[logs]:---- Cleaning Journalctl Logs (keeping 3 days / 200M) ---}"
    if command -v journalctl &>/dev/null; then
        run_cmd journalctl --vacuum-time=3d --vacuum-size=200M || ((failures++))
    fi

    echo "${MSG[crash]:---- Cleaning Stale Crash Reports & Coredumps (>7 days) ---}"
    local crash_dir
    for crash_dir in /var/crash /var/lib/systemd/coredump; do
        if [[ -d "$crash_dir" && ! -L "$crash_dir" ]]; then
            run_cmd find "$crash_dir" -xdev -mindepth 1 -type f -mtime +7 -delete || ((failures++))
        fi
    done

    if [[ -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
        if systemctl is-active --quiet systemd-tmpfiles-clean.timer 2>/dev/null; then
            echo "Info: /var/tmp cleanup is managed by active systemd-tmpfiles-clean.timer."
        else
            echo "Advisory: systemd-tmpfiles-clean.timer is not active; check tmpfiles policy for /var/tmp."
        fi
    fi

    (( failures == 0 ))
}
