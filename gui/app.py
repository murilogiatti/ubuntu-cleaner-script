#!/usr/bin/python3
"""Optional GTK4/libadwaita frontend. Never run as root."""
import datetime
import os
from pathlib import Path
import sys
import threading

import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gio, GLib, Gtk
sys.path.insert(0, str(Path(__file__).resolve().parent))
from controller import Controller, read_history, rollback_available
from maintenance import MaintenanceController, CATEGORIES, USER_CHILDREN, MAX_TRANSCRIPT

PT = (os.environ.get("LANGUAGE") or os.environ.get("LC_ALL") or os.environ.get("LC_MESSAGES") or os.environ.get("LANG", "")).lower().startswith("pt")


def tr(en, pt):
    return pt if PT else en


PT_TEXT = {
    'No NVIDIA GPU detected; gate not applicable.': 'Nenhuma GPU NVIDIA detectada; proteção não aplicável.',
    'Cannot verify PCI hardware; pruning would be blocked.': 'Não foi possível verificar o hardware PCI; poda bloqueada.',
    'NVIDIA GPU detected but nvidia-smi is unavailable.': 'GPU NVIDIA detectada, mas nvidia-smi indisponível.',
    'nvidia-smi failed; verify the driver before pruning.': 'nvidia-smi falhou; verifique o driver antes da poda.',
    'NVIDIA driver/library version mismatch; reboot and audit again.': 'Versões do driver e bibliotecas NVIDIA incompatíveis; reinicie e audite novamente.',
    'Could not verify all NVIDIA driver versions.': 'Não foi possível verificar todas as versões do driver NVIDIA.',
    'Loaded NVIDIA module and reported driver version differ or cannot be verified.': 'O módulo NVIDIA carregado difere da versão informada ou não pode ser verificado.',
    'A reboot is pending; reboot and audit again.': 'Reinicialização pendente; reinicie e audite novamente.',
    'Cannot verify NVIDIA service health.': 'Não foi possível verificar a saúde dos serviços NVIDIA.',
    'An NVIDIA service reports failure; investigate before pruning.': 'Um serviço NVIDIA falhou; investigue antes de podar.',
    'NVIDIA driver, loaded module and service checks passed.': 'Driver, módulo carregado e serviços NVIDIA verificados.',
    'Could not read the NVIDIA gate': 'Não foi possível ler a proteção NVIDIA.',
    'NVIDIA gate could not be read; pruning would be blocked.': 'Não foi possível ler a proteção NVIDIA; poda bloqueada.',
    'Fixture: NVIDIA checks passed': 'Demonstração: verificações NVIDIA aprovadas',
    'Fixture: NVIDIA driver/library mismatch': 'Demonstração: incompatibilidade entre driver e bibliotecas NVIDIA',
'APT download cache': 'Cache de downloads APT',
 'Hunspell Portuguese (Portugal)': 'Hunspell português (Portugal)',
 'SPICE guest agent': 'Agente convidado SPICE',
 'Orca autostart': 'Inicialização automática do Orca',
 'Geoclue Demo autostart': 'Inicialização automática do Geoclue Demo',
 'MOTD news': 'Notícias MOTD',
 'Excess Snap revisions': 'Revisões Snap excedentes',
 'Excess kernels': 'Kernels excedentes',
 'Old journal': 'Journal antigo',
 'Steam caches': 'Caches da Steam',
 'Development caches': 'Caches de desenvolvimento',
 'FLUX caches': 'Caches FLUX',
 'User cache': 'Cache do usuário',
 'Bluetooth service': 'Serviço Bluetooth',
 'GNOME Remote Desktop': 'Área de trabalho remota GNOME',
 'Epson ESC/P-R driver': 'Driver Epson ESC/P-R',
 'Ubuntu desktop minimal': 'Ubuntu desktop mínimo',
 'HWE kernel metapackages': 'Metapacotes de kernel HWE',
 'Running and reserve kernels': 'Kernels em uso e reserva',
 'NVIDIA power and sleep services': 'Serviços NVIDIA de energia e suspensão',
 'Snapd / Snap Store / active bases': 'Snapd / Snap Store / bases ativas',
 'BlueZ package': 'Pacote BlueZ',
 'Livepatch / Ubuntu Advantage (detached only)': 'Livepatch / Ubuntu Advantage (somente desconectado)',
 'Livepatch / Ubuntu Advantage (active or unknown)': 'Livepatch / Ubuntu Advantage (ativo ou indeterminado)',
 'Confirm input method is unused.': 'Confirme que o método de entrada não é utilizado.',
 'Confirm pt-PT is unused and pt-BR remains installed.': 'Confirme que pt-PT não é utilizado e pt-BR permanece '
                                                         'instalado.',
 'Confirm this system does not use SPICE.': 'Confirme que este sistema não utiliza SPICE.',
 'Confirm assistive technology is not required.': 'Confirme que a tecnologia assistiva não é necessária.',
 'Confirm the demo agent is unused; do not remove Geoclue.': 'Confirme que o agente de demonstração não é '
                                                             'utilizado; não remova o Geoclue.',
 'Confirm optional news only.': 'Confirme que são apenas notícias opcionais.',
 'Confirm only optional reporting components.': 'Confirme que são somente componentes opcionais de relatório.',
 'Downloaded .deb files only; no package removal.': 'Somente arquivos .deb baixados, sem remoção de pacotes.',
 'Preserve active revision and previous reserve; verify candidates before promotion.': 'Preserve a revisão ativa '
                                                                                       'e a reserva anterior; '
                                                                                       'verifique os candidatos '
                                                                                       'antes de aprovar.',
 'Preserve running and previous known-good kernel and kernel metapackages; verify candidates before promotion.': 'Preserve '
                                                                                                                 'o '
                                                                                                                 'kernel '
                                                                                                                 'em '
                                                                                                                 'uso, '
                                                                                                                 'o '
                                                                                                                 'anterior '
                                                                                                                 'com '
                                                                                                                 'boot '
                                                                                                                 'validado '
                                                                                                                 'e '
                                                                                                                 'os '
                                                                                                                 'metapacotes; '
                                                                                                                 'verifique '
                                                                                                                 'os '
                                                                                                                 'candidatos '
                                                                                                                 'antes '
                                                                                                                 'de '
                                                                                                                 'aprovar.',
 'Confirm retention and preserve recent diagnostics.': 'Confirme a retenção e preserve diagnósticos recentes.',
 'Verify disposable caches, never games, prefixes or saves.': 'Verifique caches descartáveis, nunca jogos, '
                                                              'prefixos ou saves.',
 'Verify disposable caches; preserve projects, environments and credentials.': 'Verifique caches descartáveis; '
                                                                               'preserve projetos, ambientes e '
                                                                               'credenciais.',
 'Verify disposable cache only; preserve models and outputs.': 'Verifique somente cache descartável; preserve '
                                                               'modelos e resultados.',
 'Review per application; do not clear ~/.cache indiscriminately.': 'Revise por aplicativo; não limpe ~/.cache '
                                                                    'indiscriminadamente.',
 'Confirm service, hardware, accessibility, remote access or workflow dependency is unused before approval.': 'Confirme '
                                                                                                              'que '
                                                                                                              'não '
                                                                                                              'há '
                                                                                                              'uso '
                                                                                                              'do '
                                                                                                              'serviço, '
                                                                                                              'hardware, '
                                                                                                              'acessibilidade, '
                                                                                                              'acesso '
                                                                                                              'remoto '
                                                                                                              'ou '
                                                                                                              'dependência '
                                                                                                              'de '
                                                                                                              'trabalho '
                                                                                                              'antes '
                                                                                                              'da '
                                                                                                              'aprovação.',
 'Confirm application is unused and data is backed up.': 'Confirme que o aplicativo não é utilizado e os dados '
                                                         'estão em backup.',
 'Confirm unused application or development dependency; preserve user data.': 'Confirme que o aplicativo ou a '
                                                                              'dependência de desenvolvimento não '
                                                                              'é utilizada; preserve os dados do '
                                                                              'usuário.',
 'Only if subscription is independently confirmed detached; otherwise protected.': 'Somente se a desconexão da '
                                                                                   'assinatura for confirmada de '
                                                                                   'forma independente; caso '
                                                                                   'contrário, protegido.',
 'Do not prune.': 'Não podar.',
 'Only exact system desktop entry; refuse user overrides and require all-user non-use evidence.': 'Somente '
                                                                                                  'entrada exata '
                                                                                                  'do sistema; '
                                                                                                  'recusa '
                                                                                                  'substituições '
                                                                                                  'do usuário e '
                                                                                                  'exige prova de '
                                                                                                  'não uso por '
                                                                                                  'todos os '
                                                                                                  'usuários.',
 'No supported exact offline inverse for revision removal; inventory and reserve simulation only.': 'Sem inversão '
                                                                                                    'offline '
                                                                                                    'exata para '
                                                                                                    'remoção da '
                                                                                                    'revisão; '
                                                                                                    'apenas '
                                                                                                    'inventário e '
                                                                                                    'simulação de '
                                                                                                    'reserva.',
 'No supported exact offline inverse for removal; inventory and revision evidence only.': 'Sem inversão offline '
                                                                                          'exata para remoção; '
                                                                                          'apenas inventário e '
                                                                                          'evidências de revisão.',
 'No narrowly verified disposable-file action in this release.': 'Sem ação verificada para arquivos descartáveis '
                                                                 'nesta versão.',
 'Review only; confirmation does not grant an executable action.': 'Somente revisão; a confirmação não libera '
                                                                   'execução.',
 'Ubuntu Pro detachment has not been verified; active protection must remain.': 'A desconexão do Ubuntu Pro não '
                                                                                'foi verificada; a proteção deve '
                                                                                'permanecer.',
 'Desktop integration.': 'Integração da área de trabalho.',
 'Future kernel security updates.': 'Atualizações futuras de segurança do kernel.',
 'Boot safety; running and previous known-good kernel always protected.': 'Segurança de inicialização; kernel '
                                                                          'atual e anterior validado sempre '
                                                                          'protegidos.',
 'Hybrid graphics, CUDA and gaming.': 'Gráficos híbridos, CUDA e jogos.',
 'Power and suspend/resume.': 'Energia, suspensão e retomada.',
 'Notebook-specific management.': 'Gerenciamento específico do notebook.',
 'Thermal, power and graphics management.': 'Gerenciamento térmico, de energia e de gráficos.',
 'Required connectivity.': 'Conectividade necessária.',
 'Firewall and security updates.': 'Firewall e atualizações de segurança.',
 'Firmware updates.': 'Atualizações de firmware.',
 'Snap infrastructure and active bases.': 'Infraestrutura Snap e bases ativas.',
 'Desktop security integration.': 'Integração da segurança da área de trabalho.',
 'GNOME desktop integration.': 'Integração da área de trabalho GNOME.',
 'Audio and application integration.': 'Integração de áudio e aplicativos.',
 'Bluetooth hardware and peripherals; service reviewed separately.': 'Hardware e periféricos Bluetooth; serviço '
                                                                     'revisado separadamente.',
 'Storage, device access and permissions.': 'Armazenamento, acesso a dispositivos e permissões.',
 'AppImage and Android development.': 'AppImage e desenvolvimento Android.',
 'Active or unverified Ubuntu Pro protection must not be pruned.': 'Não pode ser removida a proteção Ubuntu Pro '
                                                                   'ativa ou não verificada.',
 'Protected rule': 'Regra protegida',
 'No audited executable action': 'Sem ação executável auditada',
 'Absent or indeterminate': 'Ausente ou indeterminado',
 'Positive evidence not verified': 'Evidência positiva não verificada',
 'red rule is locked': 'Regra vermelha travada',
 'yellow confirmation required': 'Confirmação amarela obrigatória',
 'explicit non-use evidence required': 'Declaração explícita de não uso obrigatória',
 'explicit optional-service evidence required': 'Declaração explícita sobre serviço opcional obrigatória',
 'all-user non-use evidence required': 'Declaração de não uso por todos os usuários obrigatória',
 'cache deletion requires explicit irrecoverable authorization': 'Exclusão do cache exige autorização explícita '
                                                                 'de irreversibilidade',
 'Timeshift unavailable or unconfigured; snapshot required': 'Timeshift indisponível ou não configurado; snapshot '
                                                             'obrigatório',
 'no verified APT downloads': 'Nenhum download APT verificado',
 'no audited action': 'Sem ação auditada',
 'cache removal may destroy inverse archives; separate plans': 'A exclusão do cache pode destruir arquivos de '
                                                               'reversão; separe os planos',
 'complete': 'Concluído',
 'failed': 'Falhou',
 'preparing': 'Preparando',
 'rolled_back': 'Revertido',
 'rollback_partial': 'Reversão parcial',
 'rollback_failed': 'Falha na reversão',
 'rollback_in_progress': 'Reversão em andamento',
 'attempted': 'Tentado',
 'restored': 'Restaurado',
 'irrecoverable': 'Irrecuperável',
 'none_irrecoverable': 'Sem reversão (irrecuperável)',
 'snapshot_restore': 'Restaurar estado do snapshot',
 'Firefox Snap volatile browser cache': 'Cache volátil do Firefox Snap',
 'Chromium Snap volatile browser cache': 'Cache volátil do Chromium Snap',
 'Brave Snap volatile browser cache': 'Cache volátil do Brave Snap',
 'Inspect volatile browser caches only; use user maintenance with the browser closed.': 'Revise apenas caches voláteis; use a manutenção de usuário com o navegador fechado.',
 'Review only in selective pruning; handled by ordinary user maintenance with path and process guards.': 'Somente revisão na poda seletiva; manutenção de usuário verifica caminhos e processos.',
 'restore_desktop_entry': 'Restaurar arquivo de início automático',
 'Timeshift unavailable or unconfigured; choose explicit no-snapshot consent or configure Timeshift': 'Timeshift indisponível ou não configurado; aceite explicitamente o risco sem snapshot ou configure o Timeshift',
 'exact local APT archive unavailable; explicit package-specific irreversible consent required': 'Arquivo APT local exato indisponível; é necessário consentir especificamente com remoção sem reversão',
 'exact local APT archive required for kernel': 'Para kernel, o arquivo APT local exato continua obrigatório',
 'reinstall_pkg': 'Reinstalar pacote',
 'reenable_unit': 'Restaurar unidade',
 'apt_cache': 'Cache APT',
 'package': 'Pacote',
 'unit': 'Unidade',
 'autostart': 'Início automático'}


