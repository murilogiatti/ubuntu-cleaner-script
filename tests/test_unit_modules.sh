#!/usr/bin/env bash
# Comprehensive, fully isolated unit tests for all UCM modules (v1.9.0)

set -euo pipefail

if [[ "$EUID" -eq 0 ]]; then
    echo "ERROR: test_unit_modules.sh must NOT be executed as root." >&2
    exit 1
fi

# Strip potentially dangerous external cache/daemon environment variables
unset DOCKER_HOST DOCKER_CONTEXT CONTAINER_HOST CONTAINER_CONNECTION GOCACHE GOMODCACHE UV_CACHE_DIR PIP_CACHE_DIR NPM_CONFIG_CACHE PNPM_HOME

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TMP_ROOT="$(mktemp -d /tmp/ucm_unit_XXXXXX)"
trap 'rm -rf "$TMP_ROOT"' EXIT

STUB_BIN="$TMP_ROOT/stub_bin"
STUB_LOG="$TMP_ROOT/stub_calls.log"
mkdir -p "$STUB_BIN"
: > "$STUB_LOG"

# Create recording stubs for all external tools so NO real host CLI/daemon is ever touched
for tool in uv pip npm pnpm go docker sqlite3 apt-get journalctl git dpkg systemctl; do
    cat > "$STUB_BIN/$tool" <<EOF
#!/usr/bin/env bash
echo "$tool \$*" >> "$STUB_LOG"
exit 0
EOF
    chmod +x "$STUB_BIN/$tool"
done

# Stub podman: simulates one old exited container (10d ago) and one recently exited container (5m ago)
cat > "$STUB_BIN/podman" <<EOF
#!/usr/bin/env bash
echo "podman \$*" >> "$STUB_LOG"
if [[ "\$1" == "ps" ]]; then
    printf 'cid_old_stopped\ncid_recent_stopped\n'
    exit 0
elif [[ "\$1" == "inspect" ]]; then
    if [[ "\$*" == *"cid_old_stopped"* ]]; then
        date -d '10 days ago' -Iseconds
    else
        date -d '5 minutes ago' -Iseconds
    fi
    exit 0
fi
exit 0
EOF
chmod +x "$STUB_BIN/podman"

# Stub flatpak: supports `flatpak ps --columns=application` returning STUB_RUNNING_FLATPAK
cat > "$STUB_BIN/flatpak" <<EOF
#!/usr/bin/env bash
echo "flatpak \$*" >> "$STUB_LOG"
if [[ "\$1" == "ps" ]]; then
    if [[ "\${STUB_FLATPAK_PS_FAIL:-0}" == "1" ]]; then
        exit 1
    fi
    if [[ -n "\${STUB_RUNNING_FLATPAK:-}" ]]; then
        printf '%s\n' "\$STUB_RUNNING_FLATPAK"
    fi
    exit 0
fi
exit 0
EOF
chmod +x "$STUB_BIN/flatpak"

# Stub snap: returns realistic `snap list --all` output when requested
cat > "$STUB_BIN/snap" <<EOF
#!/usr/bin/env bash
echo "snap \$*" >> "$STUB_LOG"
if [[ "\$1" == "list" && "\$2" == "--all" ]]; then
    cat <<'SNAP_OUT'
Name       Version  Rev   Tracking       Publisher  Notes
firefox    130.0    4001  latest/stable  mozilla    disabled
firefox    131.0    4002  latest/stable  mozilla    disabled
firefox    132.0    4003  latest/stable  mozilla    -
disabledpk 1.0      100   latest/stable  someone    disabled
disabledpk 1.1      101   latest/stable  someone    disabled
SNAP_OUT
    exit 0
fi
exit 0
EOF
chmod +x "$STUB_BIN/snap"

# Stub pgrep: configurable exit code (STUB_PGREP_EXIT) or pattern match (STUB_RUNNING_PATTERN)
cat > "$STUB_BIN/pgrep" <<'EOF'
#!/usr/bin/env bash
if [[ -n "${STUB_PGREP_EXIT:-}" ]]; then
    exit "$STUB_PGREP_EXIT"
fi
if [[ -n "${STUB_RUNNING_PATTERN:-}" && "$*" == *"$STUB_RUNNING_PATTERN"* ]]; then
    exit 0
fi
exit 1
EOF
chmod +x "$STUB_BIN/pgrep"

