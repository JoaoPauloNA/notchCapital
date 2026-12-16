import XCTest
@testable import notchCapital

final class QuotaParsingTests: XCTestCase {
    // MARK: Codex

    func testCodexMultiBucket() throws {
        let out = """
        {"id":1,"result":{"userAgent":"x"}}
        {"method":"account/rateLimits/updated","params":{}}
        {"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"pro","primary":{"usedPercent":27,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":60,"windowDurationMins":10080,"resetsAt":1800500000}},"rateLimitsByLimitId":{"codex":{"limitId":"codex","planType":"pro","primary":{"usedPercent":27,"windowDurationMins":300,"resetsAt":1800000000},"secondary":{"usedPercent":60,"windowDurationMins":10080,"resetsAt":1800500000}},"codex_spark":{"limitId":"codex_spark","limitName":"GPT-5 Spark","primary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":null},"secondary":null}}}}
        """
        let s = try QuotaParsing.parseCodex(out).get()
        XCTAssertEqual(s.plan, "pro")
        XCTAssertEqual(s.buckets.count, 2)
        XCTAssertNil(s.buckets[0].name)
        XCTAssertEqual(s.buckets[0].windows.map(\.kind), [.short, .weekly])
        XCTAssertEqual(s.buckets[0].windows[0].remainingPercent, 73)
        XCTAssertEqual(s.buckets[0].windows[1].resetsAt, Date(timeIntervalSince1970: 1800500000))
        XCTAssertEqual(s.buckets[1].name, "GPT-5 Spark")
        XCTAssertNil(s.buckets[1].windows[0].resetsAt)
    }

    func testCodexSingleBucketAndClamp() throws {
        let out = #"{"id":2,"result":{"rateLimits":{"limitId":null,"primary":{"usedPercent":140},"secondary":null}}}"#
        let s = try QuotaParsing.parseCodex(out).get()
        XCTAssertEqual(s.buckets[0].windows[0].remainingPercent, 0)
        XCTAssertEqual(s.buckets[0].windows[0].kind, .other)
    }

    func testCodexWeeklyOnly() throws {
        let out = #"{"id":2,"result":{"rateLimits":{"limitId":"codex","planType":"pro","primary":{"usedPercent":30,"windowDurationMins":10080,"resetsAt":1800500000},"secondary":null}}}"#
        let s = try QuotaParsing.parseCodex(out).get()
        XCTAssertEqual(s.buckets.count, 1)
        XCTAssertEqual(s.buckets[0].windows.count, 1)
        XCTAssertEqual(s.buckets[0].windows[0].kind, .weekly)
        XCTAssertEqual(s.buckets[0].windows[0].remainingPercent, 70)
    }

