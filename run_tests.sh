#!/usr/bin/env bash

set -uo pipefail

if [[ "$EUID" -eq 0 ]]; then
    echo "ERROR: Refusing to run test suite as root (EUID=0)." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Running tests from $SCRIPT_DIR..."
echo "----------------"

errors=0
found_tests=0

for test_file in "$SCRIPT_DIR"/tests/test_*.sh; do
    if [[ -f "$test_file" ]]; then
        ((found_tests++))
        echo "Executing $(basename "$test_file")..."
        if ! bash "$test_file"; then
            ((errors++))
        fi
        echo "----------------"
    fi
done

if (( found_tests == 0 )); then
    echo "ERROR: No test_*.sh files found under $SCRIPT_DIR/tests." >&2
    exit 1
fi

if command -v bats >/dev/null 2>&1; then
    echo "Executing Bats tests..."
    if ! (cd "$SCRIPT_DIR/tests/bats" && bats .); then
        ((errors++))
    fi
    echo "----------------"
else
    if [[ "${REQUIRE_BATS:-0}" == "1" ]]; then
        echo "ERROR: Bats is required (REQUIRE_BATS=1) but not installed." >&2
        ((errors++))
    else
        echo "WARNING: Bats not installed; skipping tests/bats."
    fi
    echo "----------------"
fi

if (( errors == 0 )); then
    echo "All executed test suites passed!"
    exit 0
else
    echo "$errors test suite(s) failed."
    exit 1
fi