# Put stub bin first in PATH
export PATH="$STUB_BIN:/usr/bin:/bin"

# Source modules
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/apt_maint.sh"
source "$SCRIPT_DIR/lib/snap_clean.sh"
source "$SCRIPT_DIR/lib/log_vacuum.sh"
source "$SCRIPT_DIR/lib/run_as_user.sh"
source "$SCRIPT_DIR/lib/browser_cache.sh"
source "$SCRIPT_DIR/lib/thumbnail.sh"
source "$SCRIPT_DIR/lib/dev_clean.sh"
source "$SCRIPT_DIR/lib/gpu_cache.sh"
source "$SCRIPT_DIR/lib/system_extra.sh"
source "$SCRIPT_DIR/lib/diagnostics.sh"

echo "=== Running UCM Comprehensive Isolated Unit Tests (v1.9.0) ==="

# Test 1: require_root blocks non-root naturally
echo "Test 1: require_root behavior..."
if bash -c "source '$SCRIPT_DIR/lib/common.sh'; require_root" >/dev/null 2>&1; then
    echo "FAIL: require_root did not exit on non-root"
    exit 1
fi
echo "PASS: require_root blocks non-root"

# Test 2: process_is_running exit code contract (0=running, 1=not running, 2=error/unavailable)
echo "Test 2: process_is_running contract..."
rc=0; STUB_PGREP_EXIT=0 process_is_running "foo" || rc=$?; [[ "$rc" -eq 0 ]]
rc=0; STUB_PGREP_EXIT=1 process_is_running "foo" || rc=$?; [[ "$rc" -eq 1 ]]
rc=0; STUB_PGREP_EXIT=2 process_is_running "foo" || rc=$?; [[ "$rc" -eq 2 ]]
rc=0; UCM_DRYRUN_UID_MISMATCH=true process_is_running "foo" || rc=$?; [[ "$rc" -eq 2 ]]
echo "PASS: process_is_running distinguishes running (0), absent (1), unavailable (2)"

# Test 3: Locale messages & signed delta formatter
echo "Test 3: Locale messages and delta formatting..."
LANG=pt_BR.UTF-8 bash -c "source '$SCRIPT_DIR/lib/common.sh'; set_locale_messages; [[ \${MSG[start]} == 'Iniciando manutenção do sistema' ]]"
LANG=en_US.UTF-8 bash -c "source '$SCRIPT_DIR/lib/common.sh'; set_locale_messages; [[ \${MSG[start]} == 'Starting system maintenance' ]]"
[[ "$(format_signed_delta_kb 1000 2024)" == "+1.0 MiB" ]]
[[ "$(format_signed_delta_kb 2024 1000)" == "-1.0 MiB" ]]
[[ "$(format_signed_delta_kb "" 1000)" == "N/A" ]]
echo "PASS: Bilingual translations and signed delta formatting verified"

