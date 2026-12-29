#!/bin/bash
# Installed root-only entry point. No source-tree or test-mode execution.
set -euo pipefail
[[ "$EUID" == 0 && "$0" == /usr/local/lib/ucm/prune/helper.sh && "${PKEXEC_UID:-}" =~ ^[0-9]+$ && "${PKEXEC_UID:-0}" != 0 ]] || exit 77
[[ $# == 1 && "$1" =~ ^(apply|rollback)$ ]] || exit 2
# Refuse a changed/writable installation before Python imports any project file.
for p in /usr /usr/local /usr/local/lib /usr/local/lib/ucm /usr/local/lib/ucm/lib /usr/local/lib/ucm/prune \
    /usr/local/lib/ucm/prune/helper.sh /usr/local/lib/ucm/prune/transaction.py \
    /usr/local/lib/ucm/prune/planner.py /usr/local/lib/ucm/prune/catalog.json \
    /usr/local/lib/ucm/lib/prune_ops.sh /usr/local/lib/ucm/lib/prune_audit.sh /usr/local/lib/ucm/lib/gpu_health.sh; do
    [[ ! -L "$p" ]] || exit 77
    meta=$(/usr/bin/stat -c '%u %a' -- "$p") || exit 77
    read -r owner mode <<< "$meta"
    [[ "$owner" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] || exit 77
    (( (8#$mode & 0022) == 0 )) || exit 77
done
exec /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C HOME=/root PKEXEC_UID="$PKEXEC_UID" /usr/bin/python3 -I -B /usr/local/lib/ucm/prune/transaction.py "$1"
