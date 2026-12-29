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
        [[ $# == 2 && "$2" != -* && "$2" =~ ^[A-Za-z0-9@_.-]+\.(service|socket|timer)$ ]] || exit 2
        timeout 3 systemctl show --no-pager -p Id -p LoadState -p ActiveState -p UnitFileState -p Result -- "$2"
        ;;
    snaps)
        [[ -S /run/snapd.socket ]] || exit 3
        timeout 5 curl --silent --show-error --fail --noproxy '*' --unix-socket /run/snapd.socket 'http://localhost/v2/snaps?select=all'
        ;;
    physical-host)
        [[ $# == 1 ]] || exit 2
        # systemd-detect-virt exits 1 and prints "none" on a physical host.
        rc=0
        output=$(timeout 3 systemd-detect-virt) || rc=$?
        [[ "$rc" == 1 && "$output" == none && ! -e /dev/virtio-ports/com.redhat.spice.0 ]] || exit 3
        printf 'physical\n'
        ;;
    previous-kernel)
        [[ $# == 1 ]] || exit 2
        # Require kernel version AND startup-completed event from the same previous boot.
        completed=$(timeout 5 journalctl -b -1 --no-pager -o cat -n 1 MESSAGE_ID=b07a249cd024414a82dd00cd181378ff _PID=1) || exit 3
        [[ "$completed" == *"Startup finished in "* ]] || exit 3
        timeout 5 journalctl -b -1 -k --no-pager -o cat -n 1 -g '^Linux version '
        ;;
    *) exit 2;;
esac
