"""All mutation adapters are mocked. Never run the installed helper or mutate the OS."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import subprocess
import stat
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("tx", ROOT / "prune/transaction.py")
tx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tx)


class Inventory:
    def __init__(self):
        self.packages = {"ibus-pinyin": ("1.0", 1000), "ibus-cangjie": ("2.0", 2000),
                         "hunspell-pt-br": ("3", 500)}
        self.snaps = []
    def probe(self, p):
        return dict(p, state="present", partial=False, matches=[{"name": p["pattern"],
                    "state": "present", "size_bytes": 1000}])


class Host:
    def __init__(self):
        self.inv = Inventory()
        self.gate = {"pruning_blocked": False, "reason": "nvidia_checks_passed"}
        self.snapshot = {"available": True, "configured": True}
        self.events = []
        self.fail = None
        self.archive = True
    def inventory(self, uid):
        return self.inv
    def gpu(self):
        return self.gate
    def boot(self):
        return "boot-1"
    def package_state(self, name, inv):
        return {"name": name, "version": inv.packages[name][0], "manual": True, "units": {},
                "artifact": {"sha256": "a"*64} if self.archive else None, "removed": [name], "size_bytes": 1000}
    def snapshot_status(self):
        return self.snapshot
    def snap_evidence(self, item, inv):
        return {"policy": "no exact offline inverse", "local_artifacts": []}
    def unit_states(self, names):
        return {n: {"ActiveState": "active", "UnitFileState": "enabled"} for n in sorted(names)}
    def cache(self):
        return [{"name": "sample.deb", "size": 100}]
    def stage_archive(self, op, folder):
        self.events.append(("stage", op["id"]))
    def create_snapshot(self, run):
        self.events.append(("snapshot", run))
        return {} if self.fail == "snapshot" else {"id": "snapshot1"}
    def verify_snapshot_item(self, snapshot, op):
        if self.fail == "snapshot_item":
            raise tx.Refused("snapshot lacks original")
    def verify_snapshot_exists(self, snapshot):
        if self.fail == "missing_snapshot":
            raise tx.Refused("snapshot no longer exists")
    def post_state(self, op):
        return None
    def check_step(self, op, uid):
        self.events.append(("check", op["id"]))
    def apply_step(self, op, folder):
        self.events.append(("apply", op["id"]))
        if self.fail == op["id"]:
            raise tx.Refused("unexpected partial failure")
    def revert_step(self, op, folder):
        self.events.append(("revert", op["id"]))
        return "irrecoverable" if op["revert_mode"] == "none_irrecoverable" else "restored"


def request(*ids, confirm=None, irreversible=False, evidence=None, snapshot_mode=None, allow_unverified_packages=None):
    req = {"ids": list(ids), "confirm": list(ids) if confirm is None else confirm,
            "irrecoverable": irreversible, "evidence": evidence if evidence is not None else {i:"operator confirms non-use" for i in ids}}
    if snapshot_mode is not None:
        req.update(snapshot_mode=snapshot_mode, allow_unverified_packages=allow_unverified_packages or [])
    return req


class TxTests(unittest.TestCase):
    def setUp(self):
        self.h = Host()
        self.uid = 1000
    def plan(self, *ids, **kw):
        return tx.make_plan(request(*ids, **kw), self.uid, self.h)
    def blocked(self, plan, phrase):
        self.assertFalse(plan["manifest"]["executable"])
        self.assertTrue(any(phrase in x["reason"] for x in plan["manifest"]["blocked"]), plan["manifest"]["blocked"])
    def test_red(self):
        self.blocked(self.plan("bluez"), "red rule")
        self.blocked(self.plan("ubuntu-pro-detached"), "red rule")
    def test_unknown_id_and_injection(self):
        for bad in ("not-in-list", "ibus-pinyin;touch-pwn", "../../etc"):
            with self.assertRaises(tx.Refused):
                self.plan(bad)
    def test_review_yellow(self):
        self.blocked(self.plan("openssh-server"), "Review only")
    def test_yellow_confirmation(self):
        self.blocked(self.plan("ibus-pinyin", confirm=[]), "yellow confirmation")
    def test_green_attestation(self):
        p = self.plan("ibus-pinyin", evidence={})
        self.blocked(p, "non-use evidence")
    def test_cache_explicit(self):
        self.blocked(self.plan("apt-cache"), "irrecoverable")
        p = self.plan("apt-cache", irreversible=True, confirm=[])
        self.assertTrue(p["manifest"]["executable"])
        self.assertFalse(p["manifest"]["snapshot_required"])
        self.assertEqual(p["manifest"]["operations"][0]["revert_mode"],"none_irrecoverable")
    def test_snapshot_absent(self):
        self.h.snapshot = {"available": False, "configured": False}
        self.blocked(self.plan("ibus-pinyin"), "Timeshift")
        self.assertTrue(self.plan("apt-cache", irreversible=True)["manifest"]["executable"])
    def test_optional_snapshot_reversible_package(self):
        self.h.snapshot = {"available": False, "configured": False}
        p = self.plan("ibus-pinyin", snapshot_mode="without")
        self.assertTrue(p["manifest"]["executable"])
        self.assertTrue(p["manifest"]["without_snapshot_consented"])
        self.assertFalse(p["manifest"]["snapshot_required"])
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); r = tx.execute_plan(p,self.uid,self.h,folder)
            self.assertEqual(r["status"], "complete")
            self.assertIsNone(r["snapshot"])
            self.assertFalse(any(x[0] == "snapshot" for x in self.h.events))
            self.assertIn(("stage", "ibus-pinyin"), self.h.events)
            r = tx.reverse_run(r,self.uid,self.h,folder)
            self.assertEqual(r["status"], "rolled_back")
    def test_package_without_archive_specific_consent(self):
        self.h.archive = False
        self.h.snapshot = {"available": False, "configured": False}
        self.blocked(self.plan("ibus-pinyin", snapshot_mode="without"), "irreversible consent")
        p = self.plan("ibus-pinyin", snapshot_mode="without", allow_unverified_packages=["ibus-pinyin"])
        self.assertTrue(p["manifest"]["executable"])
        self.assertEqual(p["manifest"]["operations"][0]["revert_mode"],"none_irrecoverable")
        self.assertIsNone(p["manifest"]["operations"][0]["before"]["artifact"])
        with tempfile.TemporaryDirectory() as d:
            folder = Path(d); r = tx.execute_plan(p,self.uid,self.h,folder)
            self.assertEqual(r["status"], "complete")
            self.assertFalse(any(x[0] in ("snapshot", "stage") for x in self.h.events))
            self.assertEqual(tx.reverse_run(r,self.uid,self.h,folder)["status"], "rollback_partial")
        self.blocked(self.plan("ibus-pinyin", snapshot_mode="create", allow_unverified_packages=["ibus-pinyin"]), "Timeshift")
    def test_kernel_inverse_never_optional(self):
        key = "kernel-excess"
        name = "linux-image-6.8.0-12-generic"
        self.h.inv.packages[name] = ("v", 100)
        self.h.archive = False
        with mock.patch.object(tx.planner, "kernel_candidates", return_value=([name], [])):
            self.blocked(self.plan(key, snapshot_mode="without"), "archive required for kernel")
            with self.assertRaisesRegex(tx.Refused, "non-kernel"):
                self.plan(key, snapshot_mode="without", allow_unverified_packages=[key])

    def test_risk_choices_are_validated_and_sealed(self):
        for kwargs in ({"snapshot_mode":"arbitrary"}, {"snapshot_mode":"without", "allow_unverified_packages":["bluez"]}):
            with self.assertRaises(tx.Refused):
                self.plan("ibus-pinyin", **kwargs)
        with self.assertRaises(tx.Refused):
            self.plan("bluez", snapshot_mode="without", allow_unverified_packages=["bluez"])
        p = self.plan("ibus-pinyin", snapshot_mode="without")
        token = tx.seal_plan(p,self.uid,self.h,b"a"*32,now=100)
        self.assertEqual(tx.verify_seal(token,self.uid,b"a"*32,now=101), p)
        # Both risk fields are signed even if an attacker recomputes the public digest.
        for field, value in (("snapshot_mode", "create"), ("allow_unverified_packages", ["ibus-pinyin"])):
            with self.subTest(field=field):
                altered = copy.deepcopy(token)
                altered["plan"]["manifest"]["request"][field] = value
                with self.assertRaisesRegex(tx.Refused, "manifest hash mismatch"):
                    tx.verify_plan(altered["plan"], self.uid, self.h)
                altered["plan"]["hash"] = tx.digest(altered["plan"]["manifest"])
                with self.assertRaisesRegex(tx.Refused,"MAC mismatch"):
                    tx.verify_seal(altered,self.uid,b"a"*32,now=101)
        # Revoking an actually granted package-specific consent also invalidates the seal.
        self.h.archive = False
        p = self.plan("ibus-pinyin", snapshot_mode="without", allow_unverified_packages=["ibus-pinyin"])
        token = tx.seal_plan(p,self.uid,self.h,b"a"*32,now=100)
        altered = copy.deepcopy(token)
        altered["plan"]["manifest"]["request"]["allow_unverified_packages"] = []
        altered["plan"]["hash"] = tx.digest(altered["plan"]["manifest"])
        with self.assertRaisesRegex(tx.Refused, "MAC mismatch"):
            tx.verify_seal(altered,self.uid,b"a"*32,now=101)
        self.blocked(self.plan("bluez", snapshot_mode="without"), "red rule")
        self.blocked(self.plan("snap-firefox-browser-cache", snapshot_mode="without"), "Review only")
    def test_nvidia(self):
        self.h.gate = {"pruning_blocked": True, "reason": "driver_library_mismatch"}
        self.blocked(self.plan("apt-cache", irreversible=True), "driver_library_mismatch")
    def test_snap_policy(self):
        p = self.plan("snap-brave")
        self.blocked(p, "offline inverse")
        self.assertEqual(p["manifest"]["blocked"][0]["evidence"]["policy"],"no exact offline inverse")
    def test_kernel_reserve(self):
        p = self.plan("kernel-excess")
        self.blocked(p, "item absent or partially observed")
    def test_archive_required(self):
        self.h.archive = False
        self.blocked(self.plan("ibus-pinyin"), "exact local APT archive")
    def test_dependencies(self):
        self.assertEqual(tx.removed_by_simulation("Remv ibus-pinyin [1.0]\n", "ibus-pinyin"), ["ibus-pinyin"])
        for s in ("Remv ibus-pinyin\nRemv bluez\n", "Purg ibus-pinyin\n", "Inst other\nRemv ibus-pinyin\n", ""):
            with self.assertRaises(tx.Refused):
                tx.removed_by_simulation(s, "ibus-pinyin")
    def test_hash_and_recompute(self):
        p = self.plan("ibus-pinyin")
        self.assertTrue(p["manifest"]["executable"])
        a = copy.deepcopy(p); a["manifest"]["operations"][0]["before"]["name"]="bluez"
        with self.assertRaisesRegex(tx.Refused,"hash mismatch"):
            tx.verify_plan(a,self.uid,self.h)
        a["hash"]=tx.digest(a["manifest"])
        with self.assertRaisesRegex(tx.Refused,"adulterated"):
            tx.verify_plan(a,self.uid,self.h)
        self.h.inv.packages["ibus-pinyin"]=("2",1000)
        with self.assertRaisesRegex(tx.Refused,"no longer matches"):
            tx.verify_plan(p,self.uid,self.h)
    def test_snap_inventory_order_only(self):
        entries = [{"name": "snapd", "revision": "28332", "status": "active",
                    "installed-size": 123, "links": {"contact": ["a", "b"]}},
                   {"name": "core22", "revision": "3129", "status": "active",
                    "installed-size": 456, "health": {"status": "okay"}}]
        self.h.inv.snaps = copy.deepcopy(entries)
        draft = self.plan("apt-cache", irreversible=True)
        self.h.inv.snaps.reverse()
        self.assertEqual(tx.verify_plan(draft, self.uid, self.h), draft["manifest"])
        # The root HMAC seals exactly the same plan across harmless reordering.
        key = b"x" * 32
        sealed = tx.seal_plan(draft, self.uid, self.h, key, now=1000)
        self.assertEqual(tx.verify_seal(sealed, self.uid, key, now=1001), draft)
        self.assertNotEqual(tx.snap_inventory_digest(None), tx.snap_inventory_digest([]))
        for changed in (
                [entries[0]],
                entries + [entries[1]],
                [dict(entries[0], revision="28333"), entries[1]],
                [dict(entries[0], status="disabled"), entries[1]],
                [dict(entries[0], **{"installed-size": 999}), entries[1]],
                [dict(entries[0], links={"contact": ["b", "a"]}), entries[1]],
                [entries[0], dict(entries[1], health={"status": "error"})],
                None):
            with self.subTest(changed=changed):
                self.h.inv.snaps = copy.deepcopy(changed)
                with self.assertRaisesRegex(tx.Refused, "no longer matches"):
                    tx.verify_plan(draft, self.uid, self.h)

    def test_snapshot_failure(self):
        p = self.plan("ibus-pinyin")
        self.h.fail="snapshot"
        with tempfile.TemporaryDirectory() as d:
            r=tx.execute_plan(p,self.uid,self.h,Path(d))
            self.assertEqual(r["status"],"failed")
            self.assertFalse(any(e[0]=="apply" for e in self.h.events))
    def test_partial_rollback(self):
        p=self.plan("ibus-pinyin","ibus-cangjie","motd-news")
        self.h.fail="ibus-pinyin"
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            r=tx.execute_plan(p,self.uid,self.h,folder)
            self.assertEqual(r["status"],"failed")
            self.assertEqual([s["state"] for s in r["steps"]],["complete","attempted"])
            self.assertEqual(r["execution_manifest"]["snapshot_id"],"snapshot1")
            self.assertNotIn(("apply","motd-news"),self.h.events)
            r=tx.reverse_run(r,self.uid,self.h,folder)
            self.assertEqual(r["status"],"rolled_back")
            self.assertEqual([e[1] for e in self.h.events if e[0]=="revert"],["ibus-pinyin","ibus-cangjie"])
    def test_irrecoverable_rollback(self):
        p=self.plan("apt-cache",irreversible=True)
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d);r=tx.execute_plan(p,self.uid,self.h,folder)
            self.assertEqual(r["status"],"complete")
            r=tx.reverse_run(r,self.uid,self.h,folder)
            self.assertEqual(r["status"],"rollback_partial")
            self.assertEqual(r["steps"][0]["rollback"],"irrecoverable")
    def test_mixed_cache_package(self):
        self.blocked(self.plan("apt-cache","ibus-pinyin",irreversible=True),"separate plans")
    def test_snapshot_item_validation(self):
        p=self.plan("ibus-pinyin")
        self.h.fail="snapshot_item"
        with tempfile.TemporaryDirectory() as d:
            r=tx.execute_plan(p,self.uid,self.h,Path(d))
            self.assertEqual(r["status"],"failed")
            self.assertEqual(r["steps"],[])
    def test_unit_restore_states(self):
        class Fake(tx.Host):
            def __init__(self):
                self.states={"motd-news.timer": {"UnitFileState":"enabled","ActiveState":"active"},
                             "motd-news.service":{"UnitFileState":"static","ActiveState":"inactive"},
                             "masked.service":{"UnitFileState":"masked","ActiveState":"inactive"}}
                self.log=[]
            def unit_states(self,names):
                return {n:dict(self.states[n]) for n in names}
            def op(self,action,op,name):
                self.assertion = action == "unit-change"
                self.log.append((op,name))
                if op in ("start","stop"):
                    self.states[name]["ActiveState"]="active" if op=="start" else "inactive"
                else:
                    self.states[name]["UnitFileState"]={"enable":"enabled","disable":"disabled","mask":"masked","unmask":"disabled"}[op]
        f=Fake(); before=copy.deepcopy(f.states)
        f.stop_units(before)
        self.assertIn(("stop","motd-news.timer"),f.log)
        f.restore_units(before)
        self.assertEqual(f.states,before)
        self.assertFalse(any(n=="masked.service" for _,n in f.log))
    def test_lock(self):
        # Production enforces root-owned inode; mock only ownership check for temporary fixture.
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"lock"
            p.touch(mode=0o600)
            real=tx.os.fstat
            def st(fd):
                s=real(fd)
                return type("Stat",(),{"st_mode":s.st_mode,"st_uid":0,"st_gid":0,"st_nlink":s.st_nlink})()
            with mock.patch.object(tx,"protected"),mock.patch.object(tx.os,"fstat",side_effect=st):
                with tx.exclusive(p):
                    with self.assertRaisesRegex(tx.Refused,"already running"):
                        with tx.exclusive(p):
                            pass
    def test_seal_integrity_and_expiry(self):
        p = self.plan("ibus-pinyin")
        key = b"k" * 32
        token = tx.seal_plan(p, self.uid, self.h, key, now=100)
        self.assertEqual(tx.verify_seal(token,self.uid,key,now=101),p)
        with self.assertRaisesRegex(tx.Refused,"seal required"):
            tx.verify_seal(p,self.uid,key,now=101)
        modified = copy.deepcopy(token)
        modified["plan"]["manifest"]["request"]["evidence"]["ibus-pinyin"]="forged"
        modified["plan"]["hash"] = tx.digest(modified["plan"]["manifest"])
        with self.assertRaisesRegex(tx.Refused,"MAC mismatch"):
            tx.verify_seal(modified,self.uid,key,now=101)
        with self.assertRaisesRegex(tx.Refused,"MAC mismatch"):
            tx.verify_seal(token,self.uid,b"x"*32,now=101)
        with self.assertRaisesRegex(tx.Refused,"another caller"):
            tx.verify_seal(token,self.uid+1,key,now=101)
        with self.assertRaisesRegex(tx.Refused,"expired"):
            tx.verify_seal(token,self.uid,key,now=100+tx.SEAL_TTL+1)
        self.assertEqual(tx.verify_seal(token,self.uid,key,now=99999,historical=True),p)
        self.h.inv.packages["ibus-pinyin"]=("2",1000)
        with self.assertRaisesRegex(tx.Refused,"no longer matches"):
            tx.verify_plan(tx.verify_seal(token,self.uid,key,now=101),self.uid,self.h)

    def test_seal_single_use(self):
        p=self.plan("apt-cache",irreversible=True)
        token=tx.seal_plan(p,self.uid,self.h,b"k"*32)
        with tempfile.TemporaryDirectory() as d,mock.patch.object(tx,"USED",Path(d)):
            tx.consume_seal(token,"a"*32)
            self.assertEqual((Path(d)/token["authorization"]["nonce"]).read_text(),"a"*32+"\n")
            with self.assertRaisesRegex(tx.Refused,"already consumed"):
                tx.consume_seal(token,"b"*32)

    def test_key_protected(self):
        with tempfile.TemporaryDirectory() as d,mock.patch.object(tx,"KEY",Path(d)/"key"),mock.patch.object(tx,"protected"):
            key=tx.signing_key(create=True)
            self.assertEqual(len(key),32)
            self.assertEqual(tx.signing_key(),key)
            self.assertEqual(stat.S_IMODE(tx.KEY.stat().st_mode),0o600)
            tx.KEY.chmod(0o644)
            with self.assertRaisesRegex(tx.Refused,"unsafe signing key"):
                tx.signing_key()

    def test_installation_validation(self):
        from types import SimpleNamespace
        fake=Path("/mock/ucm")
        with mock.patch.object(tx.os,"geteuid",return_value=0), mock.patch.object(tx,"INSTALLED",fake):
            with self.assertRaisesRegex(tx.Refused,"installed root helper"):
                tx.validate_installation()
        target=Path("/usr/local/lib/ucm/prune/planner.py")
        def meta(p, mode=stat.S_IFDIR|0o755, uid=0, gid=0):
            return SimpleNamespace(st_uid=uid,st_gid=gid,st_mode=mode)
        for bad in (meta(target,stat.S_IFREG|0o664),meta(target,stat.S_IFLNK|0o777),
                    meta(target,stat.S_IFREG|0o644,gid=1000),meta(target,stat.S_IFDIR|0o755)):
            with mock.patch.object(Path,"lstat",autospec=True,side_effect=lambda p: bad if p==target else meta(p)):
                with self.assertRaises(tx.Refused):
                    tx.protected(target)
        with mock.patch.object(Path,"lstat",autospec=True,side_effect=lambda p: meta(p,stat.S_IFREG|0o644) if p==target else meta(p)):
            tx.protected(target)

    def test_lock_other_process(self):
        # Actual external flock holder, no root or system paths involved.
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"lock"
            p.touch(mode=0o600)
            proc=subprocess.Popen(["/usr/bin/flock","-x",str(p),"/bin/sh","-c","echo locked; read x"],
                                  stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
            try:
                self.assertEqual(proc.stdout.readline().strip(),"locked")
                real=tx.os.fstat
                def st(fd):
                    s=real(fd)
                    return type("Stat",(),{"st_mode":s.st_mode,"st_uid":0,"st_gid":0,"st_nlink":s.st_nlink})()
                with mock.patch.object(tx,"protected"),mock.patch.object(tx.os,"fstat",side_effect=st):
                    with self.assertRaisesRegex(tx.Refused,"already running"):
                        with tx.exclusive(p):
                            self.fail("entered despite another process holding flock")
            finally:
                proc.communicate("done\n",timeout=5)

    def test_interruption_drift(self):
        for during_apply in (True, False):
            with tempfile.TemporaryDirectory() as d:
                h=Host()
                p=tx.make_plan(request("motd-news"),1000,h)
                if during_apply:
                    h.fail="motd-news"
                r=tx.execute_plan(p,1000,h,Path(d))
                if not during_apply:
                    with mock.patch.object(h,"revert_step",side_effect=tx.Refused("stop")):
                        tx.reverse_run(r,1000,h,Path(d))
                h.post_state=lambda op:"changed"
                self.assertEqual(tx.reverse_run(r,1000,h,Path(d))["status"],"rollback_failed")
                self.assertNotIn(("revert","motd-news"),h.events)

    def test_record_limits(self):
        import io
        self.h.cache=lambda:[dict(name="x"*120+str(i)+".deb",size=i) for i in range(8000)]
        p=self.plan("apt-cache","motd-news",irreversible=True)
        key=b"a"*32
        seal=tx.seal_plan(p,self.uid,self.h,key)
        with tempfile.TemporaryDirectory() as d:
            r=tx.execute_plan(p,self.uid,self.h,Path(d),seal)
            with (Path(d)/"record.json").open("rb") as f:
                self.assertEqual(tx.read_record(f)["plan"],p)
            raw=tx.canonical(dict(r,plan=p))
            self.assertGreater(len(raw),tx.MAX_INPUT)
            self.assertEqual(tx.read_record(io.BytesIO(raw))["plan"],p)
            with self.assertRaises(tx.Refused):
                tx.read_json(io.BytesIO(raw))

    def test_reverse_changed_state(self):
        p=self.plan("ibus-pinyin")
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)
            r=tx.execute_plan(p,self.uid,self.h,folder)
            self.assertEqual(r["status"],"complete")
            self.h.post_state=lambda op: {"installed":"unexpected"}
            r=tx.reverse_run(r,self.uid,self.h,folder)
            self.assertEqual(r["status"],"rollback_failed")
            self.assertIn("state changed",r["rollback_error"])
            self.assertFalse(any(e[0]=="revert" for e in self.h.events))

    def test_sanitized(self):
        r={"run_id":"abc","status":"complete","created_at":1,"snapshot":{"id":"foo","root_path":"secret"},
           "steps":[{"id":"x","state":"complete","revert_mode":"reinstall_pkg","private":"secret"}],
           "uid":1000,"plan":{"private":"secret"}}
        self.assertNotIn("secret",json.dumps(tx.sanitized(r)))
    def test_package_inverse(self):
        class Fake(tx.Host):
            def __init__(self):
                self.log=[]
                self.inv=Inventory()
                self.inv.packages.pop("ibus-pinyin")
            def inventory(self,uid):
                return self.inv
            def op(self,a,*args,**kw):
                self.log.append((a,*args))
                if a=="package-restore":
                    self.inv.packages["ibus-pinyin"]=("1.0",1000)
                if a=="package-manual":
                    return "ibus-pinyin\n"
                return ""
            def restore_units(self,states):
                self.log.append(("restore_units",states))
        f=Fake()
        op={"kind":"package","revert_mode":"reinstall_pkg","before":{
            "name":"ibus-pinyin","version":"1.0","manual":True,
            "artifact":{"sha256":"a"*64},"units":{"demo.service":{}}}}
        with tempfile.TemporaryDirectory() as d,mock.patch.object(tx,"protected"),mock.patch.object(tx,"file_hash",return_value="a"*64):
            self.assertEqual(f.revert_step(op,Path(d)),"restored")
            self.assertNotIn(("package-mark","manual","ibus-pinyin"),f.log)
            self.assertIn(("restore_units",{"demo.service":{}}),f.log)
            self.assertEqual(f.log[0][0],"package-restore")
        f.inv.packages["ibus-pinyin"]=("different",1000)
        with tempfile.TemporaryDirectory() as d,mock.patch.object(tx,"protected"),mock.patch.object(tx,"file_hash",return_value="a"*64):
            with self.assertRaisesRegex(tx.Refused,"changed since run"):
                f.revert_step(op,Path(d))

    def test_snapshot_disappeared(self):
        p=self.plan("ibus-pinyin")
        with tempfile.TemporaryDirectory() as d:
            r=tx.execute_plan(p,self.uid,self.h,Path(d))
            self.h.fail="missing_snapshot"
            with self.assertRaisesRegex(tx.Refused,"no longer exists"):
                tx.reverse_run(r,self.uid,self.h,Path(d))
            self.assertFalse(any(e[0]=="revert" for e in self.h.events))

    def test_positive_kernel_reserve(self):
        inv=Inventory()
        inv.packages={f"linux-image-6.8.0-{n}-generic":("v",100) for n in (12,13,14)}
        from types import SimpleNamespace
        with mock.patch.object(tx.planner.os,"uname",return_value=SimpleNamespace(release="6.8.0-14-generic")),mock.patch.object(tx.planner,"call",return_value=(0,"Linux version 6.8.0-13-generic (mock)")):
            names,evidence=tx.planner.kernel_candidates(inv)
            self.assertEqual(names,["linux-image-6.8.0-12-generic"])
            self.assertEqual(evidence[0]["previous_boot_completed"],"6.8.0-13-generic")
        with mock.patch.object(tx.planner.os,"uname",return_value=SimpleNamespace(release="6.8.0-14-generic")),mock.patch.object(tx.planner,"call",return_value=(1,"")):
            self.assertEqual(tx.planner.kernel_candidates(inv)[0],[])

    def test_duplicate_json(self):
        import io
        with self.assertRaises(tx.Refused):
            tx.read_json(io.BytesIO(b'{"ids":[],"ids":[]}'))


if __name__ == "__main__":
    unittest.main()
