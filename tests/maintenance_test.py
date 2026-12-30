"""All root maintenance operations are mocked. Never install or execute real maintenance."""
import copy
import concurrent.futures
import json
import stat
import subprocess
from types import SimpleNamespace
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
from prune_transaction_test import tx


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
        return {"type": "result", "exit_code": self.preview_code, "preconditions": {"fixture": "state1"}}
    def execute(self, request, preconditions, callback):
        self.calls.append(("execute", copy.deepcopy(request), copy.deepcopy(preconditions)))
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

    def test_installed_root_delegates_exact_argv_with_inherited_lock(self):
        with tempfile.TemporaryDirectory() as d:
            private = Path(d) / "maintenance"
            folder = private / ("a"*32)
            folder.mkdir(parents=True)
            protected = mock.Mock()
            def fake_stream(args, env, lock_fd):
                self.assertEqual(args[:5], ["/bin/bash", str(bridge.INSTALLED / "ucm.sh"), "--yes", "--user", "1000"])
                self.assertNotIn("--dry-run", args)
                self.assertNotIn("--prune-plan", args)
                self.assertNotIn("--purge-residual", args)
                self.assertEqual(args[args.index("--report")+1], str(folder/"report.md"))
                self.assertEqual(env["HOME"], "/root")
                self.assertEqual(env["LC_ALL"], "C")
                self.assertEqual(lock_fd, 12)
                (folder / "report.md").write_text("fixture report")
                return 0
            with mock.patch.multiple(bridge, ROOT=bridge.INSTALLED, PRIVATE=private, LOCK=Path(d)/"lock"), \
                 mock.patch.object(bridge.os, "geteuid", return_value=0), \
                 mock.patch.object(bridge, "root_report_folder", return_value=folder), \
                 mock.patch.object(bridge, "stream_cli", side_effect=fake_stream), \
                 mock.patch.object(bridge, "read_run_report", return_value=("fixture report", False, str(folder/"report.md"))), \
                 mock.patch.object(bridge, "emit") as emit:
                self.assertEqual(bridge.execute_installed(req(("diagnostics",), True), 1000, protected, 12, "a"*32), 0)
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
                bridge.execute_installed(req(confirmed=True), 1000, mock.Mock(), 12, "a"*32)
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
            backend.execute(req(confirmed=True), {"fixture":"state"}, lambda _: None)
        self.assertEqual(transport.call_count, 1)

    def test_installed_transport_seals_before_fixed_execute(self):
        from maintenance import MaintenanceBackend
        transport = mock.Mock(return_value={"exit_code": 0})
        backend = MaintenanceBackend(bridge.INSTALLED, process=transport)
        request = req(confirmed=True)
        state = {"fixture": "state"}
        token = {"purpose":"maintenance", "request":request, "preconditions":state, "mac":"fixture"}
        with mock.patch.object(MaintenanceBackend, "installed", new_callable=mock.PropertyMock, return_value=True), \
             mock.patch("maintenance.json_call", return_value=token) as seal:
            backend.execute(request, state, lambda _: None)
            self.assertEqual(seal.call_args.args[0][-1], "maintenance-seal")
            self.assertEqual(seal.call_args.args[1], {"request":request,"preconditions":state})
            self.assertEqual(transport.call_args.args[0][-1], "maintenance")
            self.assertEqual(transport.call_args.args[1], token)
        with mock.patch.object(MaintenanceBackend, "installed", new_callable=mock.PropertyMock, return_value=True), \
             mock.patch("maintenance.json_call", return_value=dict(token, preconditions={"wrong": True})):
            with self.assertRaises(GUIError):
                backend.execute(request, state, lambda _: None)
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

    def test_maintenance_seal_revalidates_purpose_uid_ttl_and_state(self):
        fake = mock.Mock()
        fake.capture_preconditions.return_value = {"packages": "one", "boot": "boot1"}
        fake.validate_request.side_effect = bridge.validate_request
        envelope = {"request": req(("apt",), True), "preconditions": {"packages": "one", "boot": "boot1"}}
        key = b"x"*32
        token = tx.seal_maintenance(envelope, 1000, fake, key, now=1000)
        self.assertEqual(tx.verify_maintenance(token, 1000, fake, key, now=1100), envelope["request"])
        for bad_uid, bad_now in ((1001, 1100), (1000, 1601), (1000, 999)):
            with self.assertRaises(tx.Refused):
                tx.verify_maintenance(token, bad_uid, fake, key, now=bad_now)
        forged = copy.deepcopy(token)
        forged["request"]["categories"] = ["snap"]
        with self.assertRaisesRegex(tx.Refused, "MAC"):
            tx.verify_maintenance(forged, 1000, fake, key, now=1100)
        fake.capture_preconditions.return_value = {"packages": "different", "boot": "boot1"}
        with self.assertRaisesRegex(tx.Refused, "preconditions changed"):
            tx.verify_maintenance(token, 1000, fake, key, now=1100)
        with self.assertRaisesRegex(tx.Refused, "preconditions changed"):
            tx.seal_maintenance(envelope, 1000, fake, key, now=1000)

    def test_nonce_atomic_concurrent_consume(self):
        token = {"authorization": {"nonce": "a"*32}}
        with tempfile.TemporaryDirectory() as d, mock.patch.object(tx, "USED", Path(d)):
            def consume(i):
                try:
                    tx.consume_seal(token, str(i))
                    return "success"
                except tx.Refused:
                    return "refused"
            with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
                outcomes = list(pool.map(consume, range(8)))
            self.assertEqual(outcomes.count("success"), 1)
            self.assertEqual(outcomes.count("refused"), 7)
            with self.assertRaisesRegex(tx.Refused, "already consumed"):
                tx.consume_seal(token, "replay")

    def test_report_fixed_folder_symlink_permission_and_size(self):
        with tempfile.TemporaryDirectory() as d:
            private = Path(d) / "maintenance"
            folder = private / ("b"*32)
            folder.mkdir(parents=True, mode=0o700)
            report = folder / "report.md"
            with mock.patch.object(bridge, "PRIVATE", private):
                with self.assertRaises(ValueError):
                    bridge.read_run_report(Path(d), mock.Mock())
                report.symlink_to("/etc/hosts")
                with self.assertRaises(OSError):
                    bridge.read_run_report(folder, mock.Mock())
                report.unlink()
                report.write_bytes(b"z" * (bridge.MAX_REPORT + 1))
                report.chmod(0o644)
                real = os.fstat
                def root_owned(fd):
                    st = real(fd)
                    return SimpleNamespace(st_mode=st.st_mode, st_uid=0, st_gid=0, st_nlink=st.st_nlink,
                                           st_dev=st.st_dev, st_ino=st.st_ino)
                with mock.patch.object(bridge.os, "fstat", side_effect=root_owned):
                    with self.assertRaisesRegex(ValueError, "Unsafe report"):
                        bridge.read_run_report(folder, mock.Mock())
                    report.chmod(0o600)
                    text, truncated, path = bridge.read_run_report(folder, mock.Mock())
                    self.assertTrue(truncated)
                    self.assertEqual(len(text), bridge.MAX_REPORT)
                    self.assertEqual(path, str(report))

    def test_stale_lock_file_after_process_crash_is_not_ownership(self):
        with tempfile.TemporaryDirectory() as d:
            lock = Path(d) / "lock"
            child = subprocess.Popen([sys.executable, "-c",
                "import fcntl,os,signal,sys; f=open(sys.argv[1],'a'); fcntl.flock(f,fcntl.LOCK_EX); print('locked',flush=True); sys.stdin.readline(); os.kill(os.getpid(), signal.SIGKILL)", str(lock)],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
            try:
                self.assertEqual(child.stdout.readline().strip(), "locked")
                check = subprocess.run(["/usr/bin/flock", "-n", str(lock), "/bin/true"])
                self.assertNotEqual(check.returncode, 0)
                child.communicate("crash\n", timeout=5)
                self.assertNotEqual(child.returncode, 0)
                self.assertTrue(lock.exists())
                self.assertEqual(subprocess.run(["/usr/bin/flock", "-n", str(lock), "/bin/true"]).returncode, 0)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()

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
