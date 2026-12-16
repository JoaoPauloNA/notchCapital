import Foundation
import Darwin

/// Leitura das cotas. Tudo somente leitura e sem inferência: o Codex responde
/// pelo app-server (JSONL), o Claude por `control_request get_usage` no modo
/// stream-json e o Antigravity por `agy usage --json`. Nenhum token, Keychain,
/// transcrição ou arquivo de configuração é tocado pelo app.

enum QuotaFailure: Error, Equatable {
    case notInstalled
    case timeout
    case remote(String)
    case unreadable
    case spawn(String)
}

/// Uma leitura boa e o instante a que ela se refere.
struct QuotaReading {
    var snapshot: QuotaSnapshot
    var asOf: Date
}

/// Grupos de processos filhos vivos, para nenhum sobreviver ao app. Cada filho
/// roda no próprio grupo (pgid == pid), então `killpg` nunca atinge o grupo do app.
final class ChildRegistry: @unchecked Sendable {
    static let shared = ChildRegistry()
    private let lock = NSLock()
    private var pids = Set<pid_t>()
    private var closed = false

    /// Cria o filho e o registra sob o mesmo lock: o encerramento do app não
    /// pode cair entre as duas coisas. Depois de `killAll` nada mais é criado.
    func spawn(_ path: String, args: [String], env: [String: String], cwd: String, stdinFD: Int32, stdoutFD: Int32) -> Result<pid_t, QuotaFailure> {
        lock.lock(); defer { lock.unlock() }
        if closed { return .failure(.spawn("app encerrando")) }
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        // CLOEXEC_DEFAULT fecha tudo que o app tem aberto; só 0/1/2 são herdados.
        posix_spawn_file_actions_adddup2(&fa, stdinFD, 0)
        posix_spawn_file_actions_adddup2(&fa, stdoutFD, 1)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&fa, cwd)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)   // grupo novo, líder = o próprio filho
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &fa, &attr, argv, envp)
        guard rc == 0 else { return .failure(.spawn(String(cString: strerror(rc)))) }
        pids.insert(pid)
        return .success(pid)
    }

    func remove(_ p: pid_t) { lock.lock(); pids.remove(p); lock.unlock() }

    func killAll() {
        // Sinaliza sob o lock, antes de retirar do registro: `stop` só colhe depois
        // de `remove`, que espera este lock, então o pid ainda não foi reutilizado.
        lock.lock(); defer { lock.unlock() }
        closed = true
        for p in pids { killpg(p, SIGKILL) }
        pids.removeAll()
    }
}

/// Encerra o grupo inteiro do filho (SIGTERM, depois SIGKILL) e colhe o líder, sem zumbi.
/// Funciona mesmo que o líder já tenha saído deixando netos no grupo.
private func stop(_ pid: pid_t) {
    // O líder só é colhido DEPOIS de todos os sinais: enquanto não colhido, o pid
    // (e o pgid) não pode ser reutilizado, então killpg nunca atinge outro grupo.
    func exited() -> Bool {
        var info = siginfo_t()
        // WNOWAIT: detecta a saída sem colher.
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }
    killpg(pid, SIGTERM)
    let end = Date().addingTimeInterval(1.5)
    while !exited() && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
    killpg(pid, SIGKILL)   // quem ignorou o SIGTERM, ou netos que sobraram no grupo
    ChildRegistry.shared.remove(pid)   // sai do registro antes de colher; killAll só sinaliza quem ainda não foi colhido
    var status: Int32 = 0
    waitpid(pid, &status, 0)
}

/// Separa o stdout em linhas completas. Linha acima do limite é descartada
/// inteira (nunca guardada): a resposta `initialize` do Claude é grande e privada.
final class LineSplitter {
    static let maxLine = 1_000_000
    private var buf = Data()
    private var dropping = false
    func feed(_ chunk: Data) -> [Data] {
        var out: [Data] = []
        for b in chunk {
            if b == 10 {
                if !dropping && !buf.isEmpty { out.append(buf) }
                buf.removeAll(keepingCapacity: true); dropping = false
            } else if !dropping {
                if buf.count >= Self.maxLine { dropping = true; buf.removeAll() } else { buf.append(b) }
            }
        }
        return out
    }
}

enum QuotaRunners {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var codexURL: URL { home.appendingPathComponent(".local/node/bin/codex") }
    static var claudeURL: URL { home.appendingPathComponent(".local/bin/claude") }
    static var agyURL: URL { home.appendingPathComponent(".local/bin/agy") }

