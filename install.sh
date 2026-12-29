#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Installer for UCM
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --with-gui ) ]]; then
    echo "Usage: install.sh [--with-gui]" >&2
    exit 2
fi
require_root

install_ucm "${SCRIPT_DIR}/ucm.sh" "/" "${1:-}"
