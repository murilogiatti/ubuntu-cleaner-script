#!/usr/bin/env python3
"""Read-only catalogue/inventory adapter. No plan execution or state writes."""
import fnmatch
import glob
import json
import os
import pwd
from pathlib import Path
import shutil
import re
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "prune/catalog.json"
KINDS = {"package", "unit", "snap", "path", "command", "extension", "kernel"}
RISKS = {"green", "yellow", "red"}
GPU_MESSAGES = {
    "no_nvidia_gpu": "No NVIDIA GPU detected; gate not applicable.",
    "pci_inventory_unavailable": "Cannot verify PCI hardware; pruning would be blocked.",
    "nvidia_smi_missing": "NVIDIA GPU detected but nvidia-smi is unavailable.",
    "nvidia_smi_failed": "nvidia-smi failed; verify the driver before pruning.",
    "driver_library_mismatch": "NVIDIA driver/library version mismatch; reboot and audit again.",
    "driver_version_unverified": "Could not verify all NVIDIA driver versions.",
    "driver_module_mismatch": "Loaded NVIDIA module and reported driver version differ or cannot be verified.",
    "reboot_required": "A reboot is pending; reboot and audit again.",
    "nvidia_service_unverified": "Cannot verify NVIDIA service health.",
    "nvidia_service_failed": "An NVIDIA service reports failure; investigate before pruning.",
    "nvidia_checks_passed": "NVIDIA driver, loaded module and service checks passed.",
    "probe_unavailable": "NVIDIA gate could not be read; pruning would be blocked.",
}


def load_catalog():
    data = json.loads(CATALOG.read_text(encoding="utf-8"))
    if data["schema_version"] != 1 or not data["items"]:
        raise ValueError("unsupported or empty catalog")
    seen = set()
    for item in data["items"]:
        required = ("id", "label", "risk", "operation", "condition")
        if any(not isinstance(item.get(k), str) or not item[k] for k in required):
            raise ValueError("missing catalog field")
        if item["id"] in seen or item["risk"] not in RISKS:
            raise ValueError("duplicate id or invalid risk")
        if (item["risk"] == "red" or item.get("unverified_risk") == "red") and not item.get("lock_reason"):
            raise ValueError("red rule requires a lock reason")
        if not item["probes"] or any(
            p["kind"] not in KINDS or not isinstance(p["pattern"], str) or not p["pattern"]
            for p in item["probes"]
        ):
            raise ValueError("invalid probes")
        if item.get("audit_verifier") not in (None, "apt_downloads", "explicit_evidence", "snap_reserve", "kernel_reserve"):
            raise ValueError("unknown audit verifier")
        if item.get("unverified_risk") not in (None, "red", "yellow"):
            raise ValueError("invalid unverified risk")
        if item["risk"] == "red" and item.get("unverified_risk") not in (None, "red"):
            raise ValueError("red rule cannot be downgraded")
        if item.get("action") not in (None, "package", "unit", "reporting_units", "apt_cache", "snap_inventory", "autostart"):
            raise ValueError("unknown execution action")
        if (item["risk"] == "red" or item.get("unverified_risk") == "red" or
                item["operation"] in ("review", "protect")) and item.get("action"):
            raise ValueError("locked or review rule cannot define an action")
        action_map = {"remove-package": "package", "disable-service": "unit",
                      "disable-optional": "reporting_units", "remove-revision": "snap_inventory",
                      "remove-snap": "snap_inventory", "disable-autostart": "autostart", "clean-cache": "apt_cache"}
        if item.get("action") and (action_map.get(item["operation"]) != item["action"] or
                                   item["action"] == "apt_cache" and item["id"] != "apt-cache"):
            raise ValueError("action does not match audited catalogue operation")
        seen.add(item["id"])
    return data


def call(module, *args, timeout=30):
    try:
        proc = subprocess.run(
            ["/bin/bash", str(ROOT / "lib" / module), *args],
            capture_output=True, text=True, errors="replace", timeout=timeout, check=False,
        )
        return proc.returncode, proc.stdout
    except (OSError, subprocess.TimeoutExpired):
        return 127, ""


