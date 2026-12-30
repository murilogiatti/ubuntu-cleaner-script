# UCM 2.2 — optional GUI / interface opcional

Dependencies: system Python 3, `python3-gi`, `gir1.2-gtk-4.0`, `gir1.2-adw-1`. Review and run `sudo ./install.sh --with-gui` only when ready to deploy. The installer checks all three packages and imports GTK/Adw; it invokes APT only for missing packages, after a positive interactive confirmation (no noninteractive install), with --no-install-recommends and --no-remove. Refusal or a failed dependency check aborts before writing UCM files. Default fresh install is CLI-only; an existing GUI is preserved on upgrade. Uninstall removes its launcher and desktop entry, retaining protected pruning history and keys.

Start **Ubuntu Cleaner & Maintainer** from the applications menu (never sudo), or `ucm-gui`. A checkout launched as normal user with `./gui/ucm-gui` can audit, simulate pruning and preview conventional maintenance but cannot authorize or execute. The GUI uses the system color scheme, English/pt-BR based on process locale, and translates catalogue conditions and common backend messages in pt-BR, retaining untranslated technical evidence verbatim.

1. **Health / Saúde**: read-only audit and NVIDIA gate. A failed audit invalidates selection and all plans.
2. **Selection / Seleção**: confirmed executable green items start checked; other items are off. Red, review-only, unsupported Snap, absent and indeterminate items are shown but cannot be selected. Yellow confirmation and non-use testimony are explicit per item; cache deletion requires its own irreversible consent. Selected non-kernel packages can separately authorize removal without an exact verified local reinstall archive; no UCM inverse is promised. No attestation is inferred.
3. **Simulation / Simulação**: submit the catalogue IDs to the existing unprivileged CLI. Show estimated sizes, affected dependencies/units, snapshot preflight, blocking reasons and plan digest. The Timeshift choice defaults to creation; explicit no-snapshot risk consent invalidates the last simulation and permits a fresh plan. If creation is chosen, any snapshot failure stops execution; there is no silent fallback. Any selection change invalidates the plan. Only a successful current plan can be authorized from the installed app. After a separate confirmation, pkexec invokes the existing protected helper to seal then apply using JSON stdin; no GUI runs as root. Cancellation or errors invalidate authorization; backend revalidates independently. Timeshift, NVIDIA and all operation safety rules remain backend responsibilities.
4. **History / Histórico**: read the per-user sanitized copy, show outcome and per-item reversibility; request rollback with only the run ID. Official history and execution state remain root-controlled. Irrecoverable cache and package removal without a verified archive are not offered as reversible; verified desktop entries, units and staged package archives retain individual inverses. A new audit is needed after an operation.
5. **Maintenance / Manutenção**: selected conventional CLI stages, normal-user dry-run, explicit admin authentication through the fixed helper action, streamed output, actual exit result and protected CLI report; read-only timer/service status. No autonomous maintenance from the UI.

The weekly timer and CLI remain independent; the GUI delegates selected conventional stages through the fixed maintenance bridge, never implements cleanup itself. Tests use mock transport and a headless GTK smoke with synthetic audit/history/maintenance and plan fixtures, no pkexec call. Existing hosted VM backend acceptance retains its previous limits (no real Timeshift, NVIDIA GPU, interactive pkexec, or full systemd lifecycle). Real interactive Polkit acceptance and a complete Timeshift-backed reversible batch remain separate deployment gates.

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
`get_dark()` on all five pages. It no longer calls `set_color_scheme()`.
A headless simulation is not a real GNOME session test.

## Matriz de cobertura (GUI 2.1 / CLI)

**GUI** = fluxo acessível pelas telas da aplicação (a ação real continua no
backend protegido). **Parcial** = apenas inventário, confirmação ou subconjunto
menor; não equivale à rotina de manutenção. **Só CLI** = não existe controle
equivalente na GUI. A GUI cobre a poda seletiva e as etapas convencionais padrão para o usuário atual.
Não configura o timer semanal nem expõe as operações convencionais de alto impacto. Os comandos de exemplo não
precisam ser executados para consultar esta matriz.

