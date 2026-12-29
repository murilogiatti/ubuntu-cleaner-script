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
