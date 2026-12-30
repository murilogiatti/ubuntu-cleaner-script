#!/usr/bin/env bats
setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}
@test "GUI dependency detection skips apt entirely when installed" {
    run bash -c 'source "$1/lib/common.sh"; gui_missing_dependencies(){ :; }; gui_confirm_dependencies(){ exit 88; }; gui_install_dependencies(){ exit 89; }; gui_import_ready(){ :; }; ensure_gui_dependencies' _ "$ROOT"
    [ "$status" -eq 0 ]
}
@test "GUI missing dependencies never install without explicit approval" {
    run bash -c 'source "$1/lib/common.sh"; gui_missing_dependencies(){ printf "%s\n" gir1.2-adw-1; }; gui_confirm_dependencies(){ return 1; }; gui_install_dependencies(){ exit 89; }; ensure_gui_dependencies' _ "$ROOT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"no packages installed"* ]]
}
@test "GUI dependency installation requests only missing names and verifies afterward" {
    run bash -c 'source "$1/lib/common.sh"; marker="$2/installed"; gui_missing_dependencies(){ [[ -f "$marker" ]] || printf "%s\n" python3-gi gir1.2-adw-1; }; gui_confirm_dependencies(){ :; }; gui_install_dependencies(){ [[ "$*" == "python3-gi gir1.2-adw-1" ]] || exit 90; touch "$marker"; }; gui_import_ready(){ :; }; ensure_gui_dependencies' _ "$ROOT" "$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]
    [ -f "$BATS_TEST_TMPDIR/installed" ]
}
@test "GUI clone launcher is executable and resolves checkout; installed path is fixed" {
    [ -x "$ROOT/gui/ucm-gui" ]
    run "$ROOT/gui/ucm-gui" --check-launcher
    [ "$status" -eq 0 ]
    [ "$output" = "$ROOT/gui/app.py" ]
    run bash -c 'source "$1/gui/ucm-gui"; gui_launch_target /usr/local/bin/ucm-gui' _ "$ROOT"
    [ "$status" -eq 0 ]
    [ "$output" = /usr/local/lib/ucm/gui/app.py ]
}
