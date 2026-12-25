import SwiftUI
import AppKit
import DismenaKit

/// Podpis programu wg skilla `podpis-programu` i `standard-aplikacji` pkt 3 (wzór: Kadr, AboutWindow.swift).
struct AboutView: View {
    private func info(_ key: String) -> String { Bundle.main.infoDictionary?[key] as? String ?? "?" }
    private var versionLine: String {
        let v = info("CFBundleShortVersionString"), b = info("CFBundleVersion")
        return b == v ? "macOS: \(v)" : "macOS: \(v) b\(b)"
    }
    /// Znak TG z zasobów .app, barwiony systemowym kolorem drugorzędnym (znak wodny, działa też w trybie ciemnym).
    private var logo: NSImage {
        let i = Bundle.main.image(forResource: "LogoGmerekIT") ?? NSImage()
        i.isTemplate = true
        return i
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: logo).resizable().scaledToFit().frame(height: 44).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "dismena").font(.title3.bold())
                    Text(verbatim: versionLine).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: "\u{00A9} 2026 Tomasz Gmerek").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Divider()
            Text(L("Monitory z paska menu: odłączanie, jasność, głośność, wejście i tryb ekranu. Wszystko lokalnie, bez wysyłania danych."))
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Co nowego")) { WhatsNew.show() }
                Spacer()
                Link(L("Postaw kawę"), destination: URL(string: "https://dismena.gmerek.at/kawa/")!)
            }
            .font(.caption)
        }
        .padding(20)
        .frame(width: 340)
    }
}