### Manutenção convencional e agendamento

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Manutenção convencional por etapas | GUI | Manutenção: mapeia categorias para as flags existentes `--skip-*`, usa `--yes` após confirmação explícita. O CLI interativo continua disponível; GUI não repete prompts etapa a etapa. |
| Simulação da manutenção normal e rastreamento Bash | Parcial | Manutenção: `ucm.sh --dry-run` como usuário normal, saída real do dry-run; `--verbose` e `--estimate-skipped` permanecem CLI. Não equivale à simulação de poda seletiva. |
| Usuário explícito, autodetectado ou todos os usuários elegíveis | Parcial | GUI usa somente UID do usuário da sessão/PKEXEC_UID, `--user UID` e `--skip-user`; CLI oferece qualquer usuário não-root elegível ou `--all-users`. |
| APT: índices, upgrade, autoremove | GUI | Manutenção: categoria APT inteira, `lib/apt_maint.sh`, `--skip-apt`. Não há seleção isolada de subcomando. |
| APT: cache de downloads | GUI | Manutenção: limpeza APT convencional (`apt-get clean`) dentro da categoria APT. Separadamente, Seleção/Simulação oferece a regra `apt-cache` verificada, com consentimento irrecuperável. |
| APT: purge de configs residuais e backups de fontes | Só CLI | `--purge-residual` para configs/backups, `lib/apt_maint.sh`; GUI não habilita essa opção. |
| APT: diretório i386 vazio sem arquitetura ativa | GUI (etapa APT) | Checagem e remoção condicional do diretório vazio em `lib/apt_maint.sh`; não remove arquitetura/pacote i386. |
| Snap: refresh e remoção de revisões antigas preservando reserva | GUI | Manutenção usa `lib/snap_clean.sh`, `--skip-snap`. Poda seletiva Snap continua só inventário, sem remoção de Snap completo ou revisão. |
| Flatpak sistema: update e runtimes sem uso | GUI | `lib/system_extra.sh::flatpak_maintenance`; `--skip-flatpak`. |
| Flatpak usuário: update, runtimes e caches de apps não abertos | GUI (com usuário selecionado) | `lib/system_extra.sh::flatpak_user_maintenance/clean_flatpak_user_cache`, `lib/user_maint.sh`; `--skip-flatpak`. |
| Journal: vacuum 3 dias/200 MB, crash/coredumps >7 dias | GUI | Manutenção: categoria Logs inteira, `lib/log_vacuum.sh`, `--skip-logs`; poda seletiva `journal` permanece só revisão. |
| `/var/tmp` e órfãos Ollama: avisos, não exclusão automática | GUI (saída/log da etapa) | `lib/log_vacuum.sh`, `lib/system_extra.sh::system_orphan_cleanup`, dentro de logs; delega /var/tmp ao tmpfiles. |
| Timer semanal systemd (cron fallback), configuração de usuário/drop-in | Parcial | Manutenção mostra estado, próximo/último disparo e resultado com data de término quando disponível; cron detectado sem histórico certo. Configuração e ativação continuam CLI, timer não chama GUI/poda seletiva. |
| Instalar/desinstalar/atualizar UCM, logrotate | Só CLI | `install.sh [--with-gui]`, `uninstall.sh`, `update.sh`, `lib/common.sh`, `logrotate_ucm`. Não há atualizador gráfico. |
| Log da manutenção, relatório Markdown/texto, delta de espaço por etapa | GUI | Manutenção transmite saída CLI, exibe resultado e relatório real produzido pela flag `--report` no caminho privado fixo; CLI ainda permite configurar caminho. A cópia local da última execução GUI não substitui histórico de outras execuções. |

