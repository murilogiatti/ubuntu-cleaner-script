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

@test "Snap browser caches are confined to known common cache leaves; preview and data preserved" {
    local chrome="$TMP_SANDBOX/snap/chromium/common/.cache/chromium/Default"
    local brave="$TMP_SANDBOX/snap/brave/common/.cache/BraveSoftware/Brave-Browser/Profile 2"
    local firefox="$TMP_SANDBOX/snap/firefox/common/.cache/mozilla/firefox/test.default"
    local profile="$TMP_SANDBOX/snap/firefox/common/.mozilla/firefox/test.default"
    mkdir -p "$chrome/Cache" "$brave/Code Cache" "$firefox/cache2" "$profile" "$TMP_SANDBOX/outside"
    touch "$chrome/Cache/tmp" "$brave/Code Cache/tmp" "$firefox/cache2/tmp" "$profile/cookies.sqlite" "$profile/places.sqlite" "$chrome/History" "$brave/Preferences" "$TMP_SANDBOX/outside/keep"
    ln -s "$TMP_SANDBOX/outside" "$chrome/GPUCache"
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=true; clean_browser_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ -f "$chrome/Cache/tmp" ]
    [ -f "$brave/Code Cache/tmp" ]
    [ -f "$firefox/cache2/tmp" ]
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=false; clean_browser_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ ! -e "$chrome/Cache/tmp" ]
    [ ! -e "$brave/Code Cache/tmp" ]
    [ ! -e "$firefox/cache2/tmp" ]
    [ -f "$profile/cookies.sqlite" ] && [ -f "$profile/places.sqlite" ]
    [ -f "$chrome/History" ] && [ -f "$brave/Preferences" ]
    [ -L "$chrome/GPUCache" ] && [ -f "$TMP_SANDBOX/outside/keep" ]
}

@test "Snap browser cleanup skips running and uninspectable processes" {
    local cache="$TMP_SANDBOX/snap/firefox/common/.cache/mozilla/firefox/test.default/cache2"
    local chrome="$TMP_SANDBOX/snap/chromium/common/.cache/chromium/Default/Cache"
    local brave="$TMP_SANDBOX/snap/brave/common/.cache/BraveSoftware/Brave-Browser/Default/Cache"
    mkdir -p "$cache" "$chrome" "$brave"
    touch "$cache/keep" "$chrome/keep" "$brave/keep"
    for rc in 0 2; do
        printf '#!/usr/bin/env bash\nexit %s\n' "$rc" > "$STUB_BIN/pgrep"
        run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=false; clean_browser_cache '$TMP_SANDBOX'"
        [ "$status" -eq 0 ]
        [ -f "$cache/keep" ] && [ -f "$chrome/keep" ] && [ -f "$brave/keep" ]
    done
}

@test "Snap browser cache skips symlinked app, common and .cache ancestors even when target is inside home" {
    local snap="$TMP_SANDBOX/snap"
    local fixtures="$BATS_TEST_TMPDIR/linked-fixtures"
    local within="$TMP_SANDBOX/linked-inside"
    # Exercise all three intermediate ancestors, not just a symlinked cache leaf.
    mkdir -p "$snap" "$fixtures/chromium/common/.cache/chromium/Default/Cache" \
        "$snap/brave" "$within/brave-common/.cache/BraveSoftware/Brave-Browser/Default/Cache" \
        "$snap/firefox/common" "$fixtures/firefox-cache/mozilla/firefox/test.default/cache2"
    touch "$fixtures/chromium/common/.cache/chromium/Default/Cache/keep" \
        "$within/brave-common/.cache/BraveSoftware/Brave-Browser/Default/Cache/keep" \
        "$fixtures/firefox-cache/mozilla/firefox/test.default/cache2/keep"
    ln -s "$fixtures/chromium" "$snap/chromium"
    ln -s "$within/brave-common" "$snap/brave/common"
    ln -s "$fixtures/firefox-cache" "$snap/firefox/common/.cache"
    run bash -c "PATH='$STUB_BIN:/usr/bin:/bin'; source ../../lib/common.sh; source ../../lib/browser_cache.sh; DRY_RUN=false; clean_browser_cache '$TMP_SANDBOX'"
    [ "$status" -eq 0 ]
    [ -f "$fixtures/chromium/common/.cache/chromium/Default/Cache/keep" ]
    [ -f "$within/brave-common/.cache/BraveSoftware/Brave-Browser/Default/Cache/keep" ]
    [ -f "$fixtures/firefox-cache/mozilla/firefox/test.default/cache2/keep" ]
    [ -L "$snap/chromium" ] && [ -L "$snap/brave/common" ] && [ -L "$snap/firefox/common/.cache" ]
}
