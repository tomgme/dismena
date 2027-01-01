import SwiftUI
import AppKit
import DismenaKit

/// Panel pod ikoną w pasku menu. Styl `.window`, bo w stylu `.menu` SwiftUI zamienia `Slider` na podmenu
/// "Decrement / Increment" (sprawdzone przez NSHostingMenu), więc suwaków by nie było.
/// Zasada UX: wszystko na pierwszym poziomie; jedyny wyjątek to długa lista trybów ekranu.
struct PanelView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.pendingModeConfirm.sorted(by: { $0.key < $1.key }), id: \.key) { uuid, name in
                Button(L("Zachowaj nowy tryb: \(str(name)) (inaczej wróci po 15 s)")) { model.keepMode(uuid) }
                    .buttonStyle(.borderedProminent)
            }
            if model.axTrusted {
                ForEach(model.rows, id: \.uuid) { MonitorCard(model: model, row: $0) }
                SnapButtons(model: model)
                quickActions
                switches
            } else {
                PermissionView(model: model)
                // Odłączony monitor da się podłączyć zawsze, inaczej po utracie zgody nie byłoby jak go odzyskać.
                ForEach(model.rows.filter { !$0.active }, id: \.uuid) { row in
                    Button(L("Podłącz \(str(row.name))")) { model.setEnabled(row, true) }
                }
                // Samo podłączenie nie zmienia wejścia: monitor pokazywałby dalej drugi komputer.
                ForEach(model.config.returnPresets(rows: model.rows), id: \.name) { p in
                    Button(model.config.title(p, rows: model.rows)) { model.run(p) }
                }
            }
            if !model.message.isEmpty {
                Text(model.message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 350, alignment: .leading)   // za szeroki element nie przesuwa reszty w lewo
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelTopAnchor())
        .onAppear { model.refresh() }
    }

    private func hotkey(_ p: Preset) -> String {
        model.config.hotkeys.first { $0.preset.lowercased() == p.name.lowercased() }?.symbols ?? ""
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.config.quickPresets(rows: model.rows), id: \.name) { p in
                let why = model.config.unavailableReason(p)
                Button { model.run(preset: p.name) } label: {
                    HStack {
                        Text(model.config.title(p, rows: model.rows))
                        Spacer()
                        Text(hotkey(p)).foregroundStyle(.secondary)
                    }
                }
                .disabled(why != nil)
                .help(why ?? model.config.describe(p, rows: model.rows))
            }
        }
    }

    private var switches: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.rows.filter({ !$0.isBuiltin }).count > 1 {
                Toggle(L("Ta sama jasność na wszystkich monitorach"),
                       isOn: Binding(get: { model.config.syncBrightness }, set: { model.setSyncBrightness($0) }))
                    .help(L("Zmiana jasności jednego monitora zewnętrznego ustawia tę samą jasność na pozostałych. Ekran MacBooka zostaje osobno."))
            }
            Toggle(L("Klawisze sterują monitorem pod kursorem"),
                   isOn: Binding(get: { model.config.mediaKeys }, set: { model.setMediaKeys($0) }))
                .help(L("Klawisze jasności i głośności. Na ekranie MacBooka działają jak zawsze (system). Wymaga zgody w Ustawieniach systemowych: Prywatność i ochrona > \(str(axPermissionName()))."))
            Toggle(L("Nie usypiaj komputera i ekranu"),
                   isOn: Binding(get: { model.config.preventSleep }, set: { model.setPreventSleep($0) }))
                .help(L("Dopóki zaznaczone, Mac i monitory nie przechodzą w stan uśpienia. Domyślnie wyłączone."))
        }
        .toggleStyle(.checkbox)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack {
                // Także bez zgody: inaczej nie dałoby się wyłączyć aktualizacji ani blokady uśpienia z dawnej wersji.
                Button(L("Ustawienia...")) { open("ustawienia") }.keyboardShortcut(",")
                Button(L("Informacje o monitorach...")) { open("informacje") }
                    .help(L("Producent, model, numer seryjny (EDID), połączenie, tryb, Hz i wejście DDC każdego monitora."))
                    .disabled(!model.axTrusted)
                Spacer()
            }
            HStack {
                Button(L("O programie")) { open("oprogramie") }
                Spacer()
                Button(L("Zakończ")) { NSApplication.shared.terminate(nil) }
            }
        }
    }

    private func open(_ id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
    }
}

/// Jeden monitor: odłączanie, suwaki i tryb w jednym miejscu.
private struct MonitorCard: View {
    @ObservedObject var model: AppModel
    let row: DisplayRow