# Test 4: Isolated sandbox cleanup (Chromium allowlist, Electron guards, Steam, Flatpak, Podman, pnpm, Trash)
echo "Test 4: Isolated Browser, Electron, Steam, Flatpak, Podman, pnpm, GPU, Trash checks..."
TMP_USER_HOME="$TMP_ROOT/user_home"
mkdir -p \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Cache" \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Code Cache" \
    "$TMP_USER_HOME/.cache/google-chrome/Profile 1/GPUCache" \
    "$TMP_USER_HOME/.cache/google-chrome/CustomDir/Cache" \
    "$TMP_USER_HOME/.config/google-chrome/ShaderCache" \
    "$TMP_USER_HOME/.config/google-chrome/GPUPersistentCache/GPUCache" \
    "$TMP_USER_HOME/.config/google-chrome/component_crx_cache" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/ScriptCache" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/CacheStorage" \
    "$TMP_USER_HOME/.cache/mozilla/firefox/test.default/cache2" \
    "$TMP_USER_HOME/.cache/pip" \
    "$TMP_USER_HOME/.cache/ruff" \
    "$TMP_USER_HOME/.npm/_cacache" \
    "$TMP_USER_HOME/.npm/_npx" \
    "$TMP_USER_HOME/.gradle/caches" \
    "$TMP_USER_HOME/.cargo/registry/cache" \
    "$TMP_USER_HOME/.cargo/registry/src" \
    "$TMP_USER_HOME/.cache/go-build" \
    "$TMP_USER_HOME/.config/Code/Cache" \
    "$TMP_USER_HOME/.config/Codex/Code Cache" \
    "$TMP_USER_HOME/.config/Codex/component_crx_cache" \
    "$TMP_USER_HOME/.config/Antigravity/Cache" \
    "$TMP_USER_HOME/.config/Antigravity/GPUPersistentCache/GPUCache" \
    "$TMP_USER_HOME/.gemini/antigravity-cli/cache" \
    "$TMP_USER_HOME/.local/share/Steam/appcache/httpcache" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Cache" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Network" \
    "$TMP_USER_HOME/.local/share/Steam/steamapps/shadercache/123" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-primary-runtime" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-recent" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-stale" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.159.0" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.160.0" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.162.1/bin" \
    "$TMP_USER_HOME/.local/bin" \
    "$TMP_USER_HOME/.cache/mesa_shader_cache" \
    "$TMP_USER_HOME/.cache/AppImage-Cache/mesa_shader_cache" \
    "$TMP_USER_HOME/.cache/radv_builtin_shaders" \
    "$TMP_USER_HOME/.nv/GLCache" \
    "$TMP_USER_HOME/.var/app/com.example.Idle/cache" \
    "$TMP_USER_HOME/.var/app/com.example.Running/cache" \
    "$TMP_USER_HOME/.local/share/containers/storage" \
    "$TMP_USER_HOME/.cache/thumbnails" \
    "$TMP_USER_HOME/.local/share/Trash/files" \
    "$TMP_USER_HOME/.local/share/Trash/info" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Network" \
    "$TMP_USER_HOME/.mozilla/firefox/test.default"

ln -s "$TMP_USER_HOME/.codex/packages/standalone/releases/0.162.1/bin" "$TMP_USER_HOME/.codex/packages/standalone/current"
ln -s "/non_existent_target_ucm_test_12345" "$TMP_USER_HOME/.local/bin/broken_link"
ln -s "$TMP_USER_HOME/.codex/packages/standalone/current" "$TMP_USER_HOME/.local/bin/valid_link"

touch \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Cache/data_0" \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Code Cache/wasm_0" \
    "$TMP_USER_HOME/.cache/google-chrome/Profile 1/GPUCache/data_1" \
    "$TMP_USER_HOME/.cache/google-chrome/CustomDir/Cache/keep_unknown_dir" \
    "$TMP_USER_HOME/.config/google-chrome/ShaderCache/shader_bin" \
    "$TMP_USER_HOME/.config/google-chrome/GPUPersistentCache/GPUCache/gpu_persist" \
    "$TMP_USER_HOME/.config/google-chrome/component_crx_cache/crx_0" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/ScriptCache/sw_script" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/CacheStorage/offline_app" \
    "$TMP_USER_HOME/.cache/mozilla/firefox/test.default/cache2/ff_entry" \
    "$TMP_USER_HOME/.cache/pip/pip_test" \
    "$TMP_USER_HOME/.cache/ruff/ruff_test" \
    "$TMP_USER_HOME/.npm/_cacache/npm_entry" \
    "$TMP_USER_HOME/.npm/_npx/npx_entry" \
    "$TMP_USER_HOME/.gradle/caches/gradle_entry" \
    "$TMP_USER_HOME/.cargo/registry/cache/crate_0" \
    "$TMP_USER_HOME/.cargo/registry/src/crate_src_0" \
    "$TMP_USER_HOME/.cache/go-build/go_0" \
    "$TMP_USER_HOME/.config/Code/Cache/vscode_entry" \
    "$TMP_USER_HOME/.config/Codex/Code Cache/codex_wasm" \
    "$TMP_USER_HOME/.config/Codex/component_crx_cache/codex_crx" \
    "$TMP_USER_HOME/.config/Antigravity/Cache/agy_cache" \
    "$TMP_USER_HOME/.config/Antigravity/GPUPersistentCache/GPUCache/agy_gpu" \
    "$TMP_USER_HOME/.gemini/antigravity-cli/cache/agy_cli_cache" \
    "$TMP_USER_HOME/.local/share/Steam/appcache/httpcache/st_http" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Cache/st_cache" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Network/Cookies" \
    "$TMP_USER_HOME/.local/share/Steam/steamapps/shadercache/123/shader_keep" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-primary-runtime/keep_me" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-recent/keep_recent" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-stale/del_stale" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.159.0/oldest_bin" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.160.0/rollback_bin" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.162.1/bin/active_bin" \
    "$TMP_USER_HOME/.codex/logs_2.sqlite" \
    "$TMP_USER_HOME/.gemini/antigravity-cli/conversation_summaries.db" \
    "$TMP_USER_HOME/.cache/mesa_shader_cache/shader_0" \
    "$TMP_USER_HOME/.cache/AppImage-Cache/mesa_shader_cache/appimg_shader" \
    "$TMP_USER_HOME/.cache/radv_builtin_shaders/radv_0" \
    "$TMP_USER_HOME/.nv/GLCache/nv_0" \
    "$TMP_USER_HOME/.var/app/com.example.Idle/cache/idle_entry" \
    "$TMP_USER_HOME/.var/app/com.example.Running/cache/running_entry" \
    "$TMP_USER_HOME/.cache/thumbnails/thumb_0" \
    "$TMP_USER_HOME/.local/share/Trash/files/old_mtime_recent_delete" \
    "$TMP_USER_HOME/.local/share/Trash/files/old_deleted_item" \
    "$TMP_USER_HOME/.local/share/Trash/files/.hidden_old_item" \
    "$TMP_USER_HOME/.local/share/Trash/files/no_metadata_item" \
    "$TMP_USER_HOME/.config/google-chrome/Default/History" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Network/Cookies" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Bookmarks" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Login Data" \
    "$TMP_USER_HOME/.mozilla/firefox/test.default/places.sqlite" \
    "$TMP_USER_HOME/.mozilla/firefox/test.default/cookies.sqlite"

