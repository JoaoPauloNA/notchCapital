import SwiftUI

/// Barra de progresso no estilo do controle de Som do macOS 27 (controle
/// nativo, trilho branco). Anda sozinha durante o play; arrastar e soltar
/// avança a música no próprio player.
struct ProgressRow: View {
    @ObservedObject var np: NowPlaying
    @State private var dragValue: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let t = np.track
            let dur = max(t?.duration ?? 0, 1)
            let elapsed = (t?.isPlaying ?? false) ? ctx.date.timeIntervalSince(t?.readAt ?? ctx.date) : 0
            let live = min(dur, max(0, (t?.position ?? 0) + elapsed))
            let shown = dragValue ?? live
            HStack(spacing: 8) {
                Text(Self.fmt(shown)).frame(width: 34, alignment: .trailing)
                Slider(value: Binding(get: { shown }, set: { dragValue = $0 }), in: 0...dur) { editing in
                    if !editing, let v = dragValue {
                        np.seek(to: v)
                        // segura o valor arrastado até a leitura nova chegar
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { dragValue = nil }
                    }
                }
                .tint(.white).controlSize(.small)
                Text("-" + Self.fmt(max(0, dur - shown))).frame(width: 38, alignment: .leading)
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
            .disabled(t == nil || (t?.duration ?? 0) <= 0)
        }
    }

    static func fmt(_ s: Double) -> String {
        let n = Int(s.rounded(.down))
        return "\(n / 60):" + String(format: "%02d", n % 60)
    }
}

/// Volume do player numa cápsula de vidro, igual ao controle de Som do macOS 27.
struct VolumeRow: View {
    @ObservedObject var np: NowPlaying
    /// Avisa a barra que o volume foi mexido (para adiar o fechamento automático).
    var touched: () -> Void = {}
    @State private var value: Double?
    @State private var pending: DispatchWorkItem?

    var body: some View {
        let v = value ?? np.track?.volume ?? 0
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Slider(value: Binding(get: { v }, set: { change($0) }), in: 0...100)
                .tint(.white).controlSize(.small)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10, weight: .semibold))
        }
        .padding(.horizontal, 12).frame(height: 26)
        .modifier(Glass(shape: Capsule(), dim: 0))
        .disabled(np.track == nil)
    }

    /// Mostra na hora e manda para o player com um pequeno intervalo,
    /// para não disparar um script a cada pixel arrastado.
    private func change(_ nv: Double) {
        value = nv
        touched()
        pending?.cancel()
        let work = DispatchWorkItem {
            np.setVolume(nv)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if value == nv { value = nil } }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}
