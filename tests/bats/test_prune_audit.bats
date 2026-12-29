#!/usr/bin/env bats
setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export ROOT
    FIX="$BATS_TEST_TMPDIR/fixture"
    mkdir -p "$FIX/pci/gpu" "$FIX/bin" "$FIX/home"
    printf '0x10de\n' > "$FIX/pci/gpu/vendor"
    printf '0x030200\n' > "$FIX/pci/gpu/class"
    printf '595.112.07\n' > "$FIX/module"
    export PATH="$FIX/bin:$PATH"
    export GPU_REPLY=healthy SERVICE_REPLY=healthy
    cat > "$FIX/bin/nvidia-smi" <<'MOCK'
#!/bin/bash
case "$GPU_REPLY" in
healthy) echo 595.112.07;;
mismatch) echo 'Failed to initialize NVML: Driver/library version mismatch' >&2; exit 1;;
failed) exit 1;;
esac
MOCK
    cat > "$FIX/bin/systemctl" <<'MOCK'
#!/bin/bash
case "$1" in show) ;; *) echo "MUTATING systemctl" >&2; exit 99;; esac
case "$SERVICE_REPLY" in
healthy) printf 'LoadState=loaded\nActiveState=inactive\nResult=success\n';;
failed) printf 'LoadState=loaded\nActiveState=failed\nResult=exit-code\n';;
unknown) exit 1;;
never-run)
    case "${@: -1}" in
        nvidia-suspend.service|nvidia-resume.service|nvidia-hibernate.service)
            printf 'LoadState=loaded\nActiveState=inactive\nResult=\n';;
        *) printf 'LoadState=loaded\nActiveState=active\nResult=success\n';;
    esac;;
persistent-empty) printf 'LoadState=loaded\nActiveState=inactive\nResult=\n';;
sleep-failed)
    case "${@: -1}" in
        nvidia-suspend.service) printf 'LoadState=loaded\nActiveState=inactive\nResult=exit-code\n';;
        *) printf 'LoadState=loaded\nActiveState=active\nResult=success\n';;
    esac;;
sleep-missing-result)
    case "${@: -1}" in
        nvidia-suspend.service) printf 'LoadState=loaded\nActiveState=inactive\n';;
        *) printf 'LoadState=loaded\nActiveState=active\nResult=success\n';;
    esac;;