touch -d "180 days ago" "$TMP_USER_HOME/.local/share/Trash/files/old_mtime_recent_delete"
printf '[Trash Info]\nPath=/tmp/old_mtime_recent_delete\nDeletionDate=%s\n' "$(date +%Y-%m-%dT%H:%M:%S)" \
    > "$TMP_USER_HOME/.local/share/Trash/info/old_mtime_recent_delete.trashinfo"
printf '[Trash Info]\nPath=/tmp/old_deleted_item\nDeletionDate=%s\n' "$(date -d '10 days ago' +%Y-%m-%dT%H:%M:%S)" \
    > "$TMP_USER_HOME/.local/share/Trash/info/old_deleted_item.trashinfo"
printf '[Trash Info]\nPath=/tmp/.hidden_old_item\nDeletionDate=%s\n' "$(date -d '10 days ago' +%Y-%m-%dT%H:%M:%S)" \
    > "$TMP_USER_HOME/.local/share/Trash/info/.hidden_old_item.trashinfo"
touch -d "3 days ago" "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-stale"

# Simulate Antigravity running (must be skipped!) and Flatpak com.example.Running active
DRY_RUN=false
DOCKER_PRUNE=false
PODMAN_PRUNE=false
PODMAN_PRUNE_CONTAINERS=false
VACUUM_AGENT_DBS=false
CLEAN_BROKEN_LINKS=false
STUB_RUNNING_PATTERN="antigravity"
STUB_RUNNING_FLATPAK="com.example.Running"
export STUB_RUNNING_PATTERN STUB_RUNNING_FLATPAK

clean_browser_cache "$TMP_USER_HOME" >/dev/null
clean_dev_cache "$TMP_USER_HOME" >/dev/null
clean_gpu_cache "$TMP_USER_HOME" >/dev/null
clean_flatpak_user_cache "$TMP_USER_HOME" >/dev/null
clean_thumbnail "$TMP_USER_HOME" >/dev/null
clean_user_trash "$TMP_USER_HOME" 7 >/dev/null
unset STUB_RUNNING_PATTERN STUB_RUNNING_FLATPAK

