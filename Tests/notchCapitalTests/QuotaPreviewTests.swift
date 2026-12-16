import XCTest
import SwiftUI
import AppKit
@testable import notchCapital

/// Dados simulados do caso real: sem CLIs, sem preferências, sem rede.
@MainActor
private enum QuotaFixture {
    static func states(now: Date) -> [QuotaStore.Provider: QuotaStore.State] {
        func win(_ kind: QuotaWindow.Kind, _ mins: Int, used: Double, resetIn: TimeInterval?) -> QuotaWindow {
            QuotaWindow(kind: kind, label: nil, minutes: mins, usedPercent: used,
                        resetsAt: resetIn.map { now.addingTimeInterval($0) })
        }
        func fable(_ w: QuotaWindow) -> QuotaWindow { var w = w; w.model = "Fable"; return w }
        let day: TimeInterval = 86_400, hour: TimeInterval = 3_600
        let read = now.addingTimeInterval(-60)
        let claude = QuotaSnapshot(plan: nil, buckets: [
            QuotaBucket(name: nil, windows: [win(.weekly, 10080, used: 14, resetIn: 3 * day + 2 * hour),
                                             fable(win(.weekly, 10080, used: 5, resetIn: 3 * day + 2 * hour))])])
        let codex = QuotaSnapshot(plan: "pro", buckets: [
            QuotaBucket(name: nil, windows: [win(.weekly, 10080, used: 22, resetIn: 6 * day)])])
        let agy = QuotaSnapshot(plan: nil, buckets: [
            QuotaBucket(name: "Gemini Models", windows: [win(.short, 300, used: 0, resetIn: 2 * hour),
                                                  win(.weekly, 10080, used: 25, resetIn: 4 * day)]),
            QuotaBucket(name: "Claude and GPT models", windows: [win(.short, 300, used: 60, resetIn: nil),
                                                        win(.weekly, 10080, used: 20, resetIn: 5 * day)])])
        return [.claude: .init(snapshot: claude, updated: read, attempted: read),
                .codex: .init(snapshot: codex, updated: read, attempted: read),
                .agy: .init(snapshot: agy, updated: read, attempted: read)]
    }
}

@MainActor
final class QuotaPreviewTests: XCTestCase {
    private func content(scrollable: Bool, locale: String = "pt_BR") -> QuotaContent {
        let now = Date()
        return QuotaContent(states: QuotaFixture.states(now: now), now: now,
                            locale: Locale(identifier: locale), loading: false, scrollable: scrollable)
    }

    /// O caso real (7 janelas, com a subcota Fable) cabe no painel sem rolar, nos dois idiomas, e respeita a largura interna.
    func testQuotaContentFitsPanelWithoutScrolling() {
        for id in ["pt_BR", "en_US"] {
            let host = NSHostingView(rootView: content(scrollable: false, locale: id))
            let size = host.fittingSize
            XCTAssertEqual(size.width, 516, accuracy: 0.5)
            XCTAssertLessThanOrEqual(size.height, QuotaView.panelHeight - 44, "conteúdo estoura o painel (\(id))")
        }
        XCTAssertGreaterThanOrEqual(QuotaView.panelHeight, 370)
        XCTAssertLessThanOrEqual(QuotaView.panelHeight, 420)
        XCTAssertEqual(BarView.width, 560)
        XCTAssertEqual(BarView.quotasHeight, QuotaView.panelHeight)
    }

    /// Opt-in: `NOTCH_PREVIEW_PNG=/caminho/preview.png swift test --filter testQuotaPreview`.
    /// Gera o PT no caminho dado e o EN ao lado, com sufixo `-en`.
    func testQuotaPreview() throws {
        guard let path = ProcessInfo.processInfo.environment["NOTCH_PREVIEW_PNG"], !path.isEmpty else {
            throw XCTSkip("defina NOTCH_PREVIEW_PNG para gerar a prévia")
        }
        try render(locale: "pt_BR", to: path)
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        try render(locale: "en_US", to: url.deletingPathExtension().path + "-en." + ext)
    }

    /// Sem `Settings` nem `Glass`: a engrenagem é um círculo com SF Symbol.
    private func render(locale: String, to path: String) throws {
        let shape = RoundedRectangle(cornerRadius: BarView.radius, style: .continuous)
        let panel = ZStack(alignment: .topLeading) {
            Color(white: 0.12)
            QuotaView.graphite.opacity(0.8)
            content(scrollable: false, locale: locale).padding(22)
        }
        .frame(width: BarView.width, height: QuotaView.panelHeight, alignment: .topLeading)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12)) }
        .overlay(alignment: .topTrailing) {
            // Mesma posição e tamanho da engrenagem real (BarView.panel), sem Glass.
            Circle().fill(.white.opacity(0.12)).frame(width: 32, height: 32)
                .overlay { Image(systemName: "gearshape.fill").font(.system(size: 13.4, weight: .semibold)).foregroundStyle(.white) }
                .padding(14)
        }
        let root = panel.padding(22).background(Color(white: 0.05)).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(image.width, Int((BarView.width + 44) * 2))
        XCTAssertEqual(image.height, Int((QuotaView.panelHeight + 44) * 2))
    }
}
