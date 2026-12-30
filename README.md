# Ubuntu Cleaner & Maintainer (UCM)

[English](#english) | [Português](#português)

---

<a name="english"></a>
## Features (English)

A modular, hardened system maintenance, preventive diagnostics, and cache cleanup tool for Ubuntu and Debian-based systems (**v2.2.1**). It combines system-level package/log maintenance with process-aware user-level cache cleanup, keeping higher-impact operations strictly opt-in.

### Optional graphical interface (2.2)

GTK4 + libadwaita, system light/dark, English and Brazilian Portuguese interface. Health, catalogue selection, mandatory backend simulation and sanitized run history, plus conventional maintenance with category selection, dry-run, authenticated execution, timer status and live log. Run `sudo ./install.sh --with-gui`; the installer detects `python3-gi gir1.2-gtk-4.0 gir1.2-adw-1` and offers to install only missing packages and required dependencies after an explicit interactive confirmation. If none are missing, APT is not invoked. The default new installation remains CLI-only. The desktop launcher never runs as root. From a source checkout, `./gui/ucm-gui` permits audit and preview only; `./gui/ucm-gui --check-launcher` checks the selected path without opening the GUI. See [GUI guide](docs/GUI.md).

### Selective pruning backend (1.11)

Run `./ucm.sh --json-audit` as a normal user (Python 3 required). It reports inventory, conditional risk and NVIDIA health; it never executes pruning. New standalone --prune-plan simulates an explicit selection; the protected Polkit helper authenticates and seals the matching plan before apply, requiring fresh administrator authorization and fresh checks. Timeshift is recommended; proceeding without a snapshot needs separate explicit risk consent. Package-specific consent is also required if an exact verified rollback archive is unavailable (never for kernels); the manifest then reports no verified reinstall. See [PRUNING.md](docs/PRUNING.md). Existing maintenance and the weekly timer are unchanged.

### 1.11 hosted VM acceptance
GitHub Actions runs a separate, disposable Ubuntu VM integration job: installation, normal-user audit/plan, actual root-protected helper through runner sudo, refusal tests, real APT archive removal and an honest irrecoverable rollback record, root/user history integrity, and a reversible synthetic autostart file adapter roundtrip and an explicit no-snapshot helper roundtrip on the same inert fixture. The hosted image’s writable Polkit parent directories are hardened non-recursively in the disposable VM before install; the production installer remains fail-closed. No maintenance timer is executed. Root test fixtures create an expired seal and a prior-use nonce receipt; sudo substitutes interactive Polkit. Full reversible batch with real Timeshift, NVIDIA hardware, complete systemd lifecycle and interactive pkexec remain separate acceptance gates. Unit/Bats mocks are not hardware/desktop validation. Do not run the hosted-VM harness on a workstation.

### Architecture & Safety (v2.2.1)
- Direct cache cleanup requires Python 3.9+ and Linux /proc. It checks mount points, including bind mounts, and walks directories by file descriptor. Unsafe Trash layouts are skipped. Dry-run lists intentions. Native tools manage their own paths.
- Busy or unverifiable tool families are skipped. Gradle daemon data is preserved. Docker prune requires an explicit request and a recognized local Unix socket. Exit 3 signals partial maintenance.
- **Process-Aware Guards (Fail-Closed):** Skips running browsers, Electron IDEs/agents (VS Code, VSCodium, Cursor, Codex, Antigravity, Hydra Launcher), Steam, and running Flatpak apps (`flatpak ps`), failing closed if process inspection is unavailable.
- **Single User-Session Execution (No Shell Interpolation):** Runs user-level tasks via the fixed `lib/user_maint.sh` entry point with positional arguments (`runuser`/`su`), strictly refusing `root` (UID 0).
- Installation and maintenance share a lock. Upgrades preserve weekly scheduling. A failed systemd setup does not activate cron. On interruption, rerun the installer from the checkout for recovery, inspect the result and retry. Uninstall preserves modified files, unknown files, logs and recovery data under /var/lib/ucm.
- **Per-Stage Space Telemetry & Preventive Diagnostics:** Reports estimated net free space delta per stage (`APT`, `Snap`, `Flatpak`, `Logs/Crash`, `User`) and runs read-only health diagnostics (disk/inode pressure, `dpkg --audit`, `/var/run/reboot-required`, `systemctl --failed`, `snap saved`).
- **Idle Scheduling:** Systemd service runs with `Nice=19`, `IOSchedulingClass=idle`, and `CPUSchedulingPolicy=idle`.

### System Level (Root)
- **APT:** Runs `apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=2 update`, `upgrade`, `autoremove`, and `clean`, aborting dependent steps on partial index failures. Residual config purging (`~c`) and `.bak`/`.curtin.orig` removal are opt-in via `--purge-residual`.
- **Snap:** Refreshes snaps and removes older disabled revisions without overwriting the administrator's `refresh.retain` setting, keeping at least 1 disabled revision per active snap for rollback.
- **Flatpak:** Updates system Flatpaks (`--system`) and removes unused runtimes; when user maintenance runs without `--skip-flatpak`, updates user Flatpaks (`--user`) and cleans `~/.var/app/*/cache` for non-running apps.
- **Logs & Stale Crash Reports (Confirmation-Gated):** Vacuums archived journalctl logs (`--vacuum-time=3d --vacuum-size=200M`), removes crash reports and coredumps older than 7 days (preserving recent diagnostics), and defers `/var/tmp` to `systemd-tmpfiles-clean.timer`.

### User Level (`-u USER` or `--all-users`)
- **Developer & Electron Caches:** Runs `uv cache prune`, `pip cache purge`, `npm cache clean --force`, `go clean -cache`, and `COREPACK_ENABLE_NETWORK=0 pnpm store prune` (only when a pnpm store exists); cleans volatile caches for Python, Node/JS, Rust, Go, Gradle/Maven, and process-guarded Electron apps (`Code`, `VSCodium`, `Cursor`, `Codex`, `Antigravity`, `hydralauncher`, including `GPUPersistentCache/GPUCache` and `component_crx_cache`). Prunes stale `codex-runtime-install-*` (>1 day) and superseded Codex releases (keeping active + 1 rollback).
- **Browser Caches (Known Profiles Only, Process-Aware):** Targets volatile caches (`Cache`, `Code Cache`, `GPUCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `ShaderCache`, `GrShaderCache`, `GraphiteDawnCache`, `GPUPersistentCache/GPUCache`, `component_crx_cache`, `Crashpad`, Firefox `cache2`/`startupCache`) across known profiles (`Default`, `Profile <N>`, `Guest Profile`, `System Profile`). Preserves History, Cookies, Bookmarks, Passwords, and Service Worker storage.
- **Steam Volatile Caches (When Closed):** Cleans only `appcache/httpcache` and volatile subdirs (`Cache`, `Code Cache`, `GPUCache`) inside `config/htmlcache` — preserving cookies, sessions, IndexedDB, and `shadercache`.
- **GPU Shader Caches:** Cleans Mesa, RADV, AppImage Mesa (`~/.cache/AppImage-Cache/mesa_shader_cache`), and NVIDIA shader caches.
- **Desktop & Trash:** Cleans `~/.cache/thumbnails` and removes Trash items whose `.trashinfo` `DeletionDate` (strict ISO-8601) is older than `--trash-max-age` days (default: `7`; `0` empties all).
- **Opt-In Operations (Disabled by Default):**
  - `--update-tools`: Updates global `npm` packages, `uv` tools, and Git-backed skills in `~/.codex/skills/*`.
  - `--docker-prune`: Runs `docker system prune -f`.
  - `--podman-prune`: Runs `podman image prune -f` (dangling images only; never `-a` or `--volumes`).
  - `--podman-prune-containers`: Removes exited Podman containers whose `FinishedAt` timestamp is older than 7 days.
  - `--vacuum-agent-dbs`: Runs `SQLite VACUUM` on `~/.codex/logs_2.sqlite` and `~/.gemini/antigravity-cli/conversation_summaries.db` (only when idle).
  - `--clean-broken-links`: Removes broken symlinks in `~/.local/bin`.

---

## Command-Line Options

| Flag | Description |
|------|-------------|
| `-d`, `--dry-run` | Show what would be done without executing actions (no root required). |
| `-v`, `--verbose` | Enable Bash tracing (`set -x`) and estimate skipped caches. |
| `-u USER`, `--user USER` | Target non-root user for user-level maintenance (UID 0 rejected). |
| `--all-users` | Run user-level maintenance for all human users (`UID 1000–59999`). |
| `--log FILE` | Write log to `FILE` (default `/var/log/ucm_maintenance.log`; symlinks rejected). |
| `--skip-apt` / `--skip-snap` / `--skip-flatpak` | Skip APT / Snap / Flatpak maintenance. |
| `--skip-logs` / `--skip-diagnostics` | Skip logs/crash cleanup / read-only health diagnostics. |
| `--skip-user` / `--skip-dev` / `--skip-gpu` / `--skip-trash` | Skip user / dev / GPU / trash cleanup. |
| `--purge-residual` | Opt-in: purge APT residual configs (`~c`) and `.bak`/`.curtin.orig` files. |
| `--update-tools` | Opt-in: update global `npm` packages, `uv` tools, and `~/.codex/skills/*`. |
| `--docker-prune` | Opt-in: run `docker system prune -f`. |
| `--podman-prune` | Opt-in: run `podman image prune -f` (dangling images only). |
| `--podman-prune-containers` | Opt-in: prune stopped Podman containers older than 7 days. |
| `--vacuum-agent-dbs` | Opt-in: run `SQLite VACUUM` on agent databases when idle. |
| `--clean-broken-links` | Opt-in: delete broken symlinks in `~/.local/bin`. |
| `--estimate-skipped` | Estimate cached size (`du -skx`) when skipping running browsers/apps. |
| `--trash-max-age DAYS` | Remove trash items older than `DAYS` (default `7`; `0` empties all). |
| `-y`, `--yes`, `--non-interactive` | Assume yes for prompts. |
| `--report FILE` | Generate a summary report at `FILE` (`.md` or `.txt`; symlinks rejected). |

---

## Installation, Systemd Drop-In & Usage

1. **Install / Uninstall / Update:**
   - **Install:** `sudo ./install.sh`
   - **Uninstall:** `sudo ./uninstall.sh`
   - **Update:** `./update.sh` (non-root `git pull --ff-only`; review changes, then run `sudo ./install.sh`)
   - **Dry Run (no root):** `./ucm.sh --dry-run -u "$USER"`
   - **Interactive Run:** `sudo ./ucm.sh -u "$USER"`
   - **Report:** `sudo ./ucm.sh --yes -u "$USER" --report /var/log/ucm-report.md`

2. **Enable user-level maintenance in the weekly systemd timer (drop-in):**
   By default `ucm.service` runs system-level maintenance only. To include a specific user without editing the installed unit file:
   ```bash
   sudo systemctl edit ucm.service
   ```
   Add:
   ```ini
   [Service]
   ExecStart=
   ExecStart=/usr/local/sbin/ucm.sh --yes -u YOUR_USER --log /var/log/ucm_maintenance.log
   ```
   Verify with `systemctl cat ucm.service`. To revert, run `sudo systemctl revert ucm.service`.

---

<a name="português"></a>
## Funcionalidades (Português)

Ferramenta modular e endurecida de manutenção, diagnósticos preventivos e limpeza de caches para Ubuntu e sistemas baseados em Debian (**v2.2.1**), mantendo operações de maior impacto estritamente sob *opt-in*.

### Interface gráfica opcional (2.2)

GTK4 + libadwaita, tema claro/escuro do sistema, interface em inglês e português brasileiro. Saúde, seleção, simulação obrigatória e histórico sanitizado, além da manutenção convencional com etapas selecionáveis, prévia, execução autenticada, estado do timer e log ao vivo. Execute `sudo ./install.sh --with-gui`; o instalador detecta `python3-gi gir1.2-gtk-4.0 gir1.2-adw-1` e oferece instalar apenas os pacotes faltantes e dependências necessárias após confirmação interativa explícita. Se todos estiverem presentes, não chama APT. A primeira instalação padrão continua somente CLI. O atalho gráfico não roda como root. Na cópia de desenvolvimento, `./gui/ucm-gui` permite apenas auditoria e prévia; `./gui/ucm-gui --check-launcher` verifica o caminho selecionado sem abrir a GUI. Veja [guia da GUI](docs/GUI.md).

### Backend de poda seletiva (1.11)

Execute `./ucm.sh --json-audit` como usuário normal (Python 3 necessário). Relata inventário, risco condicional e saúde NVIDIA, sem executar poda. O novo --prune-plan simula seleção explícita; o helper Polkit protegido autentica e sela o plano antes da execução, exigindo nova autorização administrativa e nova validação. Timeshift é recomendado, mas pode ser dispensado com consentimento explícito separado. Pacote sem arquivo exato para reinstalação exige consentimento específico (não vale para kernels), e fica sem reversão verificável. Veja [PRUNING.md](docs/PRUNING.md). A manutenção e o timer semanal continuam iguais.

**Homologação em VM descartável:** job próprio do GitHub Actions instala o sistema, testa auditoria e planejamento sem root, helper real via sudo, recusas, exclusão real de arquivos do cache APT, histórico e reversão corretamente irrecuperável; testa também a restauração de autostart sintético pelo adaptador e pelo helper com consentimento sem snapshot. Selos expirados/nonce pré-consumido são fixtures controladas; sudo substitui autenticação interativa. Timeshift real, GPU NVIDIA, ciclo completo systemd, pkexec interativo e lote integralmente reversível permanecem fora dessa homologação. Não execute o harness em uma estação de trabalho.

### Arquitetura & Segurança (v2.2.1)
- A limpeza direta requer Python 3.9+ e /proc do Linux. Verifica montagens, inclusive bind, e percorre diretórios por descritor. Uma lixeira insegura é preservada. A simulação mostra intenções. Ferramentas nativas gerenciam seus próprios caminhos.
- Famílias de ferramentas ocupadas ou com atividade incerta são puladas. Os dados do daemon Gradle são preservados. A poda Docker exige opção explícita e socket Unix local reconhecido. O código 3 indica manutenção parcial.
- Instalação e manutenção compartilham um bloqueio. A atualização preserva o agendamento semanal. Falha no systemd não ativa cron. Após interrupção, execute novamente o instalador do repositório para recuperar, confira o resultado e repita. A desinstalação preserva arquivos modificados, extras, logs e dados de recuperação em /var/lib/ucm.
- **Guarda de Processos (*Fail-Closed*):** Pula navegadores, apps Electron (VS Code, VSCodium, Cursor, Codex, Antigravity, Hydra Launcher), Steam e apps Flatpak (`flatpak ps`) que estejam abertos.
- **Sessão Única de Usuário (Sem Interpolação):** Executa a manutenção pessoal via `lib/user_maint.sh` com argumentos posicionais (`runuser`/`su`), recusando `root` (UID 0).
- **Telemetria por Etapa & Diagnósticos Preventivos:** Exibe a variação líquida estimada de espaço livre por etapa (`APT`, `Snap`, `Flatpak`, `Logs/Crash`, `Usuário`) e executa diagnósticos somente leitura (espaço/inodes em `/`, `/boot`, `/var`, `/home`, `dpkg --audit`, `/var/run/reboot-required`, `systemctl --failed`, `snap saved`).
- **Habilitar manutenção de usuário no timer semanal (drop-in systemd):**
  ```bash
  sudo systemctl edit ucm.service
  ```
  ```ini
  [Service]
  ExecStart=
  ExecStart=/usr/local/sbin/ucm.sh --yes -u SEU_USUARIO --log /var/log/ucm_maintenance.log
  ```
  Confira com `systemctl cat ucm.service` ou reverta com `sudo systemctl revert ucm.service`.

---

## Licença / License

MIT License.

See [2.2 cleanup research and design choices](docs/RESEARCH-2.2.md). / Veja a [pesquisa e decisões de limpeza da 2.2](docs/RESEARCH-2.2.md).
