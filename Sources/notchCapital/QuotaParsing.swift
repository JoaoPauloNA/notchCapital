import Foundation

/// Parsing puro (sem I/O) das cotas das CLIs. Separado da UI e dos processos
/// para poder ser testado com texto fixo.

struct QuotaWindow: Equatable {
    enum Kind: Equatable { case short, weekly, other }
    var kind: Kind
    /// Rótulo cru quando a fonte informa.
    var label: String?
    /// Duração da janela em minutos, quando informada.
    var minutes: Int?
    var usedPercent: Double          // 0…100
    var resetsAt: Date?
    /// Subcota de um modelo dentro do mesmo limite (ex.: "Fable" no Claude); nil = limite geral.
    var model: String? = nil
    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }
}

struct QuotaBucket: Equatable {
    /// Modelo/limite discriminado pela fonte (nil = limite geral).
    var name: String?
    var windows: [QuotaWindow]
}

struct QuotaSnapshot: Equatable {
    var plan: String?
    var buckets: [QuotaBucket]
}

enum QuotaParseError: Error, Equatable {
    case remote(String)   // a própria CLI respondeu com erro
    case malformed        // resposta sem o formato esperado
    case empty            // formato certo, mas sem nenhuma janela
}

enum QuotaParsing {
    // MARK: Codex (app-server, JSONL)

