import SwiftUI

enum PanelTab: Int, CaseIterable { case music, calendar, system, quotas }

final class NotchState: ObservableObject {
    @Published var expanded = false
    @Published var tab: PanelTab = .music
    @Published var drawerOpen = false
}

/// Painel de vidro no padrão do WallPeer_local (Ajustes): retângulo contínuo
/// de raio grande, vidro `.clear` sobre fundo escuro, cartões com branco 6,5%
/// e borda 9%, título serifado. A capa desfocada tinge o painel inteiro.
struct BarView: View {
    @ObservedObject var np: NowPlaying
    @ObservedObject var state: NotchState
    @ObservedObject var settings = Settings.shared
    @ObservedObject var cal: CalendarStore
    @Namespace private var tabNS
    @State private var showVolume = false
    @State private var volumeHide: DispatchWorkItem?

    private func toggleVolume() {
        withAnimation(.smooth(duration: 0.35)) { showVolume.toggle() }
        if showVolume { armVolumeHide() }
    }

    private func armVolumeHide() {
        volumeHide?.cancel()
        let w = DispatchWorkItem { withAnimation(.smooth(duration: 0.35)) { showVolume = false } }
        volumeHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    static let width: CGFloat = 560
    static let musicHeight: CGFloat = 222
    static let calendarHeight: CGFloat = 300
    static let systemHeight: CGFloat = 236
    static let quotasHeight: CGFloat = QuotaView.panelHeight
    static func height(for t: PanelTab) -> CGFloat {
        switch t { case .music: musicHeight; case .calendar: calendarHeight; case .system: systemHeight; case .quotas: quotasHeight }
    }
    /// A janela tem o tamanho do maior conjunto (música + menu de playlists);
    /// o que aparece muda de altura com animação.
    static let height: CGFloat = 222 + 10 + PlaylistDrawer.height + 12 + 34 + 8

    /// Altura visível agora (para o mouse "segurar aberto" só onde há conteúdo).
    static func visibleHeight(_ s: NotchState) -> CGFloat {
        let panel = height(for: s.tab)
        let drawer = (s.tab == .music && s.drawerOpen) ? 10 + PlaylistDrawer.height : 0
        return panel + drawer + 12 + 34
    }
    var panelHeight: CGFloat { Self.height(for: state.tab) }
    static let radius: CGFloat = 22

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                panel
                if state.tab == .music && state.drawerOpen {
                    PlaylistDrawer(np: np)
                        .transition(.blurFade.combined(with: .move(edge: .top)))
                }
            }
            HStack(spacing: 8) {
                tabPill
                if state.tab == .music { meetingChip }
            }
            .animation(.smooth(duration: 0.4), value: cal.upcoming?.id)
        }
        .frame(width: Self.width, height: Self.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        // Escondido até o mouse passar no notch: nasce do topo e some do mesmo jeito.
        .scaleEffect(state.expanded ? 1 : 0.5, anchor: .top)
        .offset(y: state.expanded ? 0 : -20)
        .opacity(state.expanded ? 1 : 0)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: state.expanded)
        .allowsHitTesting(state.expanded)
    }

    // MARK: painel

    private var panel: some View {
        let t = np.track
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        // Troca de aba no estilo macOS: o conteúdo que sai desfoca e some,
        // o que entra nasce desfocado e entra em foco, enquanto o painel muda
        // de altura com uma mola suave (a animação vem do botão da aba).
        return ZStack(alignment: .topLeading) {
            if state.tab == .music {
                musicContent(t).transition(.blurFade)
            } else if state.tab == .calendar {
                CalendarView(cal: cal).padding(22).transition(.blurFade)
            } else if state.tab == .system {
                SystemView().padding(22).transition(.blurFade)
            } else {
                QuotaView(expanded: state.expanded).padding(22).transition(.blurFade)
            }
        }
        .frame(width: Self.width, height: panelHeight, alignment: .topLeading)
        // A view fica montada com o painel fechado: reabrir com a aba Cotas não dispara onAppear.
        .onChange(of: state.expanded) { _, open in
            if open && state.tab == .quotas { QuotaStore.shared.refreshIfStale() }
        }
        .background {
            backdrop.opacity(state.tab == .music ? 1 : 0)
            // Só a aba Cotas: grafite escuro sob o vidro, legível sobre telas claras.
            QuotaView.graphite.opacity(state.tab == .quotas ? 0.8 : 0)
        }
        .clipShape(shape)
        .modifier(Glass(shape: shape, dim: 0, base: true))
        .overlay(alignment: .topTrailing) {
            RoundButton(symbol: "gearshape.fill", size: 32) { SettingsController.shared.show() }
                .help(tr("Configurações", "Settings"))
                .padding(14)
        }
    }

    /// Aviso de reunião próxima (até 15 min) no topo da aba Música.
    @ViewBuilder private var meetingChip: some View {
        if let e = cal.upcoming {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let live = e.start <= ctx.date
                let mins = max(1, Int((e.start.timeIntervalSince(ctx.date) / 60).rounded(.up)))
                HStack(spacing: 6) {
                    Circle().fill(e.color).frame(width: 6, height: 6)
                    Text(live ? tr("Agora: ", "Now: ") + e.title : tr("Em \(mins) min: ", "In \(mins) min: ") + e.title)
                        .font(.system(size: 11, weight: .semibold)).lineLimit(1).frame(maxWidth: 170, alignment: .leading)
                    if let j = e.joinURL {
                        Button(tr("Entrar", "Join")) { NSWorkspace.shared.open(j) }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .bold)).foregroundStyle(.green)
                    }
                }
                .padding(.horizontal, 10).frame(height: 26)
                .modifier(Glass(shape: Capsule(), dim: 0, base: true))
                .contentShape(Capsule())
                .onTapGesture { withAnimation(.smooth(duration: 0.45, extraBounce: 0.04)) { state.tab = .calendar } }
                .help(tr("Abrir o Calendário", "Open Calendar"))
            }
            .transition(.blurFade)
        }
    }

    private func musicContent(_ t: TrackInfo?) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(t?.title ?? tr("Nada tocando", "Nothing playing"))
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .lineLimit(2).minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 1)
                Text(np.errorText ?? t?.artist ?? tr("Abra o Spotify ou o Apple Music", "Open Spotify or Apple Music"))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(np.errorText == nil ? Color.white.opacity(0.8) : Color.orange)
                    .shadow(color: .black.opacity(0.5), radius: 5)
                    .padding(.top, 4)
                Spacer(minLength: 6)
                // O volume só aparece quando o ícone é clicado: ocupa o lugar da
                // barra de progresso e some sozinho 3 s depois do último toque.
                ZStack {
                    if showVolume {
                        VolumeRow(np: np, touched: armVolumeHide).transition(.blurFade)
                    } else {
                        ProgressRow(np: np).transition(.blurFade)
                    }
                }
                .frame(height: 26).padding(.bottom, 8)
                controls
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 24).padding(.trailing, 24).padding(.leading, 176)
        .frame(width: Self.width, height: Self.musicHeight)
    }

    private var volumeSymbol: String {
        let v = np.track?.volume ?? 0
        return v == 0 ? "speaker.slash.fill" : v < 35 ? "speaker.wave.1.fill" : v < 70 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private var controls: some View {
        let t = np.track
        return HStack(spacing: 8) {
            RoundButton(symbol: "shuffle", tint: t?.shuffle == true ? .green : nil) { np.toggleShuffle() }
                .disabled(t == nil)
                // A ordem aleatória inteligente do Spotify não é liberada para apps
                // de fora: o clique direito abre o Spotify para trocar o modo lá.
                .contextMenu {
                    if t?.source == .spotify {
                        Button(tr("Ordem aleatória inteligente… (abre o Spotify)", "Smart Shuffle… (opens Spotify)")) {
                            state.expanded = false
                            np.openQueue()
                        }
                    }
                }
                .help(tr("Aleatório · clique direito: ordem inteligente no Spotify", "Shuffle · right-click: Smart Shuffle in Spotify"))
            RoundButton(symbol: t?.liked == true ? "heart.fill" : "heart") { np.toggleLike() }
                .disabled(t?.source.supportsLike != true)
                .help(t?.source == .spotify ? tr("O Spotify não permite curtir por script", "Spotify does not allow liking via script") : tr("Curtir", "Like"))
            RoundButton(symbol: "backward.fill") { np.previous() }.disabled(t == nil)
            RoundButton(symbol: t?.isPlaying == true ? "pause.fill" : "play.fill", size: 52) { np.playPause() }
                .disabled(t == nil)
            RoundButton(symbol: "forward.fill") { np.next() }.disabled(t == nil)
            RoundButton(symbol: "music.note.list", tint: state.drawerOpen ? .green : nil) {
                    withAnimation(.smooth(duration: 0.42)) { state.drawerOpen.toggle() }
                }
                .disabled(t == nil).help(tr("Playlists e busca", "Playlists and search"))
            RoundButton(symbol: volumeSymbol, tint: showVolume ? .green : nil) { toggleVolume() }
                .disabled(t == nil)
                .help(tr("Volume da música (não muda o volume do Mac)", "Music volume (does not change the Mac volume)"))
        }
    }

    /// Igual ao Ajustes do WallPeer: miniatura 320x188 no canto, máscara
    /// horizontal (clear→branco) e vertical (0.9→0.65→clear). Aqui no canto
    /// ESQUERDO, então a máscara horizontal é espelhada.
    private var backdrop: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let img = np.artwork {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 320, height: 188).clipped()
                    .mask(LinearGradient(colors: [.white, .white, .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .mask(LinearGradient(stops: [
                        .init(color: .white.opacity(0.9), location: 0),
                        .init(color: .white.opacity(0.65), location: 0.35),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: Self.width, height: Self.musicHeight)
    }

    // MARK: abas (pílula inferior, como a barra de abas do print de referência)

    private var tabPill: some View {
        HStack(spacing: 2) {
            tabButton(.music, "music.note") {
                if settings.showSourcePill, let t = np.track {
                    HStack(spacing: 5) {
                        if t.isPlaying { Circle().fill(.green).frame(width: 5, height: 5) }
                        Text(t.source.displayName).font(.system(size: 11, weight: .semibold))
                    }
                }
            }
            tabButton(.calendar, "calendar") { EmptyView() }
            tabButton(.system, "gauge.with.dots.needle.33percent") { EmptyView() }
            tabButton(.quotas, "terminal") { EmptyView() }
        }
        .padding(3)
        .modifier(Glass(shape: Capsule(), dim: 0, base: true))
    }

    private func tabButton<Extra: View>(_ tab: PanelTab, _ symbol: String, @ViewBuilder extra: () -> Extra) -> some View {
        Button {
            if tab == .calendar { cal.startIfNeeded() }
            withAnimation(.smooth(duration: 0.45, extraBounce: 0.04)) { state.tab = tab }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                extra()
            }
            .foregroundStyle(.white.opacity(state.tab == tab ? 1 : 0.7))
            .padding(.horizontal, 14).frame(height: 28)
            .background {
                // A pílula de seleção desliza de uma aba para a outra.
                if state.tab == tab {
                    Capsule().fill(.white.opacity(0.19)).matchedGeometryEffect(id: "abaSelecionada", in: tabNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab == .music ? tr("Música", "Music") : tab == .calendar ? tr("Calendário", "Calendar") : tab == .system ? tr("Sistema", "System") : tr("Cotas", "Quotas"))
    }
}

/// Botão redondo de vidro (cartão branco 6,5% + borda 9%, como no WallPeer).
struct RoundButton: View {
    let symbol: String
    var tint: Color? = nil
    var size: CGFloat = 40
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint ?? .white)
                .frame(width: size, height: size)
                .modifier(Glass(shape: Circle(), dim: 0))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
    }
}

/// Mesmo efeito vidro do WallPeer (WallpaperGlass): vidro `.clear` do sistema,
/// sem fundo leitoso. `dim` é só uma sombra leve para dar leitura ao texto.
struct Glass<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    var dim: Double = 0.06
    /// Superfícies grandes (painel, menu, abas): sem o desfoque da tela por trás,
    /// o vidro claro some sobre páginas brancas — então escurece o fundo.
    var base = false
    @ObservedObject private var settings = Settings.shared
    private var effDim: Double {
        base && !(settings.blurEnabled && settings.hoverOpens) ? max(dim, 0.55) : dim
    }
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if reduceTransparency {
                content.glassEffect(.regular, in: shape)
            } else {
                content.foregroundStyle(.white)
                    .glassEffect(.clear, in: shape)
                    .background { shape.fill(.black.opacity(effDim)) }
            }
        } else {
            content.foregroundStyle(.white).background { shape.fill(.ultraThinMaterial) }
        }
    }
}

/// Desfoque + opacidade + leve escala: a transição "nível Mac" entre abas.
private struct BlurFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 14 : 0)
            .opacity(active ? 0 : 1)
            .scaleEffect(active ? 0.97 : 1, anchor: .top)
    }
}

extension AnyTransition {
    static var blurFade: AnyTransition {
        .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
    }
}
