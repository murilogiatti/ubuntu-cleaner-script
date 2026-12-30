#!/usr/bin/env bash

# dev_clean.sh – Process-aware developer tools, Electron IDEs/agents, Steam volatile
# caches, and opt-in container prune (Docker / Podman rootless).

_clean_electron_app() {
    local user_home="$1"
    local label="$2"
    local proc_pattern="$3"
    local config_dir="$4"
    shift 4
    local extra_cache_dirs=("$@")

    local targets=()
    local sub_cache
    if [[ -n "$config_dir" ]] && is_safe_dir_under "$user_home" "$config_dir"; then
        for sub_cache in \
            "Cache" \
            "CachedData" \
            "Code Cache" \
            "GPUCache" \
            "DawnWebGPUCache" \
            "DawnGraphiteCache" \
            "GPUPersistentCache/GPUCache" \
            "component_crx_cache" \
            "Crashpad/completed" \
            "Crashpad/pending"; do
            if is_safe_dir_under "$user_home" "$config_dir/$sub_cache"; then
                targets+=("$config_dir/$sub_cache")
            fi
        done
    fi

    local extra
    for extra in "${extra_cache_dirs[@]}"; do
        if [[ -n "$extra" ]] && is_safe_dir_under "$user_home" "$extra"; then
            targets+=("$extra")
        fi
    done

    if [[ ${#targets[@]} -eq 0 ]]; then
        return 0
    fi

    local proc_rc=0
    process_is_running "$proc_pattern" || proc_rc=$?
    if (( proc_rc == 0 )); then
        local est
        est="$(estimate_dirs_human "${targets[@]}")"
        if [[ -n "$est" ]]; then
            echo "Skipping $label cache cleanup (running; $est cached)."
        else
            echo "Skipping $label cache cleanup (application is currently running)."
        fi
        return 0
    elif (( proc_rc == 2 )); then
        echo "Skipping $label cache cleanup (process inspection unavailable)."
        return 0
    fi

    local rc=0
    batch_empty_dirs "${targets[@]}" || rc=$?
    (( rc != 1 ))
}

dev_idle() {
    local rc=0
    process_is_running "$1" || rc=$?
    if (( rc != 1 )); then
        echo "Skipping $2 (busy or process inspection unavailable)." >&2
        return 1
    fi
}

docker_local_prune() {
    local endpoint
    if [[ -n "${DOCKER_HOST:-}" && -n "${DOCKER_CONTEXT:-}" ]]; then
        echo "Skipping ambiguous Docker configuration." >&2
        return 1
    fi
    if [[ -n "${DOCKER_HOST:-}" ]]; then
        endpoint="$DOCKER_HOST"
    else
        endpoint=$(docker context inspect --format '{{.Endpoints.docker.Host}}') || return 1
    fi
    case "$endpoint" in
        unix:///var/run/docker.sock|unix:///run/docker.sock|unix:///run/user/"$EUID"/docker.sock) ;;
        *) echo "Skipping unverified Docker endpoint." >&2; return 1 ;;
    esac
    [[ -S "${endpoint#unix://}" && ! -L "${endpoint#unix://}" ]] || return 1
    local -a client=(env -u DOCKER_CONTEXT -u DOCKER_HOST docker --host "$endpoint")
    if [[ "${DRY_RUN:-false}" != true ]]; then
        timeout 20 "${client[@]}" info &>/dev/null || return 1
    fi
    run_cmd "${client[@]}" system prune -f
}

clean_dev_cache() {
    local user_home="$1"
    local HOME="$user_home"
    export HOME
    local UCM_CONFINEMENT_BASE="$user_home"
    export UCM_CONFINEMENT_BASE
    local failures=0
    declare -gA MSG 2>/dev/null || true

    local dev_msg="${MSG[dev_clean]:---- Cleaning Developer Caches ---}"
    local docker_msg="${MSG[docker_clean]:---- Cleaning Docker unused objects ---}"

    echo "$dev_msg"

    # 1. Native CLI cache clean commands (visible in DRY_RUN, quiet in real run)
    local -a dev_cache_dirs=()
    local python_idle=false node_idle=false go_idle=false
    if dev_idle '(uv|pip[0-9.]*|python[0-9.]*|poetry|pdm|ruff|mypy|pre-commit)($| )' Python; then
        python_idle=true
        dev_cache_dirs+=("$user_home"/.cache/{pip,pypoetry/cache,pypoetry/artifacts,pdm,ruff,mypy,pre-commit})
        if ! command -v uv &>/dev/null; then
            dev_cache_dirs+=("$user_home/.cache/uv")
        fi
    fi
    if dev_idle '(npm|node|pnpm|yarn|bun|npx)($| )' Node; then
        node_idle=true
        dev_cache_dirs+=("$user_home"/.npm/{_cacache,_npx} "$user_home"/.cache/{node-gyp,electron,yarn,pnpm} "$user_home/.bun/install/cache")
    fi
    if dev_idle '(go|gopls)($| )' Go; then
        go_idle=true
        dev_cache_dirs+=("$user_home/.cache/go-build")
    fi
    if dev_idle '(cargo|rustc|rust-analyzer)($| )' Rust; then
        dev_cache_dirs+=("$user_home"/.cargo/registry/{cache,src})
    fi
    if dev_idle '(gradle|gradlew|java|mvn|mvnw)($| )' JVM; then
        dev_cache_dirs+=("$user_home/.gradle/caches" "$user_home/.m2/repository/.cache")
    fi

    local tool enabled cache
    local -a args
    for tool in uv pip npm pnpm go; do
        command -v "$tool" &>/dev/null || continue
        case "$tool" in
            uv) cache="$HOME/.cache/uv"; enabled=$python_idle; args=(cache prune) ;;
            pip) cache="$HOME/.cache/pip"; enabled=$python_idle; args=(cache purge) ;;
            npm) cache="$HOME/.npm"; enabled=$node_idle; args=(cache clean --force) ;;
            pnpm)
                enabled=$node_idle
                cache="$HOME/.local/share/pnpm/store"
                [[ -d "$cache" ]] || cache="$HOME/.pnpm-store"
                is_safe_dir_under "$user_home" "$cache" || continue
                args=(store prune) ;;
            go) cache="$HOME/.cache/go-build"; enabled=$go_idle; args=(clean -cache) ;;
        esac
        [[ "$enabled" == true ]] || continue
        if ! /usr/bin/python3 -I -B "$UCM_LIB_BASE/confined.py" probe "$HOME" "$cache"; then
            echo "Skipping unsafe $tool cache." >&2
            continue
        fi
        if ! UV_CACHE_DIR="$cache" PIP_CACHE_DIR="$cache" npm_config_cache="$cache" GOCACHE="$cache" COREPACK_ENABLE_NETWORK=0 run_cmd_quiet "$tool" "${args[@]}"; then
            echo "Warning: $tool cache maintenance failed." >&2
            ((failures+=1))
        fi
    done

    local rc=0
    batch_empty_dirs "${dev_cache_dirs[@]}" || rc=$?
    if (( rc == 1 )); then
        ((failures++))
    fi

    # 3. Process-guarded Electron IDEs & AI Agent caches (both ~/.config and ~/.cache)
    _clean_electron_app "$user_home" "VS Code" "(^|/)code($| )|/usr/share/code/" \
        "$user_home/.config/Code" "$user_home/.cache/vscode-ripgrep" || ((failures++))
    _clean_electron_app "$user_home" "VSCodium" "(^|/)codium($| )|vscodium" \
        "$user_home/.config/VSCodium" || ((failures++))
    _clean_electron_app "$user_home" "Cursor" "(^|/)cursor($| )|Cursor\\.AppImage" \
        "$user_home/.config/Cursor" || ((failures++))
    _clean_electron_app "$user_home" "Codex" "(^|/)codex($| )|/Codex" \
        "$user_home/.config/Codex" "$user_home/.cache/Codex" "$user_home/.codex/cache" || ((failures++))
    _clean_electron_app "$user_home" "Antigravity" "antigravity|(^|/)agy($| )" \
        "$user_home/.config/Antigravity" "$user_home/.gemini/antigravity-cli/cache" || ((failures++))
    _clean_electron_app "$user_home" "Hydra Launcher" "hydralauncher" \
        "$user_home/.config/hydralauncher" "$user_home/.cache/hydralauncher-updater" || ((failures++))

    # 4. Steam volatile HTTP/browser caches only (strict allowlist; NEVER cookies/IndexedDB/shadercache)
    local steam_base="$user_home/.local/share/Steam"
    if is_safe_dir_under "$user_home" "$steam_base"; then
        local steam_targets=()
        local st_sub
        for st_sub in \
            "appcache/httpcache" \
            "config/htmlcache/Cache" \
            "config/htmlcache/Code Cache" \
            "config/htmlcache/GPUCache"; do
            if is_safe_dir_under "$user_home" "$steam_base/$st_sub"; then
                steam_targets+=("$steam_base/$st_sub")
            fi
        done
        if [[ ${#steam_targets[@]} -gt 0 ]]; then
            local st_rc=0
            process_is_running "(^|/)(steam|steamwebhelper)($| )" || st_rc=$?
            if (( st_rc == 0 )); then
                echo "Skipping Steam cache cleanup (Steam is currently running)."
            elif (( st_rc == 2 )); then
                echo "Skipping Steam cache cleanup (process inspection unavailable)."
            else
                rc=0
                batch_empty_dirs "${steam_targets[@]}" || rc=$?
                if (( rc == 1 )); then
                    ((failures++))
                fi
            fi
        fi
    fi

    # 5. Codex CLI & Agent Runtime Caches
    if is_safe_dir_under "$user_home" "$user_home/.cache/codex-runtimes"; then
        local stale_dir
        while IFS= read -r -d '' stale_dir; do
            if is_safe_dir_under "$user_home" "$stale_dir"; then
                confined_cleanup tree "$user_home" "$stale_dir" || ((failures++))
            fi
        done < <(find "$user_home/.cache/codex-runtimes" -xdev -mindepth 1 -maxdepth 1 -type d -name "codex-runtime-install-*" -mtime +1 -print0 2>/dev/null)
    fi

    # Prune superseded Codex releases only when codex is confirmed not running
    local codex_rc=0
    process_is_running "(^|/)codex($| )|/Codex" || codex_rc=$?
    if (( codex_rc == 1 )); then
        local codex_pkg_dir active_rel rel_path releases_root
        for codex_pkg_dir in "$user_home/.codex/packages/standalone" "$user_home/.codex/packages/app-server-daemon"; do
            releases_root="$codex_pkg_dir/releases"
            if [[ -L "$codex_pkg_dir/current" ]] && is_safe_dir_under "$user_home" "$releases_root"; then
                local resolved_current resolved_root rel_sub
                resolved_current="$(readlink -f "$codex_pkg_dir/current" 2>/dev/null || true)"
                resolved_root="$(readlink -f "$releases_root" 2>/dev/null || true)"
                if [[ -n "$resolved_current" && -n "$resolved_root" && "$resolved_current" == "$resolved_root"/* ]]; then
                    rel_sub="${resolved_current#"$resolved_root"/}"
                    active_rel="${rel_sub%%/*}"
                    if [[ -n "$active_rel" ]] && is_safe_dir_under "$releases_root" "$releases_root/$active_rel"; then
                        local old_releases=()
                        for rel_path in "$releases_root"/*; do
                            if is_safe_dir_under "$releases_root" "$rel_path" && [[ "$(basename "$rel_path")" != "$active_rel" ]]; then
                                old_releases+=("$rel_path")
                            fi
                        done
                        if (( ${#old_releases[@]} > 1 )); then
                            local sorted_old=()
                            mapfile -d '' -t sorted_old < <(printf '%s\0' "${old_releases[@]}" | sort -z -V)
                            local idx
                            for (( idx = 0; idx < ${#sorted_old[@]} - 1; idx++ )); do
                                confined_cleanup tree "$user_home" "${sorted_old[idx]}" || ((failures++))
                            done
                        fi
                    fi
                fi
            fi
        done
    fi

    # 6. SQLite Database Vacuuming (opt-in only, skips if agent is running or check unavailable)
    if [[ "${VACUUM_AGENT_DBS:-false}" == true ]] && command -v sqlite3 &>/dev/null; then
        local sqlite_db db_rc
        for sqlite_db in "$user_home/.codex/logs_2.sqlite" "$user_home/.gemini/antigravity-cli/conversation_summaries.db"; do
            if [[ -f "$sqlite_db" && ! -L "$sqlite_db" && -w "$sqlite_db" ]] && ! path_has_symlink_component "$sqlite_db" "$user_home"; then
                db_rc=0
                if [[ "$sqlite_db" == *"/.codex/"* ]]; then
                    process_is_running "(^|/)codex($| )|/Codex" || db_rc=$?
                    if (( db_rc != 1 )); then
                        echo "Skipping SQLite VACUUM for Codex (running or process check unavailable)."
                        continue
                    fi
                elif [[ "$sqlite_db" == *"/.gemini/"* ]]; then
                    process_is_running "antigravity|(^|/)agy($| )" || db_rc=$?
                    if (( db_rc != 1 )); then
                        echo "Skipping SQLite VACUUM for Antigravity (running or process check unavailable)."
                        continue
                    fi
                fi
                run_cmd sqlite3 "$sqlite_db" "PRAGMA busy_timeout=5000; PRAGMA optimize; VACUUM;" || ((failures++))
            fi
        done
    fi

    # 7. Broken symlinks in ~/.local/bin (opt-in only)
    if [[ "${CLEAN_BROKEN_LINKS:-false}" == true ]] && is_safe_dir_under "$user_home" "$user_home/.local/bin"; then
        confined_cleanup links "$user_home" "$user_home/.local/bin" || ((failures++))
    fi

    # 8. Docker Prune (strictly opt-in via --docker-prune)
    if [[ "${DOCKER_PRUNE:-false}" == true ]] && command -v docker &>/dev/null; then
        echo "$docker_msg"
        docker_local_prune || ((failures+=1))
    fi

    # 9. Podman Rootless Prune (strictly opt-in; NEVER -a, NEVER --volumes, local storage only)
    if [[ "${PODMAN_PRUNE:-false}" == true || "${PODMAN_PRUNE_CONTAINERS:-false}" == true ]] && command -v podman &>/dev/null; then
        if [[ -n "${CONTAINER_HOST:-}" || -n "${CONTAINER_CONNECTION:-}" ]]; then
            echo "Skipping Podman prune (remote container connection configured)."
        elif is_safe_dir_under "$user_home" "$user_home/.local/share/containers/storage"; then
            if [[ "${PODMAN_PRUNE:-false}" == true ]]; then
                echo "--- Pruning dangling Podman images ---"
                run_cmd podman image prune -f || ((failures++))
            fi
            if [[ "${PODMAN_PRUNE_CONTAINERS:-false}" == true ]]; then
                echo "--- Pruning stopped Podman containers (exited >7 days) ---"
                local now_ep cutoff_ep cid fin_ts fin_ep
                now_ep="$(date +%s)"
                cutoff_ep=$(( now_ep - (7 * 86400) ))
                while read -r cid; do
                    [[ -n "$cid" ]] || continue
                    fin_ts="$(podman inspect --format '{{.State.FinishedAt}}' "$cid" 2>/dev/null || true)"
                    [[ -n "$fin_ts" && "$fin_ts" != "0001-01-01"* ]] || continue
                    fin_ep="$(date -d "$fin_ts" +%s 2>/dev/null || true)"
                    if [[ "$fin_ep" =~ ^[0-9]+$ ]] && (( fin_ep <= cutoff_ep )); then
                        run_cmd podman rm -- "$cid" || ((failures++))
                    fi
                done < <(podman ps -aq --filter status=exited 2>/dev/null)
            fi
        fi
    fi

    (( failures == 0 ))
}