    func testCodexErrorsAndGarbage() {
        XCTAssertEqual(QuotaParsing.parseCodex(#"{"id":2,"error":{"code":-1,"message":"not logged in"}}"#), .failure(.remote("not logged in")))
        XCTAssertEqual(QuotaParsing.parseCodex(""), .failure(.malformed))
        XCTAssertEqual(QuotaParsing.parseCodex("{\"id\":2,\"resu"), .failure(.malformed))   // linha parcial
        XCTAssertEqual(QuotaParsing.parseCodex(#"{"id":2,"result":{}}"#), .failure(.malformed))
        XCTAssertEqual(QuotaParsing.parseCodex(#"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#), .failure(.empty))
        XCTAssertEqual(QuotaParsing.parseCodex(#"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":"x"}}}}"#), .failure(.empty))
    }

    // MARK: Claude (control_request get_usage)

    private let claudeOut = """
    {"type":"control_response","response":{"request_id":"0","subtype":"success","response":{"models":[{"x":"dados privados"}]}}}
    {"type":"system","subtype":"init"}
    {"type":"control_response","response":{"request_id":"1","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":14,"utilization_precise":13.9,"resets_at":"2026-12-19T21:00:00.437935+00:00"},"seven_day_opus":null,"seven_day_sonnet":null}}}}
    """

    func testClaudeUsageOnlyRealWindows() throws {
        let s = try QuotaParsing.parseClaudeUsage(claudeOut).get()
        XCTAssertEqual(s.buckets.count, 1)
        XCTAssertEqual(s.buckets[0].windows.count, 1)   // five_hour nula não vira janela
        let w = s.buckets[0].windows[0]
        XCTAssertEqual(w.kind, .weekly)
        XCTAssertEqual(w.usedPercent, 13.9, accuracy: 0.0001)   // precise tem prioridade
        XCTAssertEqual(w.remainingPercent, 86.1, accuracy: 0.0001)
        let ref = ISO8601DateFormatter().date(from: "2026-12-19T21:00:00Z")!
        XCTAssertEqual(w.resetsAt!.timeIntervalSince(ref), 0.437935, accuracy: 0.001)
    }

    func testClaudeUsageVariants() throws {
        func line(_ rl: String) -> String {
            #"{"type":"control_response","response":{"request_id":"1","subtype":"success","response":{"rate_limits_available":true,"rate_limits":"# + rl + "}}}"
        }
        let s = try QuotaParsing.parseClaudeUsage(line(#"{"five_hour":{"utilization":30,"resets_at":"2026-12-15T20:00:00Z"},"seven_day":{"utilization":10},"seven_day_sonnet":{"utilization":5,"resets_at":null}}"#)).get()
        XCTAssertEqual(s.buckets.map(\.name), [nil])   // subcotas ficam no mesmo grupo
        XCTAssertEqual(s.buckets[0].windows.map(\.kind), [.short, .weekly, .weekly])
        XCTAssertEqual(s.buckets[0].windows.map(\.model), [nil, nil, "Sonnet"])
        XCTAssertEqual(s.buckets[0].windows[0].remainingPercent, 70)   // utilization sem precise, ISO sem frações
        XCTAssertNotNil(s.buckets[0].windows[0].resetsAt)
        XCTAssertNil(s.buckets[0].windows[1].resetsAt)
        XCTAssertEqual(QuotaParsing.parseClaudeUsage(line(#"{"five_hour":null}"#)), .failure(.empty))
        XCTAssertEqual(QuotaParsing.parseClaudeUsage(#"{"type":"control_response","response":{"request_id":"1","subtype":"success","response":{"rate_limits_available":false}}}"#), .failure(.empty))
        XCTAssertEqual(QuotaParsing.parseClaudeUsage(#"{"type":"control_response","response":{"request_id":"1","subtype":"error","error":"nao logado"}}"#), .failure(.remote("nao logado")))
        XCTAssertEqual(QuotaParsing.parseClaudeUsage(#"{"type":"control_response","response":{"request_id":"0","subtype":"success","response":{}}}"#), .failure(.malformed))
        XCTAssertEqual(QuotaParsing.parseClaudeUsage("lixo"), .failure(.malformed))
    }

    func testClaudeModelScopedFable() throws {
        let out = #"{"type":"control_response","response":{"request_id":"1","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":20,"utilization_precise":19.3,"resets_at":"2026-12-19T21:00:00.434662+00:00"},"seven_day_opus":null,"seven_day_sonnet":null,"model_scoped":[{"display_name":"Fable","utilization":5,"utilization_precise":4.8,"resets_at":"2026-12-19T21:00:00.434851+00:00"},{"display_name":"","utilization":1},{"display_name":"Sem dado"}]}}}}"#
        let s = try QuotaParsing.parseClaudeUsage(out).get()
        XCTAssertEqual(s.buckets.count, 1)   // Fable é subcota do Claude, não um grupo
        XCTAssertEqual(s.buckets[0].windows.map(\.model), [nil, "Fable"])
        let w = s.buckets[0].windows[1]
        XCTAssertEqual(w.kind, .weekly)
        XCTAssertEqual(w.usedPercent, 4.8, accuracy: 0.0001)
        XCTAssertNotNil(w.resetsAt)
    }

    func testClaudeInvocationIsExact() {
        XCTAssertEqual(QuotaRunners.claudeArgs, ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--tools", ""])
        XCTAssertTrue(QuotaRunners.claudeInput.hasSuffix("\n"))
        XCTAssertEqual(QuotaRunners.claudeInput.split(separator: "\n").count, 2)
    }

    func testLineSplitterDropsHugeLinesAndJoinsChunks() {
        let sp = LineSplitter()
        func text(_ d: [Data]) -> [String] { d.map { String(decoding: $0, as: UTF8.self) } }
        XCTAssertEqual(sp.feed(Data("ab".utf8)).count, 0)
        XCTAssertEqual(text(sp.feed(Data("c\nd".utf8))), ["abc"])
        XCTAssertEqual(text(sp.feed(Data("\n".utf8))), ["d"])
        let big = Data(repeating: 65, count: LineSplitter.maxLine + 10)
        XCTAssertEqual(text(sp.feed(big + Data("\nok\n".utf8))), ["ok"])
    }

    // MARK: Antigravity (agy usage --json)

    private let agyOut = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.965017,"reset_time":"2026-12-21T13:58:54Z"},{"window":"5h","remaining_fraction":0.994,"reset_time":"2026-12-15T20:59:51Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.98,"reset_time":"2026-12-17T16:38:56Z"},{"window":"5h","remaining_fraction":1}]}]}}}"#

    func testAgyGroupsAndWindows() throws {
        let s = try QuotaParsing.parseAgy(Data(agyOut.utf8)).get()
        XCTAssertEqual(s.buckets.map(\.name), ["Gemini Models", "Claude and GPT models"])
        XCTAssertEqual(s.buckets[0].windows.map(\.kind), [.short, .weekly])   // curta antes da semanal
        XCTAssertEqual(s.buckets[0].windows[0].remainingPercent, 99.4, accuracy: 0.0001)
        XCTAssertEqual(s.buckets[0].windows[1].remainingPercent, 96.5017, accuracy: 0.0001)
        XCTAssertEqual(s.buckets[0].windows[1].resetsAt, ISO8601DateFormatter().date(from: "2026-12-21T13:58:54Z"))
        XCTAssertEqual(s.buckets[1].windows[0].remainingPercent, 100)
        XCTAssertNil(s.buckets[1].windows[0].resetsAt)   // reset_time opcional
    }

    func testAgyErrorsAndInvalid() {
        XCTAssertEqual(QuotaParsing.parseAgy(Data(#"{"status":"ERROR","error":{"message":"login"}}"#.utf8)), .failure(.remote("login")))
        XCTAssertEqual(QuotaParsing.parseAgy(Data("{\"status\":\"SUCC".utf8)), .failure(.malformed))   // parcial
        XCTAssertEqual(QuotaParsing.parseAgy(Data(#"{"status":"SUCCESS","command":{"data":{"groups":[]}}}"#.utf8)), .failure(.empty))
        let bad = #"{"status":"SUCCESS","command":{"data":{"groups":[{"name":"G","buckets":[{"window":"5h","remaining_fraction":1.5},{"window":"weekly","remaining_fraction":"x"}]}]}}}"#
        XCTAssertEqual(QuotaParsing.parseAgy(Data(bad.utf8)), .failure(.empty))
    }

    func testDropRenewed() {
        let ws = [QuotaWindow(kind: .short, label: nil, minutes: 300, usedPercent: 50, resetsAt: Date(timeIntervalSince1970: 1000)),
                  QuotaWindow(kind: .weekly, label: nil, minutes: 10080, usedPercent: 40, resetsAt: Date(timeIntervalSince1970: 5000))]
        let s = QuotaSnapshot(plan: nil, buckets: [QuotaBucket(name: nil, windows: ws)])
        XCTAssertEqual(QuotaParsing.dropRenewed(s, now: Date(timeIntervalSince1970: 2000))?.buckets[0].windows.map(\.kind), [.weekly])
        XCTAssertNil(QuotaParsing.dropRenewed(s, now: Date(timeIntervalSince1970: 6000)))
    }

    // MARK: Ambiente e UI

    func testEnvironmentHasNodePath() {
        let path = QuotaRunners.environment()["PATH"] ?? ""
        XCTAssertTrue(path.contains(".local/node/bin"))
        XCTAssertTrue(path.contains("/usr/bin"))
    }

    // MARK: Agenda de renovação (determinístico)

    func testNextWakeUsesNearestFutureReset() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let w = QuotaStore.nextWake(now: now, resets: [now.addingTimeInterval(500), now.addingTimeInterval(5)])
        XCTAssertEqual(w.timeIntervalSince(now), 5.1, accuracy: 0.001)
    }

    func testNextWakeCapsAtTickAndIgnoresPast() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(QuotaStore.nextWake(now: now, resets: []).timeIntervalSince(now), 30, accuracy: 0.001)
        XCTAssertEqual(QuotaStore.nextWake(now: now, resets: [now.addingTimeInterval(-10)]).timeIntervalSince(now), 30, accuracy: 0.001)
        XCTAssertEqual(QuotaStore.nextWake(now: now, resets: [now.addingTimeInterval(900)]).timeIntervalSince(now), 30, accuracy: 0.001)
    }

    func testExpiredResetDetectedOnReopen() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let w = QuotaWindow(kind: .short, label: nil, minutes: 300, usedPercent: 10, resetsAt: now.addingTimeInterval(-1))
        let snap = QuotaSnapshot(plan: nil, buckets: [QuotaBucket(name: nil, windows: [w])])
        XCTAssertNotNil(QuotaStore.expiredReset(snap, now: now))
        XCTAssertNil(QuotaParsing.dropRenewed(snap, now: now))
        XCTAssertNil(QuotaStore.expiredReset(snap, now: now.addingTimeInterval(-5)))
    }

    func testResetString() {
        let loc = Locale(identifier: "pt_BR")
        let same = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: Date())!
        XCTAssertFalse(QuotaView.resetString(same, locale: loc).contains("·"))
        XCTAssertTrue(QuotaView.resetString(Date().addingTimeInterval(3 * 86400), locale: loc).contains("·"))
    }
}

/// Validação AO VIVO, opt-in: `NOTCH_COTAS_LIVE=1 swift test --filter QuotaLiveTests`.
/// Imprime só contagem de grupos/janelas e percentuais restantes; nunca a resposta bruta.
final class QuotaLiveTests: XCTestCase {
    private func check(_ name: String, _ run: () -> Result<QuotaReading, QuotaFailure>) throws {
        guard ProcessInfo.processInfo.environment["NOTCH_COTAS_LIVE"] == "1" else { throw XCTSkip("defina NOTCH_COTAS_LIVE=1") }
        switch run() {
        case .failure(let f):
            // Só a categoria da falha; a mensagem devolvida pela CLI nunca é impressa.
            let kind: String
            switch f {
            case .notInstalled: kind = "não instalado"
            case .timeout: kind = "timeout"
            case .remote: kind = "erro remoto"
            case .unreadable: kind = "resposta ilegível"
            case .spawn: kind = "falha ao iniciar"
            }
            XCTFail("\(name): \(kind)")
        case .success(let reading):
            let b = reading.snapshot.buckets
            let pcts = b.map { $0.windows.map { "\(Int($0.remainingPercent.rounded()))%" }.joined(separator: ",") }
            print("LIVE \(name): grupos=\(b.count) janelas=\(b.flatMap(\.windows).count) restante=\(pcts)")
            XCTAssertFalse(b.flatMap(\.windows).isEmpty)
        }
    }

    func testLiveClaude() throws { try check("claude") { QuotaRunners.claude() } }
    func testLiveCodex() throws { try check("codex") { QuotaRunners.codex() } }
    func testLiveAgy() throws { try check("agy") { QuotaRunners.agy() } }
}

final class QuotaProjectionTests: XCTestCase {
    private let reset = Date(timeIntervalSince1970: 1_800_000_000)
    private func proj(_ used: Double, _ mins: Int?, elapsedMin: Double, hasReset: Bool = true) -> QuotaProjection {
        let dur = Double(mins ?? 300) * 60
        let readAt = reset.addingTimeInterval(-dur + elapsedMin * 60)
        return QuotaProjection.project(usedPercent: used, minutes: mins, resetsAt: hasReset ? reset : nil, readAt: readAt)
    }

    func testRunOutExactDate() {
        guard case .mayRunOut(let d) = proj(60, 300, elapsedMin: 100) else { return XCTFail() }
        // faltam 40% a 0,6%/min = 66,67 min depois da leitura (que é 200 min antes do reset)
        XCTAssertEqual(d.timeIntervalSince(reset.addingTimeInterval(-200 * 60)), 40 / 0.6 * 60, accuracy: 0.001)
        XCTAssertLessThan(d, reset)
    }

    func testLeftover() { XCTAssertEqual(proj(20, 300, elapsedMin: 150), .leftover(60)) }
    func testTieAtLimit() { XCTAssertEqual(proj(50, 300, elapsedMin: 150), .atLimit) }
    func testLeftoverRoundsToZero() { XCTAssertEqual(proj(49.8, 300, elapsedMin: 150), .atLimit) }

    func testWeekly() {
        XCTAssertEqual(proj(30, 10080, elapsedMin: 5040), .leftover(40))
        guard case .mayRunOut = proj(80, 10080, elapsedMin: 5040) else { return XCTFail() }
    }

    func testTooEarly() {
        XCTAssertEqual(proj(5, 300, elapsedMin: 4), .tooEarly)
        XCTAssertEqual(proj(5, 10080, elapsedMin: 60), .tooEarly)       // 1% de 7 d = 100,8 min
        XCTAssertNotEqual(proj(5, 10080, elapsedMin: 101), .tooEarly)
    }

    func testZeroAndFull() {
        XCTAssertEqual(proj(0, 300, elapsedMin: 100), .leftover(100))
        XCTAssertEqual(proj(100, 300, elapsedMin: 100), .exhausted)
        XCTAssertEqual(proj(100, 300, elapsedMin: 1), .exhausted)
        XCTAssertEqual(proj(100, nil, elapsedMin: 1, hasReset: false), .exhausted)
    }

    func testNoData() {
        XCTAssertEqual(proj(40, 300, elapsedMin: 100, hasReset: false), .unavailable)
        XCTAssertEqual(proj(40, nil, elapsedMin: 100), .unavailable)
        XCTAssertEqual(proj(40, 0, elapsedMin: 100), .unavailable)
        XCTAssertEqual(QuotaProjection.project(usedPercent: 40, minutes: 300, resetsAt: reset, readAt: nil), .unavailable)
        XCTAssertEqual(QuotaProjection.project(usedPercent: .nan, minutes: 300, resetsAt: reset, readAt: reset.addingTimeInterval(-100)), .unavailable)
    }

    func testExpiredAndInconsistentWindow() {
        XCTAssertEqual(QuotaProjection.project(usedPercent: 40, minutes: 300, resetsAt: reset, readAt: reset), .unavailable)
        XCTAssertEqual(QuotaProjection.project(usedPercent: 40, minutes: 300, resetsAt: reset, readAt: reset.addingTimeInterval(60)), .unavailable)
        XCTAssertEqual(proj(40, 300, elapsedMin: -10), .unavailable)    // leitura antes do início inferido
    }

    func testExtremes() {
        XCTAssertEqual(QuotaProjection.project(usedPercent: 1e300, minutes: 300, resetsAt: reset, readAt: reset.addingTimeInterval(-100)), .exhausted)
        XCTAssertEqual(QuotaProjection.project(usedPercent: -5, minutes: 300, resetsAt: reset, readAt: reset.addingTimeInterval(-100 * 60)), .leftover(100))
        _ = QuotaProjection.project(usedPercent: 1e-300, minutes: Int.max / 100, resetsAt: reset, readAt: reset.addingTimeInterval(-1000))
        guard case .mayRunOut = proj(99.9, 300, elapsedMin: 10) else { return XCTFail() }
    }

    func testDeterministic() { XCTAssertEqual(proj(60, 300, elapsedMin: 100), proj(60, 300, elapsedMin: 100)) }
}
