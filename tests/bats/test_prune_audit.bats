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
