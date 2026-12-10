import SwiftUI
import ServiceManagement

enum Lang: String, CaseIterable { case pt, en }
enum SourcePref: String, CaseIterable { case auto, spotify, music }

/// Ajustes guardados em UserDefaults (domínio do app de teste).
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var language: Lang { didSet { d.set(language.rawValue, forKey: "language") } }
    @Published var hoverOpens: Bool { didSet { d.set(hoverOpens, forKey: "hoverOpens") } }
    @Published var closeDelay: Double { didSet { d.set(closeDelay, forKey: "closeDelay") } }
    /// "" = automática (a que tem notch).
    @Published var screenName: String { didSet { d.set(screenName, forKey: "screenName") } }
    @Published var sourcePref: SourcePref { didSet { d.set(sourcePref.rawValue, forKey: "sourcePref") } }
    @Published var showSourcePill: Bool { didSet { d.set(showSourcePill, forKey: "showSourcePill") } }
    @Published var blurEnabled: Bool { didSet { d.set(blurEnabled, forKey: "blurEnabled") } }
    /// 0 = só desfoque, 1 = desfoque bem escuro.
    @Published var blurAmount: Double { didSet { d.set(blurAmount, forKey: "blurAmount") } }
    /// Desfocar só a tela do notch (útil com mais de um monitor).
    @Published var blurOnlyNotchScreen: Bool { didSet { d.set(blurOnlyNotchScreen, forKey: "blurOnlyNotchScreen") } }
    /// Atalho de teclado ⌃⌥N para abrir/fechar o notch.
    @Published var hotkeyEnabled: Bool { didSet { d.set(hotkeyEnabled, forKey: "hotkeyEnabled") } }
    /// Capa e onda em volta do notch fechado enquanto a música toca.
    @Published var miniPlayer: Bool { didSet { d.set(miniPlayer, forKey: "miniPlayer") } }
    @Published var spotifyClientID: String { didSet { d.set(spotifyClientID, forKey: "spotifyClientID") } }
    @Published var launchError: String?

    init() {
        d.register(defaults: ["language": "pt", "hoverOpens": true, "closeDelay": 0.6, "screenName": "",
                              "sourcePref": "auto", "showSourcePill": true, "blurEnabled": true, "blurAmount": 0.55,
                              "blurOnlyNotchScreen": false, "hotkeyEnabled": true, "miniPlayer": true])
        language = Lang(rawValue: d.string(forKey: "language") ?? "") ?? .pt
        hoverOpens = d.bool(forKey: "hoverOpens")
        closeDelay = d.double(forKey: "closeDelay")
        screenName = d.string(forKey: "screenName") ?? ""
        sourcePref = SourcePref(rawValue: d.string(forKey: "sourcePref") ?? "") ?? .auto
        showSourcePill = d.bool(forKey: "showSourcePill")
        blurEnabled = d.bool(forKey: "blurEnabled")
        blurAmount = d.double(forKey: "blurAmount")
        blurOnlyNotchScreen = d.bool(forKey: "blurOnlyNotchScreen")
        hotkeyEnabled = d.bool(forKey: "hotkeyEnabled")
        miniPlayer = d.bool(forKey: "miniPlayer")
        spotifyClientID = d.string(forKey: "spotifyClientID") ?? ""
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Sem fallback silencioso: se o macOS recusar, o erro aparece na tela.
    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchError = nil
        } catch {
            launchError = "\(error.localizedDescription)"
        }
        objectWillChange.send()
    }
}

/// Textos nos dois idiomas.
@MainActor
func tr(_ pt: String, _ en: String) -> String {
    Settings.shared.language == .pt ? pt : en
}
