import AppKit
import Combine

/// Fontes de música suportadas na fase 1. Cada uma é lida pelo AppleScript
/// do próprio app (API pública e estável), sem MediaRemote privado.
enum MusicSource: String {
    case spotify = "Spotify"
    case music = "Music"

    var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .music: return "com.apple.Music"
        }
    }
    var displayName: String { self == .spotify ? "Spotify" : "Apple Music" }
    var supportsLike: Bool { self == .music }
}

struct TrackInfo: Equatable {
    var source: MusicSource
    var title: String
    var artist: String
    var album: String
    var isPlaying: Bool
    var shuffle: Bool
    var liked: Bool
    var artworkURL: String
    /// Posição (s) lida no momento `readAt`; durante o play a barra anda sozinha a partir dela.
    var position: Double = 0
    var duration: Double = 0
    var volume: Double = 0
    var readAt: Date = Date()
    /// Identifica a faixa para saber quando buscar a capa de novo.
    var key: String { "\(source.rawValue)|\(title)|\(artist)|\(album)" }
}

struct ScriptError: Error, CustomStringConvertible {
    let code: Int
    let message: String
    var description: String { "\(message) (\(code))" }
    var isNotAuthorized: Bool { code == -1743 }
}

/// Executa AppleScript numa fila serial; nunca engole erro.
final class ScriptRunner {
    private let queue = DispatchQueue(label: "notchCapital.applescript")

    func run(_ source: String) async throws -> NSAppleEventDescriptor {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                var info: NSDictionary?
                // Limite de 4 s por pedido: se o Spotify/Music não responder, vira
                // erro na tela em vez de segurar a fila (era o que travava o app).
                let wrapped = "with timeout of 4 seconds\n" + source + "\nend timeout"
                guard let script = NSAppleScript(source: wrapped) else {
                    cont.resume(throwing: ScriptError(code: -1, message: "Script inválido"))
                    return
                }
                let result = script.executeAndReturnError(&info)
                if let info {
                    cont.resume(throwing: ScriptError(
                        code: info[NSAppleScript.errorNumber] as? Int ?? -1,
                        message: info[NSAppleScript.errorMessage] as? String ?? "Erro desconhecido"))
                } else {
                    cont.resume(returning: result)
                }
            }
        }
    }
}

@MainActor
final class NowPlaying: ObservableObject {
    @Published var track: TrackInfo?
    @Published var artwork: NSImage?
    @Published var tint: NSColor?
    @Published var errorText: String?

    private let runner = ScriptRunner()
    private var timer: Timer?
    private var artworkKey: String?
    private var polling = false

    /// Sincronia: o Spotify e o Music avisam o sistema na hora em que a faixa
    /// muda, pausa ou toca (notificações distribuídas). Ao receber o aviso o app
    /// lê o player na hora. A leitura a cada 5 s só corrige a posição da barra
    /// de progresso (ex.: quando você avança a música no próprio Spotify).
    func start() {
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.poll() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
        Task { await poll() }
    }

