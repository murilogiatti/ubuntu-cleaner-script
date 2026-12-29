# UCM 2.0 — optional GUI / interface opcional

Dependencies: system Python 3, `python3-gi`, `gir1.2-gtk-4.0`, `gir1.2-adw-1`. Install these packages yourself, then review and run `sudo ./install.sh --with-gui` only when ready to deploy. Missing GUI dependencies abort the optional installation before any writes. Default fresh install is CLI-only; an existing GUI is preserved on upgrade. Uninstall removes its launcher and desktop entry, retaining protected pruning history and keys.

Start **Ubuntu Cleaner & Maintainer** from the applications menu (never sudo), or `ucm-gui`. A checkout launched as normal user with `/usr/bin/python3 -B gui/app.py` can audit and simulate but cannot authorize or execute. The GUI uses the system color scheme, English/pt-BR based on process locale, and translates catalogue conditions and common backend messages in pt-BR, retaining untranslated technical evidence verbatim.

1. **Health / Saúde**: read-only audit and NVIDIA gate. A failed audit invalidates selection and all plans.
2. **Selection / Seleção**: confirmed executable green items start checked; other items are off. Red, review-only, unsupported Snap, absent and indeterminate items are shown but cannot be selected. Yellow confirmation and non-use testimony are explicit per item; cache deletion requires its own irreversible consent. No attestation is inferred.
3. **Simulation / Simulação**: submit the catalogue IDs to the existing unprivileged CLI. Show estimated sizes, affected dependencies/units, snapshot preflight, blocking reasons and plan digest. Any selection change invalidates the plan. Only a successful current plan can be authorized from the installed app. After a separate confirmation, pkexec invokes the existing protected helper to seal then apply using JSON stdin; no GUI runs as root. Cancellation or errors invalidate authorization; backend revalidates independently. Timeshift, NVIDIA and all operation safety rules remain backend responsibilities.
4. **History / Histórico**: read the per-user sanitized copy, show outcome and per-item reversibility; request rollback with only the run ID. Official history and execution state remain root-controlled. Irrecoverable cache is not offered as reversible. A new audit is needed after an operation.

The weekly timer and CLI remain independent; the GUI never calls maintenance commands itself. Tests use mock transport and a headless GTK smoke with synthetic audit/history and plan fixtures, no pkexec call. Existing hosted VM backend acceptance retains its previous limits (no real Timeshift, NVIDIA GPU, interactive pkexec, or full systemd lifecycle). Real interactive Polkit acceptance and a complete Timeshift-backed reversible batch remain separate deployment gates.

CI stability: the disposable integration VM pauses APT timers/services after in-flight operations settle and holds Snap auto-refresh if present. Independent mutation/refusal cases use fresh real plans; a deliberate change to cache-fixture mtime must invalidate the old plan. Production plan comparison stays exact, and any unexpected drift fails CI and logs the differing manifest fields.

Snapd may return exactly the same installed objects in a different top-level order. The plan hashes the canonically sorted full objects, preserving every field, duplicate and nested list order, and distinguishing unknown from empty inventory. The same state is accepted regardless of listing order; any actual inventory change still invalidates the plan.

## Automatic system appearance / Tema automático

The production `gui/app.py` subclasses `Adw.Application` and leaves
`Adw.StyleManager:color-scheme` at `DEFAULT`. On the default style manager this
means prefer light unless the system prefers dark, not force light.
Standard GTK/libadwaita widgets and their semantic style classes adjust automatically;
the GUI has no application-specific theme switch or hardcoded light/dark CSS.
See [libadwaita Styles & Appearance](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/1-latest/styles-and-appearance.html).

No GNOME settings are changed by the app. On Ubuntu GNOME, open **Settings →
Appearance → Style**, switch between Default/Light and Dark while UCM is open;
the window should update without restarting. This live desktop check remains
separate from headless CI.

The initial dark screenshot used a forced dark scheme **in the smoke fixture
only**, never production. The revised smoke uses the real application startup
and libadwaita's test-only `ADW_DEBUG_COLOR_SCHEME=prefer-light/prefer-dark`
to simulate the system preference in two isolated processes. It asserts
`get_color_scheme() == DEFAULT`, system preference support, and the expected
`get_dark()` on all four pages. It no longer calls `set_color_scheme()`.
A headless simulation is not a real GNOME session test.

## Matriz de cobertura (GUI 2.0 / CLI)

**GUI** = fluxo acessível pelas telas da aplicação (a ação real continua no
backend protegido). **Parcial** = apenas inventário, confirmação ou subconjunto
menor; não equivale à rotina de manutenção. **Só CLI** = não existe controle
equivalente na GUI. A GUI é uma interface para poda seletiva, não uma migração
da manutenção semanal para a interface gráfica. Os comandos de exemplo não
precisam ser executados para consultar esta matriz.

