#!/usr/bin/env bats

setup() {
    [ "$EUID" -ne 0 ]
    export STUB_BIN="$BATS_TEST_TMPDIR/stub_bin"
    export STUB_LOG="$BATS_TEST_TMPDIR/apt_calls.log"
    export UCM_APT_SOURCES_DIR="$BATS_TEST_TMPDIR/sources.list.d"
    mkdir -p "$STUB_BIN" "$UCM_APT_SOURCES_DIR"
    : > "$STUB_LOG"

    touch "$UCM_APT_SOURCES_DIR/old.list.bak"
    touch "$UCM_APT_SOURCES_DIR/keep.sources"

    cat > "$STUB_BIN/apt-get" <<EOF
#!/usr/bin/env bash
echo "apt-get \$*" >> "$STUB_LOG"
if [[ "\${FAIL_APT_UPDATE:-0}" == "1" && "\$*" == *" update "* || "\${FAIL_APT_UPDATE:-0}" == "1" && "\$*" == *" update" ]]; then
    exit 1
fi
exit 0
EOF
    chmod +x "$STUB_BIN/apt-get"

    cat > "$STUB_BIN/dpkg" <<'EOF'
#!/usr/bin/env bash
echo "i386"
EOF
    chmod +x "$STUB_BIN/dpkg"
}

@test "apt_maintenance executes expected sequence in real mode (no purge by default)" {
    run bash -c 'PATH="$STUB_BIN:$PATH"; source ../../lib/common.sh; source ../../lib/apt_maint.sh; set_locale_messages; DRY_RUN=false; PURGE_RESIDUAL=false; apt_maintenance'
    [ "$status" -eq 0 ]
    grep -qx 'apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=2 update -q' "$STUB_LOG"
    grep -qx 'apt-get upgrade -yq' "$STUB_LOG"
    grep -qx 'apt-get autoremove -yq' "$STUB_LOG"
    grep -qx 'apt-get clean -q' "$STUB_LOG"
    run grep -q 'autoclean' "$STUB_LOG"
    [ "$status" -ne 0 ]
    run grep -q 'purge' "$STUB_LOG"
    [ "$status" -ne 0 ]
    [ -f "$UCM_APT_SOURCES_DIR/old.list.bak" ]
}

@test "apt_maintenance aborts upgrade when apt-get update fails" {
    run bash -c 'PATH="$STUB_BIN:$PATH"; FAIL_APT_UPDATE=1; export FAIL_APT_UPDATE; source ../../lib/common.sh; source ../../lib/apt_maint.sh; set_locale_messages; DRY_RUN=false; apt_maintenance'
    [ "$status" -eq 1 ]
    grep -qx 'apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=2 update -q' "$STUB_LOG"
    run grep -q 'upgrade' "$STUB_LOG"
    [ "$status" -ne 0 ]
}

@test "apt_maintenance purges residual configs and .bak files only inside UCM_APT_SOURCES_DIR when PURGE_RESIDUAL=true" {
    run bash -c 'PATH="$STUB_BIN:$PATH"; source ../../lib/common.sh; source ../../lib/apt_maint.sh; set_locale_messages; DRY_RUN=false; PURGE_RESIDUAL=true; apt_maintenance'
    [ "$status" -eq 0 ]
    grep -qx 'apt-get purge -yq ~c' "$STUB_LOG"
    [ ! -f "$UCM_APT_SOURCES_DIR/old.list.bak" ]
    [ -f "$UCM_APT_SOURCES_DIR/keep.sources" ]
}
