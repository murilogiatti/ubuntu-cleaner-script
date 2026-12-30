"""Manifest-based UCM deployment. Shell entry points hold /run/ucm.lock."""
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
from contextlib import ExitStack

SOURCE = Path(__file__).resolve().parents[1]
LIB = 'usr/local/lib/ucm'
MARK = LIB + '/.ucm-installed'
BIN = 'usr/local/sbin/ucm.sh'
DESKTOP = 'usr/share/applications/org.giatti.UCM.desktop'
TIMER = 'etc/systemd/system/ucm.timer'
CRON = 'etc/cron.weekly/ucm'
WRAPPER = b'#!/usr/bin/env bash\nexec /usr/local/lib/ucm/ucm.sh "$@"\n'
WEEKLY = b"""#!/usr/bin/env bash
if [[ -d /run/systemd/system ]] && command -v systemctl &>/dev/null && systemctl is-active --quiet ucm.timer; then
    exit 0
fi
exec /usr/local/sbin/ucm.sh --yes --log /var/log/ucm_maintenance.log
"""
PRIVATE = 'var/lib/ucm'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def check(ok, msg):
    if not ok:
        raise ValueError(msg)


def sync_dir(path):
    fd = os.open(path, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def validate(root, path, directory=False):
    check(path.is_relative_to(root) and '..' not in path.parts, str(path))
    for p in [*reversed(path.parents), path]:
        if not p.is_relative_to(root) or not os.path.lexists(p):
            continue
        st = p.lstat()
        if p != path or directory:
            check(stat.S_ISDIR(st.st_mode), f'Unsafe directory {p}')
        else:
            check(stat.S_ISREG(st.st_mode) and st.st_nlink == 1, f'Unsafe destination {p}')
        if root == Path('/'):
            check(st.st_uid == st.st_gid == 0 and not st.st_mode & 0o022, f'Untrusted {p}')


def atomic(path, data, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(data)
            out.flush()
            os.fchmod(out.fileno(), mode)
            os.fsync(out.fileno())
            os.replace(tmp, path)
            sync_dir(path.parent)
        finally:
            tmp.unlink(missing_ok=True)


def files():
    sources = json.loads((SOURCE/'lib/legacy.json').read_text())
    result = {}
    for src in [*sources, 'lib/confined.py', 'lib/deploy.py', 'lib/legacy.json']:
        check((SOURCE/src).is_file(), f"Missing source: {src}")
        dest = {'gui/ucm-gui':'usr/local/bin/ucm-gui', 'gui/ucm.desktop':DESKTOP,
                'logrotate_ucm':'etc/logrotate.d/ucm'}.get(src, LIB+'/'+src)
        if src.startswith('systemd/'):
            dest = 'etc/systemd/system/'+Path(src).name
        if src.startswith('polkit/'):
            dest = 'usr/share/polkit-1/actions/'+Path(src).name
        mode = 0o755 if src in ('ucm.sh','lib/user_maint.sh','prune/helper.sh','gui/ucm-gui') else 0o644
        result[dest] = ((SOURCE/src).read_bytes(), mode, sources.get(src, []), src.startswith('gui/'))
    result[BIN] = (WRAPPER, 0o755, [sha(WRAPPER)], False)
    result[CRON] = (WEEKLY, 0o755, [sha(WEEKLY)], False)
    return result


def recover(root, journal, known):
    state = json.loads((journal/'pending').read_text())
    timer = state.pop('@timer', None)
    for rel, (previous, planned, mode) in reversed(list(state.items())):
        check(rel in known, 'Unknown deployment entry')
        path = root/rel
        validate(root, path)
        current = sha(path.read_bytes()) if path.exists() else None
        if current == previous:
            continue
        check(current == planned, f'External change during recovery: {path}')
        if previous is None:
            path.unlink()
            sync_dir(path.parent)
        else:
            data = (journal/previous).read_bytes()
            check(sha(data) == previous, 'Invalid recovery copy')
            atomic(path, data, mode)
    if timer is not None:
        check(root == Path('/'), 'Unexpected timer state')
        systemctl('daemon-reload')
        if timer['enabled']:
            systemctl('enable', 'ucm.timer')
        if timer['active']:
            systemctl('start', 'ucm.timer')
    (journal/'pending').unlink()
    sync_dir(journal)


def systemctl(*args, strict=True):
    return subprocess.run(['/usr/bin/systemctl', *args], check=strict, capture_output=True,
                          text=True, timeout=60).stdout.strip()


def commit(root, journal, changes, known, disable=False):
    # Prepare every file on its destination filesystem before publishing any.
    with ExitStack() as stack:
        staged, state = {}, {}
        for rel, (data, mode) in changes.items():
            path = root/rel
            validate(root, path)
            path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
            validate(root, path)
            old, oldmode = None, None
            if path.exists():
                original = path.read_bytes()
                old, oldmode = sha(original), stat.S_IMODE(path.stat().st_mode)
                atomic(journal/old, original, 0o600)
            if data is not None:
                tmp = Path(stack.enter_context(tempfile.TemporaryDirectory(dir=path.parent)))/'new'
                atomic(tmp, data, mode)
                check(sha(tmp.read_bytes()) == sha(data), 'Staging mismatch')
                staged[rel] = tmp
            state[rel] = [old, sha(data) if data is not None else None, oldmode]
        if disable:
            enabled = systemctl('is-enabled', 'ucm.timer', strict=False)
            active = systemctl('is-active', 'ucm.timer', strict=False)
            check(enabled in ('enabled', 'disabled') and active in ('active', 'inactive', 'failed'),
                  'Unknown timer state')
            state['@timer'] = dict(enabled=enabled == 'enabled', active=active == 'active')
        pending = journal/'pending'
        atomic(pending, json.dumps(state).encode(), 0o600)
        try:
            if disable:
                systemctl('disable', '--now', 'ucm.timer')
            for rel in changes:
                path = root/rel
                validate(root, path)
                check((sha(path.read_bytes()) if path.exists() else None) == state[rel][0],
                      f'Changed during deployment: {path}')
                if rel in staged:
                    os.replace(staged[rel], path)
                else:
                    path.unlink()
                sync_dir(path.parent)
        except BaseException:
            recover(root, journal, known)
            raise
        pending.unlink()
        sync_dir(journal)


def deploy(action, prefix, version, gui=''):
    root = Path(prefix)
    check(root.is_absolute() and root.resolve(strict=True) == root, 'Invalid prefix')
    live = root == Path('/')
    check(not live or os.geteuid() == 0, 'Root required')
    uninstall = action == 'uninstall'
    check(action in ('install','uninstall'), 'Invalid operation')
    catalog = files()
    known = {*catalog, MARK}
    journal = root/PRIVATE/'deployment'
    validate(root, journal, True)
    if journal.exists():
        check(stat.S_IMODE(journal.stat().st_mode) == 0o700, 'Unsafe journal')
        if (journal/'pending').exists():
            recover(root, journal, known)
            raise ValueError('Recovered interrupted deployment. Review and rerun.')
    marker = root/MARK
    validate(root, marker)
    upgrade = marker.exists()
    check(upgrade or not uninstall, 'No installation marker')
    check(upgrade or not marker.parent.exists() or not any(marker.parent.iterdir()), 'Unmanaged UCM tree')
    previous, legacy = {}, False
    if upgrade:
        raw = marker.read_text()
        legacy = raw in ('version=2.2.0\n','version=1.9.0\n')
        if not legacy:
            previous = json.loads(raw)['files']
            check(previous and set(previous) <= catalog.keys(), 'Invalid manifest')
    systemd = live and Path('/run/systemd/system').is_dir()
    with_gui = gui == '--with-gui' or DESKTOP in previous or (legacy and (root/DESKTOP).exists())
    changes, manifest = {}, {}
    for rel, (data, mode, hashes, graphical) in catalog.items():
        path = root/rel
        if graphical and not with_gui and rel not in previous and not legacy:
            continue
        if rel == TIMER and path.is_symlink() and os.readlink(path) == '/dev/null':
            validate(root, path.parent, True)
            continue
        validate(root, path)
        actual = sha(path.read_bytes()) if path.exists() else None
        owned = actual and (actual in hashes if legacy else previous.get(rel) == actual)
        if uninstall:
            if owned:
                changes[rel] = (None, None)
            elif actual:
                print('Preserving unmanaged or modified file:', path)
            continue
        if graphical and not with_gui:
            continue
        if rel == CRON and (not owned if upgrade else systemd):
            continue
        check(not actual or owned, f'Preserving conflicting file: {path}')
        changes[rel] = (data, mode)
        manifest[rel] = sha(data)
    if legacy:
        check(LIB+'/ucm.sh' in changes and (root/LIB/'ucm.sh').is_file()
              and sha((root/LIB/'ucm.sh').read_bytes()) in catalog[LIB+'/ucm.sh'][2], 'Unknown legacy installation')
    for suffix in ('','/prune','/prune/runs','/prune/used-authorizations','/deployment'):
        path = root/(PRIVATE+suffix)
        validate(root, path, True)
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
        check(stat.S_IMODE(path.stat().st_mode) == 0o700, f'Unsafe history directory {path}')
    changes[MARK] = (None, None) if uninstall else (json.dumps(
        {'version':version,'files':manifest},sort_keys=True).encode(),0o644)
    commit(root, journal, changes, known, systemd and uninstall and TIMER in changes)
    if uninstall:
        for name in ('gui','lib','prune',''):
            try:
                (root/LIB/name).rmdir()
            except OSError:
                pass
        print('Uninstalled managed files. Logs, recovery state and unknown files retained.')
    if systemd:
        subprocess.run(['/usr/bin/systemctl','daemon-reload'],check=True)
        if not upgrade and TIMER in changes and not (root/CRON).exists():
            subprocess.run(['/usr/bin/systemctl','enable','--now','ucm.timer'],check=True)
    if not uninstall:
        print('Installation complete.')


if __name__ == '__main__':
    try:
        deploy(*sys.argv[1:])
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        sys.exit(f'Deployment stopped: {exc}')