    private func isRunning(_ s: MusicSource) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: s.bundleID).isEmpty
    }

    // MARK: leitura

    func poll() async {
        if polling { return }
        polling = true
        defer { polling = false }
        var found: [TrackInfo] = []
        var errors: [String] = []
        let pref = Settings.shared.sourcePref
        for s in [MusicSource.spotify, .music] where isRunning(s)
            && (pref == .auto || (pref == .spotify) == (s == .spotify)) {
            do {
                if let t = try await read(s) { found.append(t) }
            } catch let e as ScriptError {
                errors.append(e.isNotAuthorized
                    ? "Sem permissão de Automação para \(s.displayName). Libere em Ajustes › Privacidade › Automação."
                    : "\(s.displayName): \(e)")
            } catch {
                errors.append("\(s.displayName): \(error)")
            }
        }
        errorText = errors.first
        let chosen = found.first(where: { $0.isPlaying }) ?? found.first
        if chosen != track { track = chosen }
        guard let chosen else {
            artwork = nil; tint = nil; artworkKey = nil
            return
        }
        if artworkKey != chosen.key {
            artworkKey = chosen.key
            await loadArtwork(for: chosen)
        }
    }

    private func read(_ s: MusicSource) async throws -> TrackInfo? {
        let script: String
        switch s {
        case .spotify:
            script = """
            tell application "Spotify"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as string) & "||" & (name of t) & "||" & (artist of t) & "||" & (album of t) & "||" & (artwork url of t) & "||" & (shuffling as string) & "||false" & "||" & ((round (player position * 10)) as integer) & "||" & ((round ((duration of t) / 100)) as integer) & "||" & (sound volume)
            end tell
            """
        case .music:
            script = """
            tell application "Music"
              if player state is stopped then return "stopped"
              set t to current track
              return (player state as string) & "||" & (name of t) & "||" & (artist of t) & "||" & (album of t) & "||" & "" & "||" & (shuffle enabled as string) & "||" & (favorited of t as string) & "||" & ((round (player position * 10)) as integer) & "||" & ((round ((duration of t) * 10)) as integer) & "||" & (sound volume)
            end tell
            """
        }
        let out = try await runner.run(script).stringValue ?? ""
        if out == "stopped" || out.isEmpty { return nil }
        let p = out.components(separatedBy: "||")
        guard p.count >= 10 else {
            throw ScriptError(code: -2, message: "Resposta inesperada: \(out)")
        }
        return TrackInfo(source: s, title: p[1], artist: p[2], album: p[3],
                         isPlaying: p[0] == "playing", shuffle: p[5] == "true",
                         liked: p[6] == "true", artworkURL: p[4],
                         // posição e duração chegam em décimos de segundo
                         position: (Double(p[7]) ?? 0) / 10, duration: (Double(p[8]) ?? 0) / 10,
                         volume: Double(p[9]) ?? 0, readAt: Date())
    }

    private func loadArtwork(for t: TrackInfo) async {
        do {
            var image: NSImage?
            switch t.source {
            case .spotify:
                guard let url = URL(string: t.artworkURL) else {
                    throw ScriptError(code: -3, message: "Spotify não informou a URL da capa")
                }
                let (data, _) = try await URLSession.shared.data(from: url)
                image = NSImage(data: data)
            case .music:
                let d = try await runner.run("tell application \"Music\" to return data of artwork 1 of current track")
                image = NSImage(data: d.data)
            }
            guard let image else { throw ScriptError(code: -4, message: "Capa em formato não reconhecido") }
            artwork = image
            // A cor média é calculada fora da thread principal (imagem grande = engasgo).
            let img = image
            tint = await Task.detached(priority: .utility) { img.averageColor }.value
        } catch {
            artwork = nil; tint = nil
            errorText = "Capa: \(error)"
        }
    }

    // MARK: controles

    private func command(_ body: String) {
        guard let s = track?.source else { return }
        Task {
            do {
                _ = try await runner.run("tell application \"\(s.rawValue)\"\n\(body)\nend tell")
                await poll()
            } catch {
                errorText = "\(s.displayName): \(error)"
            }
        }
    }

    /// Toca uma faixa do Spotify dentro da playlist (o Spotify segue a playlist depois dela).
    func playSpotify(track uri: String, context: String?) {
        let ctx = (context?.isEmpty == false) ? " in context \"\(context!)\"" : ""
        Task {
            do {
                _ = try await runner.run("tell application \"Spotify\" to play track \"\(uri)\"\(ctx)")
                await poll()
            } catch {
                errorText = "Spotify: \(error)"
            }
        }
    }

    /// Avança/volta a música (segundos).
    func seek(to seconds: Double) {
        command("set player position to \(Int(seconds.rounded()))")
    }

    /// Volume do player (0–100), aplicado no próprio Spotify/Music.
    func setVolume(_ v: Double) {
        command("set sound volume to \(Int(v.rounded()))")
    }

    func playPause() { command("playpause") }
    func next() { command("next track") }
    func previous() { command("previous track") }
    func toggleShuffle() {
        let prop = track?.source == .music ? "shuffle enabled" : "shuffling"
        command("set \(prop) to not \(prop)")
    }
    func toggleLike() {
        guard track?.source == .music, let liked = track?.liked else { return }
        command("set favorited of current track to \(!liked)")
    }
    /// Fase 1: a fila não tem API pública nos dois apps; abre o app.
    func openQueue() {
        guard let s = track?.source else { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

extension NSImage {
    var averageColor: NSColor? {
        guard let tiff = tiffRepresentation, let ci = CIImage(data: tiff) else { return nil }
        let f = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])
        guard let out = f?.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
    }
}
