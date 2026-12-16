import SwiftUI

/// Estado das cotas das três CLIs. Atualiza ao abrir a aba e sob demanda;
/// a leitura roda fora da thread principal e cada processo tem timeout.
/// Cache curto: reabrir a aba não repete a chamada enquanto o dado é recente.
@MainActor
final class QuotaStore: ObservableObject {
    static let shared = QuotaStore()

    enum Provider: CaseIterable { case claude, codex, agy }
    struct State {
        var snapshot: QuotaSnapshot?
        var updated: Date?
        var attempted: Date?
        var loading = false
        var failure: QuotaFailure?
    }
    @Published private(set) var states: [Provider: State] = [.claude: State(), .codex: State(), .agy: State()]

    static let freshFor: TimeInterval = 60        // dado bom: não relê ao reabrir
    static let retryAfterFailure: TimeInterval = 15
    static let manualMinInterval: TimeInterval = 5

    /// Ao abrir a aba: relê só o que está velho, com falha antiga ou com janela já renovada.
    func refreshIfStale() {
        let now = Date()
        for p in Provider.allCases {
            let s = states[p]!
            if s.loading { continue }
            if let a = s.attempted {
                let limit = s.failure == nil ? Self.freshFor : Self.retryAfterFailure
                if now.timeIntervalSince(a) < limit, Self.expiredReset(s.snapshot, now: now) == nil { continue }
            }
            refresh(p)
        }
    }

    /// Maior horário de renovação já vencido no snapshot (nil se nenhuma janela venceu).
    nonisolated static func expiredReset(_ snap: QuotaSnapshot?, now: Date) -> Date? {
        snap?.buckets.flatMap(\.windows).compactMap(\.resetsAt).filter { $0 <= now }.max()
    }

    /// Todos os horários de renovação de todos os snapshots, ordenados (chave de reagendamento).
    var allResets: [Date] {
        states.values.compactMap(\.snapshot).flatMap(\.buckets).flatMap(\.windows)
            .compactMap(\.resetsAt).sorted()
    }

    /// Próximo despertar: o primeiro reset futuro (+0,1 s) ou, no máximo, `tick` segundos adiante.
    nonisolated static func nextWake(now: Date, resets: [Date], tick: TimeInterval = 30) -> Date {
        let limit = now.addingTimeInterval(tick)
        guard let r = resets.filter({ $0 > now }).min() else { return limit }
        return min(limit, r.addingTimeInterval(0.1))
    }

    /// Chamado no instante de uma renovação: relê só se o dado foi lido ANTES do reset vencido.
    /// Resposta já posterior ao reset (mesmo vencida) não dispara nova leitura, evitando laço.
    func refreshExpired(now: Date) {
        for p in Provider.allCases {
            guard let s = states[p], !s.loading, let r = Self.expiredReset(s.snapshot, now: now) else { continue }
            if let u = s.updated, u >= r { continue }
            refresh(p)
        }
    }

    /// Botão manual: ignora o cache, mas não dispara de novo dentro de poucos segundos.
    func refreshAll() {
        let now = Date()
        for p in Provider.allCases {
            if let a = states[p]?.attempted, now.timeIntervalSince(a) < Self.manualMinInterval { continue }
            refresh(p)
        }
    }

    private func refresh(_ p: Provider) {
        guard states[p]?.loading != true else { return }
        states[p]?.loading = true
        Task.detached(priority: .utility) {
            let r: Result<QuotaReading, QuotaFailure>
            switch p {
            case .claude: r = QuotaRunners.claude()
            case .codex: r = QuotaRunners.codex()
            case .agy: r = QuotaRunners.agy()
            }
            await MainActor.run { QuotaStore.shared.finish(p, r) }
        }
    }

    private func finish(_ p: Provider, _ r: Result<QuotaReading, QuotaFailure>) {
        var s = states[p] ?? State()
        s.loading = false
        s.attempted = Date()
        switch r {
        case .success(let r): s.snapshot = r.snapshot; s.updated = r.asOf; s.failure = nil
        case .failure(let f):
            // Falha nunca fica escondida atrás de dado antigo.
            s.failure = f; s.snapshot = nil; s.updated = nil
        }
        states[p] = s
    }

    var anyLoading: Bool { states.values.contains { $0.loading } }
}

/// Aba Cotas: liga a `QuotaStore` ao conteúdo puro (`QuotaContent`) e cuida do reagendamento.
struct QuotaView: View {
    @ObservedObject var store = QuotaStore.shared
    @ObservedObject var settings = Settings.shared
    /// Vem da BarView: invalida o corpo e reinicia a tarefa ao reabrir o painel.
    var expanded = true
    @State private var tick = 0
    private var locale: Locale { Locale(identifier: settings.language == .pt ? "pt_BR" : "en_US") }

    private struct TaskKey: Hashable { var resets: [Date]; var expanded: Bool }

    /// Altura externa do painel: o caso real (7 janelas, com o Fable) cabe sem rolar.
    static let panelHeight: CGFloat = 412
    /// Grafite do fundo desta aba, sob o vidro nativo.
    static let graphite = Color(red: 0.085, green: 0.093, blue: 0.108)

    var body: some View {
        QuotaContent(states: store.states, now: Date(), locale: locale, loading: store.anyLoading,
                     scrollable: true, onRefresh: { store.refreshAll() })
        .onAppear { store.refreshIfStale() }
        // Reinicia quando muda qualquer reset (nova leitura) ou o painel abre/fecha.
        // Acorda no próximo reset (ou a cada 30 s) para reavaliar o corpo.
        .task(id: TaskKey(resets: store.allResets, expanded: expanded)) {
            guard expanded else { return }
            store.refreshExpired(now: Date())
            while !Task.isCancelled {
                let t = Date()
                let wake = QuotaStore.nextWake(now: t, resets: store.allResets)
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, wake.timeIntervalSince(t)) * 1_000_000_000))
                if Task.isCancelled { break }
                tick &+= 1   // força nova avaliação do body com now real
                store.refreshExpired(now: Date())
            }
        }
    }

    /// Hoje: só a hora; outro dia: dia da semana + hora (horário local).
    static func resetString(_ d: Date, now: Date = Date(), locale: Locale) -> String {
        let time = d.formatted(.dateTime.hour().minute().locale(locale))
        if Calendar.current.isDate(d, inSameDayAs: now) { return time }
        return d.formatted(.dateTime.weekday(.abbreviated).day().locale(locale)) + " · " + time
    }

    /// Previsão: sempre dia/mês e hora local (curto), inclusive hoje.
    static func forecastString(_ d: Date, locale: Locale) -> String {
        d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).hour().minute().locale(locale))
    }

    /// Mensagem de falha no idioma do `locale` injetado (não consulta os ajustes).
    static func message(_ f: QuotaFailure, locale: Locale) -> String {
        let pt = locale.identifier.hasPrefix("pt")
        func t(_ a: String, _ b: String) -> String { pt ? a : b }
        switch f {
        case .notInstalled: return t("CLI não encontrada no caminho esperado.", "CLI not found at the expected path.")
        case .timeout: return t("A CLI não respondeu a tempo.", "The CLI did not answer in time.")
        case .remote(let m): return t("A CLI respondeu com erro: ", "The CLI returned an error: ") + String(m.prefix(80))
        case .unreadable: return t("Não consegui ler a resposta da CLI.", "Could not read the CLI response.")
        case .spawn: return t("Não consegui iniciar a CLI.", "Could not start the CLI.")
        }
    }
}