def gpu_health():
    code, output = call("gpu_health.sh", timeout=35)
    parts = output.strip("\n").split("\t")
    if (code != 0 or len(parts) != 3 or parts[0] not in {"healthy", "blocked", "not_applicable"}
            or parts[1] not in GPU_MESSAGES):
        parts = ["blocked", "probe_unavailable", ""]
    state, reason, version = parts
    return {"state": state, "reason": reason, "message": GPU_MESSAGES[reason],
            "driver_version": version or None, "pruning_blocked": state == "blocked"}


class Inventory:
    def __init__(self):
        code, output = call("prune_audit.sh", "packages")
        self.packages = None if code else {}
        if self.packages is not None:
            for line in output.splitlines():
                fields = line.split("\t")
                if len(fields) == 4 and fields[1] == "installed":
                    name, _, version, size = fields
                    self.packages[name] = (version, int(size)*1024 if size.isdigit() else None)
        code, output = call("prune_audit.sh", "snaps")
        self.snaps = [] if code == 3 and self.packages is not None and "snapd" not in self.packages else None
        if code == 0:
            try:
                payload = json.loads(output)
                if payload.get("status-code") == 200 and isinstance(payload["result"], list) and all(isinstance(entry, dict) for entry in payload["result"]):
                    self.snaps = payload["result"]
            except (ValueError, KeyError, TypeError, AttributeError):
                pass
        self.units = {}
        try:
            self.home = pwd.getpwuid(os.getuid()).pw_dir
            if not os.path.isabs(self.home):
                self.home = None
        except KeyError:
            self.home = None

    def probe(self, probe):
        kind, pattern = probe["kind"], probe["pattern"]
        matches = []
        unknown = False
        if kind == "package":
            unknown = self.packages is None
            for name, (version, size) in (self.packages or {}).items():
                if fnmatch.fnmatchcase(name.split(":")[0], pattern):
                    matches.append(dict(name=name, state="installed", version=version, size_bytes=size))
        elif kind == "snap":
            unknown = self.snaps is None
            for snap in self.snaps or []:
                name = snap.get("name", "")
                if fnmatch.fnmatchcase(name, pattern):
                    size = snap.get("installed-size")
                    matches.append(dict(name=name, state=snap.get("status", "unknown"),
                                        revision=snap.get("revision"),
                                        size_bytes=size if type(size) is int and size >= 0 else None))
        elif kind == "unit":
            if pattern not in self.units:
                code, output = call("prune_audit.sh", "unit", pattern)
                self.units[pattern] = (code, dict(line.split("=", 1) for line in output.splitlines() if "=" in line))
            code, props = self.units[pattern]
            load = props.get("LoadState")
            unknown = code != 0 or not load or load in {"error", "bad-setting"} or not props.get("ActiveState")
            if not unknown and load != "not-found":
                matches.append(dict(name=pattern, state=props.get("ActiveState", "unknown"),
                                    enabled=props.get("UnitFileState"), load=load, size_bytes=None))
        elif kind == "command":
            found = shutil.which(pattern)
            if found:
                matches.append(dict(name=pattern, state="on_path", size_bytes=None))
        elif kind in {"path", "extension"}:
            paths = ([pattern] if kind == "path" else
                     ["/usr/share/gnome-shell/extensions/" + pattern,
                      "~/.local/share/gnome-shell/extensions/" + pattern])
            for path in paths:
                if path.startswith("~/"):
                    if self.home is None:
                        unknown = True
                        continue
                    expanded = os.path.join(self.home, path[2:])
                else:
                    expanded = path
                # Only static catalogue globs; no recursive walk or directory size measurement.
                parent = Path(expanded)
                while glob.has_magic(str(parent)):
                    parent = parent.parent
                try:
                    parent.stat()
                    if parent.is_dir() and not os.access(parent, os.R_OK | os.X_OK):
                        unknown = True
                        continue
                except PermissionError:
                    unknown = True
                    continue
                except OSError:
                    pass
                for found in glob.glob(expanded):
                    try:
                        info = os.lstat(found)
                    except OSError:
                        unknown = True
                        continue
                    matches.append(dict(name=found, state="symlink" if stat.S_ISLNK(info.st_mode)
                                        else "present", size_bytes=info.st_size if stat.S_ISREG(info.st_mode) else None))
        elif kind == "kernel":
            running = os.uname().release
            if pattern == "running" or fnmatch.fnmatchcase(running, pattern):
                matches.append(dict(name=running, state="running", size_bytes=None))
            if pattern != "running":
                unknown = self.packages is None
                for package in self.packages or {}:
                    if fnmatch.fnmatchcase(package.split(":")[0], "linux-image-" + pattern):
                        matches.append(dict(name=package, state="installed", size_bytes=None))
        return {"kind": kind, "pattern": pattern, "state": "present" if matches else
                ("unknown" if unknown else "absent"), "matches": matches,
                "partial": unknown}


