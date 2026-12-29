#!/usr/bin/env bash
# Read-only NVIDIA gate. Fixed TSV protocol: state, reason, driver version.
gpu_health() {
    local pci_root="${1:-/sys/bus/pci/devices}" module_file="${2:-/sys/module/nvidia/version}"
    local reboot_file="${3:-/run/reboot-required}" dev vendor class found=false unreadable=false
    local version="" result state load active unit key value unit_rc result_seen
    if [[ ! -d "$pci_root" || ! -r "$pci_root" || ! -x "$pci_root" ]]; then
        printf 'blocked\tpci_inventory_unavailable\t\n'; return
    fi
    for dev in "$pci_root"/*; do
        [[ -e "$dev" || -L "$dev" ]] || continue
        if ! read -r vendor 2>/dev/null < "$dev/vendor" || ! read -r class 2>/dev/null < "$dev/class" ||
            [[ ! "$vendor" =~ ^0x[[:xdigit:]]{4}$ || ! "$class" =~ ^0x[[:xdigit:]]{6}$ ]]; then
            unreadable=true; continue
        fi
        if [[ "$vendor" == 0x10de && ( "$class" == 0x03* || "$class" == 0x12* ) ]]; then
            found=true
        fi
    done
    if [[ "$unreadable" == true ]]; then
        printf 'blocked\tpci_inventory_unavailable\t\n'; return
    fi
    if [[ "$found" != true ]]; then
        printf 'not_applicable\tno_nvidia_gpu\t\n'; return
    fi
    if ! command -v nvidia-smi >/dev/null 2>&1; then
        printf 'blocked\tnvidia_smi_missing\t\n'; return
    fi
    if ! result=$(LC_ALL=C timeout 8 nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>&1); then
        case "$result" in
            *"Driver/library version mismatch"*|*"driver/library version mismatch"*)
                printf 'blocked\tdriver_library_mismatch\t\n';;
            *) printf 'blocked\tnvidia_smi_failed\t\n';;
        esac
        return
    fi
    # Every GPU must report the same, syntactically valid version.
    while IFS= read -r value; do
        if [[ ! "$value" =~ ^[0-9]+(\.[0-9]+)+$ || ( -n "$version" && "$version" != "$value" ) ]]; then
            printf 'blocked\tdriver_version_unverified\t\n'; return
        fi
        version="$value"
    done <<< "$result"
    if ! read -r value 2>/dev/null < "$module_file" || [[ "$value" != "$version" ]]; then
        printf 'blocked\tdriver_module_mismatch\t%s\n' "$version"; return
    fi
    if [[ -e "$reboot_file" ]]; then
        printf 'blocked\treboot_required\t%s\n' "$version"; return
    fi
    for unit in nvidia-powerd.service nvidia-persistenced.service nvidia-suspend.service nvidia-resume.service nvidia-hibernate.service nvidia-fabricmanager.service; do
        # show returns machine-readable key=value fields; absent optional units are normal.
        unit_rc=0
        state=$(LC_ALL=C timeout 3 systemctl show --no-pager -p LoadState -p ActiveState -p Result "$unit" 2>/dev/null) || unit_rc=$?
        if (( unit_rc != 0 )); then
            printf 'blocked\tnvidia_service_unverified\t%s\n' "$version"; return
        fi
        load="" active="" result="" result_seen=false
        while IFS='=' read -r key value; do
            case "$key" in
                LoadState) load="$value";;
                ActiveState) active="$value";;
                Result) result="$value"; result_seen=true;;
            esac
        done <<< "$state"
        [[ "$load" == not-found ]] && continue
        if [[ "$load" != loaded || -z "$active" ]]; then
            printf 'blocked\tnvidia_service_unverified\t%s\n' "$version"; return
        fi
        if [[ "$active" == failed || ( -n "$result" && "$result" != success ) ]]; then
            printf 'blocked\tnvidia_service_failed\t%s\n' "$version"; return
        fi
        # Sleep hooks are oneshots; an explicitly empty Result before their first
        # invocation is normal only while inactive. Persistent services stay strict.
        if [[ "$result_seen" == true && -z "$result" && "$active" == inactive ]]; then
            case "$unit" in
                nvidia-suspend.service|nvidia-resume.service|nvidia-hibernate.service) continue;;
            esac
        fi
        if [[ -z "$result" ]]; then
            printf 'blocked\tnvidia_service_unverified\t%s\n' "$version"; return
        fi
    done
    printf 'healthy\tnvidia_checks_passed\t%s\n' "$version"
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    gpu_health
fi