    /// Argumentos exatos do Claude: sem sessão, sem ferramentas, sem MCP.
    static let claudeArgs = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                             "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--tools", ""]
    static let claudeInput = [
        #"{"type":"control_request","request_id":"0","request":{"subtype":"initialize"}}"#,
        #"{"type":"control_request","request_id":"1","request":{"subtype":"get_usage","skip_behaviors":true}}"#,
    ].joined(separator: "\n") + "\n"

    /// Aberto pelo Finder o app não herda o PATH do shell, e o `codex` é um
    /// script `#!/usr/bin/env node`: o node em ~/.local/node/bin precisa estar no PATH.
    static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = [home.appendingPathComponent(".local/node/bin").path, home.appendingPathComponent(".local/bin").path]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }

    // MARK: Execução comum

    /// Roda a CLI no próprio grupo de processos, escreve `input`, FECHA o stdin e
    /// entrega cada pedaço do stdout a `consume` até ele devolver um resultado.
    /// Sempre encerra o grupo ao sair (resultado, EOF, timeout). Chamar fora da main thread.
    static func run(_ url: URL, args: [String], input: String, timeout: TimeInterval,
                    keepStdinOpen: Bool = false,
                    consume: (Data) -> Result<QuotaSnapshot, QuotaFailure>?) -> Result<QuotaReading, QuotaFailure> {
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return .failure(.notInstalled) }
        signal(SIGPIPE, SIG_IGN)   // escrever num filho que já saiu não pode derrubar o app
        var inFDs: [Int32] = [0, 0], outFDs: [Int32] = [0, 0]
        guard pipe(&inFDs) == 0 else { return .failure(.spawn("pipe")) }
        guard pipe(&outFDs) == 0 else { close(inFDs[0]); close(inFDs[1]); return .failure(.spawn("pipe")) }
        let spawned = ChildRegistry.shared.spawn(url.path, args: args, env: environment(), cwd: home.path,
                                                 stdinFD: inFDs[0], stdoutFD: outFDs[1])
        close(inFDs[0]); close(outFDs[1])   // pontas do filho
        let pid: pid_t
        switch spawned {
        case .success(let p): pid = p
        case .failure(let f): close(inFDs[1]); close(outFDs[0]); return .failure(f)
        }
        let wfd = inFDs[1], rfd = outFDs[0]
        var wfdOpen = true
        defer { if wfdOpen { close(wfd) }; close(rfd); stop(pid) }

        // Pedidos pequenos (cabem no buffer do pipe); depois o stdin é fechado.
        var bytes = Array(input.utf8)[...]
        while !bytes.isEmpty {
            let n = bytes.withUnsafeBytes { write(wfd, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            bytes = bytes.dropFirst(n)
        }
        // Codex precisa do stdin aberto até a resposta (fecha no defer); Claude e agy fecham já.
        if !keepStdinOpen { close(wfd); wfdOpen = false }

        let end = Date().addingTimeInterval(timeout)
        var total = 0
        var eof = false
        var buf = [UInt8](repeating: 0, count: 16384)
        while Date() < end && !eof {
            var pfd = pollfd(fd: rfd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, 100) > 0 else { continue }
            let n = read(rfd, &buf, buf.count)
            if n <= 0 { eof = true; continue }
            total += n
            if total > 32 * 1024 * 1024 { return .failure(.unreadable) }
            switch consume(Data(buf.prefix(n))) {
            case .success(let s)?: return .success(QuotaReading(snapshot: s, asOf: Date()))
            case .failure(let f)?: return .failure(f)
            case nil: break
            }
        }
        return .failure(eof ? .unreadable : .timeout)
    }

    private static func mapped(_ f: QuotaParseError) -> QuotaFailure? {
        switch f {
        case .remote(let m): .remote(m)
        case .empty: .remote("sem janelas de uso")
        case .malformed: nil
        }
    }

    // MARK: Codex

    static func codex(timeout: TimeInterval = 15) -> Result<QuotaReading, QuotaFailure> {
        let req = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"notchCapital","version":"1.0"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read","params":null}"#,
        ].joined(separator: "\n") + "\n"
        let split = LineSplitter()
        return run(codexURL, args: ["app-server"], input: req, timeout: timeout, keepStdinOpen: true) { chunk in
            for line in split.feed(chunk) {
                switch QuotaParsing.parseCodex(String(decoding: line, as: UTF8.self)) {
                case .success(let s): return .success(s)
                case .failure(let f): if let m = mapped(f) { return .failure(m) }
                }
            }
            return nil
        }
    }

    // MARK: Claude (control_request get_usage; não gera inferência)

    static func claude(timeout: TimeInterval = 25) -> Result<QuotaReading, QuotaFailure> {
        let split = LineSplitter()
        return run(claudeURL, args: claudeArgs, input: claudeInput, timeout: timeout) { chunk in
            for line in split.feed(chunk) {
                // Só a resposta do id "1" é interpretada; o resto (initialize) é descartado.
                switch QuotaParsing.parseClaudeUsageLine(line) {
                case nil: continue
                case .success(let s)?: return .success(s)
                case .failure(let f)?: return .failure(mapped(f) ?? .unreadable)
                }
            }
            return nil
        }
    }

    // MARK: Antigravity (agy usage --json; nunca -p)

    static func agy(timeout: TimeInterval = 25) -> Result<QuotaReading, QuotaFailure> {
        var acc = Data()
        return run(agyURL, args: ["usage", "--json"], input: "", timeout: timeout) { chunk in
            if acc.count < 1_000_000 { acc.append(chunk) }
            switch QuotaParsing.parseAgy(acc) {
            case .success(let s): return .success(s)
            case .failure(let f): return mapped(f).map { .failure($0) }
            }
        }
    }
}
