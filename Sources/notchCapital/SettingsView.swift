import SwiftUI
import AppKit

/// Tela de Configurações no padrão do Ajustes do WallPeer_local:
/// vidro `.clear` raio 22, título serifado 36, cartões brancos 6,5% com borda 9%.
struct SettingsView: View {
    @ObservedObject var s: Settings
    let close: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(tr("Configurações", "Settings")).font(.system(size: 36, weight: .semibold, design: .serif))
                Spacer()
                Button(action: close) { Image(systemName: "xmark").frame(width: 12, height: 16) }
                    .buttonStyle(CapsuleGlassStyle()).keyboardShortcut(.cancelAction)
            }
            card(tr("Geral", "General"), "slider.horizontal.3") {
                row(tr("Idioma", "Language")) {
                    Segmented(options: Lang.allCases, selection: $s.language) { $0 == .pt ? "Português" : "English" }
                }
                Divider()
                row(tr("Abrir ao iniciar o Mac", "Open at login")) {
                    Toggle("", isOn: Binding(get: { s.launchAtLogin }, set: { s.setLaunchAtLogin($0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
                if let e = s.launchError { Text(e).font(.caption).foregroundStyle(.orange) }
            }
            card(tr("Notch", "Notch"), "rectangle.topthird.inset.filled") {
                row(tr("Abrir ao passar o mouse", "Open on hover")) {
                    Toggle("", isOn: $s.hoverOpens).toggleStyle(.switch).labelsHidden()
                }
                row(tr("Mini-player no notch fechado", "Mini player on the closed notch")) {
                    Toggle("", isOn: $s.miniPlayer).toggleStyle(.switch).labelsHidden()
                }
                row(tr("Atalho ⌃⌥N para abrir", "⌃⌥N shortcut to open")) {
                    Toggle("", isOn: $s.hotkeyEnabled).toggleStyle(.switch).labelsHidden()
                }
                if s.hotkeyEnabled, let e = HotKey.shared.error {
                    Text(e).font(.caption).foregroundStyle(.orange)
                }
                row(tr("Atraso para fechar", "Close delay")) {
                    Segmented(options: [0.3, 0.6, 1.0], selection: $s.closeDelay) { String(format: "%.1f s", $0) }
                }.disabled(!s.hoverOpens)
                row(tr("Tela do notch", "Notch display")) {
                    Picker("", selection: $s.screenName) {
                        Text(tr("Automática", "Automatic")).tag("")
                        ForEach(NSScreen.screens.map { $0.localizedName }, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(width: 190)
                }
            }
            card(tr("Desfoque", "Blur"), "drop.halffull") {
                row(tr("Desfocar a tela ao abrir", "Blur the screen when open")) {
                    Toggle("", isOn: $s.blurEnabled).toggleStyle(.switch).labelsHidden()
                }
                if NSScreen.screens.count > 1 {
                    row(tr("Só na tela do notch", "Only on the notch screen")) {
                        Toggle("", isOn: $s.blurOnlyNotchScreen).toggleStyle(.switch).labelsHidden()
                    }
                }
                // Como o controle de Som da Central de Controle do macOS 27:
                // ícone fraco, trilho com preenchimento branco, ícone forte e o valor.
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Intensidade", "Intensity"))
                    HStack(spacing: 10) {
                        Image(systemName: "drop").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        Slider(value: $s.blurAmount, in: 0...1)
                            .tint(.white)
                            // Qualquer mudança mostra o desfoque ao vivo; some 0,9 s depois de parar.
                            .onChange(of: s.blurAmount) { _, v in
                                BlurOverlay.shared.preview(v, below: SettingsController.shared.window)
                                BlurOverlay.shared.endPreview()
                            }
                        Image(systemName: "drop.fill").font(.system(size: 13, weight: .semibold))
                        Text("\(Int((s.blurAmount * 100).rounded()))%")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit()).frame(width: 38, alignment: .trailing)
                    }
                    .padding(.horizontal, 12).frame(height: 40)
                    .modifier(Glass(shape: Capsule(), dim: 0))
                }.disabled(!s.blurEnabled)
            }
            card(tr("Música", "Music"), "music.note") {
                row(tr("Fonte", "Source")) {
                    Segmented(options: SourcePref.allCases, selection: $s.sourcePref) {
                        switch $0 {
                        case .auto: return tr("Automática", "Auto")
                        case .spotify: return "Spotify"
                        case .music: return "Apple Music"
                        }
                    }
                }
                row(tr("Mostrar nome do player", "Show player name")) {
                    Toggle("", isOn: $s.showSourcePill).toggleStyle(.switch).labelsHidden()
                }
            }
            card("Spotify", "music.note.house") {
                SpotifyCard(s: s)
            }
            card(tr("Sobre", "About"), "info.circle") {
                row("notchCapital") {
                    Text("0.1.0").foregroundStyle(.secondary)
                }
                Button(tr("Abrir permissão de Automação", "Open Automation permission")) {
                    openAutomationPrivacy()
                }.buttonStyle(CapsuleGlassStyle())
            }
        }
        .padding(24)
        .frame(width: 540)
        .environment(\.colorScheme, .dark)
        // Janela solta (sem app escurecido atrás, como no WallPeer): base de desfoque escuro para ler.
        .background { shape.fill(.regularMaterial); shape.fill(.black.opacity(0.4)) }
        .clipShape(shape)
        .modifier(Glass(shape: shape, dim: 0))
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            control()
        }
    }

    private func card<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.white.opacity(0.09)) }
    }
}

