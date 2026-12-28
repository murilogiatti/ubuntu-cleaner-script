#!/usr/bin/env bats

setup() {
    unset DOCKER_HOST DOCKER_CONTEXT GOCACHE GOMODCACHE UV_CACHE_DIR PIP_CACHE_DIR NPM_CONFIG_CACHE PNPM_HOME
    export TMP_SANDBOX="$BATS_TEST_TMPDIR/home"
    export STUB_BIN="$BATS_TEST_TMPDIR/stub_bin"
    export STUB_LOG="$BATS_TEST_TMPDIR/stub_calls.log"
    mkdir -p "$STUB_BIN"
    : > "$STUB_LOG"

    for tool in uv pip npm pnpm go docker podman sqlite3; do
        cat > "$STUB_BIN/$tool" <<EOF
#!/usr/bin/env bash
echo "$tool \$*" >> "$STUB_LOG"
exit 0
EOF
        chmod +x "$STUB_BIN/$tool"
    done
    printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$STUB_BIN/pgrep"
    chmod +x "$STUB_BIN/pgrep"

    mkdir -p "$TMP_SANDBOX/.cache/google-chrome/Default/Cache"
    mkdir -p "$TMP_SANDBOX/.cache/google-chrome/Default/Code Cache"
    mkdir -p "$TMP_SANDBOX/.cache/uv"
    mkdir -p "$TMP_SANDBOX/.cache/mesa_shader_cache"
    mkdir -p "$TMP_SANDBOX/.cache/thumbnails"
    mkdir -p "$TMP_SANDBOX/.local/share/Trash/files" "$TMP_SANDBOX/.local/share/Trash/info"

    touch "$TMP_SANDBOX/.cache/google-chrome/Default/Cache/item1"
    touch "$TMP_SANDBOX/.cache/google-chrome/Default/Code Cache/item2"
    touch "$TMP_SANDBOX/.cache/uv/item3"
    touch "$TMP_SANDBOX/.cache/mesa_shader_cache/item4"
    touch "$TMP_SANDBOX/.cache/thumbnails/item5"
    touch "$TMP_SANDBOX/.local/share/Trash/files/item_recent"
    touch "$TMP_SANDBOX/.local/share/Trash/files/item_old"
    touch -d "180 days ago" "$TMP_SANDBOX/.local/share/Trash/files/item_recent"
    printf '[Trash Info]\nPath=/tmp/item_recent\nDeletionDate=%s\n' "$(date +%Y-%m-%dT%H:%M:%S)" > "$TMP_SANDBOX/.local/share/Trash/info/item_recent.trashinfo"
    printf '[Trash Info]\nPath=/tmp/item_old\nDeletionDate=%s\n' "$(date -d '10 days ago' +%Y-%m-%dT%H:%M:%S)" > "$TMP_SANDBOX/.local/share/Trash/info/item_old.trashinfo"
}

@test "clean_browser_cache cleans deep chromium cache" {
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=false; clean_browser_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ ! -f "$TMP_SANDBOX/.cache/google-chrome/Default/Cache/item1" ]
    [ ! -f "$TMP_SANDBOX/.cache/google-chrome/Default/Code Cache/item2" ]
}

@test "clean_dev_cache calls uv cache prune and skips docker/podman by default" {
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/dev_clean.sh; DRY_RUN=false; clean_dev_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    grep -qx 'uv cache prune' "$STUB_LOG"
    run grep -qE '^(docker|podman) ' "$STUB_LOG"
    [ "$status" -ne 0 ]
}

@test "clean_gpu_cache cleans mesa shader cache" {
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/gpu_cache.sh; DRY_RUN=false; clean_gpu_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ ! -f "$TMP_SANDBOX/.cache/mesa_shader_cache/item4" ]
}

@test "clean_thumbnail cleans thumbnails directory" {
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/thumbnail.sh; DRY_RUN=false; clean_thumbnail '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ ! -f "$TMP_SANDBOX/.cache/thumbnails/item5" ]
}

@test "clean_user_trash retains recently deleted items (even with old mtime) and removes old DeletionDate pairs" {
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/system_extra.sh; DRY_RUN=false; clean_user_trash '$TMP_SANDBOX' 7"
    [ "$status" -eq 0 ]
    [ ! -f "$TMP_SANDBOX/.local/share/Trash/files/item_old" ]
    [ ! -f "$TMP_SANDBOX/.local/share/Trash/info/item_old.trashinfo" ]
    [ -f "$TMP_SANDBOX/.local/share/Trash/files/item_recent" ]
    [ -f "$TMP_SANDBOX/.local/share/Trash/info/item_recent.trashinfo" ]
}

@test "clean_browser_cache NEVER removes history or cookies" {
    mkdir -p "$TMP_SANDBOX/.config/google-chrome/Default/Network"
    mkdir -p "$TMP_SANDBOX/.mozilla/firefox/test.default"
    touch "$TMP_SANDBOX/.config/google-chrome/Default/History"
    touch "$TMP_SANDBOX/.config/google-chrome/Default/Network/Cookies"
    touch "$TMP_SANDBOX/.mozilla/firefox/test.default/places.sqlite"
    touch "$TMP_SANDBOX/.mozilla/firefox/test.default/cookies.sqlite"

    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=false; clean_browser_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ -f "$TMP_SANDBOX/.config/google-chrome/Default/History" ]
    [ -f "$TMP_SANDBOX/.config/google-chrome/Default/Network/Cookies" ]
    [ -f "$TMP_SANDBOX/.mozilla/firefox/test.default/places.sqlite" ]
    [ -f "$TMP_SANDBOX/.mozilla/firefox/test.default/cookies.sqlite" ]
}