def classify(item, probes):
    present = any(p["state"] == "present" for p in probes)
    unknown = any(p["state"] == "unknown" or p["partial"] for p in probes)
    state = "present" if present else "unknown" if unknown else "absent"
    risk = item["risk"]
    # Green is only effective when the catalogue's explicit inexpensive verifier passes.
    verified = (item.get("audit_verifier") == "apt_downloads" and present and not unknown
                and all(m["state"] == "present" and m["size_bytes"] is not None
                        for p in probes for m in p["matches"]))
    effective = risk if risk == "red" or verified else item.get("unverified_risk", "yellow" if risk == "green" else risk)
    # An installed kernel or Snap is inventory evidence, not proof of an excess revision.
    if item.get("candidate_inventory_only") and state == "present":
        state = "unknown"
    return dict(item, state=state, effective_risk=effective,
                condition_verified=verified, locked=effective == "red",
                size_bytes=None, observations=probes)


def snap_candidates(inv):
    if inv.snaps is None:
        return None, []
    candidates, evidence = [], []
    locked = [p["pattern"] for i in load_catalog()["items"] if i["risk"] == "red" or i.get("unverified_risk") == "red"
              for p in i["probes"] if p["kind"] == "snap"]
    for name in sorted({s.get("name", "") for s in inv.snaps}):
        group = [s for s in inv.snaps if s.get("name") == name]
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name):
            return None, []
        active = [s for s in group if s.get("status") == "active"]
        if len(active) != 1 or any(not re.fullmatch(r"[0-9]+", str(s.get("revision", ""))) for s in group):
            continue
        try:
            data = json.loads((Path("/var/lib/snapd/sequence") / (name + ".json")).read_text())
            sequence = [str(v["revision"]) for v in data["sequence"]]
            current = str(active[0]["revision"])
            if (str(data["current"]) != current or len(set(sequence)) != len(sequence)
                    or set(sequence) != {str(s["revision"]) for s in group}
                    or sequence[-1] != current):
                continue
        except (OSError, ValueError, KeyError, TypeError, IndexError):
            continue
        # Actual snapd sequence, not numeric revision order. Ambiguous post-revert order stays protected.
        reserve = sequence[-2] if len(sequence) >= 2 else None
        evidence.append({"name": name, "active": current, "reserve": reserve})
        if any(fnmatch.fnmatchcase(name, p) for p in locked):
            continue
        candidates.extend({"name": name, "revision": str(s["revision"]),
                           "size_bytes": s.get("installed-size")} for s in group if str(s["revision"]) in sequence[:-2])
    return candidates, evidence


def kernel_candidates(inv):
    if inv.packages is None:
        return None, []
    running = os.uname().release
    pre = re.compile(r"linux-image-(?:unsigned-)?([0-9]+\.[0-9]+\.[0-9]+-[0-9]+-[a-zA-Z0-9-]+)$")
    images = {n: pre.fullmatch(n).group(1) for n in inv.packages if pre.fullmatch(n)}
    evidence = {"running": running, "protected": sorted(images), "reason": "known_good_previous_not_verified"}
    if len(images) <= 2:
        evidence["reason"] = "at_most_two_installed_images"
        return [], [evidence]
    code, out = call("prune_audit.sh", "previous-kernel", timeout=12)
    match = re.fullmatch(r"Linux version ([^ ]+) .+", out.strip()) if code == 0 else None
    old = match.group(1) if match else None
    if old is None or old == running or old not in images.values() or running not in images.values():
        return [], [evidence]
    # Require unique installed images, same flavour, and strictly older than BOTH booted kernels.
    if len(set(images.values())) != len(images):
        return [], [evidence]
    def version(v):
        m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)-(\d+)-(.+)", v)
        return ((tuple(map(int,m.groups()[:4])),m.group(5)) if m else ((), ""))
    now_v, flavour = version(running)
    previous_v, old_flavour = version(old)
    if not now_v or flavour != old_flavour or previous_v >= now_v:
        return [], [evidence]
    protected_patterns = [p["pattern"] for i in load_catalog()["items"] if i["id"]=="kernel-reserve"
                          for p in i["probes"] if p["kind"]=="kernel"]
    candidates = [n for n, v in images.items() if version(v)[1] == flavour and version(v)[0] < previous_v
                  and not any(fnmatch.fnmatchcase(v,p) for p in protected_patterns)]
    return sorted(candidates), [{"running": running, "previous_boot_completed": old,
                                 "protected": sorted(set(images)-set(candidates))}]


