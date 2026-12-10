import AppKit

/// Desfoca toda a tela (todas as telas) enquanto o notch está aberto.
/// Uma janela transparente por tela, abaixo do painel, que não pega cliques.
@MainActor
final class BlurOverlay {
    static let shared = BlurOverlay()
    private var hidePreview: DispatchWorkItem?
    private var windows: [NSWindow] = []
    /// Telas a desfocar (nil = todas). Definido pelo app conforme a opção.
    var onlyScreen: NSScreen?
    private var builtFor: [CGRect] = []

    func set(visible: Bool, amount: Double) {
        if visible { show(amount) } else { hide() }
    }

    private var dims: [NSView] = []

    private func show(_ amount: Double) {
        let targets = onlyScreen.map { [$0] } ?? NSScreen.screens
        if !windows.isEmpty, builtFor != targets.map(\.frame) {
            // A opção mudou (ou um monitor entrou/saiu): refaz as janelas.
            windows.forEach { $0.orderOut(nil) }; windows = []; dims = []
        }
        if windows.isEmpty {
            builtFor = targets.map(\.frame)
            windows = targets.map { screen in
                let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
                w.ignoresMouseEvents = true; w.isReleasedWhenClosed = false
                w.level = .statusBar
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                // Desfoque escuro: blur + camada preta por cima (a camada dá o "escuro").
                let box = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
                let v = NSVisualEffectView(frame: box.bounds)
                v.material = .underWindowBackground; v.blendingMode = .behindWindow; v.state = .active
                v.appearance = NSAppearance(named: .darkAqua)
                v.autoresizingMask = [.width, .height]
                let dim = NSView(frame: box.bounds)
                dim.wantsLayer = true
                dims.append(dim)
                dim.autoresizingMask = [.width, .height]
                box.addSubview(v); box.addSubview(dim)
                w.contentView = box
                w.setFrame(screen.frame, display: false)
                w.alphaValue = 0
                w.orderFrontRegardless()
                return w
            }
        }
        let alpha: CGFloat = 1
        // 0% = só desfoque; 100% = 85% de preto por cima. Muda ao vivo pelo controle.
        for d in dims { d.layer?.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(amount) * 0.85).cgColor }
        for w in windows {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.35
                w.animator().alphaValue = alpha
            }
        }
    }

    /// Prévia ao vivo enquanto o controle é arrastado: o desfoque fica logo
    /// ABAIXO da janela de Configurações, para ela continuar visível por cima.
    func preview(_ amount: Double, below w: NSWindow?) {
        hidePreview?.cancel(); hidePreview = nil
        show(amount)
        for win in windows {
            win.level = .normal
            if let w { win.order(.below, relativeTo: w.windowNumber) }
        }
    }

    /// Solta o controle: mostra mais um instante e some.
    func endPreview() {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hidePreview = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func hide() {
        let ws = windows
        guard !ws.isEmpty else { return }
        windows = []
        dims = []
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.3
            ws.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { ws.forEach { $0.orderOut(nil) } })
    }
}
