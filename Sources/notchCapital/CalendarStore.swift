import EventKit
import SwiftUI
import AppKit

struct AgendaEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendar: String
    let color: Color
    let location: String?
    let joinURL: URL?
    let notes: String?
    let link: URL?
    let eventID: String?

    /// Abre o evento no app Calendário.
    func openInCalendar() {
        if let id = eventID?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let u = URL(string: "ical://ekevent/\(id)?method=show&options=more"),
           NSWorkspace.shared.open(u) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
    }
}

/// Lê o Calendário do macOS pelo EventKit (API pública). Sem acesso, mostra o
/// motivo na tela; não inventa eventos.
@MainActor
final class CalendarStore: ObservableObject {
    enum Access { case unknown, granted, denied }

    @Published var access: Access = .unknown
    @Published var day: Date = Calendar.current.startOfDay(for: Date())
    @Published var events: [AgendaEvent] = []
    /// Reunião que começa em até 15 min (ou já está rolando) — aviso na aba Música.
    @Published var upcoming: AgendaEvent?
    /// Mês mostrado na grade (primeiro dia do mês).
    @Published var month: Date = Calendar.current.dateInterval(of: .month, for: Date())!.start
    /// Cores dos eventos por dia do mês visível (para os pontinhos).
    @Published var dots: [Date: [Color]] = [:]
    @Published var errorText: String?

    private let store = EKEventStore()
    private var timer: Timer?
    private var started = false

    func startIfNeeded() {
        guard !started else { reload(); return }
        started = true
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        Task { await requestAccess() }
    }

    func requestAccess() async {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
        case .notDetermined:
            do {
                access = try await store.requestFullAccessToEvents() ? .granted : .denied
            } catch {
                access = .denied
                errorText = error.localizedDescription
            }
        default:
            access = .denied
        }
        reload()
    }

    func select(_ d: Date) {
        let cal = Calendar.current
        day = cal.startOfDay(for: d)
        month = cal.dateInterval(of: .month, for: day)!.start
        reload()
    }
    func shiftMonth(_ n: Int) {
        month = Calendar.current.date(byAdding: .month, value: n, to: month)!
        reload()
    }
    func shift(days: Int) { select(Calendar.current.date(byAdding: .day, value: days, to: day)!) }

    /// 6 semanas x 7 dias cobrindo o mês (com dias do mês vizinho nas pontas).
    var grid: [Date] {
        let cal = Calendar.current
        let start = cal.dateInterval(of: .weekOfYear, for: month)?.start ?? month
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }

    /// Busca no EventKit fora da thread principal e só publica o resultado nela.
    func reload() {
        guard access == .granted else { events = []; dots = [:]; return }
        let cal = Calendar.current
        let day = self.day, g = grid, store = self.store
        Task {
            let now = Date()
            let (dayEvs, monthEvs, soonEvs) = await Task.detached(priority: .userInitiated) { () -> ([EKEvent], [EKEvent], [EKEvent]) in
                let p3 = store.predicateForEvents(withStart: now.addingTimeInterval(-3600), end: now.addingTimeInterval(15 * 60), calendars: nil)
                let p1 = store.predicateForEvents(withStart: day, end: cal.date(byAdding: .day, value: 1, to: day)!, calendars: nil)
                let p2 = store.predicateForEvents(withStart: g.first!, end: cal.date(byAdding: .day, value: 1, to: g.last!)!, calendars: nil)
                return (store.events(matching: p1), store.events(matching: p2), store.events(matching: p3))
            }.value
            upcoming = map(soonEvs).first { !$0.isAllDay && $0.end > now && $0.start <= now.addingTimeInterval(15 * 60) }
            guard day == self.day else { return } // usuário já trocou de dia
            events = map(dayEvs)
            var m: [Date: [Color]] = [:]
            for e in map(monthEvs) {
                var d = cal.startOfDay(for: e.start)
                // Evento de vários dias marca cada dia.
                while d < e.end && d <= g.last! {
                    if (m[d]?.count ?? 0) < 3 { m[d, default: []].append(e.color) }
                    d = cal.date(byAdding: .day, value: 1, to: d)!
                }
            }
            dots = m
        }
    }

    private func map(_ evs: [EKEvent]) -> [AgendaEvent] {
        evs.map { e in
            AgendaEvent(id: (e.eventIdentifier ?? UUID().uuidString) + "\(e.startDate.timeIntervalSince1970)",
                        title: e.title ?? tr("(sem título)", "(untitled)"),
                        start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
                        calendar: e.calendar?.title ?? "",
                        color: Color(cgColor: e.calendar?.cgColor ?? CGColor(gray: 0.7, alpha: 1)),
                        location: e.location,
                        joinURL: Self.joinURL([e.url?.absoluteString, e.location, e.notes]),
                        notes: e.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                        link: e.url, eventID: e.eventIdentifier)
        }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Link de reunião (Meet, Zoom, Teams, Webex) achado no evento.
    static func joinURL(_ texts: [String?]) -> URL? {
        let hosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com"]
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for t in texts.compactMap({ $0 }) {
            let r = NSRange(t.startIndex..., in: t)
            for m in detector?.matches(in: t, range: r) ?? [] {
                if let u = m.url, let h = u.host, hosts.contains(where: { h.hasSuffix($0) }) { return u }
            }
        }
        return nil
    }
}

/// Abre um painel de Privacidade do Ajustes e o traz para a frente.
@MainActor
func openPrivacyPane(_ anchor: String) {
    let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    NSWorkspace.shared.open(url, configuration: cfg) { app, _ in
        DispatchQueue.main.async {
            app?.activate()
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first?.activate()
        }
    }
}
