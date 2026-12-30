"""Unprivileged GUI adapter. The existing planner and helper own all decisions."""
import json
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess

ROOT = Path(__file__).resolve().parent.parent
INSTALLED = Path("/usr/local/lib/ucm")
HELPER = INSTALLED / "prune/helper.sh"
RUN_ID = re.compile(r"[a-f0-9]{32}\Z")
MAX_HISTORY = 1024 * 1024


class GUIError(RuntimeError):
    pass


def require(ok, message):
    if not ok:
        raise GUIError(message)


def json_call(argv, payload=None, *, elevated=False):
    # No shell, no command arguments from the user, no privileged temporary files.
    # Do not time out/kill an applying helper: its durable record is authoritative.
    result = subprocess.run(argv, input=None if payload is None else json.dumps(payload),
                            stdin=subprocess.DEVNULL if payload is None else None,
                            capture_output=True, text=True, errors="replace",
                            timeout=None if elevated else 180, check=False)
    try:
        value = json.loads(result.stdout)
    except ValueError as exc:
        raise GUIError(result.stderr.strip() or "Backend returned no valid JSON (authentication may have been cancelled).") from exc
    require(isinstance(value, dict), "Invalid backend response")
    if "error" in value:
        raise GUIError(str(value["error"]))
    if result.returncode and "run_id" not in value:
        raise GUIError(result.stderr.strip() or "Backend refused the request")
    return value


class Backend:
    def __init__(self, root=ROOT, call=json_call):
        self.root = root
        self.call = call

    @property
    def installed(self):
        return self.root == INSTALLED and os.geteuid() != 0 and HELPER.is_file() and Path("/usr/bin/pkexec").is_file()

    def audit(self):
        return self.call([str(self.root / "ucm.sh"), "--json-audit"])

    def plan(self, request):
        return self.call([str(self.root / "ucm.sh"), "--prune-plan"], request)

    def privileged(self, action, data):
        require(self.installed, "Install the optional GUI and the protected helper first; source checkout is read-only.")
        require(action in ("seal", "apply", "rollback"), "Unsupported helper operation")
        return self.call(["/usr/bin/pkexec", str(HELPER), action], data, elevated=True)


def read_history(folder=None):
    """Read only the per-user sanitized copy. Never trust it as authorization."""
    folder = folder or Path(pwd.getpwuid(os.getuid()).pw_dir) / ".local/state/ucm/runs"
    if not folder.exists():
        return []
    require(folder.is_dir() and not folder.is_symlink(), "Invalid history directory")
    records = []
    for path in folder.glob("*.json"):
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            with os.fdopen(fd, "rb") as f:
                s = os.fstat(f.fileno())
                if not stat.S_ISREG(s.st_mode) or s.st_uid != os.getuid() or s.st_size > MAX_HISTORY:
                    continue
                value = json.loads(f.read(MAX_HISTORY + 1))
            if valid_record(value) and path.name == value["run_id"] + ".json":
                records.append(value)
        except (OSError, ValueError, TypeError):
            continue
    return sorted(records, key=lambda x: x["created_at"], reverse=True)


def valid_record(value):
    return (isinstance(value, dict) and isinstance(value.get("run_id"), str)
            and RUN_ID.fullmatch(value["run_id"]) is not None
            and type(value.get("created_at")) is int and isinstance(value.get("status"), str)
            and isinstance(value.get("steps"), list)
            and all(isinstance(step, dict) for step in value["steps"]))


def rollback_available(record):
    return (valid_record(record) and record["status"] in
            {"complete", "failed", "rollback_failed", "rollback_in_progress", "preparing"}
            and any(s.get("revert_mode") in {"snapshot_restore", "restore_desktop_entry", "reinstall_pkg", "reenable_unit"}
                    and s.get("rollback") != "restored" for s in record["steps"]))