# Verify volatile targets were removed
for target in \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Cache/data_0" \
    "$TMP_USER_HOME/.cache/google-chrome/Default/Code Cache/wasm_0" \
    "$TMP_USER_HOME/.cache/google-chrome/Profile 1/GPUCache/data_1" \
    "$TMP_USER_HOME/.config/google-chrome/ShaderCache/shader_bin" \
    "$TMP_USER_HOME/.config/google-chrome/GPUPersistentCache/GPUCache/gpu_persist" \
    "$TMP_USER_HOME/.config/google-chrome/component_crx_cache/crx_0" \
    "$TMP_USER_HOME/.cache/mozilla/firefox/test.default/cache2/ff_entry" \
    "$TMP_USER_HOME/.config/Code/Cache/vscode_entry" \
    "$TMP_USER_HOME/.config/Codex/Code Cache/codex_wasm" \
    "$TMP_USER_HOME/.config/Codex/component_crx_cache/codex_crx" \
    "$TMP_USER_HOME/.local/share/Steam/appcache/httpcache/st_http" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Cache/st_cache" \
    "$TMP_USER_HOME/.cache/codex-runtimes/codex-runtime-install-stale" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.159.0" \
    "$TMP_USER_HOME/.cache/mesa_shader_cache/shader_0" \
    "$TMP_USER_HOME/.cache/AppImage-Cache/mesa_shader_cache/appimg_shader" \
    "$TMP_USER_HOME/.var/app/com.example.Idle/cache/idle_entry" \
    "$TMP_USER_HOME/.cache/thumbnails/thumb_0" \
    "$TMP_USER_HOME/.local/share/Trash/files/old_deleted_item" \
    "$TMP_USER_HOME/.local/share/Trash/files/.hidden_old_item"; do
    if [[ -e "$target" || -L "$target" ]]; then
        echo "FAIL: Expected volatile target $target to be deleted, but it still exists!"
        exit 1
    fi
done

# Verify protected data, running Antigravity/Flatpak, unknown Chrome dir, Steam cookies/shadercache, Service Worker
for protected in \
    "$TMP_USER_HOME/.config/google-chrome/Default/History" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Network/Cookies" \
    "$TMP_USER_HOME/.cache/google-chrome/CustomDir/Cache/keep_unknown_dir" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/ScriptCache/sw_script" \
    "$TMP_USER_HOME/.config/google-chrome/Default/Service Worker/CacheStorage/offline_app" \
    "$TMP_USER_HOME/.config/Antigravity/Cache/agy_cache" \
    "$TMP_USER_HOME/.config/Antigravity/GPUPersistentCache/GPUCache/agy_gpu" \
    "$TMP_USER_HOME/.gemini/antigravity-cli/cache/agy_cli_cache" \
    "$TMP_USER_HOME/.local/share/Steam/config/htmlcache/Network/Cookies" \
    "$TMP_USER_HOME/.local/share/Steam/steamapps/shadercache/123/shader_keep" \
    "$TMP_USER_HOME/.var/app/com.example.Running/cache/running_entry" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.160.0/rollback_bin" \
    "$TMP_USER_HOME/.codex/packages/standalone/releases/0.162.1/bin/active_bin" \
    "$TMP_USER_HOME/.local/share/Trash/files/old_mtime_recent_delete" \
    "$TMP_USER_HOME/.local/share/Trash/files/no_metadata_item"; do
    if [[ ! -f "$protected" ]]; then
        echo "SECURITY FAIL: Protected file $protected was deleted!"
        exit 1
    fi
done

# pnpm must NOT have been called (no store dir exists); docker/podman/sqlite3 must NOT be called by default
if grep -qE '^(pnpm|docker|podman|sqlite3) ' "$STUB_LOG"; then
    echo "FAIL: pnpm (without store) or opt-in tool (docker/podman/sqlite3) was called!"
    cat "$STUB_LOG"
    exit 1
fi
# uv must use `uv cache prune`
grep -qx 'uv cache prune' "$STUB_LOG"

# Verify Podman opt-in (dangling images only; container prune checks FinishedAt > 7d, NEVER -a/--volumes)
: > "$STUB_LOG"
PODMAN_PRUNE=true PODMAN_PRUNE_CONTAINERS=true clean_dev_cache "$TMP_USER_HOME" >/dev/null
grep -qx 'podman image prune -f' "$STUB_LOG"
grep -qx 'podman rm -- cid_old_stopped' "$STUB_LOG"
if grep -q 'cid_recent_stopped' "$STUB_LOG" && grep -q 'podman rm -- cid_recent_stopped' "$STUB_LOG"; then
    echo "FAIL: Podman removed a recently exited container!"
    exit 1