    private var live: Bool { row.active && !row.asleep }
    private var levels: DisplayLevels { model.levels[row.uuid] ?? DisplayLevels() }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(row.alias.map { "\(row.name) (\($0))" } ?? row.name).font(.headline).lineLimit(1)
                    if row.asleep { Text(L("uśpiony")).foregroundStyle(.secondary) }
                    Spacer()
                    Button(row.active ? L("Odłącz") : L("Podłącz")) { model.setEnabled(row, !row.active) }
                        .help(row.active
                              ? L("Odłącz ten monitor od Maca. macOS przestaje go widzieć do ponownego podłączenia albo restartu.")
                              : L("Podłącz ten monitor z powrotem do Maca w dawnym miejscu układu."))
                }
                if live {
                    slider(L("Jasność"), "sun.max", levels.brightness,
                           help: L("Górna część suwaka steruje monitorem (DDC), dolna ściemnia programowo.")) { model.setBrightness(row.uuid, $0) }
                    if model.volumeCapable.contains(row.uuid) {
                        slider(L("Głośność"), levels.muted ? "speaker.slash" : "speaker.wave.2", levels.volume,
                               help: L("Głośność głośników monitora (DDC).")) { model.setVolume(row.uuid, $0) }
                    }
                    slider(L("Niebieski"), "moon", levels.blue,
                           help: L("Redukcja niebieskiego: cieplejszy obraz wieczorem (korekta gamma). 0% = wyłączone (domyślnie).")) { model.setBlue(row.uuid, $0) }
                    modeMenu
                    if model.tileKey(row.uuid) != nil { tiling }
                }
            }
            .padding(4)
        }
    }

    private func slider(_ title: String, _ symbol: String, _ value: Double, help: String, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 18).foregroundStyle(.secondary)
            Text(title).frame(width: 66, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: 0...1) { Text(title) }.labelsHidden()
            Text("\(Int((value * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
        }
        .help("\(title). \(help)")
    }

    private var tiling: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L("Ułóż okna")).foregroundStyle(.secondary)
                ForEach(TileLayout.allCases, id: \.self) { l in
                    Button(l.title) { model.arrange(row, layout: l) }
                        .fontWeight(model.tileSetting(row)?.layout == l ? .semibold : .regular)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .help(L("Układa okna widoczne na tym biurku, najwyżej 10; wielkość pól dobiera do ich liczby. Potem przeciągnij okno na inne pole, a zamienią się miejscami; z klawiszem ⌥ zostanie tam, gdzie je puścisz. Innych biurek i monitorów nie rusza."))
            Toggle(L("Układaj to biurko automatycznie"), isOn: Binding(get: { model.tileSetting(row)?.auto ?? false }, set: { model.setAutoTile(row, $0) }))
                .toggleStyle(.checkbox)
                .help(L("Po otwarciu, zamknięciu albo przeniesieniu okna układa je od nowa w ostatnio wybranym układzie. Nowe okno dostaje miejsce, a pozostałe się dopasowują, do 10 okien."))
        }
    }

    private var modeMenu: some View {
        let groups = model.modeGroups[row.uuid] ?? []
        let current = groups.flatMap(\.modes).first { $0.modeID == model.currentModeID[row.uuid] }
        return Menu {
            if groups.isEmpty { Text(L("Brak trybów do wyboru")) }
            ForEach(groups, id: \.title) { g in
                Section(g.title) {
                    ForEach(g.modes, id: \.modeID) { m in
                        Toggle(m.label, isOn: Binding(get: { model.currentModeID[row.uuid] == m.modeID },
                                                      set: { if $0 { model.setMode(row, modeID: m.modeID) } }))
                    }
                }
            }
            if model.canRevertMode.contains(row.uuid) {
                Divider()
                Button(L("Wróć do poprzedniego trybu")) { model.revertMode(row) }
            }
        } label: { Text(current?.label ?? L("Tryb ekranu")) }
        .help(L("Rozdzielczość skalowana (HiDPI) i częstotliwość odświeżania. Zmiana tylko do restartu Maca, nie zapisuje się na stałe."))
    }
}

/// Trzyma górną krawędź panelu pod ikoną w pasku menu.
/// Okno MenuBarExtra przy zmianie wysokości zachowuje dolną krawędź (układ AppKit liczy od dołu),
/// więc po odłączeniu monitora panel kurczył się od góry i wisiał niżej, z pustym miejscem nad sobą.
struct PanelTopAnchor: NSViewRepresentable {
    final class AnchorView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.pinTop() }
                })
            }
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.pinTop() } }
        }

        /// Dolna krawędź ikony w pasku menu; bez niej górna krawędź obszaru roboczego ekranu.
        private func menuBarBottom(for window: NSWindow) -> CGFloat? {
            let bar = NSApp.windows.first { $0 !== window && String(describing: type(of: $0)).contains("StatusBar") && $0.isVisible }
            if let bar { return bar.frame.minY }
            return (window.screen ?? NSScreen.main)?.visibleFrame.maxY
        }

        func pinTop() {
            guard let window, window.isVisible, let top = menuBarBottom(for: window) else { return }
            let f = window.frame
            guard abs(f.maxY - top) > 1 else { return }
            window.setFrameOrigin(NSPoint(x: f.minX, y: top - f.height))
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) {
        DispatchQueue.main.async { MainActor.assumeIsolated { view.pinTop() } }
    }
}
