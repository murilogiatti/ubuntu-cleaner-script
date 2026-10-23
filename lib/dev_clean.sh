#!/usr/bin/env bash

# dev_clean.sh – Vectorized developer tools & AI agents cache cleanup
# (UV, Pip, Poetry, Ruff, Mypy, NPM/NPX, Yarn, Bun, PNPM, Rust/Cargo, Go, Gradle, Maven, IDEs, Codex, Docker)

clean_dev_cache() {
    local user_home="$1"
    local HOME="$user_home"
    export HOME
    declare -gA MSG 2>/dev/null || true

    local dev_msg="${MSG[dev_clean]:---- Cleaning Developer Caches ---}"
    local docker_msg="${MSG[docker_clean]:---- Cleaning Docker unused objects ---}"

    echo "$dev_msg"

    # 1. Native CLI cache clean commands (where applicable)
    if command -v uv &>/dev/null; then
        run_cmd uv cache clean &>/dev/null || true
    fi
    if command -v pip &>/dev/null; then
        run_cmd pip cache purge &>/dev/null || true
    fi
    if command -v npm &>/dev/null; then
        run_cmd npm cache clean --force &>/dev/null || true
    fi
    if command -v pnpm &>/dev/null; then
        run_cmd pnpm store prune &>/dev/null || true
    fi
    if command -v go &>/dev/null; then
        run_cmd go clean -cache &>/dev/null || true
    fi

    # 2. Vectorized (Data-Oriented) batch emptying of all volatile developer cache directories
    local dev_cache_dirs=(
        # Python (UV, Pip, Poetry, PDM, Ruff, Mypy, Pre-commit)
        "$user_home/.cache/uv"
        "$user_home/.cache/pip"
        "$user_home/.cache/pypoetry/cache"
        "$user_home/.cache/pypoetry/artifacts"
        "$user_home/.cache/pdm"
        "$user_home/.cache/ruff"
        "$user_home/.cache/mypy"
        "$user_home/.cache/pre-commit"
        # Node / JS / Electron
        "$user_home/.npm/_cacache"
        "$user_home/.npm/_npx"
        "$user_home/.cache/node-gyp"
        "$user_home/.cache/electron"
        "$user_home/.cache/yarn"
        "$user_home/.cache/pnpm"
        "$user_home/.bun/install/cache"
        # Rust / Cargo (compressed .crate archives + unpacked src cache)
        "$user_home/.cargo/registry/cache"
        "$user_home/.cargo/registry/src"
        "$user_home/.cargo/.package-cache"
        # Go
        "$user_home/.cache/go-build"
        # Java / Android (Gradle & Maven)
        "$user_home/.gradle/caches"
        "$user_home/.gradle/daemon"
        "$user_home/.m2/repository/.cache"
        # IDE & Agent Caches
        "$user_home/.cache/vscode-ripgrep"
        "$user_home/.cache/Codex"
        "$user_home/.cache/hydralauncher-updater"
        "$user_home/.codex/cache"
        "$user_home/.gemini/antigravity-cli/cache"
    )

    local app_dir sub_cache
    for app_dir in \
        "$user_home/.config/Code" \
        "$user_home/.config/VSCodium" \
        "$user_home/.config/Cursor" \
        "$user_home/.config/Codex" \
        "$user_home/.config/hydralauncher"; do
        for sub_cache in "Cache" "CachedData" "Code Cache" "GPUCache" "DawnWebGPUCache" "DawnGraphiteCache" "Crashpad/completed" "Crashpad/pending"; do
            dev_cache_dirs+=("$app_dir/$sub_cache")
        done
    done

    batch_empty_dirs "${dev_cache_dirs[@]}" || true

    # 3. Codex CLI & Agent Runtime Caches (interrupted installs and superseded releases)
    if [[ -d "$user_home/.cache/codex-runtimes" ]]; then
        run_cmd find "$user_home/.cache/codex-runtimes" -mindepth 1 -maxdepth 1 -type d -name "codex-runtime-install-*" -exec rm -rf -- {} +
    fi
    local codex_pkg_dir active_rel rel_path
    for codex_pkg_dir in "$user_home/.codex/packages/standalone" "$user_home/.codex/packages/app-server-daemon"; do
        if [[ -L "$codex_pkg_dir/current" && -d "$codex_pkg_dir/releases" ]]; then
            active_rel="$(basename "$(readlink -f "$codex_pkg_dir/current")")"
            if [[ -n "$active_rel" && -d "$codex_pkg_dir/releases/$active_rel" ]]; then
                for rel_path in "$codex_pkg_dir/releases"/*; do
                    if [[ -d "$rel_path" && "$(basename "$rel_path")" != "$active_rel" ]]; then
                        run_cmd rm -rf -- "$rel_path"
                    fi
                done
            fi
        fi
    done

    # 4. SQLite Log & Summary Database Vacuuming
    if command -v sqlite3 &>/dev/null; then
        local sqlite_db
        for sqlite_db in "$user_home/.codex/logs_2.sqlite" "$user_home/.gemini/antigravity-cli/conversation_summaries.db"; do
            if [[ -f "$sqlite_db" && -w "$sqlite_db" ]]; then
                run_cmd sqlite3 "$sqlite_db" "PRAGMA optimize; VACUUM;" 2>/dev/null || true
            fi
        done
    fi

    # 5. Broken symlinks in ~/.local/bin
    if [[ -d "$user_home/.local/bin" ]]; then
        run_cmd find "$user_home/.local/bin" -maxdepth 1 -xtype l -delete
    fi

    # 6. Docker Prune (if docker is active)
    if command -v docker &>/dev/null && docker info &>/dev/null; then
        echo "$docker_msg"
        run_cmd docker system prune -f
    fi
}
