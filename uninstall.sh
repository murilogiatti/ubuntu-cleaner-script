#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Uninstaller for UCM
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

require_root

uninstall_ucm "/"