### Limpeza e ferramentas do usuário

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Chrome, Chromium, Brave, Edge, Vivaldi, Opera, Firefox/LibreWolf: caches voláteis em perfis conhecidos, com proteção de processo | GUI (grupo usuário) | `lib/browser_cache.sh`, `lib/user_maint.sh`; não limpa histórico, cookies, senhas ou storage persistente. |
| Python (uv, pip, Poetry, PDM, Ruff, mypy, pre-commit), Node/JS (npm, npx, pnpm, yarn, bun, node-gyp, Electron), Rust, Go, Gradle/Maven | GUI | Manutenção: categoria Dev, `lib/dev_clean.sh`, `--skip-dev`; na poda seletiva, `dev-cache` permanece revisão sem ação. |
| VS Code, VSCodium, Cursor, Codex, Antigravity e Hydra Launcher (caches Electron/CLI, versões antigas Codex com reserva) | GUI | Manutenção: categoria Dev, `lib/dev_clean.sh`, proteções de processo existentes. |
| Steam HTTP/htmlcache, somente volátil e com Steam fechado | GUI | Manutenção: categoria Dev, `lib/dev_clean.sh`; poda seletiva `steam-cache` permanece revisão. Não limpa jogos, prefixos ou saves. |
| Cache FLUX ou cache geral de usuário | Parcial | GUI `flux-cache`/`user-cache` são revisão sem ação; CLI limpa apenas caches especificamente programados nos módulos, não uma limpeza genérica de FLUX ou ~/.cache. |
| GPU shaders Mesa, RADV, AppImage Mesa, NVIDIA | GUI (categoria GPU) | `lib/gpu_cache.sh`, `--skip-gpu`; a saúde/proteção NVIDIA na GUI **não** equivale a limpar shaders. |
| Miniaturas | GUI (grupo usuário) | `lib/thumbnail.sh`, `lib/user_maint.sh`. |
| Lixeira e idade mínima | Parcial | Manutenção seleciona lixeira com padrão seguro de 7 dias, `--skip-trash`; idade customizada só CLI `--trash-max-age DAYS`. |
| Atualização global npm, uv e skills Git | Só CLI | `lib/user_maint.sh`, `--update-tools` opt-in; sem botão na GUI. |
| Docker prune e Podman imagens pendentes/contêineres parados >7 dias | Só CLI | `lib/dev_clean.sh`, `--docker-prune`, `--podman-prune`, `--podman-prune-containers` opt-in; referência Podman no catálogo é revisão, não comando de container. |
| SQLite VACUUM de Codex/Antigravity ociosos e links quebrados em ~/.local/bin | Só CLI | `lib/dev_clean.sh`, `--vacuum-agent-dbs`, `--clean-broken-links` opt-in. |

### Diagnóstico e poda seletiva

| Função existente | Cobertura | Localização / limite |
|---|---|---|
| Diagnóstico preventivo convencional (uso disco/inodes, dpkg audit, reboot, unidades systemd falhas, snapshots Snap) | GUI | Manutenção: categoria Diagnósticos, saída de `lib/diagnostics.sh` em log/relatório e dry-run. Saúde da poda usa `--json-audit` separadamente. |
| Auditoria estruturada de 79 regras e gate NVIDIA | GUI | Saúde/Seleção; `ucm.sh --json-audit`, `prune/planner.py`, `lib/gpu_health.sh`, `prune/catalog.json`. Estados presente/ausente/indeterminado, risco efetivo, bloqueio, tamanho quando conhecido, driver e motivo. |
| Seleção e explicitação de risco/consentimento/evidência | GUI | Seleção; `gui/controller.py` + catálogo/backend. Vermelho, revisão apenas, Snap sem inversa, ausente e indeterminado bloqueados; amarelo precisa confirmação e eventual declaração. |
| Poda de pacotes específicos IBus, hunspell pt-PT, SPICE e kernel excedente | GUI | Seleção/Simulação; seis IDs com ação `package`, condicionais a evidência, dependências e decisão explícita sobre snapshot; pacote não-kernel sem arquivo exato de restauração exige consentimento por item e não tem inversa; kernel exige arquivo exato. Não é um desinstalador genérico. |
| Desativar unidades opcionais MOTD news e Ubuntu Report/Insights; entradas exatas Orca e Geoclue Demo | GUI | Seleção/Simulação; quatro IDs (`unit`, `reporting_units`, `autostart`); condição, confirmação e inversa auditada no backend. Não é gerenciador geral de serviços/autostart. |
| Eliminar apenas downloads APT .deb (irrecuperável) | GUI | Regra `apt-cache`; Seleção/Simulação; consentimento explícito, plano selado, sem remover pacote instalado. |
| Inventário Snap e itens apenas revisão/proteção | Parcial | Seis IDs com `snap_inventory` sem remoção suportada; outros 62 IDs sem ação de execução. A regra pode aparecer e explicar a trava, não autorizar exclusão. |
| Planejamento seletivo obrigatório, estimativas, dependências/rejeições, Timeshift pré-check | GUI | Simulação; CLI `--prune-plan`, `prune/transaction.py`. Sem criação manual de snapshot, espaço estimado não garantido. |
| Selo HMAC, autorização Polkit, execução granular, lock, snapshot validado quando escolhido, nonce, invalidação | GUI | Simulação → autorizar lote instalado; helper `seal` → `apply`, JSON stdin; a GUI só orquestra o backend. Fonte não instalada fica em leitura/simulação. |
| Histórico root + cópia sanitizada do usuário e reversão de operação registrada | GUI | Histórico; `prune/transaction.py`, helper `rollback`. Exibição só da cópia sanitizada; não navega histórico privilegiado, restaura snapshot inteiro, cache irrecuperável, pacote sem arquivo de reinstalação nem a manutenção normal. |

