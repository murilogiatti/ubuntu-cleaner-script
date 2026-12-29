"""Fixed conventional-maintenance adapter; no cleanup implementation here.

Normal-user preview/status and installed pkexec helper delegation share the
same category-to-CLI mapping. Conventional maintenance is NOT a pruning plan.
"""
import datetime
import json
import os
from pathlib import Path
import pwd
import stat
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parent.parent
INSTALLED = Path("/usr/local/lib/ucm")
PRIVATE = Path("/var/lib/ucm/maintenance")
LOCK = Path("/run/ucm.lock")
ENV = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C"}
CATEGORIES = ("apt", "snap", "flatpak", "logs", "user", "dev", "gpu", "trash", "diagnostics")
FLAGS = {key: "--skip-" + key for key in CATEGORIES}
USER_CHILDREN = {"dev", "gpu", "trash"}
# Only these fixed installed modules can be sourced by this invocation.
MODULES = ("common.sh", "apt_maint.sh", "snap_clean.sh", "log_vacuum.sh",
           "run_as_user.sh", "system_extra.sh", "diagnostics.sh", "user_maint.sh",
           "browser_cache.sh", "thumbnail.sh", "dev_clean.sh", "gpu_cache.sh")
MAX_REQUEST = 16 * 1024
MAX_REPORT = 512 * 1024


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_request(request, *, execute):
    require(type(request) is dict and set(request) == {"categories", "language", "confirmed"},
            "Invalid maintenance request fields")
    categories = request["categories"]
    require(type(categories) is list and 0 < len(categories) <= len(CATEGORIES)
            and all(type(x) is str and x in CATEGORIES for x in categories)
            and len(set(categories)) == len(categories), "Invalid or empty maintenance categories")
    require(not (set(categories) & USER_CHILDREN) or "user" in categories,
            "User-level categories require the user scope")
    require(type(request["language"]) is str and request["language"] in {"en", "pt_BR"}, "Invalid language")
    require(type(request["confirmed"]) is bool and request["confirmed"] is execute,
            "Explicit execution confirmation required" if execute else "Preview must not authorize maintenance")
    return set(categories)


def argv_for(request, uid, *, execute, root=ROOT, report=None):
    selected = validate_request(request, execute=execute)
    require(type(uid) is int and uid > 0, "Normal user required")
    args = ["/bin/bash", str(root / "ucm.sh"), "--yes", "--user", str(uid)]
    if not execute:
        args.append("--dry-run")
        require(report is None, "Preview must not write a report")
    else:
        require(root == INSTALLED and isinstance(report, Path) and report.parent.parent == PRIVATE
                and report.name == "report.md", "Protected report path required")
        args.extend(["--log", "/var/log/ucm_maintenance.log", "--report", str(report)])
    args.extend(flag for category, flag in FLAGS.items() if category not in selected)
    return args


def environment(request, uid, *, execute):
    return {**ENV, "LANG": "pt_BR.UTF-8" if request["language"] == "pt_BR" else "en_US.UTF-8",
            "HOME": "/root" if execute else pwd.getpwuid(uid).pw_dir}


def emit(event):
    """Disconnected display must not abort the conventional maintenance child."""
    try:
        print(json.dumps(event, ensure_ascii=True), flush=True)
    except BrokenPipeError:
        # Redirect our stdout to /dev/null so future emits and interpreter
        # shutdown do not repeatedly fail. Child is still drained to EOF.
        fd = os.open(os.devnull, os.O_WRONLY)
        try:
            os.dup2(fd, sys.stdout.fileno())
        finally:
            os.close(fd)


def stream_cli(args, env, *, emit_event=emit):
    # No shell interpolation or arbitrary command; do not kill active APT/dpkg.
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, env=env, cwd="/",
                          text=True, errors="replace", bufsize=1) as proc:
        while line := proc.stdout.readline(65536):
            emit_event({"type": "line", "text": line})
        return proc.wait()


def status():
    def query(unit, props):
        try:
            r = subprocess.run(["/usr/bin/systemctl", "show", "--no-pager",
                                "-p", ",".join(props), unit],
                               stdin=subprocess.DEVNULL, capture_output=True, text=True,
                               env=ENV, timeout=8, check=False)
            if r.returncode != 0:
                return None
            fields = dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)
            return {key: fields.get(key) for key in props}
        except (OSError, subprocess.TimeoutExpired):
            return None
    return {
        "timer": query("ucm.timer", ("LoadState", "ActiveState", "UnitFileState",
                                    "LastTriggerUSec", "NextElapseUSecRealtime")),
        "service": query("ucm.service", ("LoadState", "ActiveState", "Result", "ExecMainStatus",
                                         "ExecMainExitTimestamp")),
        "cron_present": Path("/etc/cron.weekly/ucm").is_file(),
    }


