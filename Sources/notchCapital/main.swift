import AppKit
import EventKit
import SwiftUI
import Combine

final class NotchPanel: NSPanel {
    /// Pode virar janela-chave (sem ativar o app) para a busca receber o teclado.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let np = NowPlaying()
    let state = NotchState()
    let cal = CalendarStore()
    let settings = Settings.shared
    let blur = BlurOverlay.shared
    var hideWork: DispatchWorkItem?
    var monitors: [Any] = []
    var bag = Set<AnyCancellable>()
    var panel: NotchPanel!
    var statusItem: NSStatusItem!

    /// Nenhum processo das CLIs (Codex/Claude) sobrevive ao app.
    func applicationWillTerminate(_ n: Notification) { ChildRegistry.shared.killAll() }

    func applicationDidFinishLaunching(_ n: Notification) {
        let host = NSHostingView(rootView: BarView(np: np, state: state, cal: cal))
        let size = NSSize(width: BarView.width, height: BarView.height)
        host.frame = NSRect(origin: .zero, size: size)
        panel = NotchPanel(contentRect: NSRect(origin: .zero, size: size),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) // acima do desfoque
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = host
        place()
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        mini.attach(np: np, state: state)
        mini.place(on: notchScreen)

        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
            MainActor.assumeIsolated { self?.mouseMoved() }
            return e
        } as Any)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }

        // Reage às Configurações (o valor novo chega no próximo ciclo do runloop).
        settings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.settingsChanged() } }
        }.store(in: &bag)
        state.$expanded.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateBlur() } }
        }.store(in: &bag)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "notchCapital")
        buildMenu()
        SettingsController.shared.onOpen = { [weak self] in self?.closeNow() }
        HotKey.shared.onPress = { [weak self] in self?.toggleByKey() }
        // Esc fecha o notch aberto pelo atalho (Esc global não pede permissão só
        // quando o painel é a janela-chave; fora dele, use o atalho de novo).
        // Dois dedos para o lado no trackpad troca entre Música e Calendário.
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, self.state.expanded else { return e }
            return self.handleSwipe(e) ? nil : e
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53, let self, self.state.expanded, self.pinnedByKey { self.toggleByKey(); return nil }
            return e
        }
        settingsChanged()
        np.start()
        // Modo de teste: NOTCH_TESTE_ABA=calendario abre o painel fixo nessa aba (sem mouse).
        // Com acesso já dado, o calendário roda desde o início para o aviso de
        // reunião na aba Música. Sem acesso, não pede nada na abertura do app.
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess { cal.startIfNeeded() }
        #if NOTCH_TESTES
        startTestHooks()
        #endif
    }

    #if NOTCH_TESTES
    /// Modos de teste — só existem no build de teste (`TESTE=1 bash build.sh`).
    /// NOTCH_TESTE_PREVIA=0.8   abre as Configurações com a prévia do desfoque
    /// NOTCH_TESTE_ABA=calendario|musica|sistema|cotas  painel fixo aberto nessa aba (sem mouse)
    /// NOTCH_TESTE_GAVETA=1     abre também o menu de playlists
    /// NOTCH_TESTE_REUNIAO=8    finge uma reunião daqui a N minutos (aviso)
    /// NOTCH_TESTE_MINI=1       mostra o mini-player mesmo pausado
    /// NOTCH_TESTE_IDIOMA=1     troca o idioma 4 s depois de abrir (teste ao vivo)
    private func startTestHooks() {
        let env = ProcessInfo.processInfo.environment
        if let v = env["NOTCH_TESTE_PREVIA"], let a = Double(v) {
            SettingsController.shared.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { BlurOverlay.shared.preview(a, below: SettingsController.shared.window) }
            }
        }
        if let v = env["NOTCH_TESTE_REUNIAO"], let mins = Double(v) {
            let s = Date().addingTimeInterval(mins * 60)
            cal.upcoming = AgendaEvent(id: "teste", title: "Reunião de teste", start: s, end: s.addingTimeInterval(1800),
                                       isAllDay: false, calendar: "Teste", color: .orange, location: nil,
                                       joinURL: URL(string: "https://meet.google.com/teste"), notes: nil, link: nil, eventID: nil)
        }
        if env["NOTCH_TESTE_IDIOMA"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated { Settings.shared.language = Settings.shared.language == .pt ? .en : .pt }
            }
        }
        if let aba = env["NOTCH_TESTE_ABA"] {
            testMode = true
            state.tab = aba == "calendario" ? .calendar : aba == "sistema" ? .system : aba == "cotas" ? .quotas : .music
            if state.tab == .calendar { cal.startIfNeeded() }
            state.expanded = true
            updateMousePassThrough(NSEvent.mouseLocation)
            if env["NOTCH_TESTE_GAVETA"] != nil { state.drawerOpen = true }
        }
    }
    #endif

    func buildMenu() {
        let menu = NSMenu()
        let cfg = menu.addItem(withTitle: tr("Configurações…", "Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        cfg.target = self
        menu.addItem(.separator())
        let q = menu.addItem(withTitle: tr("Sair do notchCapital", "Quit notchCapital"), action: #selector(quit), keyEquivalent: "q")
        q.target = self
        statusItem.menu = menu
    }

    var lastLang: Lang?
    let mini = MiniNotch()
    var testMode = false
    /// Aberto pelo atalho: fica aberto até o atalho de novo, Esc, ou o mouse
    /// entrar e sair do painel.
    var pinnedByKey = false
    var mouseVisitedPanel = false

    private var swipeX: CGFloat = 0
    private var swipeY: CGFloat = 0
    private var swipeDone = false

    /// Soma o gesto horizontal; ao passar do limite troca de aba (uma vez por gesto).
    /// Gesto mais vertical que horizontal segue normal (rolar a agenda/playlist).
    func handleSwipe(_ e: NSEvent) -> Bool {
        #if NOTCH_TESTES
        SpotifyAPI.log("scroll precise=\(e.hasPreciseScrollingDeltas) phase=\(e.phase.rawValue) mom=\(e.momentumPhase.rawValue) dx=\(e.scrollingDeltaX) dy=\(e.scrollingDeltaY)")
        #endif
        guard e.hasPreciseScrollingDeltas else { return false } // só trackpad
        if e.phase == .began { swipeX = 0; swipeY = 0; swipeDone = false }
        if e.phase == .ended || e.phase == .cancelled { swipeX = 0; swipeY = 0; swipeDone = false; return false }
        if !e.momentumPhase.isEmpty { return swipeDone }
        swipeX += e.scrollingDeltaX; swipeY += e.scrollingDeltaY
        guard abs(swipeX) > abs(swipeY) * 1.5 else { return false }
        if !swipeDone && abs(swipeX) > 60 {
            swipeDone = true
            // Dedos para a esquerda = próxima aba (Música → Calendário → Sistema → Cotas);
            // para a direita = aba anterior.
            let i = state.tab.rawValue + (swipeX < 0 ? 1 : -1)
            let target = PanelTab(rawValue: max(0, min(PanelTab.allCases.count - 1, i))) ?? state.tab
            if state.tab != target {
                withAnimation(.smooth(duration: 0.45, extraBounce: 0.04)) { state.tab = target }
                if target == .calendar { cal.startIfNeeded() }
            }
        }
        return true
    }

    func toggleByKey() {
        if state.expanded {
            pinnedByKey = false
            hideWork?.cancel(); hideWork = nil
            if settings.hoverOpens { state.expanded = false; panel.ignoresMouseEvents = true }
        } else {
            pinnedByKey = true; mouseVisitedPanel = false
            hideWork?.cancel(); hideWork = nil
            state.expanded = true
            updateMousePassThrough(NSEvent.mouseLocation)
        }
        updateBlur()
    }
    func settingsChanged() {
        if lastLang != settings.language {
            lastLang = settings.language
            buildMenu()
            cal.reload() // textos montados no carregamento, como "(sem título)"
        }
        HotKey.shared.setEnabled(settings.hotkeyEnabled)
        place()
        if settings.hoverOpens {
            if state.expanded, !pinnedByKey, !testMode, !keepOpenRects.contains(where: { $0.contains(NSEvent.mouseLocation) }) { scheduleHide() }
        } else {
            // Sem abrir por mouse, a barra fica sempre aberta (sem desfoque).
            hideWork?.cancel(); hideWork = nil
            state.expanded = true
            updateMousePassThrough(NSEvent.mouseLocation)
        }
        updateBlur()
    }

    func updateBlur() {
        blur.onlyScreen = settings.blurOnlyNotchScreen ? notchScreen : nil
        blur.set(visible: state.expanded && settings.hoverOpens && settings.blurEnabled, amount: settings.blurAmount)
    }

    var notchScreen: NSScreen {
        if !settings.screenName.isEmpty,
           let s = NSScreen.screens.first(where: { $0.localizedName == settings.screenName }) { return s }
        return NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Centraliza logo abaixo do notch (ou da barra de menus, em telas sem notch).
    func place() {
        let screen = notchScreen
        mini.place(on: screen)
        let top = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let f = screen.frame
        panel.setFrameOrigin(NSPoint(x: f.midX - BarView.width / 2,
                                     y: f.maxY - top - 8 - BarView.height))
    }

    /// Zona sensível: a área do notch (um pouco mais larga) no topo da tela.
    var hotZone: NSRect {
        let s = notchScreen
        let h = max(s.safeAreaInsets.top, NSStatusBar.system.thickness)
        return NSRect(x: s.frame.midX - 130, y: s.frame.maxY - h, width: 260, height: h + 2)
    }

    /// Com a barra aberta, ela e o vão entre ela e o notch também seguram aberto.
    var keepOpenRects: [NSRect] {
        let hz = hotZone
        let h = BarView.visibleHeight(state)
        let bar = NSRect(x: panel.frame.minX, y: panel.frame.maxY - h, width: panel.frame.width, height: h)
            .insetBy(dx: -6, dy: -6)
        let gap = NSRect(x: hz.minX, y: bar.maxY, width: hz.width, height: hz.minY - bar.maxY + 2)
        return [hz, bar, gap]
    }

    /// Retângulo do que está visível agora (painel + menu + abas), sem folga.
    var visibleRect: NSRect {
        let h = BarView.visibleHeight(state)
        return NSRect(x: panel.frame.minX, y: panel.frame.maxY - h, width: panel.frame.width, height: h)
    }

    /// A janela é maior que o painel (espaço para o menu de playlists). Fora do
    /// que está visível ela deixa o mouse passar para os apps de baixo; antes,
    /// essa área transparente segurava cliques e arrastos de outros apps.
    func updateMousePassThrough(_ p: NSPoint) {
        let inside = state.expanded && visibleRect.contains(p)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    func mouseMoved() {
        let p = NSEvent.mouseLocation
        updateMousePassThrough(p)
        guard settings.hoverOpens, !testMode else { return }
        if pinnedByKey {
            // Aberto pelo atalho: só fecha depois que o mouse passou pelo painel e saiu.
            if keepOpenRects.contains(where: { $0.contains(p) }) { mouseVisitedPanel = true; return }
            if !mouseVisitedPanel { return }
            pinnedByKey = false
        }
        let rects = state.expanded ? keepOpenRects : [hotZone]
        if rects.contains(where: { $0.contains(p) }) {
            hideWork?.cancel(); hideWork = nil
            if !state.expanded {
                state.expanded = true
                updateMousePassThrough(p)
            }
        } else if state.expanded, hideWork == nil {
            scheduleHide()
        }
    }

    func scheduleHide() {
        guard hideWork == nil else { return }
        // Atraso configurável antes de fechar, para não piscar.
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.state.expanded = false
                self.hideWork = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    MainActor.assumeIsolated { if !self.state.expanded { self.panel.ignoresMouseEvents = true } }
                }
            }
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.closeDelay, execute: w)
    }

    /// Fecha já, sem atraso (usado ao abrir as Configurações).
    func closeNow() {
        guard settings.hoverOpens else { return }
        hideWork?.cancel(); hideWork = nil
        state.expanded = false
        panel.ignoresMouseEvents = true
    }

    @objc func openSettings() { SettingsController.shared.show() }
    @objc func quit() { NSApp.terminate(nil) }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
