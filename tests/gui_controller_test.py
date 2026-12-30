"""Fixtures exclusively; no real maintenance, pkexec, snapshot or installation."""
import copy
import json
from pathlib import Path
import tempfile
import sys
import unittest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "gui"))
from controller import (Backend, Controller, GUIError, read_history, rollback_available)

CATALOG = json.loads((ROOT / "prune/catalog.json").read_text())["items"]


def fixture_audit(blocked=False):
    selected_present = {"apt-cache", "ibus-pinyin"}
    selected_present.add(next(x["id"] for x in CATALOG if x["risk"] == "red"))
    items = []
    for rule in CATALOG:
        red = rule["risk"] == "red" or rule.get("unverified_risk") == "red"
        green = rule["id"] == "apt-cache"
        items.append(dict(rule, effective_risk="red" if red else "green" if green else "yellow",
                          locked=red, condition_verified=green, state="present" if rule["id"] in selected_present else "absent",
                          size_bytes=145*1024*1024 if green else None, observations=[]))
    return {"schema_version": 1, "mode": "read_only", "nvidia": {
        "pruning_blocked": blocked, "state": "blocked" if blocked else "healthy",
        "reason": "driver_library_mismatch" if blocked else "nvidia_checks_passed",
        "message": "Fixture: NVIDIA driver/library mismatch" if blocked else "Fixture: NVIDIA checks passed",
        "driver_version": "595.112.13"}, "items": items}


def fixture_record():
    return {"run_id": "1"*32, "status": "complete", "created_at": 1798560000, "snapshot_id": "fixture-snapshot",
            "steps": [{"id": "orca-autostart", "state": "complete", "revert_mode": "snapshot_restore"}]}


class MockBackend:
    installed = True

    def __init__(self):
        self.calls = []
        self.refuse = False
        self.tamper = False

    def audit(self):
        return fixture_audit()

    def plan(self, request):
        self.calls.append(("plan", copy.deepcopy(request)))
        ops = [{"id": k, "kind": "apt_cache" if k == "apt-cache" else "package",
                "estimated_bytes": 145*1024*1024 if k == "apt-cache" else 1024,
                "revert_mode": "none_irrecoverable" if k == "apt-cache" or k in request["allow_unverified_packages"] else "reinstall_pkg",
                "before": [] if k == "apt-cache" else {"removed": ["ibus-pinyin"], "units": {}}} for k in request["ids"]]
        return {"hash": "b"*64, "manifest": {"mode": "selective_plan", "request": copy.deepcopy(request),
                 "operations": ops, "executable": not self.refuse, "blocked": [{"id": "batch", "reason": "fixture refusal"}] if self.refuse else [],
                 "snapshot_required": "apt-cache" not in request["ids"] and request["snapshot_mode"] == "create",
                 "snapshot_recommended": "apt-cache" not in request["ids"],
                 "without_snapshot_consented": request["snapshot_mode"] == "without",
                 "snapshot_preflight": {"available": False, "configured": False}}}

    def privileged(self, action, data):
        self.calls.append((action, copy.deepcopy(data)))
        if action == "seal":
            return {"plan": {} if self.tamper else data, "mac": "fixture"}
        return fixture_record()


