"""All root maintenance operations are mocked. Never install or execute real maintenance."""
import copy
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "gui"))
from maintenance import bridge, CATEGORIES, MaintenanceBackend, MaintenanceController, read_last, save_last
from controller import GUIError


def req(categories=("diagnostics",), confirmed=False):
    return {"categories": list(categories), "language": "pt_BR", "confirmed": confirmed}


class MockMaintenance:
    installed = False
    def __init__(self):
        self.calls = []
        self.preview_code = 0
        self.execution_code = 0
    def status(self):
        return {"timer": {"LoadState": "loaded", "ActiveState": "active", "UnitFileState": "enabled",
                          "NextElapseUSecRealtime": "Mon 2027-01-04 00:00:00", "LastTriggerUSec": "Mon 2026-12-28 00:00:00"},
                "service": {"Result": "success", "ExecMainExitTimestamp": "Mon 2026-12-28 00:00:12"},
                "cron_present": False}
    def preview(self, request, callback):
        self.calls.append(("preview", copy.deepcopy(request)))
        callback("DEMO: apt-get update (dry-run)\n")
        callback("DEMO: diagnostic checks (dry-run)\n")
        return {"type": "result", "exit_code": self.preview_code}
    def execute(self, request, callback):
        self.calls.append(("execute", copy.deepcopy(request)))
        callback("DEMO: execution output (mock)\n")
        return {"type": "result", "exit_code": self.execution_code, "finished_at": 1798560000,
                "categories": request["categories"], "report": "# Synthetic report", "report_path": "/var/lib/ucm/maintenance/demo/report.md"}


