#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Installer for UCM
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

require_root

install_ucm "${SCRIPT_DIR}/ucm.sh" "/"