def verify_item(item, inventory, result):
    if item.get("audit_verifier") == "snap_reserve":
        candidates, evidence = snap_candidates(inventory)
        result["reserve_evidence"] = evidence
        result["candidates"] = candidates
        if candidates:
            result["state"] = "present"
        # Inventory does not establish an exact offline inverse.
    elif item.get("audit_verifier") == "kernel_reserve":
        candidates, evidence = kernel_candidates(inventory)
        result["reserve_evidence"] = evidence
        result["candidates"] = candidates
        if evidence and evidence[0].get("reason") == "at_most_two_installed_images":
            result["state"] = "absent"
        if candidates:
            # Positive prior completed boot and strict reserve establish candidate safety.
            # Exact package inverse is a separate mandatory planning gate.
            result.update(state="present", condition_verified=True, effective_risk="green")
    elif item.get("audit_verifier") == "explicit_evidence":
        result["verification_required"] = "Positive evidence of non-use required; mere presence does not prove safety."
        if item["id"] == "spice-vdagent" and result["state"] == "present" and not any(p["partial"] for p in result["observations"]):
            code, out = call("prune_audit.sh", "physical-host")
            if code == 0 and out.strip() == "physical":
                result["verification_evidence"] = "physical host, no SPICE virtio channel"
                result.update(condition_verified=True, effective_risk="green")
                # Explicit non-use evidence and verified inverse or package-specific risk consent are required in plan.
        if item["id"] == "hunspell-pt-pt":
            result["verification_evidence"] = {"pt_br_installed": inventory.packages is not None and "hunspell-pt-br" in inventory.packages}
        if item["id"].startswith("ibus-"):
            result["verification_evidence"] = {"installed_input_method": result["state"] == "present",
                                               "all_user_input_sources_verified": False}
        if item["id"] in ("orca-autostart", "geoclue-demo-autostart"):
            result["verification_evidence"] = {"desktop_entries": [m["name"] for p in result["observations"]
                                               for m in p["matches"]], "all_users_nonuse_verified": False}
        if item["id"] in ("motd-news", "ubuntu-report-insights"):
            result["verification_evidence"] = {"units": [m for p in result["observations"] if p["kind"]=="unit"
                                                          for m in p["matches"]],
                                               "optional_use_attestation_required": True}
    return result


def audit():

    catalog = load_catalog()
    inventory = Inventory()
    items = []
    for item in catalog["items"]:
        observations = [inventory.probe(probe) for probe in item["probes"]]
        result = classify(item, observations)
        result = verify_item(item, inventory, result)
        # Only report a total for one kind, without double-counting overlapping evidence.
        matches = [m for p in observations for m in p["matches"]]
        kinds = {p["kind"] for p in observations}
        if (matches and len(kinds) == 1 and not any(p["partial"] for p in observations)
                and all(m["size_bytes"] is not None for m in matches)):
            result["size_bytes"] = sum({(m["name"], m.get("revision")): m["size_bytes"] for m in matches}.values())
        items.append(result)
    return {"schema_version": 1, "mode": "read_only", "execution_supported": False,
            "nvidia": gpu_health(), "items": items}


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--validate-catalog"]:
            print(json.dumps({"schema_version": 1, "items": len(load_catalog()["items"])}))
        elif not sys.argv[1:]:
            print(json.dumps(audit(), ensure_ascii=False))
        else:
            raise ValueError("invalid arguments")
    except Exception as exc:
        # Emit one structured failure even for unexpected inventory/catalogue errors.
        print(json.dumps({"error": str(exc), "execution_supported": False}))
        sys.exit(1)
