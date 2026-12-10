import Foundation
import CryptoKit
import Network
import AppKit

// MARK: modelos da Web API do Spotify

struct SPImage: Codable { let url: String }
struct SPPlaylist: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let uri: String
    static func == (a: SPPlaylist, b: SPPlaylist) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}
struct SPArtist: Codable { let name: String }
struct SPAlbum: Codable { let name: String }
struct SPTrack: Codable, Identifiable {
    let id: String?
    let name: String
    let uri: String
    let duration_ms: Int
    let artists: [SPArtist]
    let album: SPAlbum?
    var artistText: String { artists.map(\.name).joined(separator: ", ") }
}
private struct SPPage<T: Codable>: Codable { let items: [T]; let next: String? }
private struct SPTrackItem: Codable { let track: SPTrack? }
private struct SPMe: Codable { let id: String; let display_name: String? }
private struct SPToken: Codable { let access_token: String; let expires_in: Int; let refresh_token: String? }

/// "Curtidas" do usuário, mostrada como se fosse uma playlist.
let likedPlaylist = SPPlaylist(id: "__liked__", name: "Músicas Curtidas", uri: "")

/// Login e leitura de playlists pela Web API oficial do Spotify.
/// Login: Authorization Code + PKCE (sem senha de app guardada), retorno
/// por uma porta local 127.0.0.1. O token de renovação fica num arquivo 600.
/// Sem fallback: qualquer erro aparece em `errorText`.
@MainActor
final class SpotifyAPI: ObservableObject {
    static let shared = SpotifyAPI()
    static let port: UInt16 = 47823
    static let redirectURI = "http://127.0.0.1:47823/callback"
    private static let scopes = "playlist-read-private playlist-read-collaborative user-library-read"

    @Published var userName: String?
    @Published var signingIn = false
    @Published var errorText: String? { didSet { if let e = errorText { Self.log("erro: " + e) } } }
    @Published var playlists: [SPPlaylist] = []
    @Published var selected: SPPlaylist?
    @Published var tracks: [SPTrack] = []
    @Published var loading = false

    private var accessToken: String?
    private var expiresAt = Date.distantPast
    private var listener: NWListener?
    private var verifier = ""
    private var state = ""

    var isSignedIn: Bool { Keychain.get("refresh") != nil }
    var clientID: String { Settings.shared.spotifyClientID.trimmingCharacters(in: .whitespaces) }

    // MARK: login

