import SwiftUI

/// Conteúdo da aba Cotas, sem store nem rede: usado pela UI e pelo teste de renderização.
/// Lista alinhada por grupo e janela: duração, saldo + barra, previsão + renovação.
struct QuotaContent: View {
    var states: [QuotaStore.Provider: QuotaStore.State]
    var now: Date
    var locale: Locale
    var loading = false
    /// `false` só na prévia (ImageRenderer não desenha o ScrollView do AppKit).
    var scrollable = true
    var onRefresh: () -> Void = {}

    // Colunas fixas (largura interna 516).
    private static let gap: CGFloat = 10
    private static let nameW: CGFloat = 114
    private static let durW: CGFloat = 52
    private static let pctW: CGFloat = 50
    private static let fcW: CGFloat = 176
    private static let rowH: CGFloat = 38

    private static let mint = Color(red: 0.42, green: 0.90, blue: 0.72)
    private static let amber = Color(red: 1.0, green: 0.72, blue: 0.28)
    private static let red = Color(red: 1.0, green: 0.42, blue: 0.42)
    private static let violet = Color(red: 0.72, green: 0.65, blue: 0.96)
    private static let teal = Color(red: 0.52, green: 0.84, blue: 0.82)

    /// Tradução local pelo `locale` injetado (não consulta `Settings`).
    private func tr(_ pt: String, _ en: String) -> String { locale.identifier.hasPrefix("pt") ? pt : en }

