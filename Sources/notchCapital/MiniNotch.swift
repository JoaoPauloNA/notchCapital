import AppKit
import SwiftUI

/// Mini-player com o notch fechado: "asas" pretas coladas ao notch, com a
/// capa à esquerda e uma onda animada à direita enquanto a música toca.
/// Não pega o mouse (a abertura continua pelo hover / atalho).
@MainActor
final class MiniNotch {
    static let wing: CGFloat = 42
    private var window: NSPanel?

    func attach(np: NowPlaying, state: NotchState) {
        let w = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.ignoresMouseEvents = true
        // Acima da barra de menus, abaixo do painel grande.
        w.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.contentView = NSHostingView(rootView: MiniNotchView(np: np, state: state))
        window = w
    }

    /// Coloca as asas em volta do notch da tela escolhida. Sem notch, some.
    func place(on screen: NSScreen) {
        guard let w = window else { return }
        let top = screen.safeAreaInsets.top
        guard top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea else {
            w.orderOut(nil); return
        }
        let notchW = screen.frame.width - l.width - r.width
        let width = notchW + Self.wing * 2
        w.setFrame(NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - top, width: width, height: top),
                   display: true)
        (w.contentView as? NSHostingView<MiniNotchView>)?.rootView.notchWidth = notchW
        w.orderFrontRegardless()
    }
}

struct MiniNotchView: View {
    @ObservedObject var np: NowPlaying
    @ObservedObject var state: NotchState
    @ObservedObject var settings = Settings.shared
    var notchWidth: CGFloat = 200

    #if NOTCH_TESTES
    /// Teste: NOTCH_TESTE_MINI=1 mostra as asas mesmo com a música pausada.
    static let forced = ProcessInfo.processInfo.environment["NOTCH_TESTE_MINI"] != nil
    #else
    static let forced = false
    #endif

    private var show: Bool {
        settings.miniPlayer && !state.expanded && (np.track?.isPlaying == true || Self.forced)
    }

    var body: some View {
        GeometryReader { g in
            let h = g.size.height
            let wing = show ? MiniNotch.wing : 0
            HStack(spacing: 0) {
                art(h).frame(width: wing, alignment: .center).opacity(show ? 1 : 0)
                Color.clear.frame(width: notchWidth)
                Bars(color: Color(nsColor: np.tint ?? .systemGreen), playing: show)
                    .frame(width: wing, alignment: .center).opacity(show ? 1 : 0)
            }
            .frame(height: h)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous)
                .fill(.black))
            .frame(maxWidth: .infinity) // centraliza: as asas crescem para os lados
            .animation(.smooth(duration: 0.4, extraBounce: 0.05), value: show)
        }
    }

    private func art(_ h: CGFloat) -> some View {
        let s = max(14, h - 12)
        return Group {
            if let img = np.artwork {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: s * 0.55, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: s, height: s)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Quatro barrinhas que sobem e descem (só animam enquanto toca).
private struct Bars: View {
    let color: Color
    let playing: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<4, id: \.self) { i in
                    let v = 0.35 + 0.65 * abs(sin(t * (3.1 + Double(i) * 0.9) + Double(i) * 1.3))
                    Capsule().fill(color.opacity(0.95)).frame(width: 3, height: 14 * v)
                }
            }
            .frame(height: 14)
        }
    }
}