class Tests(unittest.TestCase):
    def test_exact_mapping_and_groups(self):
        args = bridge.argv_for(req(("apt", "user", "gpu")), 1000, execute=False)
        self.assertEqual(args[:7], ["/bin/bash", str(ROOT / "ucm.sh"), "--yes", "--user", "1000",
                                    "--dry-run", "--skip-snap"])
        self.assertIn("--skip-flatpak", args)
        self.assertIn("--skip-dev", args)
        self.assertIn("--skip-trash", args)
        self.assertNotIn("--skip-gpu", args)
        self.assertNotIn("--skip-user", args)
        self.assertNotIn("--report", args)
        self.assertNotIn("--log", args)
        args = bridge.argv_for(req(("flatpak",)), 1000, execute=False)
        self.assertIn("--skip-user", args)
        self.assertNotIn("--skip-flatpak", args)

    def test_rejects_injection_high_impact_empty_foreign_fields(self):
        for bad in ([], ["apt;id"], ["--purge-residual"], ["apt", "apt"], ["gpu"], ["--all-users"], [7]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                bridge.validate_request(req(bad), execute=False)
        for delta in ({"uid": 0}, {"path": "/etc/shadow"}, {"language": "x;id"}, {"confirmed": 1}):
            with self.assertRaises(ValueError):
                bridge.validate_request(req() | delta, execute=False)
        with self.assertRaises(ValueError):
            bridge.argv_for(req(), 0, execute=False)

    def test_execution_requires_explicit_confirm_and_installed_path(self):
        with self.assertRaises(ValueError):
            bridge.validate_request(req(), execute=True)
        with self.assertRaises(ValueError):
            bridge.argv_for(req(confirmed=True), 1000, execute=True, root=ROOT, report=Path("/tmp/report.md"))
        with self.assertRaises(ValueError):
            bridge.argv_for(req(confirmed=True), 1000, execute=True, root=bridge.INSTALLED, report=Path("/tmp/report.md"))

    def test_installed_root_delegates_exact_argv_without_lock_reacquisition(self):
        with tempfile.TemporaryDirectory() as d:
            private = Path(d) / "maintenance"
            folder = private / ("a"*32)
            folder.mkdir(parents=True)
            protected = mock.Mock()
            def fake_stream(args, env):
                self.assertEqual(args[:5], ["/bin/bash", str(bridge.INSTALLED / "ucm.sh"), "--yes", "--user", "1000"])
                self.assertNotIn("--dry-run", args)
                self.assertNotIn("--prune-plan", args)
                self.assertNotIn("--purge-residual", args)
                self.assertEqual(args[args.index("--report")+1], str(folder/"report.md"))
                self.assertEqual(env["HOME"], "/root")
                self.assertEqual(env["LC_ALL"], "C")
                (folder / "report.md").write_text("fixture report")
                return 0
            with mock.patch.multiple(bridge, ROOT=bridge.INSTALLED, PRIVATE=private, LOCK=Path(d)/"lock"), \
                 mock.patch.object(bridge.os, "geteuid", return_value=0), \
                 mock.patch.object(bridge, "root_report_folder", return_value=folder), \
                 mock.patch.object(bridge, "stream_cli", side_effect=fake_stream), \
                 mock.patch.object(bridge, "emit") as emit:
                self.assertEqual(bridge.execute_installed(req(("diagnostics",), True), 1000, protected), 0)
            self.assertTrue(all(mock.call(bridge.INSTALLED/"lib"/name) in protected.call_args_list for name in bridge.MODULES))
            self.assertEqual(emit.call_args_list[-1].args[0]["report"], "fixture report")
            record = json.loads((folder/"result.json").read_text())
            self.assertEqual(record["uid"], 1000)
            self.assertEqual(record["exit_code"], 0)
            self.assertNotIn("report", record)

    def test_root_source_refused_before_mutation(self):
        with mock.patch.object(bridge.os, "geteuid", return_value=0), \
             mock.patch.object(bridge, "root_report_folder") as create:
            with self.assertRaises(ValueError):
                bridge.execute_installed(req(confirmed=True), 1000, mock.Mock())
            create.assert_not_called()

    def test_controller_preview_then_execute_and_invalidation(self):
        fake = MockMaintenance()
        fake.installed = True
        writer = mock.Mock()
        c = MaintenanceController(fake, reader=lambda: None, writer=writer)
        self.assertFalse(c.can_execute)
        with self.assertRaises(GUIError):
            c.execute(lambda _: None)
        c.select("gpu", True)
        self.assertIn("user", c.categories)
        c.preview(lambda _: None)
        self.assertTrue(c.can_execute)
        self.assertFalse(fake.calls[-1][1]["confirmed"])
        c.select("user", False)
        self.assertNotIn("gpu", c.categories)
        self.assertFalse(c.can_execute)
        c.preview(lambda _: None)
        c.execute(lambda _: None)
        self.assertTrue(fake.calls[-1][1]["confirmed"])
        self.assertFalse(c.can_execute)
        writer.assert_called_once()
        self.assertEqual(c.last["exit_code"], 0)

    def test_failed_preview_never_enables_execution(self):
        fake = MockMaintenance()
        fake.installed = True
        fake.preview_code = 1
        c = MaintenanceController(fake, reader=lambda: None, writer=mock.Mock())
        c.preview(lambda _: None)
        with self.assertRaises(GUIError):
            c.execute(lambda _: None)

    def test_source_preview_only_and_fixed_transport(self):
        transport = mock.Mock(return_value={"exit_code": 0})
        backend = MaintenanceBackend(ROOT, process=transport)
        self.assertFalse(backend.installed)
        backend.preview(req(), lambda _: None)
        self.assertEqual(transport.call_args.args[0], ["/usr/bin/python3", "-I", "-B", str(ROOT/"lib/maintenance_bridge.py"), "preview"])
        with self.assertRaises(GUIError):
            backend.execute(req(confirmed=True), lambda _: None)
        self.assertEqual(transport.call_count, 1)

    def test_auth_failure_invalidates_preview(self):
        fake = MockMaintenance()
        fake.installed = True
        fake.execute = mock.Mock(side_effect=GUIError("Authentication refused"))
        c = MaintenanceController(fake, reader=lambda: None, writer=mock.Mock())
        c.preview(lambda _: None)
        with self.assertRaises(GUIError):
            c.execute(lambda _: None)
        self.assertFalse(c.can_execute)

    def test_streams_lines_and_checks_exit_status(self):
        # A harmless synthetic process exercises the actual protocol reader.
        program = "import json,sys; json.load(sys.stdin); print(json.dumps({'type':'line','text':'fixture line'})); print(json.dumps({'type':'result','exit_code':0}))"
        lines = []
        result = MaintenanceBackend.stream([sys.executable, "-c", program], req(), lines.append)
        self.assertEqual(lines, ["fixture line"])
        self.assertEqual(result["exit_code"], 0)
        with self.assertRaises(GUIError):
            MaintenanceBackend.stream([sys.executable, "-c", program + "; sys.exit(1)"], req(), lines.append)

    def test_last_result_local_only(self):
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            record = {"exit_code": 0, "finished_at": 123, "categories": ["diagnostics"],
                      "report": "fixture"}
            save_last(record, base)
            self.assertEqual(read_last(base), record)
            self.assertEqual((base/"latest.json").stat().st_mode & 0o777, 0o600)
            (base/"latest.json").unlink()
            (base/"latest.json").symlink_to("/dev/null")
            self.assertIsNone(read_last(base))


if __name__ == "__main__":
    unittest.main(verbosity=2)