partial-service) printf 'LoadState=loaded\nActiveState=active\nResult=success\n'; exit 1;;
esac
MOCK
    chmod +x "$FIX/bin/"*
}
gate() {
    source "$ROOT/lib/gpu_health.sh"
    gpu_health "$FIX/pci" "$FIX/module" "$FIX/reboot"
}
@test "catalog is valid and includes agreed hard locks and yellow candidates" {
    run python3 -I -B "$ROOT/prune/planner.py" --validate-catalog
    [ "$status" -eq 0 ]
    python3 - "$ROOT/prune/catalog.json" <<'PY'
import json, sys
items={i["id"]:i for i in json.load(open(sys.argv[1]))["items"]}
for key in ("bluez","tailscale","nvidia-graphics","kernel-reserve","ubuntu-desktop-minimal"):
    assert items[key]["risk"]=="red" and items[key]["lock_reason"]
for key in ("bluetooth-service","journal","openjdk-21","podman","whoopsie","user-cache"):
    assert items[key]["risk"]=="yellow"
for key in ("apt-cache","snap-excess","kernel-excess"):
    assert items[key]["risk"]=="green"
PY
}
@test "NVIDIA healthy with inactive successful optional services" {
    run gate
    [ "$status" -eq 0 ]
    [[ "$output" == $'healthy\tnvidia_checks_passed\t595.112.07' ]]
}
@test "NVIDIA NVML mismatch blocks" {
    export GPU_REPLY=mismatch
    run gate
    [[ "$output" == $'blocked\tdriver_library_mismatch\t' ]]
}
@test "NVIDIA generic smi failure blocks" {
    export GPU_REPLY=failed
    run gate
    [[ "$output" == $'blocked\tnvidia_smi_failed\t' ]]
}
@test "NVIDIA module version mismatch blocks" {
    printf '590.1\n' > "$FIX/module"
    run gate
    [[ "$output" == $'blocked\tdriver_module_mismatch\t595.112.07' ]]
}
@test "NVIDIA pending reboot blocks" {
    touch "$FIX/reboot"
    run gate
    [[ "$output" == $'blocked\treboot_required\t595.112.07' ]]
}
@test "NVIDIA failed service blocks" {
    export SERVICE_REPLY=failed
    run gate
    [[ "$output" == $'blocked\tnvidia_service_failed\t595.112.07' ]]
}
@test "NVIDIA unknown service state blocks" {
    export SERVICE_REPLY=unknown
    run gate
    [[ "$output" == $'blocked\tnvidia_service_unverified\t595.112.07' ]]
}
@test "No NVIDIA GPU is not applicable (even if reboot pending)" {
    printf '0x1002\n' > "$FIX/pci/gpu/vendor"
    touch "$FIX/reboot"
    export GPU_REPLY=failed
    run gate
    [[ "$output" == $'not_applicable\tno_nvidia_gpu\t' ]]
}
@test "CLI rejects combinations with audit without opening log" {
    run "$ROOT/ucm.sh" --log "$FIX/forbidden.log" --json-audit
    [ "$status" -eq 2 ]
    [[ "$output" == *"must be used alone"* ]]
    [ ! -e "$FIX/forbidden.log" ]
}
@test "CLI emits JSON and never dispatches mutation commands or writes user data" {
    export HOME="$FIX/home"
    export MUTATION_LOG="$FIX/mutations"
    mkdir -p "$FIX/mutation-bin"
    for command in apt apt-get snap sudo pkexec flock rm mkdir install tee journalctl timeshift; do
        cat > "$FIX/mutation-bin/$command" <<'MOCK'
#!/bin/bash
printf '%s\n' "$0 $*" >> "$MUTATION_LOG"
exit 99
MOCK
        chmod +x "$FIX/mutation-bin/$command"
    done
    [ "$EUID" -ne 0 ]
    run env PATH="$FIX/mutation-bin:$PATH" "$ROOT/ucm.sh" --json-audit
    [ "$status" -eq 0 ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["mode"]=="read_only" and d["execution_supported"] is False; assert len(d["items"])>=70; assert d["nvidia"]["state"] in ("healthy","blocked","not_applicable"); assert all(i["locked"] and i["lock_reason"] for i in d["items"] if i["risk"]=="red"); assert all(i["effective_risk"]=="yellow" for i in d["items"] if i["risk"]=="green" and not i["condition_verified"])' "$output"
    [ ! -e "$MUTATION_LOG" ]
    [ -z "$(find "$HOME" -mindepth 1 -print -quit)" ]
}

@test "Inventory distinguishes observed, absent and unknown candidates; no unverified green or Pro unlock" {
    python3 - "$ROOT/prune/planner.py" <<'PY'
import importlib.util,sys
sys.dont_write_bytecode=True
spec=importlib.util.spec_from_file_location("planner",sys.argv[1])
p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
catalog={i["id"]:i for i in p.load_catalog()["items"]}
def observe(state, matches=()):
    return [{"kind":"package","pattern":"example","state":state,
             "matches":list(matches),"partial":state=="unknown"}]
for state in ("present","absent","unknown"):
    item=p.classify(catalog["bluez"],observe(state))
    assert item["state"]==state and item["locked"] and item["effective_risk"]=="red"
assert p.classify(catalog["kernel-excess"],observe("present"))["state"]=="unknown"
assert p.classify(catalog["ubuntu-pro-detached"],observe("present"))["locked"]
assert p.classify(catalog["spice-vdagent"],observe("present"))["effective_risk"]=="yellow"
assert p.classify(catalog["apt-cache"],[{"kind":"path","pattern":"*.deb","state":"present","partial":False,"matches":[{"name":"file.deb","state":"present","size_bytes":30}]}])["effective_risk"]=="green"
PY
}

@test "Corrupt or unreadable catalog and unexpected schema errors return JSON without traceback" {
    mkdir -p "$FIX/copy/prune"
    cp "$ROOT/prune/planner.py" "$FIX/copy/prune/"
    cp "$ROOT/ucm.sh" "$FIX/copy/"
    printf '\377\n' > "$FIX/copy/prune/catalog.json"
    run "$FIX/copy/ucm.sh" --json-audit
    [ "$status" -eq 1 ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert "error" in d and not d["execution_supported"]' "$output"
    printf '{"schema_version":1,"items":[null]}\n' > "$FIX/copy/prune/catalog.json"
    run "$FIX/copy/ucm.sh" --json-audit
    [ "$status" -eq 1 ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert "error" in d and not d["execution_supported"]' "$output"
    chmod 000 "$FIX/copy/prune/catalog.json"
    run "$FIX/copy/ucm.sh" --json-audit
    [ "$status" -eq 1 ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert "error" in d and not d["execution_supported"]' "$output"
}

@test "Red rule cannot be downgraded by unverified_risk; all current rules honor fallback" {
    mkdir -p "$FIX/copy/prune"
    cp "$ROOT/prune/planner.py" "$FIX/copy/prune/"
    python3 - "$ROOT/prune/catalog.json" "$FIX/copy/prune/catalog.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
red=[i for i in d["items"] if i["risk"]=="red"]
assert all(i.get("unverified_risk") in (None,"red") for i in red)
green=[i for i in d["items"] if i["risk"]=="green" and not i.get("audit_verifier")]
assert all(i.get("unverified_risk","yellow")=="yellow" for i in green)
red[0]["unverified_risk"]="yellow"
with open(sys.argv[2],"w") as f: json.dump(d,f)
PY
    run python3 -I -B "$FIX/copy/prune/planner.py" --validate-catalog
    [ "$status" -eq 1 ]
    python3 -c 'import json,sys; assert json.loads(sys.argv[1])["error"]=="red rule cannot be downgraded"' "$output"
}

@test "Partial PCI inventory blocks even with a confirmed NVIDIA GPU" {
    mkdir -p "$FIX/pci/unreadable"
    printf '0x1002\n' > "$FIX/pci/unreadable/vendor"
    run gate
    [[ "$output" == $'blocked\tpci_inventory_unavailable\t' ]]
}

@test "Invalid PCI evidence is not treated as no NVIDIA GPU" {
    printf 'invalid\n' > "$FIX/pci/gpu/vendor"
    run gate
    [[ "$output" == $'blocked\tpci_inventory_unavailable\t' ]]
}

@test "Inactive NVIDIA sleep hooks with explicit empty Result are healthy before first run" {
    export SERVICE_REPLY=never-run
    run gate
    [[ "$output" == $'healthy\tnvidia_checks_passed\t595.112.07' ]]
}

@test "Persistent NVIDIA services with empty Result remain blocked" {
    export SERVICE_REPLY=persistent-empty
    run gate
    [[ "$output" == $'blocked\tnvidia_service_unverified\t595.112.07' ]]
}

@test "Inactive sleep hook with failed Result remains blocked" {
    export SERVICE_REPLY=sleep-failed
    run gate
    [[ "$output" == $'blocked\tnvidia_service_failed\t595.112.07' ]]
}

@test "Missing Result on sleep hook and nonzero service query remain blocked" {
    export SERVICE_REPLY=sleep-missing-result
    run gate
    [[ "$output" == $'blocked\tnvidia_service_unverified\t595.112.07' ]]
    export SERVICE_REPLY=partial-service
    run gate
    [[ "$output" == $'blocked\tnvidia_service_unverified\t595.112.07' ]]
}

@test "Unit probe treats nonzero return code as unknown despite apparently valid output" {
    python3 - "$ROOT/prune/planner.py" <<'PY'
import importlib.util,sys
sys.dont_write_bytecode=True
spec=importlib.util.spec_from_file_location("planner",sys.argv[1])
p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
i=p.Inventory.__new__(p.Inventory);i.units={}
p.call=lambda *a:(1,"LoadState=loaded\nActiveState=active\n")
assert i.probe({"kind":"unit","pattern":"test.service"})["state"]=="unknown"
p.call=lambda *a:(0,"LoadState=not-found\nActiveState=inactive\n")
assert i.probe({"kind":"unit","pattern":"missing.service"})["state"]=="absent"
p.call=lambda *a:(0,"LoadState=loaded\nActiveState=active\n")
assert i.probe({"kind":"unit","pattern":"present.service"})["state"]=="present"
PY
}

@test "Home-relative probes use OS account home, not an overridden HOME" {
    mkdir -p "$FIX/account-home" "$FIX/env-home"
    touch "$FIX/account-home/marker"
    HOME="$FIX/env-home" python3 - "$ROOT/prune/planner.py" "$FIX/account-home" <<'PY'
import importlib.util,sys,types
sys.dont_write_bytecode=True
spec=importlib.util.spec_from_file_location("planner",sys.argv[1])
p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
p.call=lambda *args:(1,"")
p.pwd.getpwuid=lambda uid:types.SimpleNamespace(pw_dir=sys.argv[2])
i=p.Inventory()
assert i.probe({"kind":"path","pattern":"~/marker"})["state"]=="present"
i.home=None
assert i.probe({"kind":"path","pattern":"~/marker"})["state"]=="unknown"
PY
}

@test "Audit CLI invoked via symlink locates planner and emits JSON" {
    ln -s "$ROOT/ucm.sh" "$FIX/linked-ucm"
    run "$FIX/linked-ucm" --json-audit
    [ "$status" -eq 0 ]
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["mode"]=="read_only" and not d["execution_supported"]' "$output"
}