O catálogo tem 79 regras: 11 com ações de execução em princípio auditadas
(seis pacotes, duas entradas autostart, duas regras de unidades opcionais, um
cache APT); seis apenas inventário Snap e 62 sem ação. Isso **não** significa
11 executáveis na máquina: a auditoria e simulação avaliam cada condição.
Os 79 itens visíveis não equivalem a 79 funções de limpeza. O fluxo gráfico
foi exercitado com mocks/headless; a homologação real do backend em Actions
não inclui Polkit interativo, Timeshift real, GPU NVIDIA ou ciclo systemd
completo, conforme os limites já documentados.

## Ponte de manutenção 2.1 — contrato e limites

A fonte única das etapas é `lib/maintenance_bridge.py::CATEGORIES/FLAGS`,
que traduz IDs fechados nas flags já existentes de `ucm.sh`. APT, Snap,
Flatpak, logs, grupo usuário (navegadores e miniaturas), Dev, GPU, lixeira e
diagnósticos são as nove categorias. Dev, GPU e lixeira exigem o grupo usuário;
Flatpak usa escopo de sistema e, quando o grupo usuário está ativo, também o
escopo do usuário. A GUI começa somente com diagnósticos selecionado. Sem flag
inventada, comando livre, outro usuário, --all-users, purge residual, atualização
de ferramentas, Docker/Podman, VACUUM, limpeza de links quebrados, idade arbitrária
de lixeira ou mudança de timer. Essas opções continuam no CLI.

- **Prévia informativa:** ponte normal-user, `--dry-run --yes --user UID` e flags de exclusão. O CLI descreve ações/diagnósticos; não resolve lista exata de remoções nem estima espaço de manutenção. A prévia captura estado antes/depois: boot, identidade do usuário, inventário dpkg, Snap quando selecionado (coleção canônica) e hash dos arquivos fixos do CLI/helper. Divergência exige nova prévia. Não escreve relatório privilegiado. Alterar qualquer seleção invalida a prévia; uma prévia com falha bloqueia execução.
- **Executar:** confirmação que enumera etapas, seguida de autenticação
  administrativa ativa em duas etapas no helper existente (`maintenance-seal` e `maintenance`).
  Primeiro, o selo HMAC de propósito exclusivo maintenance vincula UID, categorias, idioma, consentimento, estado da prévia e nonce de uso único, validade 600s. Depois, revalidação integral do estado e consumo atômico O_EXCL, fsync do recibo, antes da primeira ação. Sem confiança apenas em TTL; replay/adulteração/alteração de estado recusados.
  O helper valida UID e árvore instalada root:root; segura `/run/ucm.lock` até o subprocesso terminar. O CLI recebe somente o descriptor herdado, compara inode, tipo, proprietário, modo e número de links e mantém flock no mesmo arquivo; timer/CLI/poda não sobrepõem execução. Lock é do kernel, arquivo remanescente depois de queda não é bloqueio; não remover arquivo manualmente. A manutenção convencional original não é um plano seletivo reversível: selo não implica snapshot ou rollback; travas da poda continuam separadas. CLI convencional pode atualizar/remover pacotes; Snap selecionado executa a limpeza das revisões desativadas antigas com reserva como no CLI `--yes` (não existe flag --auto).