    private enum Status { case loading, waiting, failure(QuotaFailure) }
    private struct Group: Identifiable {
        var id: String
        var symbol: String
        var tint: Color
        var title: String
        var subtitle: String?
        var windows: [QuotaWindow]
        var readAt: Date?
        var status: Status?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            legend.padding(.top, 8)
            if scrollable {
                ScrollView(.vertical, showsIndicators: false) { list }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                list
            }
        }
        .frame(width: 516, alignment: .topLeading)
    }

    // MARK: cabeçalho

    private var lastRead: Date? { QuotaStore.Provider.allCases.compactMap { states[$0]?.updated }.max() }

    private var header: some View {
        HStack(spacing: 10) {
            Text(tr("Cotas", "Quotas")).font(.system(size: 21, weight: .semibold))
            if loading {
                ProgressView().controlSize(.small)
            } else if let u = lastRead {
                Text(tr("Última leitura ", "Last read ") + u.formatted(.dateTime.hour().minute().locale(locale)))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
                    .rotationEffect(.degrees(loading ? 360 : 0))
                    .animation(loading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: loading)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).disabled(loading)
            .background(.white.opacity(0.1), in: Circle())
            .help(tr("Atualizar", "Refresh"))
        }
        .padding(.trailing, 40)      // folga para a engrenagem (canto superior direito do painel)
        .frame(height: 26)
        .offset(y: -4)
    }

    private var legend: some View {
        HStack(spacing: Self.gap) {
            Color.clear.frame(width: Self.nameW, height: 1)
            Text(tr("Janela", "Window")).frame(width: Self.durW, alignment: .leading)
            Text(tr("Saldo", "Balance")).frame(maxWidth: .infinity, alignment: .leading)
            Text(tr("Previsão", "Forecast")).frame(width: Self.fcW, alignment: .leading)
                .help(estimateHelp)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        .padding(.bottom, 4)
    }

    private var estimateHelp: String {
        tr("Estimativa: supõe manter o ritmo médio de uso desde o início da janela.",
           "Estimate: assumes the average usage pace since the window start continues.")
    }

    // MARK: lista

    private var list: some View {
        let top = groups(.claude) + groups(.codex)
        let agy = groups(.agy)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(top.enumerated()), id: \.element.id) { i, g in
                if i > 0 { rule }
                groupView(g)
            }
            agyDivider
            ForEach(Array(agy.enumerated()), id: \.element.id) { i, g in
                if i > 0 { rule }
                groupView(g)
            }
        }
    }

    private var rule: some View {
        Rectangle().fill(.white.opacity(0.07)).frame(height: 1).padding(.vertical, 5)
    }

    private var agyDivider: some View {
        let plan = resolved(.agy).snapshot?.plan
        return HStack(spacing: 8) {
            Text("Antigravity" + (plan.map { " · " + $0.capitalized } ?? ""))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            Rectangle().fill(.white.opacity(0.12)).frame(height: 1)
        }
        .padding(.top, 8).padding(.bottom, 5)
    }

    // MARK: dados

    /// Estado já filtrado: nunca mostra janela cujo horário de renovação passou.
    private func resolved(_ p: QuotaStore.Provider) -> QuotaStore.State {
        var s = states[p] ?? .init()
        if let stored = s.snapshot {
            if let live = QuotaParsing.dropRenewed(stored, now: now) { s.snapshot = live }
            else {
                s.snapshot = nil; s.updated = nil
                if !s.loading { s.failure = .remote(tr("janelas já renovadas", "windows already reset")) }
            }
        }
        return s
    }

    private func groups(_ p: QuotaStore.Provider) -> [Group] {
        let s = resolved(p)
        let name: String, symbol: String, tint: Color
        switch p {
        case .claude: (name, symbol, tint) = ("Claude Code", "terminal", Color(red: 0.93, green: 0.64, blue: 0.50))
        case .codex: (name, symbol, tint) = ("Codex", "chevron.left.forwardslash.chevron.right", Color(red: 0.56, green: 0.72, blue: 0.96))
        case .agy: (name, symbol, tint) = ("Antigravity", "sparkle", Self.violet)
        }
        func pending(_ status: Status) -> [Group] {
            [Group(id: "\(p)", symbol: symbol, tint: tint, title: p == .agy ? "" : name, subtitle: nil,
                   windows: [], readAt: nil, status: status)]
        }
        guard let snap = s.snapshot else {
            if s.loading { return pending(.loading) }
            if let f = s.failure { return pending(.failure(f)) }
            return pending(.waiting)
        }
        return snap.buckets.enumerated().map { i, b in
            if p == .agy {
                // A CLI informa "Gemini Models" e "Claude and GPT models": nomes curtos só na apresentação.
                let raw = b.name ?? "Antigravity"
                let low = raw.lowercased()
                let gemini = low.contains("gemini")
                let t = gemini ? "Gemini" : low.contains("claude") ? "Claude + GPT" : raw
                return Group(id: "agy\(i)", symbol: gemini ? "sparkle" : "bubbles.and.sparkles",
                             tint: gemini ? Self.violet : Self.teal, title: t, subtitle: nil,
                             windows: b.windows, readAt: s.updated, status: nil)
            }
            // Primeiro grupo: nome do provedor + plano; extras: nome do grupo.
            let title = (i == 0 ? nil : b.name) ?? name
            let sub = i == 0 ? [snap.plan?.capitalized, b.name].compactMap { $0 }.joined(separator: " · ") : ""
            return Group(id: "\(p)\(i)", symbol: symbol, tint: tint, title: title, subtitle: sub.isEmpty ? nil : sub,
                         windows: b.windows, readAt: s.updated, status: nil)
        }
    }

    // MARK: grupo e janela

    private func groupView(_ g: Group) -> some View {
        HStack(alignment: .center, spacing: Self.gap) {
            nameColumn(g)
            if let st = g.status {
                statusView(st).frame(maxWidth: .infinity, minHeight: Self.rowH, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(g.windows.enumerated()), id: \.offset) { _, w in windowRow(w, readAt: g.readAt) }
                }
            }
        }
    }

    private func nameColumn(_ g: Group) -> some View {
        // Altura de todas as linhas do grupo: o nome fica centralizado entre elas.
        let rows = CGFloat(max(1, g.windows.count))
        return HStack(spacing: 6) {
            if !g.title.isEmpty {
                Image(systemName: g.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(g.tint)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.title).font(.system(size: 13, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.85)
                    if let sub = g.subtitle {
                        Text(sub).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                }
            }
        }
        .frame(width: Self.nameW, height: Self.rowH * rows, alignment: .leading)
    }

    @ViewBuilder private func statusView(_ st: Status) -> some View {
        switch st {
        case .loading:
            Text(tr("Lendo…", "Reading…")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
        case .waiting:
            Text(tr("Aguardando leitura…", "Waiting for a reading…")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
        case .failure(let f):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Self.amber)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("Indisponível", "Unavailable")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.amber)
                    Text(QuotaView.message(f, locale: locale)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func windowRow(_ w: QuotaWindow, readAt: Date?) -> some View {
        let left = w.remainingPercent
        let proj = QuotaProjection.project(usedPercent: w.usedPercent, minutes: w.minutes, resetsAt: w.resetsAt, readAt: readAt)
        let out = proj == .exhausted || left <= 0
        var atRisk = false
        if case .mayRunOut = proj { atRisk = true }
        let barColor: Color = left < 10 ? Self.red : (left < 30 || atRisk) ? Self.amber : Self.mint
        return HStack(spacing: Self.gap) {
            durationLabel(w).frame(width: Self.durW, alignment: .leading)
                .help(w.model.map { tr("Subcota \($0) · ", "\($0) sub-quota · ") } .map { $0 + windowTitle(w) } ?? windowTitle(w))
            HStack(spacing: Self.gap) {
                Text("\(Int(left.rounded()))%").font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(out ? Self.red : .white).lineLimit(1)
                    .frame(width: Self.pctW, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.13))
                        if left > 0 { Capsule().fill(barColor).frame(width: max(3, g.size.width * left / 100)) }
                    }
                }
                .frame(height: 4)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 1) {
                if w.resetsAt == nil, case .unavailable = proj {
                    // Sem data: uma única linha secundária, sem repetir "sem estimativa".
                    Text(resetText(w)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.9).help(estimateHelp)
                } else {
                    forecast(proj)
                    Text(resetText(w)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1).minimumScaleFactor(0.9)
                }
            }
            .frame(width: Self.fcW, alignment: .leading)
        }
        .frame(height: Self.rowH)
    }

    /// Estimativa linear do ritmo médio desde o início da janela, calculada na hora da leitura.
    private func forecast(_ p: QuotaProjection) -> some View {
        let text: String, color: Color, risk: Bool
        switch p {
        case .exhausted: (text, color, risk) = (tr("Esgotada", "Exhausted"), Self.red, false)
        case .tooEarly: (text, color, risk) = (tr("Cedo para estimar", "Too early to estimate"), .white.opacity(0.55), false)
        case .mayRunOut(let d):
            // Previsão já no passado com leitura velha: não recalcula, só pede nova leitura.
            if d <= now { (text, color, risk) = (tr("Atualize a estimativa", "Refresh the estimate"), Self.amber, true) }
            else { (text, color, risk) = (tr("Pode acabar ", "May run out ") + QuotaView.forecastString(d, locale: locale), Self.amber, true) }
        case .leftover(let l): (text, color, risk) = (tr("Sobra de ~\(Int(l))%", "~\(Int(l))% left"), .white.opacity(0.8), false)
        case .atLimit: (text, color, risk) = (tr("No limite", "At the limit"), .white.opacity(0.8), false)
        case .unavailable: (text, color, risk) = (tr("Sem estimativa", "No estimate"), .white.opacity(0.55), false)
        }
        return HStack(spacing: 4) {
            if risk { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)) }
            Text(text).lineLimit(1).minimumScaleFactor(0.9)
        }
        .font(.system(size: 12, weight: p == .exhausted || risk ? .semibold : .regular))
        .foregroundStyle(color)
        .help(estimateHelp)
    }

    /// Duração curta da coluna "Janela": "5 h", "7 dias".
    /// Coluna Janela: duração; numa subcota, o nome do modelo em cima e a duração embaixo.
    @ViewBuilder private func durationLabel(_ w: QuotaWindow) -> some View {
        if let m = w.model {
            VStack(alignment: .leading, spacing: 0) {
                Text(m).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                Text(shortDuration(w)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        } else {
            Text(shortDuration(w)).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                .lineLimit(2).minimumScaleFactor(0.8)
        }
    }

    private func shortDuration(_ w: QuotaWindow) -> String {
        switch w.kind {
        case .short:
            let h = max(1, Int((Double(w.minutes ?? 300) / 60).rounded()))
            return "\(h) h"
        case .weekly:
            let d = max(1, (w.minutes ?? 10080) / 1440)
            return tr("\(d) dias", "\(d) days")
        case .other: return windowTitle(w)
        }
    }

    private func windowTitle(_ w: QuotaWindow) -> String {
        switch w.kind {
        case .short:
            let h = max(1, Int((Double(w.minutes ?? 300) / 60).rounded()))
            return tr("Janela de \(h) h", "\(h) h window")
        case .weekly: return tr("Semanal", "Weekly")
        case .other:
            if let l = w.label, !l.isEmpty { return l }
            if let m = w.minutes { return m >= 1440 ? tr("\(m / 1440) dias", "\(m / 1440) days") : tr("\(max(1, m / 60)) h", "\(max(1, m / 60)) h") }
            return tr("Janela", "Window")
        }
    }

    private func resetText(_ w: QuotaWindow) -> String {
        if let d = w.resetsAt { return tr("Renova ", "Resets ") + QuotaView.resetString(d, now: now, locale: locale) }
        return tr("Sem data de renovação", "No reset date")
    }
}
