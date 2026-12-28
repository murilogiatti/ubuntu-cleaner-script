#!/usr/bin/env bash

# diagnostics.sh – Read-only preventive health diagnostics for Ubuntu/Debian systems.
# Never modifies system state; surfaces disk/inode pressure, broken packages,
# pending reboots, failed systemd units, and stale Snap snapshots.

system_health_diagnostics() {
    echo "--- System Health Diagnostics (read-only) ---"

    # 1. Disk space & inode pressure across key mountpoints (deduplicated by mountpoint)
    local seen_mounts=""
    local p mp use_pct inode_pct
    for p in / /boot /var /home; do
        [[ -d "$p" ]] || continue
        mp="$(df -P "$p" 2>/dev/null | awk 'NR==2 {print $6}')"
        [[ -n "$mp" ]] || continue
        if printf '%s\n' "$seen_mounts" | grep -Fxq "$mp"; then
            continue
        fi
        seen_mounts="${seen_mounts}${mp}"$'\n'
        use_pct="$(df -P "$p" 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
        inode_pct="$(df -Pi "$p" 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
        if [[ "$use_pct" =~ ^[0-9]+$ ]] && (( use_pct >= 85 )); then
            echo "Warning: mount '$mp' disk usage is high (${use_pct}%)."
        fi
        if [[ "$inode_pct" =~ ^[0-9]+$ ]] && (( inode_pct >= 85 )); then
            echo "Warning: mount '$mp' inode usage is high (${inode_pct}%)."
        fi
    done

    # 2. Broken / half-configured dpkg packages
    if command -v dpkg &>/dev/null; then
        local audit_out
        audit_out="$(dpkg --audit 2>/dev/null || true)"
        if [[ -n "$audit_out" ]]; then
            echo "Warning: 'dpkg --audit' reported incomplete or broken packages:"
            printf '%s\n' "$audit_out" | head -n 10
        fi
    fi

    # 3. Running kernel and reboot-required check
    local running_kernel
    running_kernel="$(uname -r 2>/dev/null || echo unknown)"
    if [[ -f /var/run/reboot-required ]]; then
        echo "Advisory: system reboot required (running kernel: $running_kernel)."
    fi

    # 4. Failed systemd units
    if [[ -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
        local failed_units
        failed_units="$(systemctl --failed --no-legend --plain 2>/dev/null || true)"
        if [[ -n "$failed_units" ]]; then
            echo "Warning: failed systemd units detected:"
            printf '%s\n' "$failed_units" | awk '{print "  - " $1}' | head -n 10
        fi
    fi

    # 5. Snap saved snapshots (advisory only)
    if command -v snap &>/dev/null; then
        local snap_saved
        snap_saved="$(LC_ALL=C snap saved 2>/dev/null | awk 'NR>1' || true)"
        if [[ -n "$snap_saved" ]]; then
            local snap_saved_count
            snap_saved_count="$(printf '%s\n' "$snap_saved" | wc -l)"
            echo "Advisory: $snap_saved_count Snap snapshot(s) found via 'snap saved' (run 'snap forget <id>' if no longer needed)."
        fi
    fi

    return 0
}
