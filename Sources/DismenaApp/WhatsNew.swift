import SwiftUI
import AppKit
import DismenaKit

/// "Co nowego": raz po aktualizacji i z okna "O programie" (standard aplikacji pkt 6).
struct WhatsNewView: View {
    var notes = WhatsNew.notes
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Co nowego w dismena \(str(Updater.version))")).font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(notes) { n in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: n.date.isEmpty ? n.version : "\(n.version)  ·  \(n.date)")
                                .font(.headline).foregroundStyle(n.version == Updater.version ? .primary : .secondary)
                            ForEach(n.items, id: \.self) { item in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: "•").foregroundStyle(.secondary)
                                    Text(verbatim: item).fixedSize(horizontal: false, vertical: true)
                                }
                                .font(.callout)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 280)
            HStack { Spacer(); Button { close() } label: { Text(verbatim: "OK") }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(width: 400)
    }
}

@MainActor
enum WhatsNew {
    static var notes: [Release.Notes] { Release.notes(dir: Bundle.main.resourceURL?.appendingPathComponent("changelog"), lang: appLanguage()) }
    private static var window: NSWindow?

    static func show() {
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "dismena"
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: WhatsNewView { w.close() })
        window = w
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Otwarte okno w nowym języku, bez wyciągania go na wierzch.
    static func reload() {
        guard let w = window, w.isVisible else { return }
        w.contentViewController = NSHostingController(rootView: WhatsNewView { w.close() })
    }

    static func showAfterUpdate(usedBefore: Bool) {
        if Release.shouldShowNotes(current: Updater.version, notes: notes, usedBefore: usedBefore, defaults: .standard) { show() }
    }
}
