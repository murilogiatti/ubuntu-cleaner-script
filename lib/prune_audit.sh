#!/usr/bin/env bash
# Fixed, read-only subprocess operations for prune/planner.py.
set -uo pipefail
export LC_ALL=C
case "${1:-}" in
    packages)
        # shellcheck disable=SC2016 # dpkg-query expands its own fields.
        timeout 8 dpkg-query -W -f='${binary:Package}\t${db:Status-Status}\t${Version}\t${Installed-Size}\n'
        ;;
    unit)
        [[ $# == 2 && "$2" =~ ^[A-Za-z0-9@_.-]+\.(service|socket|timer)$ ]] || exit 2
        timeout 3 systemctl show --no-pager -p Id -p LoadState -p ActiveState -p UnitFileState -p Result "$2"
        ;;
    snaps)
        [[ -S /run/snapd.socket ]] || exit 3
        timeout 5 curl --silent --show-error --fail --noproxy '*' --unix-socket /run/snapd.socket 'http://localhost/v2/snaps?select=all'
        ;;
    *) exit 2;;
esac
