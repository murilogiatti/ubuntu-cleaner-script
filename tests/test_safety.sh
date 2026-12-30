#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source lib/common.sh
source lib/dev_clean.sh
source lib/system_extra.sh
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
home="$root/home"
trash="$home/.local/share/Trash"
mkdir -p "$trash/info" "$home/.gradle/caches" "$home/.cargo/registry/src"
ln -s "$root" "$trash/files"
touch "$trash/info/keep" "$home/.gradle/caches/keep" "$home/.cargo/registry/src/keep"
clean_user_trash "$home" 0
test -f "$trash/info/keep"
process_is_running(){ return 0; }
docker(){ echo "$*" >> "$root/docker"; return 0; }
run_cmd_quiet(){ return 0; }
DOCKER_HOST=tcp://example.invalid DOCKER_PRUNE=true clean_dev_cache "$home" || :
if DOCKER_HOST=ssh://example.invalid DOCKER_CONTEXT=default docker_local_prune; then exit 1; fi
test ! -e "$root/docker"
docker(){ echo 'tcp://example.invalid'; }
if DOCKER_HOST='' DOCKER_CONTEXT=remote docker_local_prune; then exit 1; fi
test -f "$home/.gradle/caches/keep"
test -f "$home/.cargo/registry/src/keep"
mkdir -p "$root/prefix/usr/local/lib/ucm"
touch "$root/prefix/usr/local/lib/ucm/extra"
if install_ucm "$PWD/ucm.sh" "$root/prefix"; then exit 1; fi
mkdir "$root/new"
install_ucm "$PWD/ucm.sh" "$root/new"
touch "$root/new/usr/local/lib/ucm/extra"
echo local >> "$root/new/usr/local/lib/ucm/ucm.sh"
uninstall_ucm "$root/new"
test -f "$root/new/usr/local/lib/ucm/extra"
grep -qx local "$root/new/usr/local/lib/ucm/ucm.sh"
python3 -B - "$root" <<'PY'
from pathlib import Path
import os, sys
from unittest.mock import patch
from lib import deploy
root = Path(sys.argv[1])
journal = root/'journal'
journal.mkdir()
(root/'one').write_bytes(b'original')
replace = os.replace
def interrupted(src, dst):
    if dst == root/'two':
        raise OSError('simulated interruption')
    replace(src, dst)
changes = dict(one=(b'new', 0o644), two=(b'new', 0o644))
with patch.object(os, 'replace', interrupted):
    try:
        deploy.commit(root, journal, changes, set(changes))
    except OSError as exc:
        assert str(exc) == 'simulated interruption'
    else:
        raise AssertionError('expected interruption')
assert (root/'one').read_bytes() == b'original'
assert not (root/'two').exists() and not (journal/'pending').exists()
PY