### Manutenção convencional e agendamento

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Manutenção completa interativa ou não interativa, por etapas | Só CLI | `ucm.sh`, `--yes`/`--non-interactive`; confirma APT, Snap, Flatpak, logs e usuário; opções `--skip-*`. |
| Simulação da manutenção normal e rastreamento Bash | Só CLI | `ucm.sh --dry-run`, `--verbose`, `--estimate-skipped`; a simulação GUI é de **poda seletiva**, não deste fluxo. |
| Usuário explícito, autodetectado ou todos os usuários elegíveis | Só CLI | `-u USER`, `--all-users`, `--skip-user`; `lib/run_as_user.sh`, `lib/user_maint.sh`; GUI usa o próprio UID. |
| APT: índices, upgrade, autoremove | Só CLI | `lib/apt_maint.sh`, etapa APT, `--skip-apt`. A GUI não atualiza pacotes nem executa autoremove. |
| APT: cache de downloads | Parcial | CLI usa `apt-get clean`; GUI oferece somente a regra `apt-cache` para arquivos .deb verificados, com consentimento irrecuperável. Seleção/Simulação. |
| APT: purge de configs residuais e backups de fontes; diretório i386 vazio sem arquitetura ativa | Só CLI | `--purge-residual` para configs/backups; checagem i386 na etapa APT, `lib/apt_maint.sh`. |
| Snap: refresh e remoção de revisões antigas preservando reserva | Parcial | CLI `lib/snap_clean.sh`, `--skip-snap`; GUI mostra inventário/regras Snap, mas **não** executa refresh nem remove Snap completo ou revisão. |
| Flatpak sistema: update e runtimes sem uso | Só CLI | `lib/system_extra.sh::flatpak_maintenance`; `--skip-flatpak`. |
| Flatpak usuário: update, runtimes e caches de apps não abertos | Só CLI | `lib/system_extra.sh::flatpak_user_maintenance/clean_flatpak_user_cache`, `lib/user_maint.sh`; `--skip-flatpak`. |
| Journal: vacuum 3 dias/200 MB, crash/coredumps >7 dias | Parcial | CLI `lib/log_vacuum.sh`, `--skip-logs`; `journal` na GUI é só revisão, sem ação de vacuum ou remoção de crash. |
| `/var/tmp` e órfãos Ollama: avisos, não exclusão automática | Só CLI | `lib/log_vacuum.sh`, `lib/system_extra.sh::system_orphan_cleanup`, dentro de logs; delega /var/tmp ao tmpfiles. |
| Timer semanal systemd (cron fallback), configuração de usuário/drop-in | Só CLI | `systemd/ucm.{service,timer}`, `install.sh`, `lib/common.sh`; padrão semanal persistente, baixa prioridade; GUI não configura/dispara timer. O timer não chama poda seletiva. |
| Instalar/desinstalar/atualizar UCM, logrotate | Só CLI | `install.sh [--with-gui]`, `uninstall.sh`, `update.sh`, `lib/common.sh`, `logrotate_ucm`. Não há atualizador gráfico. |
| Log da manutenção, relatório Markdown/texto, delta de espaço por etapa | Só CLI | `--log FILE`, `--report FILE`, `ucm.sh`; GUI mostra estimativas da poda e histórico sanitizado, não estes relatórios. |

### Limpeza e ferramentas do usuário

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Chrome, Chromium, Brave, Edge, Vivaldi, Opera, Firefox/LibreWolf: caches voláteis em perfis conhecidos, com proteção de processo | Só CLI | `lib/browser_cache.sh`, `lib/user_maint.sh`; não limpa histórico, cookies, senhas ou storage persistente. |
| Python (uv, pip, Poetry, PDM, Ruff, mypy, pre-commit), Node/JS (npm, npx, pnpm, yarn, bun, node-gyp, Electron), Rust, Go, Gradle/Maven | Parcial | CLI `lib/dev_clean.sh`, `--skip-dev`; GUI `dev-cache` é revisão **sem ação**; não executa ferramentas ou limpa seus caches. |
| VS Code, VSCodium, Cursor, Codex, Antigravity e Hydra Launcher (caches Electron/CLI, versões antigas Codex com reserva) | Parcial | CLI `lib/dev_clean.sh`; GUI possui alguns itens de inventário/revisão de apps, sem limpeza dos caches. |
| Steam HTTP/htmlcache, somente volátil e com Steam fechado | Parcial | CLI `lib/dev_clean.sh`; GUI `steam-cache` apenas revisão, não limpa jogos, prefixos ou saves. |
| Cache FLUX ou cache geral de usuário | Parcial | GUI `flux-cache`/`user-cache` são revisão sem ação; CLI limpa apenas caches especificamente programados nos módulos, não uma limpeza genérica de FLUX ou ~/.cache. |
| GPU shaders Mesa, RADV, AppImage Mesa, NVIDIA | Só CLI | `lib/gpu_cache.sh`, `--skip-gpu`; a saúde/proteção NVIDIA na GUI **não** equivale a limpar shaders. |
| Miniaturas | Só CLI | `lib/thumbnail.sh`, `lib/user_maint.sh`. |
| Lixeira e idade mínima | Só CLI | `lib/system_extra.sh::clean_user_trash`, `--trash-max-age DAYS`, `--skip-trash`. |
| Atualização global npm, uv e skills Git | Só CLI | `lib/user_maint.sh`, `--update-tools` opt-in; sem botão na GUI. |
| Docker prune e Podman imagens pendentes/contêineres parados >7 dias | Só CLI | `lib/dev_clean.sh`, `--docker-prune`, `--podman-prune`, `--podman-prune-containers` opt-in; referência Podman no catálogo é revisão, não comando de container. |
| SQLite VACUUM de Codex/Antigravity ociosos e links quebrados em ~/.local/bin | Só CLI | `lib/dev_clean.sh`, `--vacuum-agent-dbs`, `--clean-broken-links` opt-in. |

