# Ubuntu Cleaner & Maintainer (UCM)

[English](#english) | [Português](#português)

---

<a name="english"></a>
## 🚀 Features (English)

A lightweight, dynamic, modular, and Data-Oriented system maintenance and disk space recovery tool for Ubuntu and Debian-based systems. It combines system-level updates and deep package cleaning with vectorized user-level maintenance for development environments, AI agents, GPU shaders, browsers, and caches.

### ⚡ Performance & Architecture (v1.7.0)
- **Vectorized I/O Batching (DOD):** Filters target cache directories in memory and executes a single batched `find ... -exec rm -rf -- {} +` call per module instead of dozens of separate process forks.
- **Single User-Session Execution:** Runs all user-level tasks in a single `runuser`/`su` session instead of spawning multiple PAM sessions.
- **Concurrency Lock (`flock`):** Prevents overlapping runs between systemd timers, cron jobs, and manual invocations, while `/etc/cron.weekly/ucm` automatically yields if `ucm.timer` is active.
- **Zero Desktop Stutter:** Systemd service runs with `Nice=19`, `IOSchedulingClass=idle`, and `CPUSchedulingPolicy=idle`.
- **Reclaimed Space Telemetry:** Calculates and reports the exact disk space recovered (`MB`/`GB`) at the end of every run and inside Markdown/Text reports.

### 🛡️ System Level (Root)
- **APT:** Updates package indexes, upgrades packages, removes orphaned dependencies (`autoremove --purge`), cleans APT caches, natively purges residual configurations (`apt-get purge '~c'`), removes leftover source list backup files (`.bak`/`.curtin.orig`), and cleans empty residual `i386` library directories when 32-bit architecture is disabled.
- **Snap:** Enforces `refresh.retain=2` to minimize disk footprint, updates all snaps, removes old disabled revisions, and clears `/var/lib/snapd/cache`.
- **Flatpak:** Updates all Flatpak runtimes/apps, uninstalls unused runtimes (`flatpak uninstall --unused`), and cleans app caches (`~/.var/app/*/cache`).
- **Logs, Temp & Orphans:** Vacuums systemd journal logs by time and size (`--vacuum-time=3d --vacuum-size=200M`), cleans systemd coredumps (`/var/lib/systemd/coredump`), empties `/var/crash`, purges stale files older than 7 days in `/var/tmp`, and removes orphaned `/usr/local/lib/ollama` libraries when Ollama is no longer installed.

### 👤 User Level (Single-User or Multi-User via `--all-users`)
- **Developer Caches & AI Agents:**
  - **Python:** Cleans `uv`, `pip`, `pypoetry`, `pdm`, `ruff`, `mypy`, and `pre-commit` caches.
  - **Node.js / JS:** Cleans `npm` cache (`npm cache clean --force`), `~/.npm/_cacache`, `~/.npm/_npx` (ephemeral `npx` packages), `yarn`, `pnpm` (`pnpm store prune`), `bun`, `electron`, and `node-gyp` caches.
  - **Rust / Cargo:** Cleans `~/.cargo/registry/cache`, unpacked sources in `~/.cargo/registry/src`, and `~/.cargo/.package-cache`.
  - **Go, Gradle & Maven:** Cleans Go build cache (`go clean -cache`, `~/.cache/go-build`), Gradle caches (`~/.gradle/caches`, `~/.gradle/daemon`), and Maven cache (`~/.m2/repository/.cache`).
  - **IDE & AI Agents:** Cleans VS Code / VSCodium / Cursor / Codex / Antigravity CLI / Hydra Launcher volatile caches (`Cache`, `CachedData`, `Code Cache`, `GPUCache`, `Crashpad`, `vscode-ripgrep`), prunes superseded Codex CLI/Daemon releases while preserving the active `current` symlink, removes interrupted `codex-runtime-install-*` folders, runs `SQLite VACUUM` on agent log databases, and removes broken symlinks in `~/.local/bin`.
  - **Docker:** Prunes unused containers, networks, dangling images, and build cache (`docker system prune -f`).
  - **Package & Skill Updates:** Upgrades global `npm` packages (with permission check), `uv` CLI tools (`uv tool upgrade --all`), and Git-backed AI skills (`~/.codex/skills/*`).
- **Deep Browser Cache Cleaning (Volatile Caches Only):**
  - Full multi-profile deep cleaning for **Google Chrome**, **Brave Browser**, **Microsoft Edge**, **Vivaldi**, **Opera**, **Chromium**, and **Mozilla Firefox / LibreWolf**.
  - Targets strictly volatile data: `Cache`, `Code Cache` (compiled V8 JS/WASM bytecode), `GPUCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `ShaderCache`, `GrShaderCache`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache`, and `Crashpad`.
  - **🔒 Safety Guarantee:** **NEVER** deletes browsing history, cookies, saved passwords, bookmarks, or active sessions.
- **GPU Shader Caches:**
  - Cleans **Mesa / OpenGL** (`~/.cache/mesa_shader_cache*`), **AMD / RADV Vulkan** (`~/.cache/radv_builtin_shaders`), and **NVIDIA** (`~/.nv/GLCache` and `~/.cache/nvidia`).
- **Desktop & Storage:**
  - Empties user thumbnail cache (`~/.cache/thumbnails`) and safely empties the user Trash (`~/.local/share/Trash`).

---

## 🛠️ Command-Line Options

| Flag | Description |
|------|-------------|
| `-d`, `--dry-run` | Show what would be done without performing any destructive actions. |
| `-v`, `--verbose` | Enable Bash tracing (`set -x`) for detailed debugging output. |
| `-u USER`, `--user USER` | Specify the target non‑root user for user‑level maintenance (auto-detects interactive user if omitted). |
| `--all-users` | Run user‑level maintenance across all human users (`UID 1000–59999`). |
| `--log FILE` | Write the log to the specified `FILE` (default `/var/log/ucm_maintenance.log`). |
| `--skip-apt` | Skip the APT maintenance stage. |
| `--skip-snap` | Skip the Snap maintenance stage. |
| `--skip-flatpak` | Skip the Flatpak maintenance stage. |
| `--skip-user` | Skip user‑level maintenance entirely. |
| `--skip-dev` | Skip developer caches cleanup. |
| `--skip-gpu` | Skip GPU shader caches cleanup. |
| `--skip-trash` | Skip emptying user trash. |
| `-y`, `--yes`, `--non-interactive` | Assume yes for prompts (intended for cron/systemd automation). |
| `--report FILE` | Generate a summary report of the run at `FILE` (`.md` or `.txt`). |
| `-h`, `--help` | Show usage information. |

---

## 📦 Installation & Usage

1. **Clone the repository:**
   ```bash
   git clone https://github.com/murilogiatti/ubuntu-cleaner-script.git
   cd ubuntu-cleaner-script
   chmod +x *.sh
   ```

2. **Operations:**
   - **Install:** `sudo ./install.sh` (Installs under `/usr/local/lib/ucm`, creates `/usr/local/sbin/ucm.sh`, enables systemd `ucm.timer` and fallback cron automation)
   - **Uninstall:** `sudo ./uninstall.sh` (Removes systemd timers, cron automation, binaries, and logs)
   - **Update:** `./update.sh` (Pulls latest version from Git and reinstalls)
   - **Interactive Run:** `sudo ./ucm.sh`
   - **Non-interactive / Automated:** `sudo ./ucm.sh --yes`
   - **Multi-user Automated:** `sudo ./ucm.sh --yes --all-users`
   - **Dry Run (Simulation):** `sudo ./ucm.sh --dry-run --yes`
   - **Generate Report:** `sudo ./ucm.sh --yes --report /tmp/ucm-report.md`

---

<a name="português"></a>
## 🚀 Funcionalidades (Português)

Uma ferramenta de manutenção e recuperação de espaço em disco leve, dinâmica, modular e orientada a dados (DOD) para Ubuntu e distribuições baseadas em Debian. Combina atualizações e limpeza profunda do sistema com manutenção vetorizada de ambientes de desenvolvimento, agentes de IA, shaders de GPU, navegadores e caches de usuário.

### ⚡ Performance & Arquitetura (v1.7.0)
- **Batching Vetorizado de I/O (DOD):** Filtra diretórios de cache em memória e executa uma única chamada agrupada `find ... -exec rm -rf -- {} +` por módulo, eliminando dezenas de *forks* de processos.
- **Sessão Única de Usuário:** Executa toda a manutenção de usuário em uma única sessão `runuser`/`su` em vez de abrir múltiplas sessões PAM.
- **Lock de Concorrência (`flock`):** Impede execuções simultâneas entre timers do systemd, cron e execuções manuais; o job `/etc/cron.weekly/ucm` cede automaticamente caso o `ucm.timer` esteja ativo.
- **Prioridade `Idle` de CPU e I/O:** O serviço do systemd roda com `Nice=19`, `IOSchedulingClass=idle` e `CPUSchedulingPolicy=idle` para nunca causar travamentos no uso interativo.
- **Telemetria de Espaço Recuperado:** Calcula e exibe o espaço exato liberado em disco (`MB`/`GB`) ao final de cada execução e nos relatórios.

### 🛡️ Nível de Sistema (Root)
- **APT:** Atualiza repositórios, atualiza pacotes, remove dependências órfãs (`autoremove --purge`), limpa caches, purga configurações residuais nativamente (`apt-get purge '~c'`), remove backups antigos em `/etc/apt/sources.list.d/` (`.bak`/`.curtin.orig`) e remove `/usr/lib/i386-linux-gnu` se estiver vazio e sem arquitetura `i386` ativa.
- **Snap:** Configura `refresh.retain=2`, atualiza todos os snaps, remove revisões antigas desabilitadas (`disabled`) e limpa `/var/lib/snapd/cache`.
- **Flatpak:** Atualiza pacotes Flatpak, desinstala runtimes órfãos não utilizados (`flatpak uninstall --unused`) e limpa caches de apps (`~/.var/app/*/cache`).
- **Logs, Temporários & Órfãos:** Compacta logs do journalctl por tempo e tamanho (`--vacuum-time=3d --vacuum-size=200M`), limpa coredumps (`/var/lib/systemd/coredump`), esvazia `/var/crash`, remove temporários com mais de 7 dias em `/var/tmp` e remove bibliotecas órfãs em `/usr/local/lib/ollama` caso o Ollama tenha sido desinstalado.

### 👤 Nível de Usuário (Individual ou Multi-Usuário via `--all-users`)
- **Caches de Desenvolvimento e Agentes de IA:**
  - **Python:** Limpa caches do `uv`, `pip`, `pypoetry`, `pdm`, `ruff`, `mypy` e `pre-commit`.
  - **Node.js / JS:** Limpa cache do `npm`, `~/.npm/_cacache`, `~/.npm/_npx`, `yarn`, `pnpm` (`pnpm store prune`), `bun`, `electron` e `node-gyp`.
  - **Rust / Cargo:** Limpa `~/.cargo/registry/cache`, fontes descompactadas em `~/.cargo/registry/src` e `~/.cargo/.package-cache`.
  - **Go, Gradle & Maven:** Limpa cache de compilação do Go (`go clean -cache`, `~/.cache/go-build`), caches do Gradle (`~/.gradle/caches`, `~/.gradle/daemon`) e do Maven (`~/.m2/repository/.cache`).
  - **IDE & Agentes de IA:** Limpa caches voláteis do VS Code, VSCodium, Cursor, Codex, Antigravity CLI e Hydra Launcher (`Cache`, `CachedData`, `Code Cache`, `GPUCache`, `Crashpad`, `vscode-ripgrep`), remove releases antigas substituídas em `~/.codex/packages/*/releases` (preservando a versão ativa no link `current`), apaga pastas temporárias `codex-runtime-install-*`, executa `VACUUM` em bancos SQLite de logs e limpa links simbólicos quebrados em `~/.local/bin`.
  - **Docker:** Remove containers parados, imagens órfãs e build cache (`docker system prune -f`).
  - **Atualização de Pacotes e Skills:** Atualiza pacotes globais `npm`, ferramentas isoladas `uv` (`uv tool upgrade --all`) e skills de IA baseadas em Git (`~/.codex/skills/*`).
- **Limpeza Profunda de Navegadores (Apenas Caches Voláteis):**
  - Limpeza completa multi-perfil para **Google Chrome**, **Brave Browser**, **Microsoft Edge**, **Vivaldi**, **Opera**, **Chromium** e **Mozilla Firefox / LibreWolf**.
  - Remove apenas dados voláteis: `Cache`, `Code Cache`, `GPUCache`, `DawnWebGPUCache`, `DawnGraphiteCache`, `ShaderCache`, `GrShaderCache`, `Service Worker/CacheStorage`, `Service Worker/ScriptCache` e `Crashpad`.
  - **🔒 Garantia de Segurança:** **NUNCA** apaga histórico de navegação, cookies de login, senhas salvas, favoritos ou sessões de abas.
- **Shaders de Placa de Vídeo (GPU):**
  - Limpa caches de shaders **Mesa / OpenGL** (`~/.cache/mesa_shader_cache*`), **AMD / RADV Vulkan** (`~/.cache/radv_builtin_shaders`) e **NVIDIA** (`~/.nv/GLCache`, `~/.cache/nvidia`).
- **Desktop & Armazenamento:**
  - Esvazia cache de miniaturas (`~/.cache/thumbnails`) e a lixeira do usuário (`~/.local/share/Trash`).

---

## 📝 About / Sobre

- **EN:** **Ubuntu Cleaner & Maintainer (UCM)** is a high-performance, modular, Data-Oriented CLI alternative to GUI cleaners like Stacer or BleachBit—built for Ubuntu/Debian workstations and servers with vectorized I/O batching, AI/developer cache maintenance, safe multi-profile browser cache pruning, and zero-stutter systemd automation.
- **PT:** **Ubuntu Cleaner & Maintainer (UCM)** é uma alternativa CLI modular, de alta performance e orientada a dados (DOD) a limpadores gráficos como Stacer ou BleachBit — projetada para estações de trabalho e servidores Ubuntu/Debian com batching vetorizado de I/O, limpeza de caches de desenvolvimento e agentes de IA, limpeza segura multi-perfil de navegadores e automação via systemd sem impacto de performance.

---

## ⚖️ License / Licença

MIT License.
