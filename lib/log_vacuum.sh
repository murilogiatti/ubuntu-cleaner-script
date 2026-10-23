#!/usr/bin/env bash

# log_vacuum.sh – System log, crash, and stale temp cleanup for UCM

log_vacuum() {
    echo "${MSG[logs]}"
    run_cmd journalctl --vacuum-time=3d --vacuum-size=200M

    echo "${MSG[crash]}"
    batch_empty_dirs /var/crash /var/lib/systemd/coredump || true

    if [[ -d /var/tmp ]]; then
        run_cmd find /var/tmp -mindepth 1 -mtime +7 -delete 2>/dev/null || true
    fi
}