- **Progresso/resultado:** spinner e transmissão da saída real (NDJSON do
  adaptador, sem interpretar percentuais); código de saída real. O CLI usa
  o log convencional e gera relatório próprio em
  `/var/lib/ucm/maintenance/<run_id>/report.md`, pasta root:root 0700. Até
  512 KiB do relatório daquela execução são exibidos; caminho fixo gerado pelo helper, pasta UUID root:root 0700, arquivo regular root:root 0600/0640, inode verificado, O_NOFOLLOW/O_NONBLOCK, sem links múltiplos ou caminho arbitrário da GUI. Não lê arquivos em /var/log/ubuntu-cleaner/ nem aceita um caminho do usuário; cópia local da última
  execução em `~/.local/state/ucm/maintenance/latest.json` é não-autoritativa.
  Se interrupção/falha impedir o relatório, não fabricamos relatório.
  Timer/serviço são consultados via systemctl show sem root; sem timestamp de
  término, o último resultado é indeterminado. Execuções CLI manuais/cron não
  possuem histórico estruturado de status acessível na GUI.
- **Cancelamento:** somente antes da autorização. CLI não dispõe de protocolo
  seguro de interrupção de apt/dpkg/Snap/Flatpak; por isso não enviamos kill/timeout
  a um processo em execução. A interface bloqueia fechamento enquanto ocupa o
  backend. Se a GUI perder conexão, não se promete cancelamento; o adaptador
  continua drenando a saída quando o pipe fecha e o CLI preserva suas travas.
- **Testes:** unitários mockam toda execução privilegiada e verificam mapeamento,
  confirmação, injeção/paths, invalidação, relatório e histórico. Smoke renderiza
  cinco telas em ambos os temas, sem pkexec. CI hospedada mantém a validação
  seletiva anterior e acrescenta prévia e execução **somente diagnósticos**, com
  helper instalado e sudo substituindo Polkit, validação do relatório privado e
  comparação do estado de pacotes; não executa manutenção mutante para validar
  a GUI. Homologação interativa Polkit e manutenção convencional mutante seguem
  fora desta etapa.

### Ubuntu 26.04 GNOME e launcher

O [manifesto Desktop amd64 26.04.1](https://releases.ubuntu.com/26.04/ubuntu-26.04.1-desktop-amd64.manifest)
lista `libgtk-4-1:amd64` 4.22.4+ds-0ubuntu0.1,
`libadwaita-1-0:amd64` 1.9.1-0ubuntu0.1,
`gir1.2-gtk-4.0:amd64`, `gir1.2-adw-1:amd64` e `python3-gi` 3.56.2-1.
Não presumimos que toda instalação minimal/customizada os preserva: detectamos.
No G15 Ubuntu 26.04.1, a consulta dpkg confirmou todos os cinco instalados e o import funcionou. Nenhum APT foi chamado para isso.

`sudo ./install.sh --with-gui` é o comando único da 2.1. Se faltar algum pacote,
a lista é mostrada e só uma confirmação interativa positiva chama APT, sem
recomendações e sem remoções. Se todos estiverem instalados, não há instalação
de dependências. O instalador mantém verificações root/path, e o timer semanal
continua habilitado por padrão como antes. Para teste do clone,
`./gui/ucm-gui --check-launcher` comprova o caminho e `./gui/ucm-gui` abre
somente prévia/auditoria. No caminho instalado `/usr/local/bin/ucm-gui`, o
launcher exige o destino fixo `/usr/local/lib/ucm/gui/app.py`, sem fallback;
o clone jamais ganha acesso ao helper privilegiado. O índice Git e a CI
exigem modo 100755 para entrypoints diretos.

## Ampliação 2.2

A manutenção convencional de usuário inclui agora caches voláteis conhecidos dos Snaps Firefox, Chromium e Brave sob `common/.cache`, sem limpar histórico, cookies, perfis, downloads ou credenciais. Usa os mesmos guardas de processo fechado, caminhos seguros e dry-run; a limpeza é irrecuperável. Os três novos itens do catálogo são somente inventário/revisão, sem ação seletiva privilegiada. Flatpak mantém a cobertura de cache de aplicativos existente, sem duplicação. Veja [pesquisa e escolhas](RESEARCH-2.2.md).
