#!/usr/bin/env python3
"""Selective planning and execution. All production mutation goes through the installed helper."""
import base64
import configparser
import contextlib
import fcntl
import hashlib
import hmac
import importlib.util
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import secrets
import stat
import subprocess
import sys
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent
INSTALLED = Path("/usr/local/lib/ucm")
RUNS = Path("/var/lib/ucm/prune/runs")
KEY = RUNS.parent / "plan-hmac.key"
USED = RUNS.parent / "used-authorizations"
SEAL_TTL = 900
MAINTENANCE_TTL = 600
LOCK = Path("/run/ucm.lock")
CACHE = Path("/var/cache/apt/archives")
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C", "HOME": "/root"}
MAX_INPUT = 2 * 1024 * 1024
PKG = re.compile(r"[a-z0-9][a-z0-9+.-]*(?::[a-z0-9][a-z0-9-]*)?")
UNIT = re.compile(r"[A-Za-z0-9_.@-]+\.(?:service|socket|timer)")
HEX = re.compile(r"[a-f0-9]{64}")


class Refused(RuntimeError):
    pass


def require(ok, reason):
    if not ok:
        raise Refused(reason)


def canonical(data):
    return json.dumps(data, ensure_ascii=True, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def digest(data):
    return hashlib.sha256(canonical(data)).hexdigest()


def snap_inventory_digest(snaps):
    """Snapd returns a collection, not a guaranteed order for top-level entries.

    Sort the *complete* canonical objects. No fields, duplicate entries or nested
    sequence ordering are discarded. Unknown (None) stays distinct from empty.
    Actual contents/revisions/status/metadata changes still invalidate a plan.
    """
    return digest(sorted(snaps, key=canonical) if type(snaps) is list else snaps)


def file_hash(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def no_duplicates(pairs):
    obj = {}
    for k, v in pairs:
        require(k not in obj, "duplicate JSON key")
        obj[k] = v
    return obj


MAX_RECORD = 16 * 1024 * 1024


def read_record(stream):
    record = read_json(stream, MAX_RECORD)
    version = record.get("format", 1)
    require(version in (1, 2), "unknown history format")
    if version == 2:
        require("plan" not in record, "duplicate stored plan")
        record["plan"] = record["seal"]["plan"]
    require(record["plan"] == record["seal"]["plan"], "history plan mismatch")
    return record


def read_json(stream, limit=MAX_INPUT):
    raw = stream.read(limit + 1)
    require(len(raw) <= limit, "input too large")
    return json.loads(raw, object_pairs_hook=no_duplicates,
                      parse_constant=lambda _: (_ for _ in ()).throw(Refused("invalid number")))


def protected(path, directory=False):
    """Root-owned, not writable by group/world, no symlink anywhere."""
    for p in [*reversed(path.parents), path]:
        s = p.lstat()
        require(s.st_uid == 0 and s.st_gid == 0 and not s.st_mode & 0o022 and not stat.S_ISLNK(s.st_mode),
                f"unprotected path: {p}")
        require(stat.S_ISDIR(s.st_mode) if p != path or directory else stat.S_ISREG(s.st_mode),
                f"unexpected file type: {p}")


def validate_installation():
    require(os.geteuid() == 0 and ROOT == INSTALLED and
            Path(os.path.abspath(__file__)) == INSTALLED / "prune/transaction.py",
            "installed root helper required")
    for p in (INSTALLED, INSTALLED / "lib", INSTALLED / "prune"):
        protected(p, directory=True)
    for rel in ("prune/helper.sh", "prune/transaction.py", "prune/planner.py",
                "prune/catalog.json", "lib/prune_ops.sh", "lib/prune_audit.sh", "lib/gpu_health.sh"):
        protected(INSTALLED / rel)


def load_planner():
    # Refuse before importing any project code when called as an elevated entry point.
    if __name__ == "__main__" and sys.argv[1:] != ["plan"]:
        validate_installation()
    spec = importlib.util.spec_from_file_location("ucm_planner", ROOT / "prune/planner.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


planner = None


def private_history():
    for p in (RUNS.parent.parent, RUNS.parent, RUNS, USED):
        p.mkdir(mode=0o700, exist_ok=True)
        protected(p, directory=True)
        require(p.stat().st_mode & 0o777 == 0o700, "history must be root-private")


def signing_key(create=False):
    # Caller holds the shared lock. Never accept a path or key from stdin.
    if create and not KEY.exists():
        fd = os.open(KEY, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(secrets.token_bytes(32))
            f.flush()
            os.fsync(f.fileno())
        dfd = os.open(KEY.parent, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    protected(KEY)
    st = KEY.lstat()
    require(st.st_mode & 0o777 == 0o600 and st.st_nlink == 1, "unsafe signing key")
    with KEY.open("rb") as f:
        key = f.read(33)
    require(len(key) == 32, "invalid signing key")
    return key


def seal_plan(plan, uid, host, key, now=None):
    verify_plan(plan, uid, host)
    now = int(time.time()) if now is None else now
    body = {"plan": plan, "authorization": {"uid": uid, "issued": now,
            "expires": now + SEAL_TTL, "nonce": secrets.token_hex(16)}}
    return {**body, "mac": hmac.new(key, canonical(body), hashlib.sha256).hexdigest()}


def verify_seal(sealed, uid, key, now=None, historical=False):
    require(type(sealed) is dict and set(sealed) == {"plan", "authorization", "mac"},
            "root-authenticated seal required")
    body = {k: sealed[k] for k in ("plan", "authorization")}
    mac = sealed["mac"]
    require(type(mac) is str and HEX.fullmatch(mac) and
            hmac.compare_digest(mac, hmac.new(key, canonical(body), hashlib.sha256).hexdigest()),
            "root authorization MAC mismatch")
    auth = body["authorization"]
    require(auth["uid"] == uid and body["plan"]["manifest"]["uid"] == uid,
            "authorization belongs to another caller")
    require(type(auth["issued"]) is int and type(auth["expires"]) is int and
            auth["expires"] - auth["issued"] == SEAL_TTL and
            re.fullmatch(r"[a-f0-9]{32}", auth["nonce"]), "invalid authorization")
    now = int(time.time()) if now is None else now
    require(historical or auth["issued"] <= now <= auth["expires"], "authorization expired")
    return body["plan"]


def consume_seal(sealed, run_id):
    # Persist the single-use nonce before any mutation, including snapshots.
    nonce = sealed["authorization"]["nonce"]
    try:
        fd = os.open(USED / nonce, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except FileExistsError:
        raise Refused("authorization already consumed") from None
    with os.fdopen(fd, "w") as f:
        f.write(run_id + "\n")
        f.flush()
        os.fsync(f.fileno())
    dfd = os.open(USED, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def cache_meta(path):
    protected(path)
    s = path.lstat()
    require(s.st_nlink == 1 and path.parent == CACHE and path.name.endswith(".deb"), "unsafe cache file")
    return {"name": path.name, "dev": s.st_dev, "ino": s.st_ino, "size": s.st_size,
            "mtime": s.st_mtime_ns, "ctime": s.st_ctime_ns}


def fields(output):
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def apt_sections(output):
    return [dict(line.split(": ", 1) for line in section.splitlines() if ": " in line)
            for section in output.split("\n\n")]


def removed_by_simulation(output, target):
    removed = []
    for line in output.splitlines():
        if re.match(r"^(Inst|Conf|Purg)\s", line):
            raise Refused("unexpected APT operation")
        if line.startswith("Remv "):
            removed.append(line.split()[1])
    require(removed == [target], "APT would remove an unexpected dependency or cannot simulate")
    return removed


class Host:
    """Real adapter. Tests substitute this object, never PATH or a privileged test switch."""
    def op(self, action, *args, timeout=60):
        changing = action in {"unit-change", "package-restore", "package-remove", "package-mark", "daemon-reload"}
        if changing:
            self.checkpoint("before:" + action)
        p = subprocess.run(["/bin/bash", str(ROOT / "lib/prune_ops.sh"), action, *args],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                           env=ENV, cwd="/", timeout=timeout)
        require(p.returncode == 0, f"{action} failed ({p.returncode})")
        if changing:
            self.checkpoint("after:" + action)
        return p.stdout

    def checkpoint(self, phase):
        pass  # bound to the active durable step by run_step

    def inventory(self, uid):
        inv = planner.Inventory()
        inv.home = pwd.getpwuid(uid).pw_dir
        return inv

    def gpu(self):
        return planner.gpu_health()

    def boot(self):
        return Path("/proc/sys/kernel/random/boot_id").read_text().strip()

    def package_state(self, name, inv):
        require(PKG.fullmatch(name) and name in inv.packages, "package not installed")
        version, size = inv.packages[name]
        manual = set(self.op("package-manual").splitlines())
        auto = set(self.op("package-auto").splitlines())
        held = set(self.op("package-hold").splitlines())
        base = name.split(":")[0]
        aliases = {name, base}
        require(bool(aliases & manual) != bool(aliases & auto) and not aliases & held,
                "package mark unavailable or package held")
        removed = removed_by_simulation(self.op("apt-sim", name), name)
        units = set()
        for line in self.op("package-files", name).splitlines():
            if re.match(r"^/(?:usr/)?lib/systemd/system/[^/]+$", line):
                unit = Path(line).name
                if UNIT.fullmatch(unit):
                    units.add(unit)
        units = self.unit_states(units)
        # Bind the rollback archive to installed architecture as well as exact version.
        arch = self.op("package-arch", name).strip()
        require(re.fullmatch(r"[a-z0-9-]+", arch), "installed architecture not verified")
        # Missing metadata/archive is recorded honestly; do not fetch or substitute a version.
        try:
            meta = self.op("apt-metadata", name)
        except Refused:
            meta = ""
        allowed_hashes = {x.get("SHA256") for x in apt_sections(meta)
                          if x.get("Package") == base and x.get("Version") == version and x.get("Architecture") == arch}
        artifact = None
        for path in sorted(CACHE.glob(base + "_*.deb")):
            try:
                info = cache_meta(path)
                deb = apt_sections(self.op("deb-info", str(path)))[0]
                if deb.get("Package") != base or deb.get("Version") != version or deb.get("Architecture") != arch:
                    continue
                h = file_hash(path)
                if h in allowed_hashes and HEX.fullmatch(h):
                    artifact = dict(info, sha256=h, architecture=deb.get("Architecture"))
                    break
            except (OSError, Refused):
                continue
        return {"name": name, "version": version, "manual": bool(aliases & manual),
                "units": units, "artifact": artifact, "removed": removed, "size_bytes": size}

    def unit_states(self, names):
        states = {}
        for name in sorted(names):
            require(UNIT.fullmatch(name) and not name.startswith("-") and "@." not in name, "unsupported unit")
            p = fields(self.op("unit-info", name))
            if p.get("LoadState") == "not-found":
                continue
            require(p.get("Id") == name and p.get("LoadState") in ("loaded", "masked") and
                    p.get("NeedDaemonReload") == "no" and p.get("UnitFileState") in ("enabled", "disabled", "masked", "static") and
                    p.get("ActiveState") in ("active", "inactive"), "unit state is not exactly reversible")
            require(p.get("UnitFileState") != "masked" or p.get("ActiveState") == "inactive",
                    "active masked unit cannot be exactly restored")
            states[name] = p
        for p in states.values():
            require(set((p.get("Triggers", "") + " " + p.get("TriggeredBy", "")).split()) <= set(states),
                    "associated sockets/timers outside audited unit set")
        return states

    def autostart_state(self, path):
        require(path.parent == Path("/etc/xdg/autostart") and
                path.name in ("orca-autostart.desktop", "geoclue-demo-agent.desktop"),
                "autostart path outside audited system entries")
        protected(path)
        st = path.stat()
        require(st.st_nlink == 1 and st.st_size <= 65536, "unsafe desktop entry")
        raw = path.read_bytes()
        text = raw.decode("utf-8")
        parser = configparser.ConfigParser(interpolation=None, strict=True)
        parser.optionxform = str
        parser.read_string(text)
        require("Desktop Entry" in parser and parser["Desktop Entry"].get("Type") == "Application" and parser["Desktop Entry"].get("Exec") and parser["Desktop Entry"].get("Hidden", "false").lower() == "false",
                "desktop entry already disabled or unsupported")
        # Preserve comments/translations/format; set only Hidden in the main group.
        lines = text.splitlines(keepends=True)
        start = next(i for i, line in enumerate(lines) if line.strip() == "[Desktop Entry]")
        end = next((i for i in range(start+1, len(lines)) if lines[i].lstrip().startswith("[")), len(lines))
        keys = [i for i in range(start+1, end) if re.match(r"^Hidden\s*=", lines[i])]
        if keys:
            lines[keys[0]] = "Hidden=true\n"
        else:
            lines.insert(start+1, "Hidden=true\n")
        disabled = "".join(lines).encode()
        return {"path": str(path), "original": base64.b64encode(raw).decode(),
                "disabled": base64.b64encode(disabled).decode(), "mode": stat.S_IMODE(st.st_mode),
                "gid": st.st_gid, "sha256": hashlib.sha256(raw).hexdigest()}

    def replace_autostart(self, before, restore=False):
        path = Path(before["path"])
        protected(path)
        require(path.stat().st_nlink == 1, "unsafe desktop link")
        original = base64.b64decode(before["original"], validate=True)
        disabled = base64.b64decode(before["disabled"], validate=True)
        expected, desired = (disabled, original) if restore else (original, disabled)
        now = path.read_bytes()
        if now == desired:
            return
        require(now == expected, "desktop entry changed outside UCM")
        temp = path.with_name(".ucm-" + uuid.uuid4().hex)
        fd = os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, before["mode"])
        try:
            with os.fdopen(fd, "wb") as f:
                os.fchown(f.fileno(), 0, before["gid"])
                os.fchmod(f.fileno(), before["mode"])
                f.write(desired)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)

    def cache(self):
        return [cache_meta(p) for p in sorted(CACHE.glob("*.deb"))]

    def snap_evidence(self, item, inv):
        selected = [] if inv.snaps is None else [s for s in inv.snaps if any(
            planner.fnmatch.fnmatchcase(s.get("name", ""), p["pattern"]) for p in item["probes"])]
        local = []
        for s in selected:
            n, r = str(s.get("name", "")), str(s.get("revision", ""))
            if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", n) or not re.fullmatch(r"[0-9]+", r):
                continue
            p = Path("/var/lib/snapd/snaps") / f"{n}_{r}.snap"
            try:
                protected(p)
                local.append({"name": n, "revision": r, "bytes": p.stat().st_size,
                              "policy": "local file observed; exact offline restoration of disabled state unverified"})
            except OSError:
                pass
            except Refused:
                pass
        candidates, reserve = planner.snap_candidates(inv)
        return {"local_artifacts": local, "reserve": reserve, "candidates": candidates,
                "policy": "automatic removal denied: no audited exact offline inverse"}

    def snapshot_status(self):
        return {"available": Path("/usr/bin/timeshift").is_file(),
                "configured": Path("/etc/timeshift/timeshift.json").is_file()}

    def create_snapshot(self, run_id):
        # Conservative supported layout: configured RSYNC destination already mounted.
        cfg = Path("/etc/timeshift/timeshift.json")
        protected(cfg)
        d = json.loads(cfg.read_text())
        require(str(d.get("btrfs_mode")).lower() == "false", "only verified RSYNC layout supported")
        device = d.get("backup_device_uuid")
        require(isinstance(device, str) and re.fullmatch(r"[a-fA-F0-9-]{4,64}", device), "snapshot device unknown")
        p = subprocess.run(["/usr/bin/findmnt", "-rn", "-o", "TARGET", "--source", "UUID=" + device],
                           capture_output=True, text=True, env=ENV, timeout=10)
        destinations = p.stdout.splitlines()
        require(p.returncode == 0 and len(destinations) == 1, "snapshot destination must be mounted")
        mount = Path(destinations[0])
        require(mount.is_absolute(), "invalid snapshot mount")
        protected(mount, directory=True)
        store = mount / "timeshift/snapshots"
        if store.exists():
            protected(store, directory=True)
        root = shutil.disk_usage("/")
        free = shutil.disk_usage(mount).free
        require(free >= root.used + 1024**3, "insufficient conservative snapshot space estimate")
        tag = "ucm-" + run_id[:24]
        before = self.op("snapshot-list", timeout=120)
        self.op("snapshot-create", tag, timeout=7200)
        after = self.op("snapshot-list", timeout=120)
        ids = set(re.findall(r"\b\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\b", after)) - set(
            re.findall(r"\b\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\b", before))
        require(len(ids) == 1, "snapshot ID could not be uniquely verified")
        sid = ids.pop()
        require(any(sid in line and tag in line for line in after.splitlines()), "snapshot run tag not verified")
        snap = store / sid
        protected(snap, directory=True)
        protected(snap / "info.json")
        info = json.loads((snap / "info.json").read_text())
        require(isinstance(info, dict) and bool(info), "invalid snapshot metadata")
        for entry in ("localhost/etc", "localhost/var/lib/dpkg"):
            protected(snap / entry, directory=True)
        protected(snap / "localhost/var/lib/dpkg/status")
        require((snap / "localhost/var/lib/dpkg/status").stat().st_size > 0, "snapshot dpkg state absent")
        require(file_hash(snap / "localhost/var/lib/dpkg/status") == file_hash(Path("/var/lib/dpkg/status")),
                "snapshot package database differs from current root")
        return {"id": sid, "tag": tag, "device_uuid": device, "mode": "RSYNC", "root_path": str(snap / "localhost"),
                "free_before_bytes": free, "root_used_bytes": root.used}

    def verify_snapshot_exists(self, snapshot):
        p = Path(snapshot["root_path"])
        require(p.is_absolute() and p.name == "localhost" and p.parent.name == snapshot["id"], "snapshot path invalid")
        protected(p, directory=True)
        protected(p.parent / "info.json")
        protected(p / "var/lib/dpkg/status")

    def verify_snapshot_item(self, snapshot, operation):
        if operation["kind"] == "autostart":
            p = Path(snapshot["root_path"]) / operation["before"]["path"].lstrip("/")
            protected(p)
            require(file_hash(p) == operation["before"]["sha256"], "snapshot lacks original desktop entry")

    def stop_units(self, states):
        ordered = sorted(states, key=lambda n: (not n.endswith((".timer", ".socket")), n))
        for n in ordered:
            p = states[n]
            if p["ActiveState"] == "active":
                self.op("unit-change", "stop", n)
            if p["UnitFileState"] == "enabled":
                self.op("unit-change", "disable", n)

    def restore_units(self, states):
        for n, p in sorted(states.items()):
            current = self.unit_states({*states})
            require(n in current, "unit missing after restore")
            actual = current[n]["UnitFileState"]
            desired = p["UnitFileState"]
            if actual == "masked" and desired != "masked":
                self.op("unit-change", "unmask", n)
            if desired == "masked" and actual != "masked":
                self.op("unit-change", "mask", n)
            elif desired == "enabled" and actual != "enabled":
                self.op("unit-change", "enable", n)
            elif desired == "disabled" and actual == "enabled":
                self.op("unit-change", "disable", n)
        for n, p in sorted(states.items(), key=lambda x: (x[0].endswith((".timer", ".socket")), x[0])):
            current = self.unit_states(set(states))[n]
            if current["ActiveState"] != p["ActiveState"]:
                self.op("unit-change", "start" if p["ActiveState"] == "active" else "stop", n)
        actual = self.unit_states(set(states))
        require(all(actual[n][k] == p[k] for n, p in states.items()
                    for k in ("ActiveState", "UnitFileState", "SubState") if k in p), "unit restoration not verified")

    def stage_archive(self, operation, folder):
        a = operation["before"]["artifact"]
        src = CACHE / a["name"]
        require(cache_meta(src) == {k: v for k, v in a.items() if k not in ("sha256", "architecture")},
                "APT archive changed")
        target = folder / (a["sha256"] + ".deb")
        if not target.exists():
            with src.open("rb") as source, target.open("xb") as out:
                shutil.copyfileobj(source, out)
                out.flush()
                os.fsync(out.fileno())
        protected(target)
        require(file_hash(target) == a["sha256"], "staged archive SHA mismatch")

    def check_step(self, operation, uid):
        kind, before = operation["kind"], operation["before"]
        if kind == "package":
            require(self.package_state(before["name"], self.inventory(uid)) == before, "package simulation or original state changed")
        elif kind == "unit":
            require(self.unit_states(set(before)) == before, "unit state changed")
        elif kind == "autostart":
            require(self.autostart_state(Path(before["path"])) == before, "desktop entry changed")
        elif kind == "apt_cache":
            require(self.cache() == before, "cache contents changed")
        else:
            raise Refused("unsupported action")

    def post_state(self, operation):
        before = operation["before"]
        if operation["kind"] == "package":
            inv = self.inventory(0)
            require(inv.packages is not None, "package state unavailable")
            installed = inv.packages.get(before["name"])
            result = {"installed": list(installed) if installed else None}
            if before["units"]:
                result["units"] = self.unit_states(set(before["units"]))
            if installed:
                marks = set(self.op("package-manual").splitlines())
                result["manual"] = bool({before["name"], before["name"].split(":")[0]} & marks)
            return result
        if operation["kind"] == "unit":
            return self.unit_states(set(before))
        if operation["kind"] == "autostart":
            p = Path(before["path"])
            require(not p.is_symlink(), "autostart replaced by symlink")
            require(p.exists(), "autostart removed")
            protected(p)
            return {"sha256": file_hash(p)}
        return None

    def original_matches(self, op, current):
        before = op["before"]
        if op["kind"] == "unit":
            return bool(before) and before == current
        if op["kind"] == "autostart":
            return current["sha256"] == before["sha256"] and self.autostart_state(Path(before["path"])) == before
        if op["kind"] == "package":
            return bool(current["installed"] and current["installed"][0] == before["version"]
                        and current["manual"] == before["manual"]
                        and current.get("units", {}) == before["units"])
        return False

    def apply_step(self, operation, folder):
        before = operation["before"]
        if operation["kind"] == "package":
            self.stop_units(before["units"])
            previous = dict(self.inventory(0).packages)
            self.op("package-remove", before["name"], timeout=600)
            previous.pop(before["name"])
            require(self.inventory(0).packages == previous, "package removal differed from exact simulation")
        elif operation["kind"] == "unit":
            self.stop_units(before)
            now = self.unit_states(set(before))
            require(all(p["ActiveState"] == "inactive" and p["UnitFileState"] != "enabled" for p in now.values()),
                    "unit disable not verified")
        elif operation["kind"] == "autostart":
            self.replace_autostart(before)
        elif operation["kind"] == "apt_cache":
            # Delete only exact preflight regular .deb artifacts, while holding archive lock.
            protected(CACHE / "lock")
            with os.fdopen(os.open(CACHE / "lock", os.O_RDWR | os.O_NOFOLLOW), "rb+") as lock:
                fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                require(self.cache() == before, "cache contents changed before lock")
                fd = os.open(CACHE, os.O_DIRECTORY | os.O_NOFOLLOW)
                try:
                    for a in before:
                        require(cache_meta(CACHE / a["name"]) == a, "cache entry changed")
                        os.unlink(a["name"], dir_fd=fd)
                finally:
                    os.close(fd)
        else:
            raise Refused("unsupported action")

    def revert_step(self, operation, folder):
        before = operation["before"]
        if operation["revert_mode"] == "none_irrecoverable":
            return "irrecoverable"
        if operation["kind"] == "package":
            a = before["artifact"]
            archive = folder / (a["sha256"] + ".deb")
            protected(archive)
            require(file_hash(archive) == a["sha256"], "rollback artifact corrupt")
            inventory = self.inventory(0)
            require(inventory.packages is not None, "installed packages unavailable")
            if before["name"] in inventory.packages:
                require(inventory.packages[before["name"]][0] == before["version"], "package changed since run")
            else:
                self.op("package-restore", str(archive), timeout=600)
            marks = set(self.op("package-manual" if before["manual"] else "package-auto").splitlines())
            if not {before["name"], before["name"].split(":")[0]} & marks:
                self.op("package-mark", "manual" if before["manual"] else "auto", before["name"])
            self.op("daemon-reload")
            require(self.inventory(0).packages.get(before["name"], (None,))[0] == before["version"],
                    "original package version not restored")
            self.restore_units(before["units"])
            marks = set(self.op("package-manual" if before["manual"] else "package-auto").splitlines())
            require(before["name"] in marks or before["name"].split(":")[0] in marks, "original mark not restored")
        elif operation["kind"] == "unit":
            self.restore_units(before)
        elif operation["kind"] == "autostart":
            # Original bytes were sealed and persisted in the root-only manifest.
            original = base64.b64decode(before["original"], validate=True)
            require(hashlib.sha256(original).hexdigest() == before["sha256"], "desktop inverse SHA mismatch")
            self.replace_autostart(before, restore=True)
        else:
            raise Refused("no audited inverse")
        return "restored"


def validate_request(request):
    legacy = {"ids", "confirm", "irrecoverable", "evidence"}
    optional = {"snapshot_mode", "allow_unverified_packages"}
    require(type(request) is dict and set(request) in (legacy, legacy | optional),
            "request must contain ids, confirm, irrecoverable, evidence and optionally snapshot_mode and allow_unverified_packages")
    max_ids = len(planner.load_catalog()["items"])
    for k in ("ids", "confirm", *(["allow_unverified_packages"] if "snapshot_mode" in request else [])):
        v = request[k]
        require(type(v) is list and len(v) <= max_ids and all(type(x) is str and re.fullmatch(r"[a-z0-9-]+", x) for x in v)
                and len(set(v)) == len(v), "invalid or duplicated selection")
    require(bool(request["ids"]) and set(request["confirm"]) <= set(request["ids"]), "invalid confirmation")
    require(type(request["irrecoverable"]) is bool and type(request["evidence"]) is dict, "invalid evidence")
    if "snapshot_mode" in request:
        require(request["snapshot_mode"] in ("create", "without"), "invalid snapshot mode")
        require(set(request["allow_unverified_packages"]) <= set(request["ids"]), "invalid package risk confirmation")
    for k, v in request["evidence"].items():
        # An explicit operator attestation is NOT machine proof. Never promotes to green alone.
        require(k in request["ids"] and type(v) is str and 1 <= len(v) <= 500, "invalid evidence")
    normalized = {**request, "ids": sorted(request["ids"]), "confirm": sorted(request["confirm"])}
    if "snapshot_mode" in request:
        normalized["allow_unverified_packages"] = sorted(request["allow_unverified_packages"])
    return normalized


def make_plan(request, uid, host):
    request = validate_request(request)
    catalog = planner.load_catalog()["items"]
    byid = {i["id"]: i for i in catalog}
    require(set(request["ids"]) <= byid.keys(), "ID outside catalogue allowlist")
    require(all(byid[k].get("action") == "package" and k != "kernel-excess" for k in request.get("allow_unverified_packages", [])),
            "unverified package confirmation must identify an eligible non-kernel package")
    inv = host.inventory(uid)
    gpu = host.gpu()
    operations, blocked = [], []
    for key in request["ids"]:
        item = byid[key]
        observations = [inv.probe(p) for p in item["probes"]]
        classified = planner.verify_item(item, inv, planner.classify(item, observations))
        risk = classified["effective_risk"]
        try:
            require(not classified["locked"] and item["risk"] != "red", "red rule is locked")
            require(item.get("action"), item.get("execution_limit", "no audited action"))
            require(not gpu["pruning_blocked"], "NVIDIA blocked: " + gpu["reason"])
            require(classified["state"] != "absent" and not any(p["partial"] for p in observations),
                    "item absent or partially observed")
            require(risk != "yellow" or key in request["confirm"], "yellow confirmation required")
            action = item["action"]
            original, revert, estimated = None, None, None
            if action == "snap_inventory":
                blocked.append({"id": key, "reason": item["execution_limit"],
                                "evidence": host.snap_evidence(item, inv), "revert_mode": None})
                continue
            if action == "package":
                require(bool(request["evidence"].get(key)), "explicit non-use evidence required")
                if key == "kernel-excess":
                    names = set(classified.get("candidates") or [])
                    require(classified["condition_verified"], "previous successful boot not verified; preserve kernels")
                else:
                    names = {m["name"] for p in observations for m in p["matches"] if p["kind"] == "package"}
                if key == "hunspell-pt-pt":
                    require(inv.packages is not None and "hunspell-pt-br" in inv.packages, "pt-BR dictionary not verified")
                require(len(names) == 1, "must resolve to one exact package")
                name = names.pop()
                for red in catalog:
                    if red["risk"] == "red" or red.get("unverified_risk") == "red":
                        require(not any(p["kind"] == "package" and planner.fnmatch.fnmatchcase(name.split(":")[0], p["pattern"])
                                        for p in red["probes"]), "package overlaps red protection")
                original = host.package_state(name, inv)
                if original["artifact"] is None:
                    # Kernels retain the stronger inverse safeguard even with consent.
                    require(key != "kernel-excess", "exact local APT archive required for kernel")
                    require(key in request.get("allow_unverified_packages", []),
                            "exact local APT archive unavailable; explicit package-specific irreversible consent required")
                    revert = "none_irrecoverable"
                else:
                    revert = "reinstall_pkg"
                estimated = original["size_bytes"]
            elif action in ("unit", "reporting_units"):
                require(bool(request["evidence"].get(key)), "explicit optional-service evidence required")
                original = host.unit_states({p["pattern"] for p in item["probes"] if p["kind"] == "unit"})
                for red in catalog:
                    if red["risk"] == "red" or red.get("unverified_risk") == "red":
                        require(not any(p["kind"] == "unit" and any(planner.fnmatch.fnmatchcase(n,p["pattern"]) for n in original)
                                        for p in red["probes"]), "unit overlaps red protection")
                require(original and any(p["ActiveState"] == "active" or p["UnitFileState"] == "enabled" for p in original.values()),
                        "no enabled or active audited optional unit")
                action, revert, estimated = "unit", "reenable_unit", 0
            elif action == "autostart":
                require(bool(request["evidence"].get(key)), "all-user non-use evidence required")
                names = [m["name"] for p in observations for m in p["matches"]]
                require(len(names) == 1 and Path(names[0]).parent == Path("/etc/xdg/autostart"),
                        "user override or multiple desktop entries: no audited inverse")
                original = host.autostart_state(Path(names[0]))
                revert = "restore_desktop_entry" if "snapshot_mode" in request else "snapshot_restore"
                estimated = 0
            elif action == "apt_cache":
                require(request["irrecoverable"], "cache deletion requires explicit irrecoverable authorization")
                original = host.cache()
                require(original, "no verified APT downloads")
                revert, estimated = "none_irrecoverable", sum(a["size"] for a in original)
            else:
                raise Refused("unknown action")
            operations.append({"id": key, "kind": action, "risk": risk, "before": original,
                               "confirmation": key in request["confirm"],
                               "evidence": request["evidence"].get(key), "revert_mode": revert,
                               "estimated_bytes": estimated})
        except (Refused, OSError, subprocess.TimeoutExpired) as exc:
            blocked.append({"id": key, "reason": str(exc), "revert_mode": None})
    if any(o["kind"] == "apt_cache" for o in operations) and any(o["kind"] == "package" for o in operations):
        blocked.append({"id": "apt-cache", "reason": "cache removal may destroy inverse archives; separate plans", "revert_mode": None})
    # Never apply a partly accepted selection; dependencies/units must not overlap.
    unit_names = [n for o in operations for n in (o["before"]["units"] if o["kind"] == "package" else
                  o["before"] if o["kind"] == "unit" else {})]
    if len(set(unit_names)) != len(unit_names):
        blocked.append({"id": "batch", "reason": "overlapping units", "revert_mode": None})
    # Existing clients retain the old fail-closed default. Explicit omission is
    # part of the signed request; an attempted snapshot failure never downgrades.
    snapshot_recommended = any(o["kind"] != "apt_cache" for o in operations)
    snapshot_required = snapshot_recommended and request.get("snapshot_mode", "create") == "create"
    snapshot = host.snapshot_status()
    if snapshot_required and not (snapshot["available"] and snapshot["configured"]):
        blocked.append({"id": "batch", "reason": "Timeshift unavailable or unconfigured; choose explicit no-snapshot consent or configure Timeshift", "revert_mode": None})
    manifest = {"schema_version": 1, "mode": "selective_plan", "request": request, "uid": uid,
                "catalog_hash": digest(catalog), "boot_id": host.boot(), "nvidia": gpu,
                "package_inventory_hash": digest(inv.packages), "snap_inventory_hash": snap_inventory_digest(inv.snaps),
                "snapshot_required": snapshot_required, "snapshot_preflight": snapshot,
                "snapshot_recommended": snapshot_recommended,
                "without_snapshot_consented": snapshot_recommended and request.get("snapshot_mode") == "without",
                "operations": operations, "blocked": blocked, "executable": bool(operations) and not blocked}
    return {"manifest": manifest, "hash": digest(manifest)}


@contextlib.contextmanager
def exclusive(lock=LOCK):
    protected(lock.parent, directory=True)
    fd = os.open(lock, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == 0 and st.st_gid == 0 and not st.st_mode & 0o022 and st.st_nlink == 1,
                "unsafe shared lock")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Refused("UCM maintenance or pruning already running") from None
        yield fd
    finally:
        os.close(fd)


def save_record(folder, record):
    tmp = folder / ("record." + uuid.uuid4().hex + ".next")
    with tmp.open("x", encoding="utf-8") as out:
        stored = dict(record)
        if "seal" in stored:
            stored["format"] = 2
            stored.pop("plan")
        data = canonical(stored)
        require(len(data) <= MAX_RECORD, "history limit exceeded")
        out.write(data.decode("ascii"))
        out.flush()
        os.fsync(out.fileno())
    os.replace(tmp, folder / "record.json")
    fd = os.open(folder, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def verify_plan(plan, uid, host):
    require(type(plan) is dict and set(plan) == {"manifest", "hash"}, "invalid plan envelope")
    m = plan["manifest"]
    require(plan["hash"] == digest(m), "manifest hash mismatch")
    require(m.get("uid") == uid, "plan belongs to a different caller")
    fresh = make_plan(m["request"], uid, host)
    require(fresh == plan, "plan no longer matches live state or was adulterated")
    require(m["executable"], "plan blocked")
    return m


def run_step(record, step, op, host, folder, reverse=False):
    # A crash between a command and its checkpoint leaves the last proven
    # fingerprint in place. Never adopt an unverified state after an exception.
    def checkpoint(phase):
        fingerprint = digest(host.post_state(op))
        if reverse and (phase == "reverting" or phase.startswith("before:")) and "fingerprint" in step:
            require(fingerprint == step["fingerprint"], "state changed during rollback")
        step["fingerprint"] = fingerprint
        step["phase"] = phase
        save_record(folder, record)

    checkpoint("reverting" if reverse else "applying")
    host.checkpoint = checkpoint
    try:
        if reverse:
            return host.revert_step(op, folder)
        host.apply_step(op, folder)
        checkpoint("applied")
    finally:
        del host.checkpoint


def execute_plan(plan, uid, host, folder, sealed=None):
    m = verify_plan(plan, uid, host)
    record = {"run_id": folder.name, "uid": uid, "plan": plan, "snapshot": None, "status": "preparing",
              "steps": [], "created_at": int(time.time())}
    if sealed is not None:
        record["seal"] = sealed
        require(len(canonical(sealed)) + 65536 * (1 + len(m["operations"])) <= MAX_RECORD,
                "insufficient history budget")
    save_record(folder, record)
    try:
        for op in m["operations"]:
            if op["kind"] == "package" and op["revert_mode"] == "reinstall_pkg":
                record.setdefault("archives", {})[op["id"]] = "staging"
                save_record(folder, record)
                host.stage_archive(op, folder)
                record["archives"][op["id"]] = "staged"
                save_record(folder, record)
        if m["snapshot_required"]:
            record["snapshot_tag"] = "ucm-" + folder.name[:24]
            save_record(folder, record)
            record["snapshot"] = host.create_snapshot(folder.name)
            save_record(folder, record)
            require(record["snapshot"] and record["snapshot"].get("id"), "no valid snapshot")
            for op in m["operations"]:
                host.verify_snapshot_item(record["snapshot"], op)
            record["execution_manifest"] = {"plan_hash": plan["hash"], "snapshot_id": record["snapshot"]["id"],
                                            "run_id": folder.name}
            record["execution_hash"] = digest(record["execution_manifest"])
            save_record(folder, record)
        verify_plan(plan, uid, host)
        for op in m["operations"]:
            require(not host.gpu()["pruning_blocked"], "NVIDIA blocked before step")
            host.check_step(op, uid)
            step = {"id": op["id"], "state": "attempted", "revert_mode": op["revert_mode"]}
            record["steps"].append(step)
            save_record(folder, record)
            run_step(record, step, op, host, folder)
            step["state"] = "complete"
            save_record(folder, record)
        record["status"] = "complete"
    except Exception as exc:
        record["status"], record["error"] = "failed", str(exc)[:1024]
    save_record(folder, record)
    return record


def reverse_run(record, uid, host, folder):
    require(record["uid"] == uid and record["status"] in ("complete", "failed", "rollback_failed", "rollback_in_progress", "preparing"),
            "run not eligible for rollback")
    require(not host.gpu()["pruning_blocked"], "NVIDIA blocked before rollback")
    plan = record["plan"]
    require(plan["hash"] == digest(plan["manifest"]), "stored manifest corrupt")
    require(plan["manifest"]["uid"] == uid, "stored plan identity mismatch")
    if plan["manifest"]["snapshot_required"] and record["steps"]:
        em = record.get("execution_manifest")
        require(em and record.get("execution_hash") == digest(em) and
                em["snapshot_id"] == record["snapshot"]["id"] and em["plan_hash"] == plan["hash"],
                "original verified snapshot manifest missing")
        host.verify_snapshot_exists(record["snapshot"])
    if not record["steps"]:
        tag = record.get("snapshot_tag")
        if tag == "ucm-" + folder.name[:24] and not record.get("snapshot") and isinstance(host, Host):
            listing = host.op("snapshot-list", timeout=120)
            ids = {sid for line in listing.splitlines() if tag in line.split()
                   for sid in re.findall(r"\b\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\b", line)}
            if len(ids) == 1:
                record["unverified_snapshot_id"] = ids.pop()
                save_record(folder, record)
        raise Refused("no attempted steps; inspect staged archives and snapshot " +
                      str(record.get("unverified_snapshot_id") or tag))
    byid = {x["id"]: x for x in plan["manifest"]["operations"]}
    record["status"] = "rollback_in_progress"
    save_record(folder, record)
    try:
        for step in reversed(record["steps"]):
            if step.get("rollback") in ("restored", "irrecoverable"):
                continue
            require(not host.gpu()["pruning_blocked"], "NVIDIA blocked before reverse step")
            op = byid[step["id"]]
            if op["revert_mode"] != "none_irrecoverable":
                current = host.post_state(op)
                if isinstance(host, Host) and host.original_matches(op, current):
                    step["rollback"] = "restored"
                    save_record(folder, record)
                    continue
                if "fingerprint" in step:
                    matches = step["fingerprint"] == digest(current)
                else:
                    matches = (step.get("state") == "complete" and "post_state" in step
                               and step["post_state"] == current)
                require(matches, "operation state changed or unverified: " + step["id"])
                step["fingerprint"] = digest(current)
            step["rollback"] = "attempted"
            save_record(folder, record)
            step["rollback"] = run_step(record, step, op, host, folder, reverse=True)
            save_record(folder, record)
        record["status"] = ("rollback_partial" if any(s.get("rollback") == "irrecoverable" for s in record["steps"])
                            else "rolled_back")
    except Exception as exc:
        record["status"], record["rollback_error"] = "rollback_failed", str(exc)[:1024]
    save_record(folder, record)
    return record


def sanitized(record):
    return {"run_id": record["run_id"], "status": record["status"], "created_at": record["created_at"],
            "archives": record.get("archives", {}), "snapshot_tag": record.get("snapshot_tag"),
            "snapshot_id": (record.get("snapshot") or {}).get("id"),
            "steps": [{k: v for k, v in s.items() if k in ("id", "state", "revert_mode", "rollback")} for s in record["steps"]]}


def copy_to_user(uid, record):
    # Drop all privileges before touching the caller's filesystem. Do not follow directory symlinks.
    account = pwd.getpwuid(uid)
    pid = os.fork()
    if pid == 0:
        try:
            os.initgroups(account.pw_name, account.pw_gid)
            os.setgid(account.pw_gid)
            os.setuid(uid)
            fd = os.open(account.pw_dir, os.O_DIRECTORY | os.O_NOFOLLOW)
            try:
                for name in (".local", "state", "ucm", "runs"):
                    try:
                        os.mkdir(name, 0o700, dir_fd=fd)
                    except FileExistsError:
                        pass
                    nextfd = os.open(name, os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                    os.close(fd)
                    fd = nextfd
                tmp = record["run_id"] + "." + uuid.uuid4().hex + ".next"
                out = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
                with os.fdopen(out, "wb") as f:
                    f.write(canonical(sanitized(record)) + b"\n")
                os.replace(tmp, record["run_id"] + ".json", src_dir_fd=fd, dst_dir_fd=fd)
            finally:
                os.close(fd)
            os._exit(0)
        except Exception:
            os._exit(1)
    return os.waitpid(pid, 0)[1] == 0


def seal_maintenance(envelope, uid, bridge, key, now=None):
    require(type(envelope) is dict and set(envelope) == {"request", "preconditions"},
            "Maintenance preview envelope required")
    request = envelope["request"]
    bridge.validate_request(request, execute=True)
    require(bridge.capture_preconditions(request, uid) == envelope["preconditions"],
            "Maintenance preconditions changed; repeat preview")
    now = int(time.time()) if now is None else now
    body = {"purpose": "maintenance", "request": request, "preconditions": envelope["preconditions"],
            "authorization": {"uid": uid, "issued": now, "expires": now + MAINTENANCE_TTL,
                              "nonce": secrets.token_hex(16)}}
    return {**body, "mac": hmac.new(key, canonical(body), hashlib.sha256).hexdigest()}


def verify_maintenance(sealed, uid, bridge, key, now=None):
    require(type(sealed) is dict and set(sealed) == {"purpose", "request", "preconditions", "authorization", "mac"}
            and sealed.get("purpose") == "maintenance", "Root-authenticated maintenance seal required")
    body = {k: v for k, v in sealed.items() if k != "mac"}
    mac = sealed["mac"]
    require(type(mac) is str and HEX.fullmatch(mac) and hmac.compare_digest(
            mac, hmac.new(key, canonical(body), hashlib.sha256).hexdigest()), "Maintenance authorization MAC mismatch")
    auth = body["authorization"]
    require(type(auth) is dict and set(auth) == {"uid", "issued", "expires", "nonce"}
            and auth["uid"] == uid and type(auth["issued"]) is int and type(auth["expires"]) is int
            and auth["expires"] - auth["issued"] == MAINTENANCE_TTL
            and type(auth["nonce"]) is str and re.fullmatch(r"[a-f0-9]{32}", auth["nonce"]),
            "Invalid maintenance authorization or caller")
    now = int(time.time()) if now is None else now
    require(auth["issued"] <= now <= auth["expires"], "Maintenance authorization expired")
    request = body["request"]
    bridge.validate_request(request, execute=True)
    require(bridge.capture_preconditions(request, uid) == body["preconditions"],
            "Maintenance preconditions changed; repeat preview")
    return request


def privileged(action):
    validate_installation()
    raw_uid = os.environ.get("PKEXEC_UID", "")
    require(raw_uid.isdecimal() and int(raw_uid) > 0, "pkexec caller UID required")
    uid = int(raw_uid)
    pwd.getpwuid(uid)
    os.environ.clear()
    os.environ.update(ENV)
    os.umask(0o077)
    request = read_json(sys.stdin.buffer)
    if action in ("maintenance-seal", "maintenance"):
        bridge_path = INSTALLED / "lib/maintenance_bridge.py"
        protected(bridge_path)
        spec = importlib.util.spec_from_file_location("ucm_maintenance_bridge", bridge_path)
        bridge = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(bridge)
        bridge.validate_installed(protected)
        # Same lock as timer/CLI/selective pruning, held through child completion.
        with exclusive() as lock_fd:
            private_history()
            if action == "maintenance-seal":
                print(json.dumps(seal_maintenance(request, uid, bridge, signing_key(create=True))))
                return 0
            validated = verify_maintenance(request, uid, bridge, signing_key())
            run_id = uuid.uuid4().hex
            consume_seal(request, run_id)
            return bridge.execute_installed(validated, uid, protected, lock_fd, run_id)
    host = Host()
    with exclusive():
        if action == "seal":
            verify_plan(request, uid, host)
            private_history()
            print(json.dumps(seal_plan(request, uid, host, signing_key(create=True))))
            return 0
        if action == "apply":
            private_history()
            plan = verify_seal(request, uid, signing_key())
            verify_plan(plan, uid, host)
            folder = RUNS / uuid.uuid4().hex
            consume_seal(request, folder.name)
            folder.mkdir(mode=0o700)
            record = execute_plan(plan, uid, host, folder, sealed=request)
        elif action == "rollback":
            require(type(request) is dict and set(request) == {"run_id"} and
                    type(request["run_id"]) is str and re.fullmatch(r"[a-f0-9]{32}", request["run_id"]), "invalid run ID")
            private_history()
            folder = RUNS / request["run_id"]
            protected(folder, directory=True)
            protected(folder / "record.json")
            with (folder / "record.json").open("rb") as f:
                record = read_record(f)
            require(record["run_id"] == folder.name, "history identity mismatch")
            require(verify_seal(record.get("seal"), uid, signing_key(), historical=True) == record["plan"],
                    "stored plan authorization mismatch")
            record = reverse_run(record, uid, host, folder)
        else:
            raise Refused("invalid privileged action")
        public = sanitized(record)
        public["user_copy_written"] = copy_to_user(uid, record)
        print(json.dumps(public))
        return 0 if record["status"] in ("complete", "rolled_back", "rollback_partial") else 1


def main():
    global planner
    try:
        planner = load_planner()
        if sys.argv[1:] == ["plan"]:
            require(os.getuid() != 0, "plan as normal user")
            print(json.dumps(make_plan(read_json(sys.stdin.buffer), os.getuid(), Host()), ensure_ascii=False))
            return 0
        if len(sys.argv) == 2 and sys.argv[1] in ("seal", "apply", "rollback", "maintenance-seal", "maintenance"):
            return privileged(sys.argv[1])
        raise Refused("unsupported mode")
    except Exception as exc:
        print(json.dumps({"error": str(exc), "execution_supported": False}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
else:
    planner = load_planner()