    /// `lines`: saída do app-server. Procura a resposta do id 2.
    static func parseCodex(_ output: String) -> Result<QuotaSnapshot, QuotaParseError> {
        for line in output.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["id"] as? Int) == 2 else { continue }
            if let err = obj["error"] as? [String: Any] {
                return .failure(.remote((err["message"] as? String) ?? "erro"))
            }
            if obj["error"] != nil { return .failure(.remote("erro")) }
            guard let result = obj["result"] as? [String: Any] else { return .failure(.malformed) }
            return codexSnapshot(result)
        }
        return .failure(.malformed)
    }

    static func codexSnapshot(_ result: [String: Any]) -> Result<QuotaSnapshot, QuotaParseError> {
        var entries: [(key: String, snap: [String: Any])] = []
        if let by = result["rateLimitsByLimitId"] as? [String: Any], !by.isEmpty {
            for (k, v) in by { if let s = v as? [String: Any] { entries.append((k, s)) } }
        } else if let one = result["rateLimits"] as? [String: Any] {
            entries.append(((one["limitId"] as? String) ?? "codex", one))
        } else {
            return .failure(.malformed)
        }
        // Limite principal ("codex") primeiro; o resto em ordem alfabética.
        entries.sort { a, b in
            if (a.key == "codex") != (b.key == "codex") { return a.key == "codex" }
            return a.key < b.key
        }
        var plan: String?
        var buckets: [QuotaBucket] = []
        for e in entries {
            if plan == nil, let p = e.snap["planType"] as? String, !p.isEmpty { plan = p }
            let wins = ["primary", "secondary"].compactMap { codexWindow(e.snap[$0] as? [String: Any]) }
            guard !wins.isEmpty else { continue }
            let isMain = e.key == "codex"
            let name = isMain ? nil : (nonEmpty(e.snap["limitName"] as? String) ?? nonEmpty(e.snap["normalModelSlug"] as? String) ?? e.key)
            buckets.append(QuotaBucket(name: name, windows: wins))
        }
        return buckets.isEmpty ? .failure(.empty) : .success(QuotaSnapshot(plan: plan, buckets: buckets))
    }

    private static func codexWindow(_ w: [String: Any]?) -> QuotaWindow? {
        guard let w, let used = number(w["usedPercent"]) else { return nil }
        let mins = number(w["windowDurationMins"]).map { Int($0) }
        let reset = number(w["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
        return QuotaWindow(kind: kind(forMinutes: mins), label: nil, minutes: mins,
                           usedPercent: clamp(used), resetsAt: reset)
    }

    static func kind(forMinutes m: Int?) -> QuotaWindow.Kind {
        guard let m else { return .other }
        if m >= 6 * 1440 { return .weekly }
        if m <= 720 { return .short }
        return .other
    }

    // MARK: Claude (control_request get_usage, JSONL do stream-json)

    /// `output`: stdout da CLI. Só a resposta de `request_id` "1" interessa;
    /// as demais linhas (initialize, com dados privados) são ignoradas.
    static func parseClaudeUsage(_ output: String) -> Result<QuotaSnapshot, QuotaParseError> {
        for line in output.split(whereSeparator: \.isNewline) {
            if let r = parseClaudeUsageLine(Data(line.utf8)) { return r }
        }
        return .failure(.malformed)
    }

    /// nil = a linha não é a resposta do id "1".
    static func parseClaudeUsageLine(_ data: Data) -> Result<QuotaSnapshot, QuotaParseError>? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["type"] as? String) == "control_response",
              let resp = obj["response"] as? [String: Any],
              (resp["request_id"] as? String) == "1" else { return nil }
        if (resp["subtype"] as? String) == "error" { return .failure(.remote(nonEmpty(resp["error"] as? String) ?? "erro")) }
        guard let inner = resp["response"] as? [String: Any] else { return .failure(.malformed) }
        if (inner["rate_limits_available"] as? Bool) == false { return .failure(.empty) }
        guard let rl = inner["rate_limits"] as? [String: Any] else { return .failure(.malformed) }
        // Um só grupo: janelas gerais (5 h, 7 dias) e, abaixo, as subcotas semanais por modelo.
        var wins: [QuotaWindow] = []
        if let w = claudeWindow(rl["five_hour"], .short, 300) { wins.append(w) }
        if let w = claudeWindow(rl["seven_day"], .weekly, 10080) { wins.append(w) }
        func addModel(_ name: String, _ v: Any?) {
            guard !wins.contains(where: { $0.model == name }), var w = claudeWindow(v, .weekly, 10080) else { return }
            w.model = name
            wins.append(w)
        }
        addModel("Opus", rl["seven_day_opus"])
        addModel("Sonnet", rl["seven_day_sonnet"])
        // Limites por modelo (ex.: Fable) vêm em `model_scoped`, uma lista com `display_name`.
        for m in (rl["model_scoped"] as? [[String: Any]]) ?? [] {
            if let name = nonEmpty(m["display_name"] as? String) { addModel(name, m) }
        }
        return wins.isEmpty ? .failure(.empty) : .success(QuotaSnapshot(plan: nil, buckets: [QuotaBucket(name: nil, windows: wins)]))
    }

    private static func claudeWindow(_ v: Any?, _ kind: QuotaWindow.Kind, _ mins: Int) -> QuotaWindow? {
        guard let w = v as? [String: Any],
              let used = number(w["utilization_precise"]) ?? number(w["utilization"]) else { return nil }
        return QuotaWindow(kind: kind, label: nil, minutes: mins, usedPercent: clamp(used),
                           resetsAt: (w["resets_at"] as? String).flatMap(parseDate))
    }

    // MARK: Antigravity (agy usage --json)

    static func parseAgy(_ data: Data) -> Result<QuotaSnapshot, QuotaParseError> {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.malformed) }
        if let st = obj["status"] as? String, st != "SUCCESS" {
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? (obj["error"] as? String) ?? (obj["message"] as? String)
            return .failure(.remote(nonEmpty(msg) ?? st))
        }
        guard let groups = ((obj["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]]
        else { return .failure(.malformed) }
        var buckets: [QuotaBucket] = []
        for g in groups {
            var wins: [QuotaWindow] = []
            for b in (g["buckets"] as? [[String: Any]]) ?? [] {
                guard let f = number(b["remaining_fraction"]), (0...1).contains(f) else { continue }
                let raw = (b["window"] as? String) ?? ""
                let kind: QuotaWindow.Kind, mins: Int?
                switch raw.lowercased() {
                case "weekly": kind = .weekly; mins = 10080
                case "5h": kind = .short; mins = 300
                default: kind = .other; mins = nil
                }
                wins.append(QuotaWindow(kind: kind, label: nonEmpty(raw), minutes: mins, usedPercent: clamp(100 - f * 100),
                                        resetsAt: (b["reset_time"] as? String).flatMap(parseDate)))
            }
            guard !wins.isEmpty else { continue }
            wins.sort { ($0.minutes ?? Int.max) < ($1.minutes ?? Int.max) }   // curta antes da semanal
            buckets.append(QuotaBucket(name: nonEmpty(g["name"] as? String) ?? "Antigravity", windows: wins))
        }
        return buckets.isEmpty ? .failure(.empty) : .success(QuotaSnapshot(plan: nil, buckets: buckets))
    }

    /// ISO 8601 com ou sem frações de segundo.
    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// Tira as janelas que já renovaram: o uso gravado antes da renovação não vale mais.
    static func dropRenewed(_ s: QuotaSnapshot, now: Date) -> QuotaSnapshot? {
        var s = s
        for i in s.buckets.indices { s.buckets[i].windows.removeAll { ($0.resetsAt ?? .distantFuture) <= now } }
        s.buckets.removeAll { $0.windows.isEmpty }
        return s.buckets.isEmpty ? nil : s
    }

    // MARK: util

    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite { return n.doubleValue }
        return nil
    }
    private static func clamp(_ v: Double) -> Double { max(0, min(100, v)) }
    private static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }
}
