"""Unprivileged frontend transport and state for conventional maintenance."""
import importlib.util
import json
import os
from pathlib import Path
import pwd
import stat
import subprocess
import tempfile

from controller import ROOT, INSTALLED, HELPER, GUIError, require, json_call

BRIDGE = ROOT / "lib/maintenance_bridge.py"
spec = importlib.util.spec_from_file_location("maintenance_ui_mapping", BRIDGE)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
CATEGORIES = bridge.CATEGORIES
USER_CHILDREN = bridge.USER_CHILDREN
MAX_TRANSCRIPT = 256 * 1024
MAX_LOCAL = 1024 * 1024


def local_directory():
    return Path(pwd.getpwuid(os.getuid()).pw_dir) / ".local/state/ucm/maintenance"


def read_last(directory=None):
    file = (directory or local_directory()) / "latest.json"
    try:
        fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            s = os.fstat(f.fileno())
            if not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_size > MAX_LOCAL:
                return None
            value = json.loads(f.read(MAX_LOCAL + 1))
        if (isinstance(value, dict) and type(value.get("exit_code")) is int
                and type(value.get("finished_at")) is int and isinstance(value.get("categories"), list)):
            return value
    except (OSError, TypeError, ValueError):
        pass
    return None


def save_last(result, directory=None):
    """User-owned display copy only; not authoritative privileged history."""
    directory = directory or local_directory()
    # This process has no privilege; additionally refuse symlink components.
    for ancestor in (*reversed(directory.parents), directory):
        require(not ancestor.is_symlink(), "Local maintenance history path contains symlink")
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = json.dumps(result, ensure_ascii=True).encode()
    # A report may contain escaped Unicode; preserve outcome even when report
    # text is too large for the user-local bounded cache.
    if len(data) > MAX_LOCAL:
        data = json.dumps({**result, "report": None, "report_truncated": True}).encode()
    fd, name = tempfile.mkstemp(prefix=".latest-", dir=directory)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.replace(name, directory / "latest.json")
    finally:
        if os.path.exists(name):
            os.unlink(name)


class MaintenanceBackend:
    def __init__(self, root=ROOT, process=None):
        self.root = root
        self.bridge = root / "lib/maintenance_bridge.py"
        self.process = process or self.stream

    @property
    def installed(self):
        return self.root == INSTALLED and self.bridge.is_file() and HELPER.is_file() and Path("/usr/bin/pkexec").is_file() and os.geteuid() != 0

    def status(self):
        return json_call(["/usr/bin/python3", "-I", "-B", str(self.bridge), "status"])

    def preview(self, request, callback):
        bridge.validate_request(request, execute=False)
        return self.process(["/usr/bin/python3", "-I", "-B", str(self.bridge), "preview"], request, callback)

    def execute(self, request, preconditions, callback):
        require(self.installed, "Installed GUI and protected helper required")
        bridge.validate_request(request, execute=True)
        require(isinstance(preconditions, dict), "Current preview preconditions required")
        sealed = json_call(["/usr/bin/pkexec", str(HELPER), "maintenance-seal"],
                           {"request": request, "preconditions": preconditions}, elevated=True)
        require(sealed.get("purpose") == "maintenance" and sealed.get("request") == request
                and sealed.get("preconditions") == preconditions and isinstance(sealed.get("mac"), str),
                "Maintenance seal differs from reviewed preview")
        return self.process(["/usr/bin/pkexec", str(HELPER), "maintenance"], sealed, callback)

    @staticmethod
    def stream(argv, request, callback):
        # stdin is one bounded request. No shell and no arbitrary user path.
        # Do not time out or kill an active package manager.
        with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, errors="replace", bufsize=1) as proc:
            try:
                proc.stdin.write(json.dumps(request))
                proc.stdin.close()
            except BrokenPipeError:
                pass
            result, error = None, None
            for line in proc.stdout:
                try:
                    event = json.loads(line)
                except ValueError:
                    callback(line)  # auth/transport diagnostic, not protocol
                    continue
                if not isinstance(event, dict):
                    continue
                kind = event.get("type")
                if kind == "line" and isinstance(event.get("text"), str):
                    callback(event["text"])
                elif kind == "started":
                    callback("Run ID: " + str(event.get("run_id", "")) + "\n")
                elif kind == "result":
                    if result is not None:
                        error = "Multiple maintenance results"
                    else:
                        result = event
                elif kind == "error" or "error" in event:
                    error = str(event.get("text") or event.get("error"))
            code = proc.wait()
        if error:
            raise GUIError(error)
        require(isinstance(result, dict) and type(result.get("exit_code")) is int,
                "No maintenance result; authentication cancelled or helper refused")
        require((code == 0) == (result["exit_code"] == 0), "Maintenance result disagrees with process exit")
        return result


class MaintenanceController:
    def __init__(self, backend=None, language="en", reader=read_last, writer=save_last):
        self.backend = backend or MaintenanceBackend()
        self.language = language
        self.categories = {"diagnostics"}
        self.preview_request = None
        self.preview_result = None
        self.transcript = ""
        self.system_status = None
        self.read_last = reader
        self.write_last = writer
        self.last = reader()
        self.latest_result = None
        self.generation = 0

    def invalidate(self):
        self.preview_request = None
        self.preview_result = None
        self.generation += 1

    def select(self, category, selected):
        require(category in CATEGORIES, "Unknown maintenance category")
        if selected:
            self.categories.add(category)
            if category in USER_CHILDREN:
                self.categories.add("user")
        else:
            self.categories.discard(category)
            if category == "user":
                self.categories.difference_update(USER_CHILDREN)
        self.invalidate()

    def request(self, confirmed=False):
        req = {"categories": [k for k in CATEGORIES if k in self.categories],
               "language": self.language, "confirmed": confirmed}
        bridge.validate_request(req, execute=confirmed)
        return req

    @property
    def can_execute(self):
        return (self.backend.installed and self.preview_request is not None
                and self.preview_result is not None and self.preview_result.get("exit_code") == 0
                and isinstance(self.preview_result.get("preconditions"), dict)
                and bool(self.categories) and self.preview_request == self.request())

    def add_line(self, line, callback):
        self.transcript = (self.transcript + str(line))[-MAX_TRANSCRIPT:]
        callback(line)

    def refresh_status(self):
        self.system_status = self.backend.status()
        self.last = self.read_last()
        return self.system_status

    def preview(self, callback):
        req = self.request()
        self.invalidate()
        generation = self.generation
        self.transcript = ""
        result = self.backend.preview(req, lambda line: self.add_line(line, callback))
        require(generation == self.generation, "Maintenance selection changed during preview")
        self.preview_result = result
        if result["exit_code"] == 0:
            self.preview_request = req
        return result

    def execute(self, callback):
        require(self.can_execute, "Current successful maintenance preview required")
        req = self.request(confirmed=True)
        state = self.preview_result["preconditions"]
        self.invalidate()  # no retry with an old preview after refusal/cancellation
        self.transcript = ""
        self.latest_result = None
        result = self.backend.execute(req, state, lambda line: self.add_line(line, callback))
        self.latest_result = result
        self.last = result
        try:
            self.write_last(result)
        except Exception as exc:
            self.add_line("Local history copy not saved: " + str(exc) + "\n", callback)
        return result
