#!/usr/bin/env python3
"""Hosted Ubuntu VM only. Never run this acceptance suite on a workstation.

Real installed CLI and root helper, real APT cache removal, no real Timeshift,
no interactive Polkit. The root test harness explicitly substitutes only the
authenticator and sets up controlled fixtures; it never alters production code.
"""
import copy
import concurrent.futures
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import time

INSTALLED = Path("/usr/local/lib/ucm")
HELPER = INSTALLED / "prune/helper.sh"
CLI = "/usr/local/sbin/ucm.sh"
ARCHIVES = Path("/var/cache/apt/archives")
RUNS = Path("/var/lib/ucm/prune/runs")
DESKTOP = Path("/etc/xdg/autostart/geoclue-demo-agent.desktop")
FIXTURE = b"[Desktop Entry]\nType=Application\nName=UCM disposable test fixture\nExec=/bin/true\nHidden=false\n"
HERE = Path(__file__).resolve()
ROOT = HERE.parents[2]


def guard():
    assert os.environ.get("GITHUB_ACTIONS") == "true"
    assert os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
    assert os.environ.get("RUNNER_OS") == "Linux"
    assert "Ubuntu" in Path("/etc/os-release").read_text()


def command(args, stdin=None, expected=0):
    result = subprocess.run([str(a) for a in args], input=stdin, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=240)
    if result.returncode != expected:
        raise AssertionError(f"{args[:3]}: expected {expected}, got {result.returncode}: "
                             f"{result.stdout[-1500:]} {result.stderr[-1500:]}")
    return result.stdout


def root_fixture(operation, data=None):
    # Explicit CI substitute for an interactive admin session, NOT Polkit acceptance.
    return json.loads(command(["sudo", "-n", "env", "GITHUB_ACTIONS=true",
                      "RUNNER_ENVIRONMENT=github-hosted", "RUNNER_OS=Linux",
                      "/usr/bin/python3", "-I", "-B", HERE, "--root-fixture", operation],
                      None if data is None else json.dumps(data)))


