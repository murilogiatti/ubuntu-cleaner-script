#!/bin/bash
# Installed root-only entry point. No source-tree or test-mode execution.
set -euo pipefail
[[ "$EUID" == 0 && "$0" == /usr/local/lib/ucm/prune/helper.sh && "${PKEXEC_UID:-}" =~ ^[0-9]+$ && "${PKEXEC_UID:-0}" != 0 ]] || exit 77
[[ $# == 1 && "$1" =~ ^(seal|apply|rollback|maintenance-seal|maintenance)$ ]] || exit 2
protected() {
    local p="$1" kind="$2" owner group mode meta
    [[ ! -L "$p" && "$(/usr/bin/realpath -e -- "$p")" == "$p" ]] || exit 77
    if [[ "$kind" == dir ]]; then [[ -d "$p" ]] || exit 77; else [[ -f "$p" ]] || exit 77; fi
    meta=$(/usr/bin/stat -c '%u %g %a' -- "$p") || exit 77
    read -r owner group mode <<< "$meta"
    [[ "$owner" == 0 && "$group" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || exit 77
    (( (8#$mode & 0022) == 0 )) || exit 77
}
# Validate lexical components and all imported/executed files BEFORE Python.
for p in / /usr /usr/local /usr/local/lib /usr/local/lib/ucm /usr/local/lib/ucm/lib /usr/local/lib/ucm/prune; do
    protected "$p" dir
done
for p in /usr/local/lib/ucm/prune/{helper.sh,transaction.py,planner.py,catalog.json} \
    /usr/local/lib/ucm/lib/{prune_ops.sh,prune_audit.sh,gpu_health.sh}; do
    protected "$p" file
done
if [[ "$1" == maintenance || "$1" == maintenance-seal ]]; then
    protected /usr/local/lib/ucm/lib/maintenance_bridge.py file
fi
exec /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C HOME=/root PKEXEC_UID="$PKEXEC_UID" /usr/bin/python3 -I -B /usr/local/lib/ucm/prune/transaction.py "$1"
