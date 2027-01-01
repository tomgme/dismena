import AppKit
import SwiftUI
import DismenaKit

/// Zgoda macOS jako pierwszy, wymagany krok: osobne okno po uruchomieniu, a w panelu ten sam widok zamiast sterowania.
struct PermissionView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Najpierw daj dismenie zgodę")).font(.title3.bold())
            Text(L("Bez niej macOS nie pozwala układać okien ani obsługiwać klawiszy jasności i głośności."))
            VStack(alignment: .leading, spacing: 6) {
                Text(L("1. Kliknij przycisk poniżej. Otworzy się ekran \(str(axPermissionName()))."))
                Text(L("2. Włącz przełącznik przy dismena. Jeśli już jest włączony, wyłącz go i włącz ponownie."))
                Text(L("3. Wróć tutaj. Dismena sama zauważy zgodę i zacznie działać."))
            }
            Button(L("Daj zgodę na okna i klawisze...")) { model.requestAccessibility() }
                .buttonStyle(.borderedProminent)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Treść okna zgody; obserwuje model, więc przycisk zmienia język razem z resztą.
private struct PermissionWindow: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PermissionView(model: model)
            Button(L("Zakończ")) { NSApplication.shared.terminate(nil) }
        }.padding(20).frame(width: 400)
    }
}

@MainActor
enum PermissionGate {
    private static var window: NSWindow?
    private static var timer: Timer?

    /// Zgoda jest = `done` od razu. Inaczej okno bez przycisku zamknięcia, a `done` po przyznaniu zgody.
    static func require(_ model: AppModel, done: @escaping @MainActor () -> Void) {
        guard !AXIsProcessTrusted() else { done(); return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "dismena"
        w.isReleasedWhenClosed = false
        w.contentViewController = NSHostingController(rootView: PermissionWindow(model: model))
        window = w
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard AXIsProcessTrusted() else { return }
                timer?.invalidate(); timer = nil
                window?.close(); window = nil
                model.refresh()
                done()
            }
        }
    }
}