class ControllerTests(unittest.TestCase):
    def setUp(self):
        self.backend = MockBackend()
        self.c = Controller(self.backend, CATALOG)
        self.c.accept_audit(fixture_audit())

    def test_preselect_only_positive_green(self):
        self.assertEqual(self.c.selected, {"apt-cache"})
        self.assertFalse(self.c.irrecoverable)
        self.assertEqual(self.c.confirm, set())

    def test_red_absent_unknown_and_unknown_id(self):
        red = next(k for k,v in self.c.items.items() if v["locked"])
        for key in (red, "not-a-real-id"):
            with self.assertRaises(GUIError):
                self.c.select(key, True)
        absent = next(k for k,v in self.c.items.items() if v["state"] == "absent")
        with self.assertRaises(GUIError):
            self.c.select(absent, True)

    def test_gpu_blocks(self):
        self.c.accept_audit(fixture_audit(True))
        self.assertFalse(self.c.selected)
        with self.assertRaises(GUIError):
            self.c.simulate()

    def test_yellow_and_evidence_explicit(self):
        self.c.select("ibus-pinyin", True)
        self.assertNotIn("ibus-pinyin", self.c.request()["confirm"])
        self.c.consent("ibus-pinyin", True)
        self.c.attest("ibus-pinyin", "I do not use it")
        self.assertEqual(self.c.request()["evidence"], {"ibus-pinyin": "I do not use it"})
        self.c.select("ibus-pinyin", False)
        self.assertFalse(self.c.confirm)
        self.assertFalse(self.c.evidence)

    def test_simulation_invalidated_on_change(self):
        self.c.cache_consent(True)
        self.c.simulate()
        self.assertTrue(self.c.can_apply)
        self.c.cache_consent(False)
        self.assertFalse(self.c.can_apply)
        self.assertIsNone(self.c.plan_data)

    def test_explicit_risk_choices_invalidate_plan(self):
        self.assertEqual(self.c.request()["snapshot_mode"], "create")
        self.c.cache_consent(True)
        self.c.simulate()
        self.c.snapshot_consent(True)
        self.assertFalse(self.c.can_apply)
        self.assertEqual(self.c.request()["snapshot_mode"], "without")
        self.c.select("apt-cache", False)
        self.c.select("ibus-pinyin", True)
        self.c.consent("ibus-pinyin", True)
        self.c.attest("ibus-pinyin", "I do not use it")
        self.c.simulate()
        self.assertTrue(self.c.can_apply)
        self.c.package_risk_consent("ibus-pinyin", True)
        self.assertFalse(self.c.can_apply)
        self.assertIsNone(self.c.plan_data)
        self.assertEqual(self.c.request()["allow_unverified_packages"], ["ibus-pinyin"])
        self.c.simulate()
        self.assertTrue(self.c.can_apply)
        self.c.package_risk_consent("ibus-pinyin", False)
        self.assertFalse(self.c.can_apply)
        self.assertIsNone(self.c.plan_data)
        self.c.package_risk_consent("ibus-pinyin", True)
        self.c.select("ibus-pinyin", False)
        self.assertFalse(self.c.unverified_packages)
        self.c.select("apt-cache", True)
        self.assertEqual(self.c.request()["allow_unverified_packages"], [])
        self.c.reset_audit()
        self.assertFalse(self.c.without_snapshot)
        self.assertFalse(self.c.unverified_packages)

    def test_refused_plan_not_applied(self):
        self.backend.refuse = True
        self.c.simulate()
        with self.assertRaises(GUIError):
            self.c.apply()
        self.assertEqual([x[0] for x in self.backend.calls], ["plan"])

    def test_seal_then_apply_exact_reviewed_payload(self):
        self.c.cache_consent(True)
        plan = self.c.simulate()
        self.c.apply()
        self.assertEqual(self.backend.calls[1], ("seal", plan))
        self.assertEqual(self.backend.calls[2], ("apply", {"plan": plan, "mac": "fixture"}))
        self.assertFalse(self.c.can_apply)
        self.assertTrue(self.c.gpu_blocked)

    def test_wrong_seal_fails_closed(self):
        self.backend.tamper = True
        self.c.simulate()
        with self.assertRaises(GUIError):
            self.c.apply()
        self.assertEqual([x[0] for x in self.backend.calls], ["plan", "seal"])

    def test_source_no_privileged_actions(self):
        self.assertFalse(Backend(ROOT).installed)
        with self.assertRaises(GUIError):
            Backend(ROOT).privileged("apply", {})

    def test_bad_audit_invalidates_selection(self):
        self.c.simulate()
        with self.assertRaises(GUIError):
            self.c.accept_audit({"schema_version": 1, "mode": "read_only", "nvidia": {}, "items": []})
        self.assertFalse(self.c.items)
        self.assertFalse(self.c.can_apply)

    def test_history_and_rollback_id_only(self):
        r = fixture_record()
        with tempfile.TemporaryDirectory() as folder:
            p = Path(folder)
            (p / (r["run_id"] + ".json")).write_text(json.dumps(r))
            (p / "fake.json").write_text(json.dumps(r))
            (p / ("2"*32 + ".json")).symlink_to(p / (r["run_id"] + ".json"))
            self.assertEqual(read_history(p), [r])
        self.c.rollback(r)
        self.assertEqual(self.backend.calls[-1], ("rollback", {"run_id": r["run_id"]}))

    def test_irrecoverable_history_not_reversible(self):
        r = fixture_record()
        r["steps"][0]["revert_mode"] = "none_irrecoverable"
        self.assertFalse(rollback_available(r))
        with self.assertRaises(GUIError):
            self.c.rollback(r)


if __name__ == "__main__":
    unittest.main(verbosity=2)