def root_main(operation):
    guard()
    assert os.geteuid() == 0
    spec = importlib.util.spec_from_file_location("runner_tx", INSTALLED / "prune/transaction.py")
    tx = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tx)
    tx.validate_installation()
    if operation == "expired":
        draft = json.load(sys.stdin)
        uid = draft["manifest"]["uid"]
        # Authentic expired token, no system clock changes and no waiting 15 min.
        with tx.exclusive():
            expired = tx.seal_plan(draft, uid, tx.Host(), tx.signing_key(),
                                   now=int(time.time()) - tx.SEAL_TTL - 60)
        print(json.dumps(expired))
    elif operation == "consume":
        sealed = json.load(sys.stdin)
        uid = sealed["authorization"]["uid"]
        with tx.exclusive():
            tx.verify_seal(sealed, uid, tx.signing_key())
            tx.consume_seal(sealed, "f" * 32)  # controlled prior-use receipt
        print('{"consumed":true}')
    elif operation == "diagnose":
        data = json.load(sys.stdin)
        draft = data["draft"]
        uid = draft["manifest"]["uid"]
        host = tx.Host()
        with tx.exclusive():
            fresh = tx.make_plan(draft["manifest"]["request"], uid, host)
            inv = host.inventory(uid)
        old, new = draft["manifest"], fresh["manifest"]
        fields = sorted(k for k in old if old[k] != new.get(k))
        snaps = inv.snaps
        baseline = data["snaps"]
        print(json.dumps({
            "manifest_fields_changed": fields,
            "draft_snap_hash": old["snap_inventory_hash"],
            "fresh_snap_hash": new["snap_inventory_hash"],
            "observed_snap_hash": tx.snap_inventory_digest(snaps),
            "baseline_snap_hash": tx.snap_inventory_digest(baseline),
            "observed_snap_raw_hash": tx.digest(snaps),
            "baseline_snap_raw_hash": tx.digest(baseline),
            "baseline_snap_order": [(x.get("name"), x.get("revision")) for x in baseline or []],
            "observed_snap_order": [(x.get("name"), x.get("revision")) for x in snaps or []],
            "snap_entries_equal_unordered": (type(baseline) is list and type(snaps) is list and
                                             sorted(map(tx.canonical, baseline)) == sorted(map(tx.canonical, snaps))),
            "snap_changed_keys": sorted({k for a in baseline or [] for b in snaps or []
                                         if (a.get("name"), a.get("revision")) == (b.get("name"), b.get("revision"))
                                         for k in set(a) | set(b) if a.get(k) != b.get(k)}),
            "package_hash_changed": old["package_inventory_hash"] != new["package_inventory_hash"],
            "operations_changed": old["operations"] != new["operations"],
        }))
    elif operation == "desktop":
        # Adapter-level real file roundtrip on a synthetic, inert fixture.
        # NOT an apply/rollback batch and NOT proof of Timeshift recovery.
        assert DESKTOP.read_bytes() == FIXTURE
        before = tx.Host().autostart_state(DESKTOP)
        mode_before = stat.S_IMODE(DESKTOP.stat().st_mode)
        tx.Host().replace_autostart(before)
        assert DESKTOP.read_bytes() != FIXTURE and b"Hidden=true" in DESKTOP.read_bytes()
        tx.Host().replace_autostart(before, restore=True)
        assert DESKTOP.read_bytes() == FIXTURE
        assert stat.S_IMODE(DESKTOP.stat().st_mode) == mode_before
        print(json.dumps({"restored_exact_bytes": True, "mode": oct(mode_before)}))
    elif operation == "history":
        run_id = json.load(sys.stdin)["run_id"]
        assert re.fullmatch(r"[a-f0-9]{32}", run_id)
        folder = RUNS / run_id
        record_path = folder / "record.json"
        tx.protected(record_path)
        with record_path.open("rb") as stream:
            record = tx.read_record(stream)
        key_stat = tx.KEY.stat()
        assert (key_stat.st_uid, key_stat.st_gid, stat.S_IMODE(key_stat.st_mode)) == (0, 0, 0o600)
        assert stat.S_IMODE(RUNS.stat().st_mode) == 0o700
        assert stat.S_IMODE(folder.stat().st_mode) == 0o700
        assert stat.S_IMODE(record_path.stat().st_mode) == 0o600
        assert tx.verify_seal(record["seal"], record["uid"], tx.signing_key(), historical=True) == record["plan"]
        assert tx.digest(record["plan"]["manifest"]) == record["plan"]["hash"]
        receipt = tx.USED / record["seal"]["authorization"]["nonce"]
        tx.protected(receipt)
        assert receipt.read_text().strip() == run_id
        assert record["run_id"] == run_id and record["snapshot"] is None
        assert [s["id"] for s in record["steps"]] == ["apt-cache"]
        assert record["steps"][0]["state"] == "complete"
        assert record["status"] == "rollback_partial"
        assert record["steps"][0]["rollback"] == "irrecoverable"
        print(json.dumps({"status": record["status"], "seal_verified": True,
                          "nonce_receipt_verified": True, "private_modes_verified": True}))
    else:
        raise AssertionError("unknown fixture operation")


def helper(action, document, expected=0):
    # The actual installed root-protected helper and its sanitized environment.
    # sudo is the runner's non-interactive auth stand-in; do not claim pkexec UI was tested.
    raw = command(["sudo", "-n", "env", f"PKEXEC_UID={os.getuid()}", HELPER, action],
                  json.dumps(document), expected=expected)
    return json.loads(raw)


def request(*ids, confirm=(), irrecoverable=False, evidence=None):
    return {"ids": list(ids), "confirm": list(confirm), "irrecoverable": irrecoverable,
            "evidence": evidence or {}}


def plan(selection):
    return json.loads(command([CLI, "--prune-plan"], json.dumps(selection)))


def assert_blocked(draft, reason):
    m = draft["manifest"]
    assert not m["executable"], m
    assert any(reason in b["reason"] for b in m["blocked"]), m["blocked"]
    result = helper("seal", draft, expected=1)
    assert "error" in result, result
    print(f"PASS: blocked plan ({reason}) and root seal refused")