def localized(text):
    return PT_TEXT.get(str(text), str(text)) if PT else str(text)


def label(text, css=None, wrap=True):
    obj = Gtk.Label(label=str(text), xalign=0, wrap=wrap, selectable=False)
    if css:
        obj.add_css_class(css)
    return obj


def button(text, callback, css=None):
    obj = Gtk.Button(label=text)
    obj.connect("clicked", callback)
    if css:
        obj.add_css_class(css)
    return obj


def box(vertical=True, spacing=10):
    return Gtk.Box(orientation=Gtk.Orientation.VERTICAL if vertical else Gtk.Orientation.HORIZONTAL, spacing=spacing)


def card():
    b = box()
    b.add_css_class("card")
    for side in ("top", "bottom", "start", "end"):
        getattr(b, "set_margin_" + side)(4)
    inner = box(spacing=6)
    for side in ("top", "bottom", "start", "end"):
        getattr(inner, "set_margin_" + side)(10)
    b.append(inner)
    return b, inner


def size(value):
    return tr("Unknown", "Desconhecido") if type(value) is not int else f"{value / (1024 * 1024):,.1f} MiB"


def risk_name(risk):
    return {"green": tr("Green", "Verde"), "yellow": tr("Yellow", "Amarelo"), "red": tr("Red", "Vermelho")}.get(risk, risk)