### Diagnóstico e poda seletiva

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Diagnóstico preventivo convencional (uso disco/inodes, dpkg audit, reboot, unidades systemd falhas, snapshots Snap) | Parcial | CLI `lib/diagnostics.sh`, `--skip-diagnostics`. Saúde GUI usa `--json-audit`; não exibe relatório completo de disco/inodes, dpkg, todas as unidades falhas ou `snap saved`. |
| Auditoria estruturada de 76 regras e gate NVIDIA | GUI | Saúde/Seleção; `ucm.sh --json-audit`, `prune/planner.py`, `lib/gpu_health.sh`, `prune/catalog.json`. Estados presente/ausente/indeterminado, risco efetivo, bloqueio, tamanho quando conhecido, driver e motivo. |
| Seleção e explicitação de risco/consentimento/evidência | GUI | Seleção; `gui/controller.py` + catálogo/backend. Vermelho, revisão apenas, Snap sem inversa, ausente e indeterminado bloqueados; amarelo precisa confirmação e eventual declaração. |
| Poda de pacotes específicos IBus, hunspell pt-PT, SPICE e kernel excedente | GUI | Seleção/Simulação; seis IDs com ação `package`, condicionais a evidência, dependências, arquivo exato de restauração e Timeshift. Não é um desinstalador genérico. |
| Desativar unidades opcionais MOTD news e Ubuntu Report/Insights; entradas exatas Orca e Geoclue Demo | GUI | Seleção/Simulação; quatro IDs (`unit`, `reporting_units`, `autostart`); condição, confirmação e inversa auditada no backend. Não é gerenciador geral de serviços/autostart. |
| Eliminar apenas downloads APT .deb (irrecuperável) | GUI | Regra `apt-cache`; Seleção/Simulação; consentimento explícito, plano selado, sem remover pacote instalado. |
| Inventário Snap e itens apenas revisão/proteção | Parcial | Seis IDs com `snap_inventory` sem remoção suportada; outros 59 IDs sem ação de execução. A regra pode aparecer e explicar a trava, não autorizar exclusão. |
| Planejamento seletivo obrigatório, estimativas, dependências/rejeições, Timeshift pré-check | GUI | Simulação; CLI `--prune-plan`, `prune/transaction.py`. Sem criação manual de snapshot, espaço estimado não garantido. |
| Selo HMAC, autorização Polkit, execução granular, lock, snapshot validado, nonce, invalidação | GUI | Simulação → autorizar lote instalado; helper `seal` → `apply`, JSON stdin; a GUI só orquestra o backend. Fonte não instalada fica em leitura/simulação. |
| Histórico root + cópia sanitizada do usuário e reversão de operação registrada | GUI | Histórico; `prune/transaction.py`, helper `rollback`. Exibição só da cópia sanitizada; não navega histórico privilegiado, restaura snapshot inteiro, cache irrecuperável nem a manutenção normal. |

O catálogo tem 76 regras: 11 com ações de execução em princípio auditadas
(seis pacotes, duas entradas autostart, duas regras de unidades opcionais, um
cache APT); seis apenas inventário Snap e 59 sem ação. Isso **não** significa
11 executáveis na máquina: a auditoria e simulação avaliam cada condição.
Os 76 itens visíveis não equivalem a 76 funções de limpeza. O fluxo gráfico
foi exercitado com mocks/headless; a homologação real do backend em Actions
não inclui Polkit interativo, Timeshift real, GPU NVIDIA ou ciclo systemd
completo, conforme os limites já documentados.