    func signIn() {
        errorText = nil
        guard !clientID.isEmpty else {
            errorText = tr("Cole o Client ID do seu app do Spotify nas Configurações.", "Paste your Spotify app Client ID in Settings.")
            return
        }
        verifier = Self.random(64)
        state = Self.random(16)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI), .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge), .init(name: "scope", value: Self.scopes),
            .init(name: "state", value: state),
        ]
        do { try startListener() } catch {
            errorText = tr("Não abriu a porta local 47823: ", "Could not open local port 47823: ") + error.localizedDescription
            return
        }
        signingIn = true
        Self.log("login iniciado, porta \(Self.port) aberta")
        NSWorkspace.shared.open(c.url!)
    }

    func signOut() {
        Keychain.delete("refresh")
        accessToken = nil; userName = nil; playlists = []; tracks = []; selected = nil
        objectWillChange.send()
    }

    private func startListener() throws {
        listener?.cancel()
        let l = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!)
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let ok = "<html><body style='font-family:-apple-system;background:#111;color:#eee;padding:40px'>" +
                    "<h2>notchCapital</h2><p>Pronto! Pode fechar esta aba.</p></body></html>"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(ok.utf8.count)\r\nConnection: close\r\n\r\n" + ok
                conn.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
                MainActor.assumeIsolated { self?.handleCallback(req) }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    /// Registro simples para diagnosticar o login: ~/Library/Logs/notchCapital.log
    nonisolated static func log(_ msg: String) {
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/notchCapital.log")
        let line = "\(Date()) [spotify] \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    private func handleCallback(_ request: String) {
        Self.log("callback recebido: " + (request.split(separator: "\r\n").first.map(String.init)?
            .replacingOccurrences(of: #"code=[^&\s]+"#, with: "code=…", options: .regularExpression) ?? "(vazio)"))
        guard let line = request.split(separator: "\r\n").first,
              let path = line.split(separator: " ").dropFirst().first,
              path.hasPrefix("/callback"),
              let comps = URLComponents(string: "http://127.0.0.1" + path) else { return }
        listener?.cancel(); listener = nil
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        guard q["state"] == state else { signingIn = false; errorText = tr("Login recusado (state diferente).", "Login rejected (state mismatch)."); return }
        if let e = q["error"] { signingIn = false; errorText = "Spotify: \(e)"; return }
        guard let code = q["code"] else { signingIn = false; errorText = tr("Spotify não devolveu o código.", "Spotify returned no code."); return }
        Task {
            do {
                try await tokenRequest(["grant_type": "authorization_code", "code": code,
                                        "redirect_uri": Self.redirectURI, "client_id": clientID, "code_verifier": verifier])
                signingIn = false
                Self.log("token recebido e salvo")
                await loadMe()
                await loadPlaylists()
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                signingIn = false
                errorText = "\(error.localizedDescription)"
            }
        }
    }

    private func tokenRequest(_ form: [String: String]) async throws {
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await URLSession.shared.data(for: r)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError(tr("Token recusado pelo Spotify: ", "Token refused by Spotify: ") + (String(data: data, encoding: .utf8) ?? ""))
        }
        let t = try JSONDecoder().decode(SPToken.self, from: data)
        accessToken = t.access_token
        expiresAt = Date().addingTimeInterval(TimeInterval(t.expires_in - 60))
        if let rt = t.refresh_token { Keychain.set("refresh", rt) }
    }

    private func validToken() async throws -> String {
        if let a = accessToken, Date() < expiresAt { return a }
        guard let rt = Keychain.get("refresh") else { throw APIError(tr("Entre no Spotify primeiro.", "Sign in to Spotify first.")) }
        try await tokenRequest(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID])
        return accessToken!
    }

    private func get<T: Decodable>(_ url: String, as: T.Type) async throws -> T {
        var r = URLRequest(url: URL(string: url)!)
        r.setValue("Bearer \(try await validToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw APIError("Spotify \(code): " + (String(data: data, encoding: .utf8)?.prefix(200).description ?? ""))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: leitura

    func loadIfNeeded() {
        guard isSignedIn, playlists.isEmpty, !loading else { return }
        Task { await loadMe(); await loadPlaylists() }
    }

    func loadMe() async {
        do { userName = try await get("https://api.spotify.com/v1/me", as: SPMe.self).display_name }
        catch { errorText = error.localizedDescription }
    }

    func loadPlaylists() async {
        loading = true; defer { loading = false }
        do {
            var all: [SPPlaylist] = [likedPlaylist]
            var next: String? = "https://api.spotify.com/v1/me/playlists?limit=50"
            while let n = next {
                let page = try await get(n, as: SPPage<SPPlaylist>.self)
                all += page.items; next = page.next
            }
            playlists = all
            errorText = nil
            if selected == nil, let first = all.first { await choose(first) }
        } catch { errorText = error.localizedDescription }
    }

    func choose(_ p: SPPlaylist) async {
        selected = p
        loading = true; defer { loading = false }
        do {
            var all: [SPTrack] = []
            var next: String? = p.id == likedPlaylist.id
                ? "https://api.spotify.com/v1/me/tracks?limit=50"
                : "https://api.spotify.com/v1/playlists/\(p.id)/tracks?limit=100"
            while let n = next, all.count < 2000 {
                let page = try await get(n, as: SPPage<SPTrackItem>.self)
                all += page.items.compactMap(\.track); next = page.next
            }
            if selected == p { tracks = all }
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    // MARK: util

    struct APIError: LocalizedError { let msg: String; init(_ m: String) { msg = m }; var errorDescription: String? { msg } }

    private static func random(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<n).map { _ in chars.randomElement()! })
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Token de renovação do Spotify guardado num arquivo só do usuário
/// (permissão 600) em ~/Library/Application Support/notchCapital.
/// Escolha do João: sem Chaves, para não pedir senha a cada build novo.
@MainActor
enum Keychain {
    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("notchCapital", isDirectory: true)
    }
    private static func file(_ key: String) -> URL { dir.appendingPathComponent("spotify-\(key)") }

    static func set(_ key: String, _ value: String) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let f = file(key)
            try Data(value.utf8).write(to: f, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
        } catch {
            SpotifyAPI.shared.errorText = tr("Não salvou o login: ", "Could not save login: ") + error.localizedDescription
        }
    }
    static func get(_ key: String) -> String? {
        guard let d = try? Data(contentsOf: file(key)) else { return nil }
        return String(data: d, encoding: .utf8)
    }
    /// "Sair": move o arquivo para o Lixo (não apaga de vez).
    static func delete(_ key: String) {
        let f = file(key)
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        try? FileManager.default.trashItem(at: f, resultingItemURL: nil)
    }
}
