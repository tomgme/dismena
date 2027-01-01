import AppKit
import Carbon.HIToolbox
import SwiftUI
import DismenaKit

/// Podgląd miejsca, w którym stanie przeciągane okno.
@MainActor
final class SnapPreview {
    private let panel: NSPanel

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 10
        v.layer?.borderWidth = 2
        panel.contentView = v
    }

    /// `r` w układzie z początkiem w lewym górnym rogu głównego monitora.
    func show(_ r: CGRect) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let accent = NSColor.controlAccentColor
        panel.contentView?.layer?.backgroundColor = accent.withAlphaComponent(0.25).cgColor
        panel.contentView?.layer?.borderColor = accent.withAlphaComponent(0.8).cgColor
        let f = NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        let animate = panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup {
            $0.duration = animate ? 0.12 : 0
            panel.animator().setFrame(f, display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

/// Mały ekran z zaznaczonym miejscem okna; ruchy bez stałego miejsca mają symbol.
struct SnapIcon: View {
    let action: SnapAction

    private var symbol: String {
        switch action {
        case .maxHeight: return "arrow.up.and.down"
        case .larger: return "plus"
        case .smaller: return "minus"
        case .center: return "dot.squareshape"
        case .restore: return "arrow.uturn.backward"
        case .nextDisplay: return "chevron.right.2"
        case .previousDisplay: return "chevron.left.2"
        case .moveLeft: return "arrow.left"
        case .moveRight: return "arrow.right"
        case .moveUp: return "arrow.up"
        case .moveDown: return "arrow.down"
        case .wider: return "arrow.left.and.right"
        case .narrower: return "arrow.right.and.line.vertical.and.arrow.left"
        default: return "macwindow"
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.12))
            if let u = action.unit {
                Rectangle().fill(.primary.opacity(0.65))
                    .frame(width: 24 * u.width, height: 15 * u.height).offset(x: 24 * u.minX, y: 15 * u.minY)
            } else {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 15)
            }
        }
        .frame(width: 24, height: 15)
        .clipShape(RoundedRectangle(cornerRadius: 2))
    }
}

/// Przyciski ruchów w panelu; działają na oknie, które było z przodu przed otwarciem panelu.
struct SnapButtons: View {
    @ObservedObject var model: AppModel
    private static let rows: [[SnapAction]] = [
        // Najwyżej 6 w rzędzie: przycisk ma ok. 40 pt, a panel mieści ok. 310; 8 rozpychało cały panel.
        [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .almostMaximize],
        [.topLeft, .topRight, .bottomLeft, .bottomRight, .center, .restore],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds, .maxHeight],
        [.previousDisplay, .nextDisplay, .larger, .smaller],
    ]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Okno z przodu")).font(.headline)
                    .help(L("Ustawia jedno okno: to, w którym ostatnio pracujesz. Te same ruchy mają skróty, a wszystkie skróty zmienisz w Ustawieniach."))
                Grid(horizontalSpacing: 5, verticalSpacing: 5) {
                    ForEach(Self.rows, id: \.self) { row in
                        GridRow {
                            ForEach(row, id: \.self) { a in
                                Button { model.snap(a) } label: { SnapIcon(action: a) }
                                    .help([a.title, model.config.snapKeysOn ? model.config.snapKey(a)?.symbols : nil].compactMap { $0 }.joined(separator: "  "))
                                    .accessibilityLabel(a.title)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}

/// Pole skrótu: kliknij, naciśnij klawisze. Esc = bez zmiany.
private struct KeyRecorder: View {
    @ObservedObject var model: AppModel
    @Binding var combo: KeyCombo?
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button { monitor == nil ? start() : stop() } label: {
                Text(monitor != nil ? L("Naciśnij klawisze") : combo?.symbols ?? L("Utwórz skrót"))
                    .foregroundStyle(combo == nil && monitor == nil ? .secondary : .primary)
                    .frame(width: 130)
            }
            Button { stop(); combo = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).opacity(combo == nil ? 0 : 1).disabled(combo == nil)
                .help(L("Usuń skrót")).accessibilityLabel(L("Usuń skrót"))
        }
        .onDisappear { stop() }
        // Przejście do innego okna albo programu kończy nagrywanie, inaczej globalne skróty zostałyby wyłączone.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func start() {
        guard model.recordKeys(true) else { return }   // inne pole już czeka na klawisze
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = [(NSEvent.ModifierFlags.control, "control"), (.option, "option"), (.shift, "shift"), (.command, "command")]
                .filter { e.modifierFlags.contains($0.0) }.map(\.1)
            if e.keyCode == UInt16(kVK_Escape), mods.isEmpty { stop(); return nil }
            // Sam ⇧ to zwykłe pisanie, więc skrót musi mieć ⌃, ⌥ albo ⌘.
            guard mods.contains(where: { $0 != "shift" }) else { NSSound.beep(); return nil }
            combo = KeyCombo(UInt32(e.keyCode), mods)
            stop()
            return nil
        }
    }

    private func stop() {
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m); monitor = nil
        _ = model.recordKeys(false)
    }
}

struct SnapSettings: View {
    @ObservedObject var model: AppModel
    @Binding var draft: DismenaConfig

    private func key(_ a: SnapAction) -> Binding<KeyCombo?> {
        Binding(get: { draft.snapKey(a) },
                set: { new in
                    if new == a.defaultKey { draft.snapKeys.removeValue(forKey: a.rawValue) }
                    else { draft.snapKeys.updateValue(new, forKey: a.rawValue) }
                })
    }

    var body: some View {
        Section(L("Okna")) {
            Toggle(L("Przyciągaj przeciągane okno do krawędzi i rogów"), isOn: $draft.snapDrag)
                .help(L("Boki = połowa, rogi = ćwiartka, góra = maksymalizuj, dół = trzecie. Przed puszczeniem widać podgląd. Z klawiszem ⌥ okno zostaje tam, gdzie je puścisz. Na biurku układanym automatycznie przeciąganie zamienia okna miejscami."))
            Stepper(L("Odstęp między oknami: \(str(draft.windowGap)) pt"), value: $draft.windowGap, in: 0...40, step: 2)
            Toggle(L("Skróty do ustawiania okna"), isOn: $draft.snapKeysOn)
            if draft.snapKeysOn {
                DisclosureGroup(L("Lista skrótów")) {
                    ForEach(Array(SnapAction.groups.enumerated()), id: \.offset) { _, g in
                        VStack(spacing: 6) {
                            ForEach(g, id: \.self) { a in
                                HStack {
                                    SnapIcon(action: a)
                                    Text(a.title)
                                    Spacer()
                                    KeyRecorder(model: model, combo: key(a))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    Button(L("Przywróć domyślne skróty")) { draft.snapKeys = [:] }.disabled(draft.snapKeys.isEmpty)
                }
            }
        }
    }
}