fi
if grep -qE '^podman (image|system|container) prune.*( -a( |$)|--all|--volumes)' "$STUB_LOG"; then
    echo "FAIL: Podman invoked destructive -a/--volumes flag!"
    exit 1
fi
echo "PASS: Isolated cleanups, Electron/Flatpak guards, Steam allowlist, pnpm, and Podman opt-in verified"

# Test 5: Snap rollback preservation (keeps 1 rollback revision per active snap, skips disabled-only snaps)
echo "Test 5: Snap revision rollback preservation..."
: > "$STUB_LOG"
snap_maintenance >/dev/null
grep -qx 'snap refresh' "$STUB_LOG"
grep -qx 'snap remove firefox --revision=4001' "$STUB_LOG"
if grep -q 'revision=4002' "$STUB_LOG"; then
    echo "FAIL: Snap removed rollback revision 4002!"
    exit 1
fi
if grep -q 'disabledpk' "$STUB_LOG"; then
    echo "FAIL: Snap removed revisions of a disabled-only package!"
    exit 1
fi
if grep -q 'refresh.retain' "$STUB_LOG"; then
    echo "FAIL: Snap modified admin refresh.retain policy!"
    exit 1
fi
echo "PASS: Snap preserves rollback revision and admin refresh.retain policy"

# Test 6: Security, negative CLI, FIFO deadlock regression, and dry-run report with per-stage delta
echo "Test 6: Security, negative CLI, early-exit FIFO, and diagnostics/report checks..."
for bad_args in "-u root" "-u 0" "--all-users -u $(id -un)" "--trash-max-age 08" "--trash-max-age 99999999999999999999"; do
    # shellcheck disable=SC2086
    if bash "$SCRIPT_DIR/ucm.sh" --dry-run $bad_args >/dev/null 2>&1; then
        echo "FAIL: ucm.sh accepted invalid arguments: $bad_args"
        exit 1
    fi
done

EARLY_EXIT_LOG="$TMP_ROOT/early_exit.log"
rc=0
timeout 5 bash "$SCRIPT_DIR/ucm.sh" --dry-run --log "$EARLY_EXIT_LOG" -u nonexistent_ucm_user_99999 >/dev/null 2>&1 || rc=$?
[[ "$rc" -eq 1 ]]

TEST_REPORT="$TMP_ROOT/test_report.md"
TEST_LOG="$TMP_ROOT/test_log.log"
bash "$SCRIPT_DIR/ucm.sh" --dry-run --skip-user -y --log "$TEST_LOG" --report "$TEST_REPORT" >/dev/null
[[ -s "$TEST_REPORT" ]]
grep -q "Per-Stage Free Space Delta" "$TEST_REPORT"
grep -q "System Health Diagnostics" "$TEST_REPORT"
echo "PASS: Security, no-deadlock, diagnostics, and per-stage report verified"

# Test 7: Isolated Install / Uninstall Lifecycle + Strict Marker Guard
echo "Test 7: Full Install / Uninstall Lifecycle + strict marker guard..."
MOCK_ROOT="$TMP_ROOT/mock_root"
mkdir -p "$MOCK_ROOT"

