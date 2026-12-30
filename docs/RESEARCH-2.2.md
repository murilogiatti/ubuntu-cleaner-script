# 2.2: cleaning coverage research / pesquisa de cobertura

Research on 29 December 2026. Primary project documentation, not code copied from competitors.

| Tool / ferramenta | What it covers / cobertura | UCM decision / decisão |
|---|---|---|
| [BleachBit docs](https://docs.bleachbit.org/) | Per-cleaner selection, preview, caches, privacy traces and optional cookie management, free-space wiping. | Keep separate choices and informative previews. Preserve browser history, cookies, logins and local web data; do not add wiping or arbitrary file shredding. |
| [Ubuntu Cleaner](https://github.com/gerardpuig/ubuntu-cleaner) | Browser and application caches, APT cache, old kernel packages. | UCM already covers native browser/thumbnail/APT caches and selectively inventories kernels. Add known sandbox browser cache locations; kernel current/previous and exact safety checks remain protected. |
| [Stacer documentation](https://github.com/oguzhaninan/Stacer-Web/blob/master/index.html) | Category scans, service/startup controls, logs, resources, packages. | Keep the catalogue, evidence, per-item selection and diagnostic/read-only observations. Do not add generic service or package managers, direct program killing or indiscriminate `/var/log` deletion. |
| [KDE Sweeper](https://apps.kde.org/sweeper/) | Clears user traces, cookies and caches. | Cache-only by default; avoid privacy/history deletion that would compromise logins or browser profiles. |

## Sandbox layout / layout de sandbox

The [Ubuntu Snap desktop launcher](https://github.com/ubuntu/snapcraft-desktop-helpers/blob/master/common/desktop-exports) puts XDG cache under `SNAP_USER_COMMON/.cache`. UCM now recognizes the known Chromium, Brave and Firefox cache leaves under `~/snap/<name>/common/.cache`; it does not traverse `current` or revision directories, clear complete profile trees, or assume all common data is disposable. Existing process and confinement guards are reused in the user maintenance path. Only existing, narrowly matched leaves are candidates; an unavailable process check skips them. The dry-run identifies allowed directory targets but is not a guaranteed size or final file-by-file prediction.

[Flatpak conventions](https://docs.flatpak.org/en/latest/conventions.html) define `~/.var/app/<app-id>/cache`; the existing Flatpak user routine already handles that scope with running-app checks. It stays in the Flatpak stage so `--skip-flatpak` continues to work. No duplicate browser-wide Flatpak cleanup added.

Tests use disposable fake homes, mock process states, symlink escape attempts and dry-runs. The new cache paths were not cleaned on a live user's machine. Cache contents are disposable, not rollback artifacts. No new controls for optimizer promises, RAM purging, cookie or password removal, user-model caches or unrestricted cleanup paths.
