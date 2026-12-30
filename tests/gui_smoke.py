"""Render the actual five GTK pages with synthetic fixtures, never invoke pkexec."""
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "gui"))
from gui_controller_test import Controller, MockBackend, CATALOG, fixture_audit, fixture_record
from app import Adw, Gio, GLib, Gtk, Window, Application, localized
from maintenance import MaintenanceController
from maintenance_test import MockMaintenance

backend = MockBackend()
backend.installed = False
controller = Controller(backend, CATALOG)
controller.accept_audit(fixture_audit())
controller.cache_consent(True)
controller.simulate()
class SmokeApplication(Application):
    # Reuse the production application and startup. Only replace activation to
    # inject the fixture window instead of accessing a real system.
    def do_activate(self):
        activate(self)


app = SmokeApplication()
app.set_flags(Gio.ApplicationFlags.NON_UNIQUE)
expected_dark = os.environ.get("UCM_EXPECT_DARK")

screens = Path(sys.argv[1]) if len(sys.argv) == 2 else None
if screens:
    screens.mkdir(parents=True, exist_ok=True)
maintenance_backend = MockMaintenance()
fixture_last = {"type": "result", "exit_code": 0, "finished_at": 1798560000,
                "categories": ["diagnostics"], "report": "# DEMO: relatório fictício",
                "report_path": "/var/lib/ucm/maintenance/demo/report.md"}
maintenance = MaintenanceController(maintenance_backend, reader=lambda: fixture_last, writer=lambda _: None)
maintenance.refresh_status()
maintenance.select("apt", True)
maintenance.select("user", True)
maintenance.preview(lambda _: None)
pages = iter(("health", "select", "plan", "history", "maintenance"))
window = None
failure = []


def activate(application):
    global window
    try:
        # The test environment simulates the *system preference* through
        # libadwaita's debug setting; never force the app's own color scheme.
        style = Adw.StyleManager.get_default()
        assert style.get_color_scheme() == Adw.ColorScheme.DEFAULT, "App overrides its system-following default"
        if expected_dark is not None:
            assert expected_dark in {"0", "1"}
            assert style.get_system_supports_color_schemes(), "No simulated system preference"
            assert style.get_dark() == (expected_dark == "1"), "System preference was not followed"
        print(f"PASS: application theme DEFAULT; dark={style.get_dark()}; "
              f"system preference supported={style.get_system_supports_color_schemes()}", flush=True)
        window = Window(application, controller, lambda: [fixture_record()], autoload=False, maintenance_controller=maintenance)
        window.set_title("UCM 2.2 — DEMO / dados fictícios")
        if screens:
            window.set_default_size(1060, 920)
        window.report("DEMONSTRAÇÃO · dados fictícios / synthetic fixtures")
        window.present()
        GLib.timeout_add(500, next_page)
    except Exception as exc:
        failure.append(str(exc) or type(exc).__name__)
        application.quit()


def next_page():
    page = next(pages, None)
    if page is None:
        app.quit()
        return False
    window.stack.set_visible_child_name(page)
    def check():
        try:
            style = Adw.StyleManager.get_default()
            assert style.get_color_scheme() == Adw.ColorScheme.DEFAULT
            assert expected_dark is None or style.get_dark() == (expected_dark == "1")
            assert window.stack.get_visible_child_name() == page
            assert window.pages[page].get_first_child() is not None
            assert window.get_width() > 0 and window.get_height() > 0
            if page == "select":
                def descend(w):
                    yield w
                    child = w.get_first_child()
                    while child:
                        yield from descend(child)
                        child = child.get_next_sibling()
                checks = [w for w in descend(window.pages[page]) if isinstance(w, Gtk.CheckButton)]
                yellow = next(w for w in checks if w.get_label() == "IBus pinyin")
                red_label = localized(next(x["label"] for x in CATALOG if x["risk"] == "red"))
                red = next(w for w in checks if w.get_label() == red_label)
                assert not red.get_sensitive()
                yellow.set_active(True)
                assert "ibus-pinyin" in controller.selected and controller.plan_data is None
                yellow.set_active(False)
                assert "ibus-pinyin" not in controller.selected
                # Capture an expanded selected package, not just its collapsed row.
                controller.select("apt-cache", False)
                controller.select("ibus-pinyin", True)
                controller.consent("ibus-pinyin", True)
                controller.attest("ibus-pinyin", "Synthetic unused fixture")
                controller.package_risk_consent("ibus-pinyin", True)
                window.render_selection()
                controller.simulate()
                window.render_plan()
                print("PASS: GTK yellow toggle invalidates plan; red is disabled", flush=True)
            if page == "plan":
                def descend(w):
                    yield w
                    child = w.get_first_child()
                    while child:
                        yield from descend(child)
                        child = child.get_next_sibling()
                no_snapshot = next(w for w in descend(window.pages[page]) if isinstance(w, Gtk.CheckButton))
                assert not no_snapshot.get_active()
                no_snapshot.set_active(True)
                assert controller.without_snapshot and controller.plan_data is None
                controller.simulate()
                window.render_plan()
                print("PASS: snapshot risk consent invalidates prior plan", flush=True)
            if page == "maintenance":
                assert maintenance.preview_result["exit_code"] == 0
                assert not maintenance.can_execute
                assert maintenance.system_status["timer"]["ActiveState"] == "active"
                assert "dry-run" in maintenance.transcript
                def descend(w):
                    yield w
                    child = w.get_first_child()
                    while child:
                        yield from descend(child)
                        child = child.get_next_sibling()
                checks = [w for w in descend(window.pages[page]) if isinstance(w, Gtk.CheckButton)]
                gpu = next(w for w in checks if w.get_label() == window.maintenance_names["gpu"])
                gpu.set_active(True)
                assert maintenance.preview_request is None and "gpu" in maintenance.categories
                gpu.set_active(False)
                maintenance.preview(lambda _: None)
                window.render_maintenance()
                print("PASS: maintenance GUI preview fixture; source execution disabled; category change invalidates preview", flush=True)
            def capture():
                try:
                    if screens:
                        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "x11grab",
                                        "-draw_mouse", "0", "-video_size", f"{window.get_width()}x{window.get_height()}", "-i",
                                        os.environ["DISPLAY"], "-frames:v", "1", str(screens / f"{page}.png")], check=True)
                    print("PASS: GTK page", page, flush=True)
                except Exception as exc:
                    failure.append(str(exc))
                    app.quit()
                    return False
                GLib.idle_add(next_page)
                return False
            # GTK must paint the updated controls before screenshot capture.
            GLib.timeout_add(350, capture)
        except Exception as exc:
            failure.append(str(exc))
            app.quit()
            return False
        return False
    GLib.timeout_add(350, check)
    return False


app.run([])
if failure:
    sys.exit(failure[0])
assert not any(call[0] in {"seal", "apply", "rollback"} for call in backend.calls)
assert not any(call[0] == "execute" for call in maintenance_backend.calls)
print("PASS: no privileged action in GTK smoke", flush=True)
