import SwiftUI

/// Aba Calendário com a identidade do notchCapital: data grande em serifa à
/// esquerda (como o título do WallPeer), cartões de vidro, verde como destaque.
struct CalendarView: View {
    @ObservedObject var cal: CalendarStore
    @ObservedObject var settings = Settings.shared
    private let accent = Color.green
    @State private var openEvent: String?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            HStack(alignment: .top, spacing: 22) {
                dateColumn(now: ctx.date)
                agenda(now: ctx.date)
            }
        }
    }

    private var locale: Locale { Locale(identifier: settings.language == .pt ? "pt_BR" : "en_US") }
    private func time(_ d: Date) -> String { d.formatted(.dateTime.hour().minute().locale(locale)) }

    // MARK: mês inteiro (grade)

    private func dateColumn(now: Date) -> some View {
        var calendar = Calendar.current
        calendar.locale = locale // letras dos dias no idioma do app, não do sistema
        let symbols = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let heads = Array(symbols[first...] + symbols[..<first])
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(firstUpper(cal.month.formatted(.dateTime.month(.wide).year().locale(locale))))
                    .font(.system(size: 15, weight: .semibold, design: .serif)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 2)
                RoundButton(symbol: "chevron.left", size: 22) { cal.shiftMonth(-1) }
                RoundButton(symbol: "chevron.right", size: 22) { cal.shiftMonth(1) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 1), count: 7), spacing: 1) {
                ForEach(Array(heads.enumerated()), id: \.offset) { _, h in
                    Text(h).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                }
                ForEach(cal.grid, id: \.self) { d in dayCell(d, now: now) }
            }
            Button(tr("Hoje", "Today")) { cal.select(now) }
                .buttonStyle(CapsuleGlassStyle()).font(.system(size: 10.5, weight: .semibold))
                .disabled(calendar.isDate(cal.day, inSameDayAs: now))
        }
        .frame(width: 188, alignment: .leading)
    }

    private func dayCell(_ d: Date, now: Date) -> some View {
        let c = Calendar.current
        let selected = c.isDate(d, inSameDayAs: cal.day)
        let today = c.isDate(d, inSameDayAs: now)
        let inMonth = c.isDate(d, equalTo: cal.month, toGranularity: .month)
        return Button { cal.select(d) } label: {
            VStack(spacing: 1) {
                Text(d.formatted(.dateTime.day().locale(locale)))
                    .font(.system(size: 10.5, weight: selected ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(inMonth ? 1 : 0.3))
                    .frame(width: 20, height: 18)
                    .background(.white.opacity(selected ? 0.22 : 0), in: Capsule())
                    .overlay { if today { Capsule().strokeBorder(accent, lineWidth: 1.2) } }
                HStack(spacing: 1.5) {
                    ForEach(Array((cal.dots[c.startOfDay(for: d)] ?? []).enumerated()), id: \.offset) { _, col in
                        Circle().fill(col.opacity(inMonth ? 1 : 0.4)).frame(width: 3, height: 3)
                    }
                }.frame(height: 3)
            }.frame(width: 26, height: 25).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    // MARK: agenda

    @ViewBuilder private func agenda(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(now: now)
            switch cal.access {
            case .unknown:
                card { Text(tr("Pedindo acesso ao Calendário…", "Requesting Calendar access…")).font(.system(size: 12)) }
            case .denied:
                card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Sem acesso ao Calendário", "No Calendar access")).font(.system(size: 13, weight: .semibold))
                        Text(cal.errorText ?? tr("Libere o notchCapital em Privacidade › Calendários.",
                                                "Allow notchCapital in Privacy › Calendars."))
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                        Button(tr("Abrir Ajustes", "Open Settings")) { openPrivacyPane("Privacy_Calendars") }
                            .buttonStyle(CapsuleGlassStyle()).font(.system(size: 11, weight: .semibold))
                    }
                }
            case .granted:
                content(now: now)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(now: Date) -> some View {
        let isToday = Calendar.current.isDate(cal.day, inSameDayAs: now)
        let timed = cal.events.filter { !$0.isAllDay }
        let ahead = timed.filter { $0.end > now }.count
        var summary = timed.isEmpty ? "" : "\(timed.count) " + (timed.count == 1 ? tr("compromisso", "event") : tr("compromissos", "events"))
        if isToday && !timed.isEmpty { summary += " · \(ahead) " + tr("pela frente", "ahead") }
        return VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(isToday ? tr("Hoje", "Today") : firstUpper(cal.day.formatted(.dateTime.weekday(.wide).locale(locale))))
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                Text(cal.day.formatted(.dateTime.day().month(.abbreviated).locale(locale)))
                    .font(.system(size: 22, weight: .regular, design: .serif)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            if !summary.isEmpty {
                Text(summary).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 40) // espaço da engrenagem
    }

    @ViewBuilder private func content(now: Date) -> some View {
        let isToday = Calendar.current.isDate(cal.day, inSameDayAs: now)
        let allDay = cal.events.filter(\.isAllDay)
        let timed = cal.events.filter { !$0.isAllDay }
        if !allDay.isEmpty {
            HStack(spacing: 6) {
                ForEach(allDay) { e in
                    HStack(spacing: 5) {
                        Circle().fill(e.color).frame(width: 6, height: 6)
                        Text(e.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(e.color.opacity(0.22), in: Capsule())
                }
            }
        }
        if timed.isEmpty {
            card {
                HStack(spacing: 10) {
                    Image(systemName: "sun.max").font(.system(size: 18)).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tr("Dia livre", "Free day")).font(.system(size: 13, weight: .semibold))
                        Text(isToday ? tr("Nada na agenda até o fim do dia.", "Nothing left today.")
                                     : tr("Sem compromissos neste dia.", "No events this day."))
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        } else {
            if isToday, let next = timed.first(where: { $0.end > now }) { nextCard(next, now: now) }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(rows(timed, isToday: isToday, now: now), id: \.id) { r in
                        switch r.kind {
                        case .now: nowLine(now)
                        case .event(let e): eventRow(e, now: now, isToday: isToday)
                        }
                    }
                }
            }
        }
    }

    private struct Row { enum Kind { case now, event(AgendaEvent) }; let id: String; let kind: Kind }

    private func rows(_ timed: [AgendaEvent], isToday: Bool, now: Date) -> [Row] {
        var out: [Row] = []
        var drew = !isToday
        for e in timed {
            if !drew && e.start > now { out.append(Row(id: "now", kind: .now)); drew = true }
            out.append(Row(id: e.id, kind: .event(e)))
        }
        if !drew { out.append(Row(id: "now", kind: .now)) }
        return out
    }

    private func nextCard(_ e: AgendaEvent, now: Date) -> some View {
        let live = e.start <= now
        let when = live ? tr("AGORA · faltam ", "NOW · ") + dur(e.end.timeIntervalSince(now)) + (live ? "" : "")
                        : tr("PRÓXIMO · em ", "NEXT · in ") + dur(e.start.timeIntervalSince(now))
        return card {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(e.color).frame(width: 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(when).font(.system(size: 10, weight: .bold)).foregroundStyle(accent)
                    Text(e.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text("\(time(e.start))–\(time(e.end))" + (e.calendar.isEmpty ? "" : " · \(e.calendar)"))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let url = e.joinURL {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label(tr("Entrar", "Join"), systemImage: "video.fill").font(.system(size: 11, weight: .semibold))
                    }.buttonStyle(CapsuleGlassStyle())
                }
            }
        }
    }

    private func nowLine(_ now: Date) -> some View {
        HStack(spacing: 8) {
            Text(time(now)).font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(accent)
                .frame(width: 40, alignment: .leading)
            ZStack(alignment: .leading) {
                Capsule().fill(accent).frame(height: 1.5)
                Circle().fill(accent).frame(width: 6, height: 6).offset(x: -3)
            }
        }.padding(.vertical, 3)
    }

    @ViewBuilder private func eventRow(_ e: AgendaEvent, now: Date, isToday: Bool) -> some View {
        let past = isToday && e.end <= now
        let live = isToday && e.start <= now && e.end > now
        let right: String = {
            if past { return tr("terminou", "done") }
            if live { return tr("agora", "now") }
            if isToday { return tr("em ", "in ") + dur(e.start.timeIntervalSince(now)) }
            return dur(e.end.timeIntervalSince(e.start))
        }()
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(time(e.start)).font(.system(size: 12, weight: .bold).monospacedDigit())
                Text(time(e.end)).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.white.opacity(0.5))
            }.frame(width: 40, alignment: .leading)
            RoundedRectangle(cornerRadius: 1.5).fill(e.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(e.title).font(.system(size: 12.5)).lineLimit(1)
                    if e.joinURL != nil { Image(systemName: "video.fill").font(.system(size: 8.5)).foregroundStyle(accent) }
                }
                if !e.calendar.isEmpty {
                    Text(e.calendar).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text(right).font(.system(size: 10.5, weight: live ? .bold : .regular))
                .foregroundStyle(live ? accent : .white.opacity(0.55))
        }
        .padding(.vertical, 4)
        .opacity(past && openEvent != e.id ? 0.45 : 1)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.smooth(duration: 0.3)) { openEvent = openEvent == e.id ? nil : e.id } }
        if openEvent == e.id { details(e).transition(.blurFade) }
    }

    /// Tira as linhas decorativas que o Google Meet/Teams põem nas notas (-::~:~::-).
    private func cleanNotes(_ s: String?) -> String? {
        guard let s else { return nil }
        let lines = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { l in !l.isEmpty && !l.allSatisfy { "-:~_=*. ".contains($0) } }
        let r = lines.joined(separator: "\n")
        return r.isEmpty ? nil : r
    }

    /// Detalhes do evento (abre ao clicar na linha).
    private func details(_ e: AgendaEvent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let l = e.location, !l.isEmpty {
                Label(l, systemImage: "mappin.and.ellipse").lineLimit(2)
            }
            if let n = cleanNotes(e.notes) {
                Text(n).lineLimit(4).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 6) {
                if let j = e.joinURL {
                    Button(tr("Entrar", "Join")) { NSWorkspace.shared.open(j) }.buttonStyle(CapsuleGlassStyle())
                } else if let u = e.link {
                    Button(tr("Abrir link", "Open link")) { NSWorkspace.shared.open(u) }.buttonStyle(CapsuleGlassStyle())
                }
                Button(tr("Abrir no Calendário", "Open in Calendar")) { e.openInCalendar() }.buttonStyle(CapsuleGlassStyle())
            }
            .font(.system(size: 11, weight: .semibold))
        }
        .font(.system(size: 11))
        .padding(10).padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// "dezembro de 2026" → "Dezembro de 2026" (só a primeira letra).
    private func firstUpper(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func dur(_ s: TimeInterval) -> String {
        let m = max(0, Int((s / 60).rounded(.up)))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h" + String(format: "%02d", m % 60)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(.white.opacity(0.09)) }
    }
}