class Window(Adw.ApplicationWindow):
    def __init__(self, application, controller=None, history_reader=read_history, autoload=True, maintenance_controller=None):
        super().__init__(application=application, title="Ubuntu Cleaner & Maintainer", default_width=1060, default_height=760)
        self.ctrl = controller or Controller()
        self.history_reader = history_reader
        self.maint = maintenance_controller or MaintenanceController(language="pt_BR" if PT else "en")
        self.busy = False
        self.latest_result = None
        self.connect("close-request", lambda *_: self.busy)
        outer = box(spacing=0)
        header = Adw.HeaderBar()
        header.set_title_widget(Adw.WindowTitle(title="Ubuntu Cleaner & Maintainer", subtitle="2.2 · " + tr("Maintenance & selective pruning", "Manutenção e poda seletiva")))
        outer.append(header)
        self.stack = Gtk.Stack(transition_type=Gtk.StackTransitionType.NONE)
        self.pages = {}
        for name, title in (("health", tr("Health", "Saúde")), ("select", tr("Selection", "Seleção")),
                            ("plan", tr("Simulation", "Simulação")), ("history", tr("History", "Histórico")),
                            ("maintenance", tr("Maintenance", "Manutenção"))):
            contents = box(spacing=12)
            for side in ("top", "bottom", "start", "end"):
                getattr(contents, "set_margin_" + side)(22)
            scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER, vexpand=True)
            scroll.set_child(contents)
            self.pages[name] = contents
            self.stack.add_titled(scroll, name, title)
        switch = Gtk.StackSwitcher(stack=self.stack, halign=Gtk.Align.CENTER)
        switch.set_margin_top(10)
        switch.set_margin_bottom(4)
        outer.append(switch)
        self.spinner = Gtk.Spinner()
        header.pack_end(self.spinner)
        self.status = label("", "dim-label")
        self.status.set_margin_start(16)
        self.status.set_margin_end(16)
        self.status.set_margin_bottom(8)
        outer.append(self.stack)
        outer.append(self.status)
        self.set_content(outer)
        self.stack.connect("notify::visible-child-name", self.maintenance_page_opened)
        self.render_all()
        if autoload:
            GLib.idle_add(self.refresh)

    def clear(self, name, title, subtitle):
        p = self.pages[name]
        while child := p.get_first_child():
            p.remove(child)
        p.append(label(title, "title-1"))
        p.append(label(subtitle, "dim-label"))
        return p

    def report(self, message):
        self.status.set_text(localized(message))

    def work(self, operation, done):
        if self.busy:
            return
        self.busy = True
        self.stack.set_sensitive(False)
        self.spinner.start()
        self.report(tr("Working… Please wait.", "Processando… Aguarde."))
        def worker():
            try:
                value, error = operation(), None
            except Exception as exc:
                value, error = None, str(exc)
            GLib.idle_add(finish, value, error)
        def finish(value, error):
            self.busy = False
            self.spinner.stop()
            self.stack.set_sensitive(True)
            if error:
                self.report(error)
                self.render_all()
            else:
                try:
                    done(value)
                    self.report(tr("Ready", "Pronto"))
                except Exception as exc:
                    self.report(str(exc))
                    self.render_all()
            return False
        threading.Thread(target=worker, daemon=True).start()

    def refresh(self, *_):
        # Discard stale audit and simulation even if the new read fails.
        self.ctrl.reset_audit()
        def done(audit):
            self.ctrl.accept_audit(audit)
            self.render_all()
        self.work(self.ctrl.backend.audit, done)
        return False

    def render_all(self):
        self.render_health()
        self.render_selection()
        self.render_plan()
        self.render_history()
        self.render_maintenance()

    def maintenance_page_opened(self, *_):
        if self.stack.get_visible_child_name() == "maintenance" and self.maint.system_status is None and not self.busy:
            self.refresh_maintenance()

    def refresh_maintenance(self, *_):
        self.work(self.maint.refresh_status, lambda _: self.render_maintenance())

    def render_maintenance(self):
        p = self.clear("maintenance", tr("Conventional maintenance", "Manutenção convencional"),
                       tr("Choose existing CLI stages, preview, then explicitly authorize. Separate from selective pruning.",
                          "Escolha as etapas do CLI, simule e autorize expressamente. Separado da poda seletiva."))
        c, b = card()
        status_header = box(False)
        title = label(tr("Weekly timer & last known run", "Timer semanal e última execução conhecida"), "title-2")
        title.set_hexpand(True)
        status_header.append(title)
        status_header.append(button(tr("Refresh status", "Atualizar estado"), self.refresh_maintenance))
        b.append(status_header)
        status = self.maint.system_status or {}
        timer = status.get("timer") or {}
        service = status.get("service") or {}
        if timer.get("LoadState") == "loaded":
            b.append(label(tr("Timer: ", "Timer: ") + f"{timer.get('ActiveState') or '?'} · {timer.get('UnitFileState') or '?'}"))
            b.append(label(tr("Next / last trigger: ", "Próximo / último disparo: ") + f"{timer.get('NextElapseUSecRealtime') or '—'} / {timer.get('LastTriggerUSec') or '—'}"))
            if service.get("ExecMainExitTimestamp") and service["ExecMainExitTimestamp"] not in {"n/a", "—"}:
                b.append(label(tr("Last systemd service result: ", "Último resultado do serviço systemd: ") + f"{service.get('Result') or '—'} · {service['ExecMainExitTimestamp']}"))
            else:
                b.append(label(tr("Last service execution unknown (no exit timestamp).", "Última execução do serviço indeterminada (sem data de término).")))
        elif status.get("cron_present"):
            b.append(label(tr("Cron fallback present; last run time is unavailable.", "Cron alternativo presente; data da última execução indisponível.")))
        else:
            b.append(label(tr("Timer state unknown or not installed.", "Timer indeterminado ou não instalado.")))
        if self.maint.last:
            last = self.maint.last
            try:
                when = datetime.datetime.fromtimestamp(last["finished_at"]).astimezone().strftime("%Y-%m-%d %H:%M")
            except (KeyError, TypeError, ValueError, OverflowError, OSError):
                when = "—"
            b.append(label(tr("Last GUI run (local copy): ", "Última execução pela GUI (cópia local): ") + f"{when} · " + tr("exit ", "saída ") + str(last.get("exit_code", "?"))))
        else:
            b.append(label(tr("No recorded GUI run. Direct CLI/cron history is not inferred.", "Nenhuma execução pela GUI registrada. Histórico CLI/cron não é inferido."), "dim-label"))
        p.append(c)
        c, b = card()
        b.append(label(tr("Choose stages", "Escolher etapas"), "title-2"))
        names = {
            "apt": tr("APT: update, upgrade, autoremove, cache", "APT: índices, upgrade, autoremove, cache"),
            "snap": tr("Snap: refresh and old revisions", "Snap: atualizar e revisões antigas"),
            "flatpak": tr("Flatpak: system (+ selected user)", "Flatpak: sistema (+ usuário escolhido)"),
            "logs": tr("Journal, old crash reports", "Journal e relatórios de falha antigos"),
            "user": tr("Current user: browsers + thumbnails", "Usuário atual: navegadores + miniaturas"),
            "dev": tr("Development and Steam caches", "Caches de desenvolvimento e Steam"),
            "gpu": tr("GPU shader caches", "Caches de shaders GPU"),
            "trash": tr("Trash older than 7 days", "Lixeira com mais de 7 dias"),
            "diagnostics": tr("Read-only system diagnostics", "Diagnóstico do sistema somente leitura"),
        }
        self.maintenance_names = names
        grid = Gtk.Grid(column_spacing=12, row_spacing=3, column_homogeneous=True)
        checks = {}
        updating = False
        def changed(widget, key):
            nonlocal updating
            if updating:
                return
            self.maint.select(key, widget.get_active())
            updating = True
            for k, check in checks.items():
                check.set_active(k in self.maint.categories)
            updating = False
            preview_button.set_sensitive(bool(self.maint.categories))
            execute_button.set_sensitive(self.maint.can_execute)
            self.maint_state.set_text(tr("Selection changed; run a new preview.", "Seleção alterada; faça uma nova prévia."))
        for i, key in enumerate(CATEGORIES):
            check = Gtk.CheckButton(label=names[key], active=key in self.maint.categories)
            check.connect("toggled", changed, key)
            checks[key] = check
            grid.attach(check, i % 3, i // 3, 1, 1)
        b.append(grid)
        b.append(label(tr("Only standard CLI stages. User scope is your session; optional high-impact flags remain CLI-only.",
                          "Somente etapas padrão do CLI. Escopo do usuário é sua sessão; opções de alto impacto permanecem no CLI."), "dim-label"))
        p.append(c)
        controls = box(False)
        preview_button = button(tr("Informational preview", "Prévia informativa"), lambda *_: self.run_maintenance_preview(), "suggested-action")
        preview_button.set_sensitive(bool(self.maint.categories))
        execute_button = button(tr("Execute now", "Executar agora"), lambda *_: self.confirm_maintenance(), "destructive-action")
        execute_button.set_sensitive(self.maint.can_execute)
        preview_button.set_hexpand(True)
        execute_button.set_hexpand(True)
        controls.append(preview_button)
        controls.append(execute_button)
        p.append(controls)
        if self.maint.latest_result:
            state = tr("Execution exit: ", "Resultado (código de saída): ") + str(self.maint.latest_result.get("exit_code"))
            if self.maint.latest_result.get("exit_code") == 3:
                state = tr("Partial completion. Check log.", "Conclusão parcial. Consulte o log.")
        elif self.maint.preview_result is not None:
            state = tr("Preview exit: ", "Prévia (código de saída): ") + str(self.maint.preview_result.get("exit_code"))
        else:
            state = tr("Informational preview required before execution.", "Prévia informativa obrigatória antes da execução.")
        self.maint_state = label(state, "heading")
        p.append(self.maint_state)
        p.append(label(tr("CLI dry-run: actions/diagnostics only; no exact list or removal estimate.", "Dry-run do CLI: ações/diagnóstico, sem lista exata ou estimativa de remoção."), "dim-label"))
        if not self.maint.backend.installed:
            p.append(label(tr("Development checkout: real execution is disabled.", "Cópia de desenvolvimento: execução real desativada."), "dim-label"))
        p.append(label(tr("Live log / preview output", "Log ao vivo / saída da prévia"), "heading"))
        self.maint_view = Gtk.TextView(editable=False, cursor_visible=False, monospace=True,
                                      wrap_mode=Gtk.WrapMode.WORD_CHAR, top_margin=8, left_margin=8,
                                      right_margin=8, bottom_margin=8)
        self.maint_view.update_property([Gtk.AccessibleProperty.LABEL], [tr("Maintenance output", "Saída da manutenção")])
        self.maint_buffer = self.maint_view.get_buffer()
        self.maint_buffer.set_text(self.maint.transcript)
        scroll = Gtk.ScrolledWindow(min_content_height=110, max_content_height=240)
        scroll.set_child(self.maint_view)
        p.append(scroll)
        latest = self.maint.latest_result or self.maint.last
        if latest and isinstance(latest.get("report"), str) and latest["report"]:
            p.append(button(tr("View final report", "Ver relatório final"),
                            lambda *_: self.maint_buffer.set_text(latest["report"])))
        if latest and latest.get("report_path"):
            p.append(label(tr("Protected full report: ", "Relatório completo protegido: ") + str(latest["report_path"]), "dim-label"))
        if latest and latest.get("report_truncated"):
            p.append(label(tr("Displayed report is truncated; full report is protected.", "O relatório exibido está truncado; o completo está protegido."), "warning"))
        p.append(label(tr("No safe interruption during package operations. Cancel before confirming; keep the window open during a run.",
                          "Não há interrupção segura durante operações de pacotes. Cancele antes de confirmar; mantenha a janela aberta durante a execução."), "dim-label"))

    def maintenance_line(self, line):
        def append():
            b = self.maint_buffer
            b.insert(b.get_end_iter(), str(line))
            if b.get_char_count() > MAX_TRANSCRIPT:
                b.delete(b.get_start_iter(), b.get_iter_at_offset(b.get_char_count() - MAX_TRANSCRIPT))
            self.maint_view.scroll_to_iter(b.get_end_iter(), 0.0, False, 0.0, 1.0)
            return False
        GLib.idle_add(append)

    def run_maintenance_preview(self):
        self.maint_buffer.set_text("")
        self.maint_state.set_text(tr("Preview running…", "Simulação em andamento…"))
        self.work(lambda: self.maint.preview(self.maintenance_line), lambda _: self.render_maintenance())

    def confirm_maintenance(self):
        if self.busy or not self.maint.can_execute:
            return
        selected = "\n".join("• " + self.maintenance_names[k] for k in CATEGORIES if k in self.maint.categories)
        dialog = Adw.MessageDialog(transient_for=self,
            heading=tr("Run conventional maintenance?", "Executar manutenção convencional?"),
            body=tr("The selected standard CLI stages may update/remove packages and delete caches. This is not a selective pruning plan, snapshot or reversible operation. Two administrator authentications are required to seal and execute. If Snap is selected, old disabled revisions are removed automatically in the same way as CLI --yes, keeping the reserve. Running package operations cannot be safely cancelled.",
                    "As etapas padrão escolhidas podem atualizar/remover pacotes e apagar caches. Não é um plano de poda seletiva, snapshot nem operação reversível. São necessárias duas autenticações administrativas: selar e executar. Se selecionar Snap, revisões antigas desativadas são removidas automaticamente como no CLI --yes, preservando a reserva. Operações de pacotes em andamento não podem ser canceladas com segurança.") + "\n\n" + selected)
        dialog.add_response("cancel", tr("Cancel", "Cancelar"))
        dialog.add_response("run", tr("Authorize and execute", "Autorizar e executar"))
        dialog.set_default_response("cancel")
        dialog.set_close_response("cancel")
        dialog.set_response_appearance("run", Adw.ResponseAppearance.DESTRUCTIVE)
        def response(_, choice):
            if choice != "run":
                return
            self.ctrl.reset_audit()
            self.maint_buffer.set_text("")
            self.maint_state.set_text(tr("Maintenance running…", "Manutenção em andamento…"))
            def done(_):
                self.render_all()
                self.stack.set_visible_child_name("maintenance")
            self.work(lambda: self.maint.execute(self.maintenance_line), done)
        dialog.connect("response", response)
        dialog.present()

    def render_health(self):
        p = self.clear("health", tr("System health", "Saúde do sistema"),
                       tr("Read-only inventory. No maintenance is executed by opening this app.", "Inventário somente leitura. Abrir o aplicativo não executa manutenção."))
        c, b = card()
        gpu = self.ctrl.gpu
        blocked = self.ctrl.gpu_blocked
        b.append(label(tr("NVIDIA safety gate", "Proteção NVIDIA"), "title-2"))
        b.append(label(tr("BLOCKED", "BLOQUEADO") if blocked else tr("READY FOR SIMULATION", "PRONTO PARA SIMULAR"),
                       "error" if blocked else "success"))
        b.append(label(localized(gpu.get("message", tr("Audit required.", "Auditoria necessária.")))))
        if gpu.get("driver_version"):
            b.append(label(tr("Driver: ", "Driver: ") + gpu["driver_version"]))
        p.append(c)
        c, b = card()
        b.append(label(tr("Catalogue inventory", "Inventário do catálogo"), "title-2"))
        counts = box(False, 20)
        for risk, style in (("green", "success"), ("yellow", "warning"), ("red", "error")):
            col = box()
            col.append(label(sum(x["effective_risk"] == risk for x in self.ctrl.items.values()), "title-1"))
            col.append(label(risk_name(risk), style))
            counts.append(col)
        b.append(counts)
        b.append(label(tr("Audit may report unknown or absent items. Only confirmed and executable rules may be selected.",
                          "A auditoria pode mostrar itens ausentes ou indeterminados. Apenas regras selecionáveis podem avançar.")))
        p.append(c)
        p.append(button(tr("Refresh read-only audit", "Atualizar auditoria"), self.refresh, "suggested-action"))
        p.append(label(tr("Source checkout: simulation only. Install the optional GUI to authorize a real operation." if not self.ctrl.backend.installed else "Installed helper requires separate admin authentication.",
                          "Cópia de desenvolvimento: apenas simulação. Instale a GUI opcional para autorizar operações reais." if not self.ctrl.backend.installed else "O helper instalado exige autenticação administrativa separada."), "dim-label"))

    def render_selection(self):
        p = self.clear("select", tr("Select items", "Selecionar itens"),
                       tr("Green confirmed items are preselected. Yellow requires explicit consent; red is locked.",
                          "Verdes confirmados vêm selecionados. Amarelos exigem consentimento; vermelhos ficam travados."))
        search = Gtk.SearchEntry(placeholder_text=tr("Search catalogue", "Pesquisar catálogo"))
        tools = box(False)
        search.set_hexpand(True)
        tools.append(search)
        risk_filter = Gtk.DropDown.new_from_strings([tr("All risks", "Todos os riscos"), risk_name("green"), risk_name("yellow"), risk_name("red")])
        tools.append(risk_filter)
        p.append(tools)
        p.append(button(tr("Open simulation", "Abrir simulação"), lambda *_: self.stack.set_visible_child_name("plan"), "suggested-action"))
        summary = label("", "heading")
        p.append(summary)
        rows = []
        def update():
            summary.set_text(tr(f"Selected: {len(self.ctrl.selected)} · changes invalidate the simulation", f"Selecionados: {len(self.ctrl.selected)} · alterações invalidam a simulação"))
            self.render_plan()
        for key, item in sorted(self.ctrl.items.items(), key=lambda kv: (kv[1]["state"] != "present", {"green": 0, "yellow": 1, "red": 2}[kv[1]["effective_risk"]], kv[0])):
            c, b = card()
            top = box(False)
            check = Gtk.CheckButton(label=localized(item["label"]), active=key in self.ctrl.selected)
            check.set_hexpand(True)
            check.set_sensitive(self.ctrl.selectable(key))
            top.append(check)
            risk = item["effective_risk"]
            top.append(label(risk_name(risk), {"green": "success", "yellow": "warning", "red": "error"}[risk]))
            b.append(top)
            state = {"present": tr("Present", "Presente"), "absent": tr("Absent", "Ausente"), "unknown": tr("Unknown", "Indeterminado")}[item["state"]]
            b.append(label(f"{key} · {state} · {size(item.get('size_bytes'))}", "dim-label"))
            b.append(label(localized(self.ctrl.reason(key) or item["condition"])))
            details = box()
            resets = []
            details.set_visible(key in self.ctrl.selected)
            if risk == "yellow":
                consent = Gtk.CheckButton(label=tr("I explicitly accept this yellow item", "Confirmo expressamente este item amarelo"), active=key in self.ctrl.confirm)
                consent.connect("toggled", lambda w, k=key: (self.ctrl.consent(k, w.get_active()), update()))
                details.append(consent)
                resets.append(lambda w=consent: w.set_active(False))
            if item.get("action") in {"package", "unit", "reporting_units", "autostart"}:
                entry_title = label(tr("Attest non-use in your own words (all users for autostart):", "Declare o não uso com suas palavras (todos os usuários para início automático):"))
                entry = Gtk.Entry(max_length=500, text=self.ctrl.evidence.get(key, ""))
                entry_title.set_mnemonic_widget(entry)
                entry.update_property([Gtk.AccessibleProperty.LABEL], [entry_title.get_text()])
                entry.connect("changed", lambda w, k=key: (self.ctrl.attest(k, w.get_text()), update()))
                details.append(entry_title)
                details.append(entry)
                resets.append(lambda w=entry: w.set_text(""))
            if item.get("action") == "package" and key != "kernel-excess":
                risk_consent = Gtk.CheckButton(label=tr("Accept removal if exact .deb is unavailable (no verified reinstall)",
                                                       "Aceito remover sem .deb exato (sem reinstalação verificável)"),
                                              active=key in self.ctrl.unverified_packages)
                risk_consent.connect("toggled", lambda w, k=key: (self.ctrl.package_risk_consent(k, w.get_active()), update()))
                details.append(risk_consent)
                resets.append(lambda w=risk_consent: w.set_active(False))
            if key == "apt-cache":
                consent = Gtk.CheckButton(label=tr("I accept permanent cache deletion (not recoverable)", "Aceito eliminar o cache definitivamente (sem recuperação)"), active=self.ctrl.irrecoverable)
                consent.connect("toggled", lambda w: (self.ctrl.cache_consent(w.get_active()), update()))
                details.append(consent)
                resets.append(lambda w=consent: w.set_active(False))
            b.append(details)
            def changed(w, k=key, d=details, clear_controls=resets):
                active = w.get_active()
                if not active:
                    for reset in clear_controls:
                        reset()
                self.ctrl.select(k, active)
                d.set_visible(active)
                update()
            check.connect("toggled", changed)
            p.append(c)
            rows.append((c, f"{key} {localized(item['label'])} {risk_name(risk)}".casefold(), risk))
        def filter_rows(*_):
            selected = risk_filter.get_selected()
            for row, text, risk in rows:
                row.set_visible(search.get_text().casefold() in text and
                                (selected == 0 or risk == ("green", "yellow", "red")[selected - 1]))
        search.connect("search-changed", filter_rows)
        risk_filter.connect("notify::selected", filter_rows)
        update()

    def render_plan(self):
        p = self.clear("plan", tr("Review simulation", "Revisar simulação"),
                       tr("Simulation is mandatory. The backend revalidates all conditions at authorization and execution.",
                          "A simulação é obrigatória. O backend revalida todas as condições ao autorizar e executar."))
        p.append(label(tr("Timeshift is recommended. If unavailable or too little space, explicitly plan without it; UCM can only reverse verified individual operations.",
                          "Timeshift é recomendado. Se indisponível ou sem espaço suficiente, planeje explicitamente sem ele; o UCM só pode reverter operações individuais com inversa verificável.")))
        no_snapshot = Gtk.CheckButton(label=tr("I accept the risk of proceeding without a system snapshot", "Aceito o risco de prosseguir sem snapshot do sistema"),
                                      active=self.ctrl.without_snapshot)
        no_snapshot.connect("toggled", lambda w: (self.ctrl.snapshot_consent(w.get_active()), self.render_plan()))
        p.append(no_snapshot)
        b = button(tr("Simulate selected items", "Simular itens selecionados"), lambda *_: self.work(self.ctrl.simulate, lambda _: self.render_plan()), "suggested-action")
        b.set_sensitive(bool(self.ctrl.selected) and not self.ctrl.gpu_blocked)
        p.append(b)
        if not self.ctrl.plan_data:
            p.append(label(tr("No current plan. Select items and simulate first.", "Nenhum plano atual. Selecione itens e simule primeiro.")))
            return
        data = self.ctrl.plan_data
        m = data["manifest"]
        c, b = card()
        b.append(label(tr("Executable plan", "Plano executável") if m.get("executable") else tr("Execution refused", "Execução recusada"), "title-2"))
        known = [x["estimated_bytes"] for x in m["operations"] if type(x.get("estimated_bytes")) is int]
        total = size(sum(known)) if known else size(None)
        if len(known) < len(m["operations"]):
            total += tr(" (partial estimate)", " (estimativa parcial)")
        b.append(label(tr("Estimated space: ", "Espaço estimado: ") + total))
        snap = m.get("snapshot_preflight", {})
        b.append(label(tr("Timeshift: ", "Timeshift: ") + (tr("available/configured (snapshot still must be validated)", "disponível/configurado (snapshot ainda precisa ser validado)") if snap.get("available") and snap.get("configured") else tr("unavailable/unconfigured", "indisponível/não configurado"))))
        if m.get("snapshot_required"):
            b.append(label(tr("Create and validate snapshot; failure stops execution", "Criar e validar snapshot; falha impede execução")))
        elif m.get("without_snapshot_consented"):
            b.append(label(tr("No system snapshot — risk explicitly accepted", "Sem snapshot do sistema — risco aceito explicitamente"), "warning"))
        else:
            b.append(label(tr("Snapshot not needed for this cache-only plan", "Snapshot não necessário para este plano de cache")))
        b.append(label("SHA-256: " + data["hash"], "dim-label"))
        p.append(c)
        for op in m["operations"]:
            c, b = card()
            b.append(label(op["id"], "heading"))
            b.append(label(f"{localized(op['kind'])} · {size(op.get('estimated_bytes'))} · {localized(op['revert_mode'])}"))
            before = op.get("before")
            if op["kind"] == "package" and isinstance(before, dict):
                b.append(label(tr("Simulated removals: ", "Remoções simuladas: ") + ", ".join(before.get("removed", []))))
                b.append(label(tr("Affected units: ", "Unidades afetadas: ") + (", ".join(before.get("units", {})) or tr("none", "nenhuma"))))
            if op["revert_mode"] == "none_irrecoverable":
                warn = (tr("No verified reinstall; package state recorded only", "Sem reinstalação verificável; estado do pacote apenas registrado")
                        if op["kind"] == "package" else tr("Irrecoverable", "Irrecuperável"))
                b.append(label(warn, "warning"))
            p.append(c)
        for rejection in m["blocked"]:
            p.append(label(f"{rejection['id']}: {localized(rejection['reason'])}", "error"))
        apply = button(tr("Authorize and execute batch", "Autorizar e executar lote"), lambda *_: self.confirm_action(False), "destructive-action")
        apply.set_sensitive(self.ctrl.can_apply)
        p.append(apply)
        if not self.ctrl.backend.installed:
            p.append(label(tr("Development checkout: execution is disabled.", "Cópia de desenvolvimento: execução desativada."), "dim-label"))

    def confirm_action(self, rollback, record=None):
        action = tr("Reverse recorded operations?", "Reverter operações registradas?") if rollback else tr("Execute the reviewed plan?", "Executar o plano revisado?")
        dialog = Adw.MessageDialog(transient_for=self, heading=action,
            body=tr("The installed helper revalidates state and requests administrator authentication. Cache deletion and package removal without a verified archive cannot be reversed by UCM; without a snapshot there is no system-wide restore point.",
                    "O helper instalado revalida o estado e solicita autenticação administrativa. Exclusão de cache e remoção de pacote sem arquivo verificado não têm reversão pelo UCM; sem snapshot, não há ponto de restauração do sistema."))
        dialog.add_response("cancel", tr("Cancel", "Cancelar"))
        dialog.add_response("go", tr("Continue", "Continuar"))
        dialog.set_response_appearance("go", Adw.ResponseAppearance.DESTRUCTIVE)
        dialog.set_default_response("cancel")
        dialog.set_close_response("cancel")
        def response(_, choice):
            if choice != "go":
                return
            def done(value):
                self.latest_result = value
                self.ctrl.reset_audit()
                self.render_all()
                self.stack.set_visible_child_name("history")
            self.work(lambda: self.ctrl.rollback(record) if rollback else self.ctrl.apply(), done)
        dialog.connect("response", response)
        dialog.present()

    def render_history(self):
        p = self.clear("history", tr("Run history & reversal", "Histórico e reversão"),
                       tr("Sanitized local copy only. The protected backend validates ownership and reversal eligibility.",
                          "Somente cópia local sanitizada. O backend protegido valida autoria e elegibilidade da reversão."))
        p.append(button(tr("Refresh history", "Atualizar histórico"), lambda *_: self.render_history()))
        try:
            records = self.history_reader()
        except Exception as exc:
            p.append(label(str(exc), "error"))
            records = []
        if self.latest_result:
            p.append(label(tr("Last helper result: ", "Último resultado do helper: ") + localized(self.latest_result.get("status", ""))))
            if self.latest_result.get("user_copy_written") is False:
                p.append(label(tr("Local history copy failed; official protected record retained.", "Falhou a cópia local; o registro protegido permanece."), "warning"))
        if not records:
            p.append(label(tr("No recorded runs.", "Nenhuma execução registrada.")))
        for r in records:
            c, b = card()
            try:
                date = datetime.datetime.fromtimestamp(r["created_at"]).astimezone().strftime("%Y-%m-%d %H:%M")
            except (ValueError, OverflowError, OSError):
                date = tr("Unknown date", "Data desconhecida")
            b.append(label(f"{date} · {localized(r['status'])}", "heading"))
            b.append(label(r["run_id"], "dim-label"))
            if not r["steps"] and (r.get("archives") or r.get("snapshot_tag")):
                b.append(label(tr("Check staged archives and snapshot tag: ", "Confira pacotes locais e etiqueta do snapshot: ") + str(r.get("snapshot_tag") or "—"), "warning"))
            if r.get("snapshot_id"):
                b.append(label("Snapshot: " + str(r["snapshot_id"])))
            for step in r["steps"]:
                b.append(label(f"{step.get('id', '?')} · {localized(step.get('state', '?'))} · {localized(step.get('revert_mode', '?'))} · {localized(step.get('rollback', ''))}"))
            reverse = button(tr("Request reversal", "Solicitar reversão"), lambda _, record=r: self.confirm_action(True, record))
            reverse.set_sensitive(self.ctrl.backend.installed and not self.ctrl.gpu_blocked and rollback_available(r))
            b.append(reverse)
            p.append(c)


class Application(Adw.Application):
    def __init__(self):
        # Leave Adw.StyleManager at DEFAULT (prefer light unless the *system*
        # prefers dark). Standard GTK/libadwaita widgets react automatically.
        super().__init__(application_id="org.giatti.UCM", flags=Gio.ApplicationFlags.DEFAULT_FLAGS)

    def do_activate(self):
        window = self.get_active_window() or Window(self)
        window.present()


if __name__ == "__main__":
    if os.geteuid() == 0:
        sys.exit("UCM GUI must run as a normal user.")
    sys.exit(Application().run(sys.argv))
