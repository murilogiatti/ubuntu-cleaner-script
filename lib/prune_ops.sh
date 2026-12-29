#!/usr/bin/env bash
# Fixed operations, never a command interpreter. Mutation entry points are root-only.
set -euo pipefail
export LC_ALL=C
pkg() { [[ "$1" =~ ^[a-z0-9][a-z0-9+.-]*(:[a-z0-9][a-z0-9-]*)?$ ]]; }
unit() { [[ "$1" =~ ^[A-Za-z0-9_.@-]+\.(service|socket|timer)$ && "$1" != -* ]]; }
require_privileged() { [[ "$EUID" == 0 ]] || exit 77; }
case "${1:-}" in
    apt-sim)
        [[ $# == 2 ]] && pkg "$2" || exit 2
        /usr/bin/apt-get -s --no-auto-remove --no-install-recommends remove -- "$2"
        ;;
    package-arch)
        [[ $# == 2 ]] && pkg "$2" || exit 2
        # shellcheck disable=SC2016 # dpkg expands the field.
        /usr/bin/dpkg-query -W -f='${Architecture}' -- "$2"
        ;;
    package-files)
        [[ $# == 2 ]] && pkg "$2" || exit 2
        /usr/bin/dpkg-query -L -- "$2"
        ;;
    package-manual|package-auto|package-hold)
        [[ $# == 1 ]] || exit 2
        case "$1" in package-manual) op=showmanual;; package-auto) op=showauto;; *) op=showhold;; esac
        /usr/bin/apt-mark "$op"
        ;;
    deb-info)
        [[ $# == 2 && "$2" == "/var/cache/apt/archives/${2##*/}" && "${2##*/}" =~ ^[A-Za-z0-9_.+%:~-]+\.deb$ ]] || exit 2
        /usr/bin/dpkg-deb -f "$2" Package Version Architecture
        ;;
    apt-metadata)
        [[ $# == 2 ]] && pkg "$2" || exit 2
        /usr/bin/apt-cache show -- "$2"
        ;;
    unit-info)
        [[ $# == 2 ]] && unit "$2" || exit 2
        /usr/bin/systemctl show --no-pager -p Id -p LoadState -p ActiveState -p SubState -p UnitFileState -p NeedDaemonReload -p Triggers -p TriggeredBy -- "$2"
        ;;
    snapshot-list)
        require_privileged
        [[ $# == 1 ]] || exit 2
        /usr/bin/timeshift --list --scripted
        ;;
    snapshot-create)
        require_privileged
        [[ $# == 2 && "$2" =~ ^ucm-[a-f0-9]{24}$ ]] || exit 2
        /usr/bin/timeshift --create --comments "$2" --tags O --scripted
        ;;
    package-remove)
        # dpkg removes only the explicit package; no APT auto-removal or resolver at apply time.
        require_privileged
        [[ $# == 2 ]] && pkg "$2" || exit 2
        DEBIAN_FRONTEND=noninteractive /usr/bin/dpkg --remove -- "$2"
        ;;
    package-restore)
        require_privileged
        [[ $# == 2 && "$2" =~ ^/var/lib/ucm/prune/runs/[a-f0-9]{32}/[a-f0-9]{64}\.deb$ ]] || exit 2
        DEBIAN_FRONTEND=noninteractive /usr/bin/dpkg --force-confold --install -- "$2"
        ;;
    package-mark)
        require_privileged
        [[ $# == 3 && "$2" =~ ^(auto|manual)$ ]] && pkg "$3" || exit 2
        /usr/bin/apt-mark "$2" -- "$3"
        ;;
    unit-change)
        require_privileged
        [[ $# == 3 && "$2" =~ ^(stop|start|enable|disable|mask|unmask)$ ]] && unit "$3" || exit 2
        /usr/bin/systemctl "$2" -- "$3"
        ;;
    daemon-reload)
        require_privileged
        [[ $# == 1 ]] || exit 2
        /usr/bin/systemctl daemon-reload
        ;;
    *) exit 2;;
esac
