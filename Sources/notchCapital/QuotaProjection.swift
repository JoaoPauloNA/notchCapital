import Foundation

/// Previsão linear simples (sem histórico) de esgotamento de uma janela de cota.
/// Função pura: só usa o instante da leitura bem-sucedida, nunca o relógio atual.
enum QuotaProjection: Equatable {
    case exhausted                 // 100% usado
    case tooEarly                  // janela recente demais para estimar
    case mayRunOut(Date)           // fim projetado antes da renovação
    case leftover(Double)          // sobra prevista (%) na renovação, já arredondada, > 0
    case atLimit                   // sobra arredonda para zero
    case unavailable               // sem reset, duração inválida, janela vencida ou sem leitura

    /// Janela mínima decorrida para estimar: 5 min ou 1% da duração (o maior).
    static let minElapsedSeconds: TimeInterval = 300
    static let minElapsedFraction = 0.01

    /// - Parameters:
    ///   - usedPercent: % usado na leitura.
    ///   - minutes: duração da janela informada pela fonte.
    ///   - resetsAt: renovação informada pela fonte.
    ///   - readAt: instante da leitura que produziu `usedPercent`.
    static func project(usedPercent: Double, minutes: Int?, resetsAt: Date?, readAt: Date?) -> QuotaProjection {
        guard usedPercent.isFinite else { return .unavailable }
        guard let readAt, let resetsAt else { return usedPercent >= 100 ? .exhausted : .unavailable }
        if resetsAt <= readAt { return .unavailable }                       // janela vencida
        if usedPercent >= 100 { return .exhausted }
        guard let minutes, minutes > 0 else { return .unavailable }         // duração inválida
        let duration = Double(minutes) * 60
        let remaining = resetsAt.timeIntervalSince(readAt)
        let elapsed = duration - remaining                                  // início inferido = reset - duração
        guard duration.isFinite, remaining.isFinite, elapsed > 0 else { return .unavailable }
        if elapsed < max(minElapsedSeconds, duration * minElapsedFraction) { return .tooEarly }
        let used = max(0, usedPercent)
        if used == 0 { return .leftover(100) }
        let projected = used * duration / elapsed                           // % usado no reset mantendo a média
        guard projected.isFinite else { return .unavailable }
        if projected > 100 {
            let seconds = (100 - used) * elapsed / used
            guard seconds.isFinite else { return .unavailable }
            let end = readAt.addingTimeInterval(seconds)
            return end < resetsAt ? .mayRunOut(end) : .atLimit
        }
        let left = (100 - projected).rounded()
        return left <= 0 ? .atLimit : .leftover(left)
    }
}