/// Abre Ajustes do Sistema › Automação e TRAZ PARA A FRENTE.
/// Sem isso, como o notchCapital é app de barra (accessory), o Ajustes abria atrás.
@MainActor
func openAutomationPrivacy() {
    let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    NSWorkspace.shared.open(url, configuration: cfg) { app, error in
        DispatchQueue.main.async {
            if let error {
                Settings.shared.launchError = tr("Não abriu o Ajustes: ", "Could not open Settings: ") + error.localizedDescription
                return
            }
            app?.activate()
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.activate()
        }
    }
}

/// Seletor em cápsula de vidro, como o de idioma do WallPeer.
struct Segmented<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    Text(verbatim: label(o)).padding(.horizontal, 12).padding(.vertical, 5)
                        .background(.white.opacity(selection == o ? 0.19 : 0), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(3).modifier(Glass(shape: Capsule(), dim: 0))
    }
}

struct CapsuleGlassStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.primary.opacity(configuration.isPressed ? 0.14 : 0), in: Capsule())
            .modifier(Glass(shape: Capsule(), dim: 0))
            .contentShape(Capsule())
    }
}

final class SettingsWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class SettingsController {
    static let shared = SettingsController()
    private(set) var window: SettingsWindow?
    /// Chamado ao abrir: fecha o notch e o desfoque, para a janela não ficar atrás deles.
    var onOpen: (() -> Void)?

    func show() {
        onOpen?()
        if let w = window { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); return }
        let host = NSHostingView(rootView: SettingsView(s: Settings.shared, close: { [weak self] in self?.hide() }))
        let size = host.fittingSize
        let w = SettingsWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = true
        // Nível normal: janelas do sistema (Ajustes, permissões) abrem por cima dela.
        w.level = .normal
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func hide() { window?.orderOut(nil); window = nil }
}


/// Login do Spotify para o menu de playlists.
struct SpotifyCard: View {
    @ObservedObject var s: Settings
    @ObservedObject var api = SpotifyAPI.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Client ID")
                Spacer(minLength: 12)
                TextField(tr("cole aqui", "paste here"), text: $s.spotifyClientID)
                    .textFieldStyle(.roundedBorder).frame(width: 260).font(.system(size: 11).monospaced())
            }
            HStack {
                Text(tr("Endereço de retorno", "Redirect URI")).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(SpotifyAPI.redirectURI).font(.system(size: 11).monospaced()).textSelection(.enabled)
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(SpotifyAPI.redirectURI, forType: .string) } label: {
                    Image(systemName: "doc.on.doc")
                }.buttonStyle(.plain).help(tr("Copiar", "Copy"))
            }
            HStack {
                if api.isSignedIn {
                    Label(tr("Conectado", "Connected") + (api.userName.map { " · \($0)" } ?? ""), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button(tr("Sair", "Sign out")) { api.signOut() }.buttonStyle(CapsuleGlassStyle())
                } else {
                    Button(api.signingIn ? tr("Aguardando o navegador…", "Waiting for the browser…") : tr("Entrar no Spotify", "Sign in to Spotify")) {
                        api.signIn()
                    }.buttonStyle(CapsuleGlassStyle()).disabled(api.signingIn || s.spotifyClientID.isEmpty)
                    Spacer()
                    Button(tr("Abrir painel do Spotify", "Open Spotify dashboard")) {
                        NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
                    }.buttonStyle(CapsuleGlassStyle())
                }
            }
            if let e = api.errorText { Text(e).font(.caption).foregroundStyle(.orange).lineLimit(3) }
        }
        .onAppear { if api.isSignedIn && api.userName == nil { Task { await api.loadMe() } } }
    }
}