def root_report_folder(protected):
    """No user paths, never follow a symlink, private root-only run directory."""
    protected(PRIVATE.parent, directory=True)
    require(stat.S_IMODE(PRIVATE.parent.lstat().st_mode) == 0o700, "Invalid protected UCM state directory")
    PRIVATE.mkdir(mode=0o700, exist_ok=True)
    protected(PRIVATE, directory=True)
    require(stat.S_IMODE(PRIVATE.lstat().st_mode) == 0o700, "Invalid protected maintenance directory")
    folder = PRIVATE / uuid.uuid4().hex
    folder.mkdir(mode=0o700)
    protected(folder, directory=True)
    return folder


def execute_installed(request, uid, protected):
    """Called only by protected root helper after active-admin authentication."""
    validate_request(request, execute=True)
    require(os.geteuid() == 0 and ROOT == INSTALLED and uid > 0, "Installed root helper required")
    # Validate all files the conventional CLI imports before starting it.
    protected(INSTALLED, directory=True)
    protected(INSTALLED / "lib", directory=True)
    for rel in ("ucm.sh", *("lib/" + m for m in MODULES), "lib/maintenance_bridge.py"):
        protected(INSTALLED / rel)
    lock = LOCK
    if lock.exists() or lock.is_symlink():
        protected(lock)
        require(lock.lstat().st_nlink == 1, "Unsafe maintenance lock")
    # Do NOT hold the lock here: the unchanged CLI acquires /run/ucm.lock itself.
    # Real operation uses the normal maintenance protections, never selective prune.
    folder = root_report_folder(protected)
    report = folder / "report.md"
    start = int(datetime.datetime.now(datetime.timezone.utc).timestamp())
    emit({"type": "started", "run_id": folder.name, "started_at": start})
    try:
        code = stream_cli(argv_for(request, uid, execute=True, root=INSTALLED, report=report),
                          environment(request, uid, execute=True))
    except OSError as exc:
        emit({"type": "line", "text": "Maintenance subprocess failed: " + str(exc) + "\n"})
        code = 1
    record = {"type": "result", "run_id": folder.name, "started_at": start,
              "finished_at": int(datetime.datetime.now(datetime.timezone.utc).timestamp()),
              "exit_code": code, "report": None, "report_truncated": False,
              "report_path": None, "categories": list(request["categories"])}
    if report.exists() or report.is_symlink():
        try:
            protected(report)
            with report.open("rb") as f:
                data = f.read(MAX_REPORT + 1)
            record["report_truncated"] = len(data) > MAX_REPORT
            record["report"] = data[:MAX_REPORT].decode("utf-8", errors="replace")
            record["report_path"] = str(report)
        except (RuntimeError, OSError, ValueError) as exc:
            emit({"type": "line", "text": "Report unavailable: " + str(exc) + "\n"})
    # Root-private outcome metadata does not duplicate report text.
    with (folder / "result.json").open("x", encoding="utf-8") as f:
        json.dump({k: v for k, v in record.items() if k != "report"} | {"uid": uid}, f)
    emit(record)
    return 0 if code == 0 else 1


def read_preview_request():
    raw = sys.stdin.buffer.read(MAX_REQUEST + 1)
    require(len(raw) <= MAX_REQUEST, "Maintenance request too large")
    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, "Duplicate request key")
            result[key] = value
        return result
    return json.loads(raw, object_pairs_hook=unique)


def main():
    try:
        require(os.geteuid() != 0, "Maintenance preview/status must run as normal user")
        if sys.argv[1:] == ["status"]:
            print(json.dumps(status()))
            return 0
        require(sys.argv[1:] == ["preview"], "Unsupported maintenance mode")
        request = read_preview_request()
        uid = os.getuid()
        code = stream_cli(argv_for(request, uid, execute=False), environment(request, uid, execute=False))
        emit({"type": "result", "exit_code": code})
        return 0 if code == 0 else 1
    except Exception as exc:
        emit({"type": "error", "text": str(exc)})
        return 1


if __name__ == "__main__":
    sys.exit(main())