class Controller:
    def __init__(self, backend=None, catalog=None):
        self.backend = backend or Backend()
        self.catalog = catalog if catalog is not None else json.loads((ROOT / "prune/catalog.json").read_text())["items"]
        self.rules = {item["id"]: item for item in self.catalog}
        self.items = {}
        self.gpu = {}
        self.selected = set()
        self.confirm = set()
        self.evidence = {}
        self.irrecoverable = False
        self.without_snapshot = False
        self.unverified_packages = set()
        self.plan_data = None
        self.generation = 0

    def invalidate(self):
        self.plan_data = None
        self.generation += 1

    @property
    def gpu_blocked(self):
        return self.gpu.get("pruning_blocked") is not False

    def reset_audit(self):
        self.items, self.gpu = {}, {}
        self.selected, self.confirm, self.evidence = set(), set(), {}
        self.irrecoverable = False
        self.without_snapshot = False
        self.unverified_packages = set()
        self.invalidate()

    def accept_audit(self, audit):
        self.reset_audit()
        require(audit.get("schema_version") == 1 and audit.get("mode") == "read_only", "Unsupported audit schema")
        require(isinstance(audit.get("nvidia"), dict), "Missing NVIDIA health")
        items = audit.get("items")
        require(isinstance(items, list) and all(isinstance(x, dict) for x in items), "Invalid audit items")
        require(len(items) == len(self.rules) and {x.get("id") for x in items} == set(self.rules), "Audit and catalogue differ")
        for item in items:
            rule = self.rules[item["id"]]
            require(item.get("effective_risk") in {"green", "yellow", "red"} and
                    item.get("state") in {"present", "absent", "unknown"} and
                    all(item.get(k) == rule.get(k) for k in ("risk", "action", "operation")), "Invalid audit rule")
        self.items = {x["id"]: x for x in items}
        self.gpu = audit["nvidia"]
        self.selected = {key for key, item in self.items.items() if self.selectable(key)
                         and item["effective_risk"] == "green" and item.get("condition_verified") is True}

    def reason(self, key):
        rule, item = self.rules[key], self.items[key]
        if rule["risk"] == "red" or item["effective_risk"] == "red" or item.get("locked"):
            return rule.get("lock_reason", "Protected rule")
        if not rule.get("action") or rule["action"] == "snap_inventory":
            return rule.get("execution_limit", "No audited executable action")
        if item["state"] != "present" or any(p.get("partial") for p in item.get("observations", [])):
            return "Absent or indeterminate"
        if item["effective_risk"] == "green" and item.get("condition_verified") is not True:
            return "Positive evidence not verified"
        return None

    def selectable(self, key):
        return key in self.items and self.reason(key) is None and not self.gpu_blocked

    def select(self, key, active):
        require(key in self.items, "Unknown catalogue ID")
        if active:
            require(self.selectable(key), "Item not selectable")
            self.selected.add(key)
        else:
            self.selected.discard(key)
            self.confirm.discard(key)
            self.evidence.pop(key, None)
            self.unverified_packages.discard(key)
            if key == "apt-cache":
                self.irrecoverable = False
        self.invalidate()

    def consent(self, key, active):
        require(key in self.selected and self.selectable(key), "Select item first")
        if active:
            self.confirm.add(key)
        else:
            self.confirm.discard(key)
        self.invalidate()

    def attest(self, key, text):
        require(key in self.selected and self.selectable(key), "Select item first")
        if text.strip():
            require(len(text.strip()) <= 500, "Attestation too long")
            self.evidence[key] = text.strip()
        else:
            self.evidence.pop(key, None)
        self.invalidate()

    def cache_consent(self, active):
        require("apt-cache" in self.selected, "Select cache first")
        self.irrecoverable = bool(active)
        self.invalidate()

    def snapshot_consent(self, active):
        self.without_snapshot = bool(active)
        self.invalidate()

    def package_risk_consent(self, key, active):
        require(key in self.selected and self.rules[key].get("action") == "package" and key != "kernel-excess", "Select eligible package first")
        if active:
            self.unverified_packages.add(key)
        else:
            self.unverified_packages.discard(key)
        self.invalidate()

    def request(self):
        require(not self.gpu_blocked and self.selected, "Audit must permit a nonempty selection")
        require(all(self.selectable(k) for k in self.selected), "Selection no longer allowed")
        return {"ids": sorted(self.selected), "confirm": sorted(self.confirm & self.selected),
                "irrecoverable": self.irrecoverable, "evidence": {k: v for k, v in self.evidence.items() if k in self.selected},
                "snapshot_mode": "without" if self.without_snapshot else "create",
                "allow_unverified_packages": sorted(self.unverified_packages & self.selected)}

    def simulate(self):
        request = self.request()
        generation = self.generation
        self.plan_data = None
        result = self.backend.plan(request)
        manifest = result.get("manifest")
        require(isinstance(manifest, dict) and manifest.get("mode") == "selective_plan" and
                manifest.get("request") == request and isinstance(result.get("hash"), str) and
                isinstance(manifest.get("operations"), list) and isinstance(manifest.get("blocked"), list),
                "Invalid or mismatched plan")
        require(generation == self.generation, "Selection changed during simulation")
        self.plan_data = result
        return result

    @property
    def can_apply(self):
        m = (self.plan_data or {}).get("manifest", {})
        return (self.backend.installed and not self.gpu_blocked and m.get("executable") is True
                and not m.get("blocked") and bool(m.get("operations")))

    def apply(self):
        require(self.can_apply, "A current executable simulation is required")
        plan = self.plan_data
        self.invalidate()  # no retry with a stale, cancelled or consumed authorization
        try:
            sealed = self.backend.privileged("seal", plan)
            require(sealed.get("plan") == plan and isinstance(sealed.get("mac"), str), "Sealed plan differs from reviewed plan")
            return self.backend.privileged("apply", sealed)
        finally:
            self.reset_audit()

    def rollback(self, record):
        require(self.backend.installed and not self.gpu_blocked and rollback_available(record),
                "No eligible rollback; refresh health and history")
        self.invalidate()
        try:
            return self.backend.privileged("rollback", {"run_id": record["run_id"]})
        finally:
            self.reset_audit()
