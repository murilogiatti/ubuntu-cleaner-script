#!/usr/bin/env bats
setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}
check() {
    run python3 -B "$ROOT/tests/prune_transaction_test.py" "TxTests.$1"
    [ "$status" -eq 0 ]
}
@test "1.11 rejects red and effective red" { check test_red; }
@test "1.11 rejects unknown IDs and injection" { check test_unknown_id_and_injection; }
@test "1.11 review-only cannot be unlocked" { check test_review_yellow; }
@test "1.11 yellow requires exact confirmation" { check test_yellow_confirmation; }
@test "1.11 evidence required for conditional green" { check test_green_attestation; }
@test "1.11 cache irrecoverable explicit permission" { check test_cache_explicit; }
@test "1.11 snapshot absence blocks reversible operation" { check test_snapshot_absent; }
@test "1.11 NVIDIA mismatch blocks plan" { check test_nvidia; }
@test "1.11 snap offline inverse policy blocks" { check test_snap_policy; }
@test "1.11 missing previous boot keeps kernel reserve" { check test_kernel_reserve; }
@test "1.11 exact APT rollback archive required" { check test_archive_required; }
@test "1.11 unexpected apt dependencies refused" { check test_dependencies; }
@test "1.11 hash rebuilt, tamper and stale state refused" { check test_hash_and_recompute; }
@test "Snap inventory top-level ordering stable, real changes refused" { check test_snap_inventory_order_only; }
@test "1.11 snapshot failure prevents first mutation" { check test_snapshot_failure; }
@test "1.11 partial failure stops and reverses attempted steps" { check test_partial_rollback; }
@test "1.11 cache never reported recoverable" { check test_irrecoverable_rollback; }
@test "1.11 package and cache plans cannot overlap" { check test_mixed_cache_package; }
@test "1.11 bad snapshot item blocks before applying" { check test_snapshot_item_validation; }
@test "1.11 enabled disabled masked static and active states restored" { check test_unit_restore_states; }
@test "1.11 shared flock refuses concurrent operation" { check test_lock; }
@test "1.11 user history sanitized" { check test_sanitized; }
@test "1.11 duplicate JSON keys rejected" { check test_duplicate_json; }
@test "1.11 unprivileged source helper cannot apply" {
    run "$ROOT/prune/helper.sh" apply
    [ "$status" -eq 77 ]
    run python3 -I -B "$ROOT/prune/transaction.py" apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"installed root helper required"* ]]
}
@test "1.11 plan CLI rejects mixed legacy flags" {
    run "$ROOT/ucm.sh" --yes --prune-plan
    [ "$status" -eq 2 ]
    [[ "$output" == *"must be used alone"* ]]
}

@test "1.11 inverse reinstalls exact package and original mark, refuses changed version" { check test_package_inverse; }
@test "1.11 missing original snapshot blocks reverse" { check test_snapshot_disappeared; }
@test "1.11 positive previous boot permits only strictly older kernel candidate" { check test_positive_kernel_reserve; }

@test "1.11 root seal rejects forged digest, wrong UID and expiry" { check test_seal_integrity_and_expiry; }
@test "1.11 root seal cannot be consumed twice" { check test_seal_single_use; }
@test "1.11 key must remain root-private" { check test_key_protected; }
@test "1.11 protected tree rejects wrong root, symlink, group and type" { check test_installation_validation; }
@test "1.11 real competing process holds flock" { check test_lock_other_process; }
@test "1.11 strict Polkit active admin only and no retained authorization" {
    run python3 -c 'import xml.etree.ElementTree as E,sys; d=E.parse(sys.argv[1]).find(".//defaults"); assert [d.find(k).text for k in ("allow_any","allow_inactive","allow_active")]==["no","no","auth_admin"]' "$ROOT/polkit/org.giatti.ucm.prune.policy"
    [ "$status" -eq 0 ]
}
@test "1.11 Polkit does not enable GUI environment forwarding" {
    # pkexec treats any nonempty allow_gui annotation, including "false", as enabled.
    run python3 -c 'import xml.etree.ElementTree as E,sys; root=E.parse(sys.argv[1]); assert not any(a.get("key") == "org.freedesktop.policykit.exec.allow_gui" for a in root.iter("annotate"))' "$ROOT/polkit/org.giatti.ucm.prune.policy"
    [ "$status" -eq 0 ]
}
@test "1.11 command dispatch rejects options and injection without touching system" {
    run bash "$ROOT/lib/prune_ops.sh" apt-sim '--purge'
    [ "$status" -eq 2 ]
    run bash "$ROOT/lib/prune_ops.sh" unit-info '-foo.service'
    [ "$status" -eq 2 ]
    run bash "$ROOT/lib/prune_ops.sh" apt-sim 'ibus-pinyin;false'
    [ "$status" -eq 2 ]
    run bash "$ROOT/lib/prune_ops.sh" deb-info /var/cache/apt/archives/../bad.deb
    [ "$status" -eq 2 ]
    run bash "$ROOT/lib/prune_ops.sh" unknown
    [ "$status" -eq 2 ]
}

@test "1.11 wrong installation is rejected before importing project code" {
    mkdir -p "$BATS_TEST_TMPDIR/copied/prune"
    cp "$ROOT/prune/transaction.py" "$BATS_TEST_TMPDIR/copied/prune/"
    printf '%s
' 'raise RuntimeError("UNTRUSTED IMPORT WAS EXECUTED")' > "$BATS_TEST_TMPDIR/copied/prune/planner.py"
    run python3 -I -B "$BATS_TEST_TMPDIR/copied/prune/transaction.py" seal
    [ "$status" -eq 1 ]
    [[ "$output" == *"installed root helper required"* ]]
    [[ "$output" != *"UNTRUSTED IMPORT WAS EXECUTED"* ]]
}

@test "1.11 reverse refuses state changed since recorded execution" { check test_reverse_changed_state; }

@test "2.1 source-tree helper refuses conventional maintenance" {
    run bash "$ROOT/prune/helper.sh" maintenance
    [ "$status" -eq 77 ]
}

@test "2.2 explicit no-snapshot consent permits verified inverse" { check test_optional_snapshot_reversible_package; }
@test "2.2 missing package archive needs specific consent and never claims reversal" { check test_package_without_archive_specific_consent; }
@test "2.2 signed risk choices preserve red and review-only guards" { check test_risk_choices_are_validated_and_sealed; }
@test "2.2 kernel exact inverse never optional" { check test_kernel_inverse_never_optional; }
