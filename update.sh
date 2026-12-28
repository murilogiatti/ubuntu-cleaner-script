#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Updater for UCM – pulls updates as non-root user; never auto-runs root install
# ==============================================================================

if [[ "$EUID" -eq 0 ]]; then
    echo "Error: run update.sh as a normal user (not root), then review changes and run 'sudo ./install.sh'." >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Checking for updates..."
echo "Verificando por atualizações..."

if ! command -v git &>/dev/null; then
    echo "Error: git is required to update UCM." >&2
    exit 1
fi

if ! git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree &>/dev/null; then
    echo "Error: '$SCRIPT_DIR' is not a git repository. Please update manually." >&2
    exit 1
fi

git -C "$SCRIPT_DIR" pull --ff-only

if [[ -f "$SCRIPT_DIR/lib/common.sh" ]]; then
    new_ver="$(grep -m1 '^UCM_VERSION=' "$SCRIPT_DIR/lib/common.sh" | cut -d'"' -f2 || true)"
    echo "Current UCM version after update: ${new_ver:-unknown}"
fi

echo "Review the changes (e.g. 'git log -n 5') and run 'sudo ./install.sh' to apply."
echo "Revise as alterações (ex.: 'git log -n 5') e execute 'sudo ./install.sh' para instalar."
