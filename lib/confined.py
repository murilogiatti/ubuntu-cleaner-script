"""Linux cleanup with mount preflight and descriptor-relative traversal."""
import os
import re
import stat
import sys
import time
from contextlib import contextmanager
from pathlib import Path

FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def mounts():
    with open('/proc/self/mountinfo', 'rb') as f:
        for line in f:
            raw = re.sub(rb'\\([0-7]{3})', lambda m: bytes([int(m[1], 8)]), line.split()[4])
            yield Path(os.fsdecode(raw))


def mount_id(fd):
    for line in Path(f'/proc/self/fdinfo/{fd}').read_text().splitlines():
        if line.startswith('mnt_id:'):
            return int(line.split()[1])
    raise OSError('mount ID unavailable')


@contextmanager
def child(fd, name, mid):
    sub = os.open(name, FLAGS, dir_fd=fd)
    try:
        if mount_id(sub) != mid:
            raise OSError('mount boundary')
        yield sub
    finally:
        os.close(sub)


def clear(fd, mid, mode):
    for name in os.listdir(fd):
        st = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if mode == 'apt':
            if not stat.S_ISREG(st.st_mode) or not name.endswith(('.bak', '.curtin.orig')):
                continue
        elif mode == 'links':
            if not stat.S_ISLNK(st.st_mode):
                continue
            try:
                os.stat(name, dir_fd=fd)
            except (FileNotFoundError, NotADirectoryError):
                pass
            else:
                continue
        elif stat.S_ISDIR(st.st_mode):
            with child(fd, name, mid) as sub:
                clear(sub, mid, mode)
            if mode != 'logs':
                os.rmdir(name, dir_fd=fd)
            continue
        elif mode == 'logs' and (not stat.S_ISREG(st.st_mode) or time.time()-st.st_mtime < 8*86400):
            continue
        os.unlink(name, dir_fd=fd)


def walk(fd, mid, parts, mode):
    name = parts[0]
    if len(parts) == 1 and mode == 'unlink':
        os.unlink(name, dir_fd=fd)
        return
    if mode == 'probe':
        try:
            os.stat(name, dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return
    with child(fd, name, mid) as sub:
        if len(parts) > 1:
            walk(sub, mid, parts[1:], mode)
            return
        if mode not in ('check', 'probe'):
            clear(sub, mid, mode)
    if mode == 'tree':
        os.rmdir(name, dir_fd=fd)


def main(mode, base, *paths):
    if mode not in {'probe','check','batch','empty','tree','logs','apt','links','unlink'} or not paths:
        raise ValueError('invalid cleanup')
    base = Path(base)
    targets = list(map(Path, paths))
    points = set(mounts())
    if not points or not base.is_absolute() or base.resolve(strict=True) != base:
        raise ValueError('unverified base')
    safe = []
    for path in targets:
        if base not in path.parents or '..' in path.parts:
            raise ValueError('outside cleanup base')
        if any(base in m.parents and (m == path or m in path.parents or path in m.parents) for m in points):
            if mode == 'batch':
                print(f'Skipping mounted target: {path}', file=sys.stderr)
                continue
            raise ValueError(f'mounted target: {path}')
        safe.append(path)
    fd = os.open(base, FLAGS)
    try:
        mid = mount_id(fd)
        for path in safe:
            walk(fd, mid, path.relative_to(base).parts, mode)
    finally:
        os.close(fd)


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, IndexError) as e:
        sys.exit(f'Cleanup stopped: {e}')