def assert_refused(token, expected):
    result = helper("apply", token, expected=1)
    if expected not in result.get("error", "") and "plan" in token:
        print("PLAN DIAGNOSTIC AT REFUSAL:", json.dumps(root_fixture("diagnose", {"draft": token["plan"], "snaps": None})), flush=True)
    assert expected in result.get("error", ""), result
    print(f"PASS: real helper refused {expected}")


def package_fingerprint():
    output = command(["dpkg-query", "-W", "-f=${binary:Package}\t${db:Status-Status}\t${Version}\n"])
    return hashlib.sha256(output.encode()).hexdigest()


def main():
    guard()
    assert os.getuid() > 0
    assert HELPER.is_file() and Path(CLI).is_file()
    assert not Path("/usr/bin/timeshift").exists(), "runner unexpectedly has Timeshift; do not fake absence"
    assert not Path("/etc/timeshift/timeshift.json").exists()
    print("1. Installed production wrapper/helper, running as normal user; sudo stands in for interactive Polkit.")
    # Only a synthetic .deb in the VM. UCM can also select real pre-existing cache archives.
    with tempfile.TemporaryDirectory(prefix="ucm-runner-") as tmp:
        package = Path(tmp) / "fixture"
        (package / "DEBIAN").mkdir(parents=True)
        (package / "DEBIAN/control").write_text("Package: ucm-ci-cache-fixture\nVersion: 1.0\nArchitecture: all\nMaintainer: CI <ci@example.invalid>\nDescription: Disposable archive only, never installed\n")
        artifact = Path(tmp) / "ucm-ci-cache-fixture_1.0_all.deb"
        command(["dpkg-deb", "--build", package, artifact])
        destination = ARCHIVES / artifact.name
        assert not destination.exists()
        command(["sudo", "-n", "install", "-o", "root", "-g", "root", "-m", "644", artifact, destination])
        # Use a real exact, safe catalogued autostart path exclusively as a synthetic fixture.
        assert not DESKTOP.exists() and not DESKTOP.is_symlink()
        assert not list(DESKTOP.parent.glob("*geoclue*.desktop"))
        desktop_source = Path(tmp) / "fixture.desktop"
        desktop_source.write_bytes(FIXTURE)
        command(["sudo", "-n", "install", "-d", "-m", "755", DESKTOP.parent])
        command(["sudo", "-n", "install", "-o", "root", "-g", "root", "-m", "644", desktop_source, DESKTOP])

        audit = json.loads(command([CLI, "--json-audit"]))
        assert audit["mode"] == "read_only" and audit["execution_supported"] is False
        assert len(audit["items"]) == 79
        assert audit["nvidia"]["state"] == "not_applicable" and not audit["nvidia"]["pruning_blocked"], audit["nvidia"]
        cache_item = next(i for i in audit["items"] if i["id"] == "apt-cache")
        assert cache_item["effective_risk"] == "green" and cache_item["condition_verified"]
        assert destination.exists()
        print("2. PASS: real audit 79 items, no NVIDIA hardware, cache confirmed green")

        green = plan(request("apt-cache", irrecoverable=True))
        spec = importlib.util.spec_from_file_location("runner_diagnostic_tx", INSTALLED / "prune/transaction.py")
        diagnostic_tx = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(diagnostic_tx)
        baseline_snaps = diagnostic_tx.Host().inventory(os.getuid()).snaps
        def diagnose(draft):
            print("PLAN DIAGNOSTIC:", json.dumps(root_fixture("diagnose", {"draft": draft, "snaps": baseline_snaps})), flush=True)
        diagnose(green)
        def seal_fresh(draft):
            # A failed root check remains a failed CI job. No retries or
            # acceptance of a changed manifest; diagnostics identify the field.
            try:
                return helper("seal", draft)
            except AssertionError:
                diagnose(draft)
                raise
        m = green["manifest"]
        assert m["executable"] and not m["snapshot_required"], m["blocked"]
        assert [o["id"] for o in m["operations"]] == ["apt-cache"]
        assert m["operations"][0]["risk"] == "green"
        assert m["operations"][0]["revert_mode"] == "none_irrecoverable"
        expected_cache = {p.name for p in ARCHIVES.glob("*.deb")}
        assert {a["name"] for a in m["operations"][0]["before"]} == expected_cache
        assert destination.name in expected_cache
        before_packages = package_fingerprint()
        assert destination.exists(), "simulation mutated cache"
        print(f"PASS: actual read-only plan enumerated {len(expected_cache)} archives, no mutation")

        yellow = request("geoclue-demo-autostart", evidence={"geoclue-demo-autostart": "Synthetic unused fixture on hosted VM"})
        assert_blocked(plan(yellow), "yellow confirmation required")
        assert_blocked(plan(request("bluez", confirm=["bluez"], evidence={"bluez": "forced"})), "red rule is locked")
        confirmed = request("geoclue-demo-autostart", confirm=["geoclue-demo-autostart"],
                            evidence=yellow["evidence"])
        no_snapshot = plan(confirmed)
        assert no_snapshot["manifest"]["snapshot_required"]
        assert [o["kind"] for o in no_snapshot["manifest"]["operations"]] == ["autostart"]
        assert_blocked(no_snapshot, "Timeshift unavailable")
        assert DESKTOP.read_bytes() == FIXTURE
        optional = dict(confirmed, snapshot_mode="without", allow_unverified_packages=[])
        optional_plan = plan(optional)
        assert optional_plan["manifest"]["executable"], optional_plan["manifest"]["blocked"]
        assert optional_plan["manifest"]["without_snapshot_consented"]
        assert optional_plan["manifest"]["operations"][0]["revert_mode"] == "restore_desktop_entry"
        print("3. PASS: yellow/red/snapshot guards and explicit no-snapshot autostart plan on real planner")

        # Demonstrate actual live-state invalidation deterministically with the
        # synthetic archive, not a modified hash or mocked verifier.
        original = destination.stat()
        command(["sudo", "-n", "touch", "-m", "-d", f"@{original.st_mtime_ns // 1_000_000_000 + 10}", destination])
        changed = plan(request("apt-cache", irrecoverable=True))
        assert changed["manifest"]["operations"] != green["manifest"]["operations"]
        assert changed["hash"] != green["hash"]
        stale = helper("seal", green, expected=1)
        assert "plan no longer matches live state" in stale.get("error", ""), stale
        print("PASS: actual changed cache fixture invalidated old plan (operations metadata)")
        assert destination.exists() and package_fingerprint() == before_packages

        # Each independent scenario starts from its own fresh real simulation.
        # Plain digest forged by an unprivileged user does not authenticate a plan.
        green = changed
        token = seal_fresh(green)  # lazily creates the root key
        assert_refused(green, "root-authenticated seal required")
        altered = copy.deepcopy(token)
        altered["plan"]["manifest"]["request"]["irrecoverable"] = False
        altered["plan"]["hash"] = hashlib.sha256(json.dumps(altered["plan"]["manifest"],
                                        ensure_ascii=True, sort_keys=True, separators=(",", ":"),
                                        allow_nan=False).encode()).hexdigest()
        assert_refused(altered, "MAC mismatch")
        expiry_draft = plan(request("apt-cache", irrecoverable=True))
        try:
            expired = root_fixture("expired", expiry_draft)
        except AssertionError:
            diagnose(expiry_draft)
            raise
        assert_refused(expired, "authorization expired")
        consumed = seal_fresh(plan(request("apt-cache", irrecoverable=True)))
        assert root_fixture("consume", consumed)["consumed"]
        assert_refused(consumed, "authorization already consumed")
        assert destination.exists()
        assert package_fingerprint() == before_packages
        assert command(["sudo", "-n", "find", RUNS, "-mindepth", "1", "-maxdepth", "1", "-type", "d"]).strip() == ""
        print("PASS: rejected requests created no execution record or mutation")

        final_draft = plan(request("apt-cache", irrecoverable=True))
        assert {a["name"] for a in final_draft["manifest"]["operations"][0]["before"]} == expected_cache
        token = seal_fresh(final_draft)
        try:
            result = helper("apply", token)
        except AssertionError:
            diagnose(final_draft)
            raise
        assert result["status"] == "complete" and result["user_copy_written"], result
        run_id = result["run_id"]
        assert not set(p.name for p in ARCHIVES.glob("*.deb")) & expected_cache
        assert not destination.exists()
        assert package_fingerprint() == before_packages, "installed package state changed"
        print(f"4. PASS: actual installed helper removed {len(expected_cache)} planned archives; package state unchanged")
        replay = helper("apply", token, expected=1)
        assert "error" in replay, replay
        print("PASS: real completed-plan replay refused")
        reversal = helper("rollback", {"run_id": run_id})
        assert reversal["status"] == "rollback_partial"
        assert reversal["steps"][0]["rollback"] == "irrecoverable"
        assert not destination.exists() and package_fingerprint() == before_packages
        print("PASS: real rollback request recorded cache irrecoverable, not falsely restored")
        restored = root_fixture("desktop")
        assert restored["restored_exact_bytes"] and DESKTOP.read_bytes() == FIXTURE
        print("PASS: real reversible autostart adapter fixture (NOT a Timeshift-backed batch)")
        # The normal installed helper must now execute and reverse the inert
        # fixture with its explicit, HMAC-bound no-snapshot consent.
        desktop_plan = plan(optional)
        desktop_token = seal_fresh(desktop_plan)
        desktop_result = helper("apply", desktop_token)
        assert desktop_result["status"] == "complete", desktop_result
        assert desktop_result["snapshot_id"] is None
        assert desktop_result["steps"][0]["revert_mode"] == "restore_desktop_entry"
        assert b"Hidden=true" in DESKTOP.read_bytes()
        desktop_reverse = helper("rollback", {"run_id": desktop_result["run_id"]})
        assert desktop_reverse["status"] == "rolled_back", desktop_reverse
        assert DESKTOP.read_bytes() == FIXTURE and package_fingerprint() == before_packages
        print("PASS: installed helper executed and reversed exact synthetic autostart fixture without snapshot; no installed packages changed")

        history = root_fixture("history", {"run_id": run_id})
        assert history["seal_verified"] and history["nonce_receipt_verified"] and history["private_modes_verified"]
        user_path = Path.home() / ".local/state/ucm/runs" / (run_id + ".json")
        user = json.loads(user_path.read_text())
        assert user["run_id"] == run_id and user["status"] == "rollback_partial"
        assert "seal" not in user and "plan" not in user and stat.S_IMODE(user_path.stat().st_mode) == 0o600
        print("5. PASS: root history HMAC/digest/receipt and ownership/modes, sanitized user copy")
        print("6. LIMITS: no interactive pkexec, NVIDIA GPU, real Timeshift, complete systemd lifecycle or full reversible batch. Expired/prior-use tokens are controlled root test fixtures. Existing mocked Bats cover these failure paths.")
        # 2.1: installed conventional maintenance bridge, diagnostics-only.
        # This does not update packages, clean caches or run any destructive stage.
        bridge_path = INSTALLED / "lib/maintenance_bridge.py"
        assert bridge_path.is_file()
        preview_req = {"categories": ["diagnostics"], "language": "en", "confirmed": False}
        preview_events = [json.loads(line) for line in command(
            ["/usr/bin/python3", "-I", "-B", bridge_path, "preview"], json.dumps(preview_req)).splitlines()]
        assert preview_events[-1]["type"] == "result" and preview_events[-1]["exit_code"] == 0
        assert any("System Health Diagnostics" in e.get("text", "") for e in preview_events if e.get("type") == "line")
        guard_request = [preview_req, {"categories": ["apt;id"], "language": "en", "confirmed": True}]
        for invalid in guard_request:
            denied = helper("maintenance-seal", invalid, expected=1)
            assert "error" in denied
            denied = helper("maintenance", invalid, expected=1)
            assert "error" in denied
        envelope = {"request": dict(preview_req, confirmed=True), "preconditions": preview_events[-1]["preconditions"]}
        # A valid-looking draft whose state differs must not receive a seal.
        wrong = copy.deepcopy(envelope)
        wrong["preconditions"]["packages"] = "changed"
        assert "preconditions changed" in helper("maintenance-seal", wrong, expected=1)["error"]
        token = helper("maintenance-seal", envelope)
        assert token["purpose"] == "maintenance"
        tampered = copy.deepcopy(token)
        tampered["request"]["categories"] = ["apt"]
        assert "MAC mismatch" in helper("maintenance", tampered, expected=1)["error"]
        before_diagnostics = package_fingerprint()

        # Real shared lock on the hosted VM. The holder is synthetic and kills
        # itself only after releasing the test handshake; do not stop APT.
        holder_code = ("import fcntl,os,signal,sys; "
                       "f=open('/run/ucm.lock','a'); fcntl.flock(f,fcntl.LOCK_EX); "
                       "print('locked',flush=True); sys.stdin.readline(); os.kill(os.getpid(),signal.SIGKILL)")
        holder = subprocess.Popen(["sudo", "-n", "/usr/bin/python3", "-I", "-B", "-c", holder_code],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            assert holder.stdout.readline().strip() == "locked"
            busy = helper("maintenance", token, expected=1)
            assert "already running" in busy["error"], busy
            # Identical acquire_ucm_lock as weekly service, but only diagnostics.
            cli_busy = subprocess.run(["sudo", "-n", CLI, "--yes", "--skip-apt", "--skip-snap",
                                        "--skip-flatpak", "--skip-logs", "--skip-user"],
                                       capture_output=True, text=True, timeout=30)
            assert cli_busy.returncode == 1 and "already running" in (cli_busy.stdout + cli_busy.stderr).lower(), cli_busy
            holder.communicate("crash\n", timeout=10)
            assert holder.returncode != 0 and Path("/run/ucm.lock").is_file()
        finally:
            if holder.poll() is None:
                holder.communicate("crash\n", timeout=10)
        print("PASS: maintenance and conventional CLI/timer lock refuse an active holder; stale inode after crash is harmless")

        # Send the exact same authenticated token simultaneously: only one
        # diagnostic-only run may start. No retries on failed authorization.
        def submit():
            proc = subprocess.run(["sudo", "-n", "env", f"PKEXEC_UID={os.getuid()}", str(HELPER), "maintenance"],
                                  input=json.dumps(token), capture_output=True, text=True, timeout=120)
            return proc.returncode, [json.loads(line) for line in proc.stdout.splitlines()]
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            futures = [pool.submit(submit) for _ in range(2)]
            outcomes = [f.result() for f in futures]
        assert sorted(rc for rc, _ in outcomes) == [0, 1], outcomes
        result = next(events[-1] for rc, events in outcomes if rc == 0)
        refused = next(events[-1] for rc, events in outcomes if rc == 1)
        assert any(x in refused.get("error", "") for x in ("already consumed", "already running")), refused
        assert "already consumed" in helper("maintenance", token, expected=1)["error"]
        assert result["type"] == "result" and result["exit_code"] == 0 and result["categories"] == ["diagnostics"]
        assert "System Health Diagnostics" in result["report"]
        assert result["report_path"].startswith("/var/lib/ucm/maintenance/")
        assert command(["sudo", "-n", "stat", "-c", "%u:%g:%a", Path(result["report_path"]).parent]).strip() == "0:0:700"
        assert command(["sudo", "-n", "cat", Path("/var/lib/ucm/prune/used-authorizations") / token["authorization"]["nonce"]]).strip() == result["run_id"]
        assert package_fingerprint() == before_diagnostics
        print("7. PASS: installed conventional preview, state-bound seal, concurrent use/replay refused, diagnostic-only run and private report; package state unchanged")
        print("HOSTED VM ACCEPTANCE PASSED")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--root-fixture":
        root_main(sys.argv[2])
    else:
        main()