install_ucm "$SCRIPT_DIR/ucm.sh" "$MOCK_ROOT" >/dev/null
[[ -x "$MOCK_ROOT/usr/local/sbin/ucm.sh" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/.ucm-installed" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/lib/diagnostics.sh" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/lib/maintenance_bridge.py" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/prune/catalog.json" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/prune/planner.py" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/prune/transaction.py" ]]
[[ -x "$MOCK_ROOT/usr/local/lib/ucm/prune/helper.sh" ]]
[[ "$(stat -c %a "$MOCK_ROOT/usr/local/lib/ucm/prune/helper.sh")" == 755 ]]
[[ "$(stat -c %a "$MOCK_ROOT/usr/local/lib/ucm/prune/transaction.py")" == 644 ]]
[[ "$(stat -c %a "$MOCK_ROOT/var/lib/ucm/prune/runs")" == 700 ]]
[[ "$(stat -c %a "$MOCK_ROOT/var/lib/ucm/prune/used-authorizations")" == 700 ]]
[[ ! -e "$MOCK_ROOT/var/lib/ucm/prune/plan-hmac.key" ]]
[[ -f "$MOCK_ROOT/usr/share/polkit-1/actions/org.giatti.ucm.prune.policy" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/lib/gpu_health.sh" ]]
# Validate the installed artifact without accessing the system or using root.
python3 -I -B "$MOCK_ROOT/usr/local/lib/ucm/prune/planner.py" --validate-catalog >/dev/null
# The real wrapper uses an absolute production path. Redirect only that path
# in a temporary copy so the isolated installed layout is actually exercised.
grep -Fx 'exec /usr/local/lib/ucm/ucm.sh "$@"' "$MOCK_ROOT/usr/local/sbin/ucm.sh" >/dev/null
sed "s|/usr/local/lib/ucm/ucm.sh|$MOCK_ROOT/usr/local/lib/ucm/ucm.sh|" "$MOCK_ROOT/usr/local/sbin/ucm.sh" > "$TMP_ROOT/installed-wrapper"
bash "$TMP_ROOT/installed-wrapper" --json-audit > "$TMP_ROOT/installed-audit.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["mode"]=="read_only" and d["execution_supported"] is False' "$TMP_ROOT/installed-audit.json"
echo "PASS: Installed wrapper (isolated prefix) resolves planner and emits valid read-only JSON"
[[ -x "$MOCK_ROOT/usr/local/lib/ucm/lib/user_maint.sh" ]]

[[ ! -e "$MOCK_ROOT/usr/local/bin/ucm-gui" ]]
[[ ! -e "$MOCK_ROOT/usr/share/applications/org.giatti.UCM.desktop" ]]
install_ucm "$SCRIPT_DIR/ucm.sh" "$MOCK_ROOT" --with-gui >/dev/null
[[ -x "$MOCK_ROOT/usr/local/bin/ucm-gui" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/gui/app.py" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/gui/controller.py" ]]
[[ -f "$MOCK_ROOT/usr/local/lib/ucm/gui/maintenance.py" ]]
grep -Fx "Exec=/usr/local/bin/ucm-gui" "$MOCK_ROOT/usr/share/applications/org.giatti.UCM.desktop"
install_ucm "$SCRIPT_DIR/ucm.sh" "$MOCK_ROOT" >/dev/null
[[ -x "$MOCK_ROOT/usr/local/bin/ucm-gui" ]]
uninstall_ucm "$MOCK_ROOT" >/dev/null
[[ ! -e "$MOCK_ROOT/usr/local/bin/ucm-gui" ]]
[[ ! -e "$MOCK_ROOT/usr/share/applications/org.giatti.UCM.desktop" ]]
[[ ! -e "$MOCK_ROOT/usr/share/polkit-1/actions/org.giatti.ucm.prune.policy" ]]
[[ ! -e "$MOCK_ROOT/usr/local/sbin/ucm.sh" ]]
[[ ! -e "$MOCK_ROOT/usr/local/lib/ucm" ]]

mkdir -p "$MOCK_ROOT/usr/local/lib/ucm" "$MOCK_ROOT/usr/local/sbin"
touch "$MOCK_ROOT/usr/local/lib/ucm/ucm.sh" "$MOCK_ROOT/usr/local/sbin/ucm.sh"
if uninstall_ucm "$MOCK_ROOT" >/dev/null 2>&1; then
    echo "FAIL: uninstall_ucm proceeded without .ucm-installed marker"
    exit 1
fi
[[ -f "$MOCK_ROOT/usr/local/sbin/ucm.sh" ]]
echo "PASS: Install, Uninstall, and pre-flight marker guard verified"

# Test 8: batch_empty_dirs return codes (2=missing, 1=real error)
echo "Test 8: batch_empty_dirs return codes..."
rc=0
batch_empty_dirs "$TMP_ROOT/does_not_exist_123" || rc=$?
[[ "$rc" -eq 2 ]]

RO_DIR="$TMP_ROOT/ro_parent/target"
mkdir -p "$RO_DIR"
touch "$RO_DIR/locked_file"
chmod 500 "$RO_DIR"
rc=0
UCM_CONFINEMENT_BASE="$TMP_ROOT" batch_empty_dirs "$RO_DIR" >/dev/null 2>&1 || rc=$?
chmod 700 "$RO_DIR"
[[ "$rc" -eq 1 ]]
echo "PASS: batch_empty_dirs distinguishes empty/missing (2) from real error (1)"

echo "=== All Comprehensive Isolated Unit Tests Passed Successfully! ==="
exit 0
