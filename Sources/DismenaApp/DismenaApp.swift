import SwiftUI
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import DismenaKit

@MainActor
final class AppModel: ObservableObject {
    @Published var rows: [DisplayRow] = []
    @Published var message: String = ""
    /// nil = jak w systemie. Zmiana odświeża wszystkie widoki z tym modelem.
    @Published private(set) var language = AppLanguage.choice()
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    @Published var config: DismenaConfig
    @Published var axTrusted: Bool = AXIsProcessTrusted() {
        didSet { if axTrusted != oldValue { registerHotKeys() } }   // skróty okien tylko ze zgodą
    }
    @Published var sleepBlocked: Bool = false
    /// B3: poziomy jasności/głośności/niebieskiego per monitor (UUID).
    @Published var levels: [String: DisplayLevels] = [:]
    /// Monitory, które odpowiedziały na odczyt głośności DDC (pokazujemy im suwak głośności).
    @Published var volumeCapable: Set<String> = []
    @Published var keysActive: Bool = false
    /// B4: tryby per monitor (UUID) i bieżący tryb; odświeżane w tle.
    @Published var modeGroups: [String: [ModeGroup]] = [:]
    @Published var currentModeID: [String: Int32] = [:]
    @Published var canRevertMode: Set<String> = []
    @Published var details: [MonitorDetails] = []
    @Published var detailsLoading = false
    private var languageChanges = 0
    /// Zmiana trybu czeka na potwierdzenie: UUID -> nazwa. Bez "Zachowaj" tryb sam wraca po 15 s.
    @Published var pendingModeConfirm: [String: String] = [:]

    private(set) var manager: DisplayManager
    private(set) var runner: PresetRunner
    private let store = StateStore()
    private let sleepBlocker = SleepBlocker()
    private var layoutGuard: LayoutGuard
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var hotKeyPresets: [UInt32: String] = [:]
    private var recordingKeys = false
    private var timer: Timer?
    private var lastReconfig = Date.distantPast
    private var lastKey: [String] = []
    private var protectWork: DispatchWorkItem?
    /// Własne operacje dismena (off/on/preset) same układają ekrany: ochrona ich nie cofa starszym zapisem.
    private var busyOps = 0
    private var lastOwnOp = Date.distantPast

    // Układanie okien ("UUID monitora/UUID biurka" -> stan układu)
    @Published private(set) var spaces: [String: String] = [:]
    private let tileQueue = DispatchQueue(label: "at.gmerek.dismena.tile")
    private var tilers: [String: WindowTiler] = [:]
    private var tileTimer: Timer?
    private var tileBusy = false
    /// Okna z ostatniego szybkiego sprawdzenia i ile sprawdzeń co 0,1 s zostało po zmianie.
    private var seenWindows: Set<UInt32> = []
    private var hotTicks = 0, tickCount = 0
    /// `grip` = numer chwycenia, żeby zaległy koniec poprzedniego przeciągnięcia nie trafił w następne.
    private typealias DragStart = (point: CGPoint, cursor: CGPoint, windows: [(id: UInt32, frame: CGRect, pid: pid_t)], grip: Int)
    private var dragStart: DragStart?
    private var gripCount = 0, endedGrip = 0
    // Ruchy pojedynczym oknem; `snapper` i `snapAPI` tylko na `tileQueue`
    private let snapAPI = AXWindowAPI()
    private lazy var snapper = WindowSnapper(api: snapAPI, unchanged: TileScreen.unchanged)
    private lazy var preview = SnapPreview()
    private var snapperWatch: NSKeyValueObservation?
    /// Okno, którego krawędź ciągnie użytkownik; sam `EdgeResizer` żyje na `tileQueue`.
    private final class ResizeBox {
        var resizer: EdgeResizer?, tiler: Set<UInt32> = [], frame = CGRect.null, area = CGRect.null
    }
    private var resizing: (id: UInt32, display: String, box: ResizeBox, grip: Int, ending: Bool)?
    private var resizeBusy = false, resizeAgain = false
    /// Skróty okien oddane programowi Rectangle.
    private var keysYielded = false
    private var zone: (action: SnapAction, screen: String)?

    // B3
    private let displayAPI = CGDisplayAPI()
    private(set) var control: DisplayControl
    private let ioQueue = DispatchQueue(label: "at.gmerek.dismena.control")
    private let osd = OSDPanel()
    private var keyTap: MediaKeyTap?
    private var pendingBrightness: [String: Double] = [:]
    private var pendingVolume: [String: Double] = [:]
    private var pendingBlue: [String: Double] = [:]
    private var flushScheduled = false
    private var gammaWork: DispatchWorkItem?
    // B4
    private let modeAPI = CGModeAPI()
    private let modeSwitcher: ModeSwitcher
    private var wakeGuardUntil = Date.distantPast
    private var wakeWork: DispatchWorkItem?
    private let modeGuard: ModeConfirmGuard
    private var modesDirty = true
    private var lastModesKey: [String] = []
    private var lastInputKey: [String] = []

    init() {
        let usedBefore = FileManager.default.fileExists(atPath: StateStore.defaultDirectory.path)
        var loadMessage = ""
        let cfg: DismenaConfig
        do { cfg = try DismenaConfig.load() } catch {
            cfg = .default
            // Zapis z Ustawień nadpisze uszkodzony plik ustawieniami domyślnymi, więc najpierw kopia oryginału.
            let stamp = Int(Date().timeIntervalSince1970)
            let bak = DismenaConfig.defaultURL.appendingPathExtension("broken-\(stamp)")
            let copied = (try? FileManager.default.copyItem(at: DismenaConfig.defaultURL, to: bak)) != nil
            loadMessage = L("\(str(error)) - używam ustawień domyślnych") + (copied ? L(" (kopia pliku: \(str(bak.lastPathComponent)))") : "")
        }
        config = cfg
        let api = CGDisplayAPI()
        manager = DisplayManager(api: api, store: store, config: cfg,
                                 windows: cfg.restoreWindows ? WindowLayoutService(api: AXWindowAPI()) : nil)
        runner = PresetRunner(manager: manager, ddc: SystemDDCProvider())
        layoutGuard = LayoutGuard(api: api, store: store)
        control = DisplayControl(api: api, ddc: SystemDDCProvider(), gamma: CGGammaAPI(),
                                 builtin: DisplayServicesBrightness(), store: LevelStore())
        control.syncBrightness = cfg.syncBrightness
        control.names = cfg.names
        control.inputLock = store   // ten sam flock co CLI `dismena input`: wybudzenie nie nadpisze wejścia PC
        modeSwitcher = ModeSwitcher(api: displayAPI, modes: modeAPI)
        modeGuard = ModeConfirmGuard(switcher: modeSwitcher) { after, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { work() }
        }
        runner.onInputSet = { [control] uuid, code in control.rememberInput(uuid, code: code) }
        message = loadMessage
        installHotKeyHandler()
        registerHotKeys()
        applySleep()
        refresh()
        registerReconfigurationCallback()
        DispatchQueue.main.async { MainActor.assumeIsolated {
            PermissionGate.require(self) { WhatsNew.showAfterUpdate(usedBefore: usedBefore) }
        } }
        modeGuard.onAutoRevert = { [weak self] _, name, result in
            MainActor.assumeIsolated { self?.autoReverted(name: name, result: result) }
        }
        // Restart zablokowany od rozpoczęcia zmiany trybu do potwierdzenia albo cofnięcia.
        Updater.shared.canRestart = { [weak self] in self.map { $0.busyOps == 0 && $0.modeGuard.isIdle } ?? true }
        Updater.shared.start()
        keyTap = MediaKeyTap { [weak self] ev, loc, flags in
            MainActor.assumeIsolated { self?.handleMediaKey(ev, at: loc, flags: flags) ?? false }
        }
        applyKeyTap()
        scheduleGamma(after: 0.1, readHardware: true)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.control.restoreGamma() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        startTiling()
    }

    func refresh() {
        rows = manager.list()
        refreshSpaces()
        axTrusted = AXIsProcessTrusted()
        if pendingBrightness.isEmpty && pendingVolume.isEmpty && pendingBlue.isEmpty { levels = control.snapshot() }
        applyKeyTap()
        // Tryby tylko przy zmianie zestawu ekranów albo po rekonfiguracji (nie co 5 s: kolejka ioQueue jest też od DDC).
        let key = rows.filter { $0.active && !$0.asleep }.map(\.uuid).sorted()
        if modesDirty || key != lastModesKey { modesDirty = false; lastModesKey = key; refreshModes() }
        if key != lastInputKey, busyOps == 0 { lastInputKey = key; detectMacInputs(config.needsMacInput(rows: rows)) }
    }

    // MARK: wejścia monitorów

    /// Odczytuje z monitorów, na którym wejściu jest ten Mac. Tylko monitory, których wejścia nie znamy.
    private func detectMacInputs(_ uuids: [String]) {
        guard !uuids.isEmpty else { return }
        ioQueue.async { [weak self] in
            let ddc = SystemDDCProvider()
            var read: [String: Int] = [:]
            for u in uuids { if let c = try? ddc.controller(forUUID: u).getInput() { read[u] = c } }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                var c = self.config
                if c.learnMacInputs(read) { self.apply(c, quiet: true) }
            } }
        }
    }

    /// Przycisk w Ustawieniach: odczyt wejścia na żądanie (np. po przepięciu kabla).
    func readInput(_ uuid: String, done: @escaping @MainActor (Int?, String) -> Void) {
        ioQueue.async {
            var code: Int?, text = ""
            do { code = try SystemDDCProvider().controller(forUUID: uuid).getInput() } catch { text = "\(error)" }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(code, text) } }
        }
    }

    // MARK: B4 tryby ekranów, informacje, akcje uśpienie/wybudzenie

    /// Lista trybów jest czytana poza głównym wątkiem (CGDisplayCopyAllDisplayModes bywa wolne przy wielu trybach).
    func refreshModes() {
        let uuids = rows.filter { $0.active && !$0.asleep }.map(\.uuid)
        let sw = modeSwitcher
        ioQueue.async { [weak self] in
            var groups: [String: [ModeGroup]] = [:], cur: [String: Int32] = [:], rev: Set<String> = []
            for u in uuids {
                groups[u] = (try? sw.groups(u)) ?? []
                if let m = try? sw.current(u) { cur[u] = m.modeID }
                if sw.previousMode(u) != nil { rev.insert(u) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                if self.modeGroups != groups { self.modeGroups = groups }
                if self.currentModeID != cur { self.currentModeID = cur }
                if self.canRevertMode != rev { self.canRevertMode = rev }
            } }
        }
    }

    /// Zmiana trybu na głównej kolejce: zmiana CoreGraphics i uzbrojenie licznika to jeden krok (`ModeConfirmGuard`),
    /// więc ani stary licznik, ani restart aktualizatora nie wejdą między nie (zabezpieczenie przed czarnym ekranem:
    /// tryb, którego nikt nie potwierdzi w 15 s, wraca do poprzedniego).
    func setMode(_ row: DisplayRow, modeID: Int32) {
        let name = row.name
        var text = ""
        do {
            let c = try modeGuard.set(row.uuid, name: name, modeID: modeID)
            text = !c.changed ? L("\(str(name)): ten tryb już jest ustawiony")
                : "\(name): \(c.requested.label)" + (c.confirmed ? "" : L(" (odczyt nie potwierdza zmiany)"))
        } catch { text = "\(error)" }
        modeDone(text)
    }

    func keepMode(_ uuid: String) {
        modeGuard.keep(uuid)
        pendingModeConfirm = modeGuard.pendingNames
        message = L("Tryb zachowany")
    }

    func revertMode(_ row: DisplayRow) {
        modeDone(revertText(row.name, note: "", Result { try modeGuard.revert(row.uuid) }))
    }

    /// Automatyczne cofnięcie (wołane przez `ModeConfirmGuard` z licznika na głównej kolejce).
    private func autoReverted(name: String, result: Result<ModeChange, Error>) {
        var text = revertText(name, note: L(" (brak potwierdzenia)"), result)
        if case .failure = result { text += L(" - ponowię cofnięcie za \(str(Int(modeGuard.retryInterval))) s") }
        modeDone(text)
    }

    private func revertText(_ name: String, note: String, _ r: Result<ModeChange, Error>) -> String {
        switch r {
        case .success(let c): return L("\(str(name)): wrócono do \(str(c.requested.label))\(str(note))")
        case .failure(let e): return "\(e)"
        }
    }

    private func modeDone(_ text: String) {
        pendingModeConfirm = modeGuard.pendingNames
        message = text; modesDirty = true; refresh()
    }

    /// Okno Informacje: odczyt EDID i DDC trwa, więc w tle.
    func loadDetails() {
        guard !detailsLoading else { return }
        detailsLoading = true
        let asked = languageChanges
        let svc = MonitorInfoService(api: displayAPI, modes: modeAPI, probe: SystemDisplayProbe(), ddc: SystemDDCProvider(), config: config)
        ioQueue.async { [weak self] in
            let d = svc.all()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.detailsLoading = false
                if self.languageChanges == asked { self.details = d } else { self.loadDetails() }   // język zmieniony w trakcie odczytu
            } }
        }
    }

    private func powerActions() -> PowerActions {
        PowerActions(control: control, layout: layoutGuard, api: displayAPI, config: config)
    }

    private func willSleep() {
        let stable = Date().timeIntervalSince(lastReconfig)
        let p = powerActions()
        ioQueue.async { p.willSleep(stableFor: stable) }
    }

    /// Wybudzenie: po 3 s (monitory budzą się powoli) ponowienie DDC, gamma i układ; nieudane monitory raz jeszcze po 8 s.
    /// W tym czasie odczyt DDC "z monitora" nie nadpisuje zapamiętanej jasności (inaczej ponowienie nic by nie dało).
    private func didWake() {
        wakeGuardUntil = Date().addingTimeInterval(config.reapplyOnWake ? 15 : 0)
        wakeWork?.cancel()
        func attempt(_ only: Set<String>?, retry: Bool) -> DispatchWorkItem {
            DispatchWorkItem { [weak self] in
                guard let self else { return }
                let p = self.powerActions(), c = self.control
                self.ioQueue.async {
                    let r = p.didWake(only: only)
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        self.levels = c.snapshot()
                        if r.layoutMoved > 0 { self.message = L("Po wybudzeniu przywrócono układ monitorów (\(str(r.layoutMoved)))") }
                        if !r.failed.isEmpty {
                            if retry {
                                let w = attempt(Set(r.failed), retry: false)
                                self.wakeWork = w
                                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { w.perform() } }
                            } else { self.message = L("Po wybudzeniu nie udało się ponowić DDC: \(str(r.notes.joined(separator: "; ")))") }
                        }
                        self.refresh()
                    } }
                }
            }
        }
        let w = attempt(nil, retry: true)
        wakeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { w.perform() } }
    }

    // MARK: B3 jasność, głośność, niebieski, klawisze

    /// Gamma wraca po rekonfiguracji ekranów i po wybudzeniu (macOS ją zeruje); DDC trzeba dopasować od nowa.
    func scheduleGamma(after delay: TimeInterval, readHardware: Bool) {
        gammaWork?.cancel()
        let c = control
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Okno po wybudzeniu: zapamiętane poziomy mają pierwszeństwo przed tym, co monitor zgłasza po resecie.
            let skipLevels = readHardware && Date() < self.wakeGuardUntil
            self.ioQueue.async {
                let uuids = c.activeUUIDs()
                c.invalidateDDC()
                c.reapplyGamma()
                var capable: Set<String> = []
                if readHardware && !skipLevels { for u in uuids { if c.refreshFromHardware(u) { capable.insert(u) } } }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if readHardware && !skipLevels { self.volumeCapable = capable }
                    self.levels = c.snapshot()
                } }
            }
        }
        gammaWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { w.perform() } }
    }

    private func applyKeyTap() {
        if config.mediaKeys { keyTap?.start() } else { keyTap?.stop() }
        keysActive = keyTap?.isRunning ?? false
    }

    func setBrightness(_ uuid: String, _ v: Double) {
        levels[uuid, default: DisplayLevels()].brightness = v
        pendingBrightness[uuid] = v; scheduleFlush()
    }
    func setVolume(_ uuid: String, _ v: Double) {
        levels[uuid, default: DisplayLevels()].volume = v
        pendingVolume[uuid] = v; scheduleFlush()
    }
    func setBlue(_ uuid: String, _ v: Double) {
        levels[uuid, default: DisplayLevels()].blue = v
        pendingBlue[uuid] = v; scheduleFlush()
    }

    /// Suwak wysyła dużo wartości pośrednich: łączymy je w paczki co 60 ms (liczy się ostatnia).
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    }

    private func flush() {
        flushScheduled = false
        let b = pendingBrightness, v = pendingVolume, bl = pendingBlue
        pendingBrightness = [:]; pendingVolume = [:]; pendingBlue = [:]
        let c = control
        ioQueue.async { [weak self] in
            var notes: [String] = []
            for (u, x) in b { do { if let n = try c.setBrightness(u, level: x).note { notes.append(n) } } catch { notes.append("\(error)") } }
            for (u, x) in v { do { if let n = try c.setVolume(u, level: x).note { notes.append(n) } } catch { notes.append("\(error)") } }
            for (u, x) in bl { do { try c.setBlue(u, fraction: x) } catch { notes.append("\(error)") } }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                if !notes.isEmpty { self.message = notes.joined(separator: "; ") }
                if self.pendingBrightness.isEmpty && self.pendingVolume.isEmpty && self.pendingBlue.isEmpty { self.levels = c.snapshot() }
            } }
        }
    }

    func setSyncBrightness(_ on: Bool) {
        var c = config; c.syncBrightness = on
        apply(c)
    }

    func setMediaKeys(_ on: Bool) {
        var c = config; c.mediaKeys = on
        apply(c)
    }

    /// Wywoływane z tapu na wątku głównym: tylko routing, praca DDC idzie na kolejkę. true = klawisz zjedzony.
    private func handleMediaKey(_ ev: MediaKeyEvent, at loc: CGPoint, flags: CGEventFlags) -> Bool {
        let displays = displayAPI.activeDisplays()
        guard case .handle(let uuid) = MediaKeyRouter.route(ev.key, at: loc, displays: displays, enabled: config.mediaKeys) else { return false }
        let isVolume = ev.key == .volumeUp || ev.key == .volumeDown || ev.key == .mute
        if isVolume && !volumeCapable.contains(uuid) { return false }   // monitor bez (jeszcze sprawdzonej) głośności DDC: zostaje system
        guard ev.isDown else { return true }
        let fine = flags.contains(.maskShift) && flags.contains(.maskAlternate)
        let c = control
        let id = displays.first { $0.uuid == uuid }?.id
        ioQueue.async { [weak self] in
            do {
                let r = try c.handle(ev.key, uuid: uuid, fine: fine)
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    self.osd.show(r.osd, screenID: id)
                    if let n = r.note { self.message = n }
                    if self.pendingBrightness.isEmpty && self.pendingVolume.isEmpty { self.levels = c.snapshot() }
                } }
            } catch {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.message = "\(error)" } }
            }
        }
        return true
    }

    /// Co 5 s: odświeża listę, a gdy zestaw ekranów jest stabilny od >= 10 s, zapamiętuje układ.
    private func tick() {
        refresh()
        let key = rows.filter { $0.active && !$0.asleep }.map(\.uuid).sorted()
        if config.protectLayout, key == lastKey, Date().timeIntervalSince(lastReconfig) > 10 {
            let g = layoutGuard
            DispatchQueue.global().async { g.remember() }
        }
        lastKey = key
    }

    /// Operacje DDC/CG trwają do kilkunastu sekund (powrót ekranu ~6 s), więc poza wątkiem UI.
    func perform(_ title: String, _ work: @escaping @Sendable () throws -> Void) {
        message = "\(title)..."
        let m = manager
        busyOps += 1
        DispatchQueue.global().async { [weak self] in
            var result = ""
            do { try work() } catch { result = "\(error)" }
            let notice = m.lastNotice
            DispatchQueue.main.async {
                self?.busyOps -= 1
                self?.lastOwnOp = Date()
                self?.message = result.isEmpty ? (notice ?? "") : result
                self?.refresh()
            }
        }
    }

    func setEnabled(_ row: DisplayRow, _ on: Bool) {
        let m = manager
        let ref = row.uuid
        perform(on ? L("Podłączam \(str(row.name))") : L("Odłączam \(str(row.name))")) {
            if on { try m.on(ref) } else { try m.off(ref) }
        }
    }

    func run(preset: String) {
        guard let p = config.preset(named: preset) else { message = L("nieznana akcja: \(str(preset))"); return }
        run(p)
    }

    func run(_ p: Preset) {
        if let why = config.unavailableReason(p) { message = why; return }
        let r = runner
        perform(config.title(p, rows: rows)) { try r.run(p) }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { message = "\(error)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestAccessibility() {
        AXWindowAPI.requestTrust()   // dopisuje dismena do listy
        // Od razu właściwy ekran, bo od macOS 27 "Dostępność" to inna lista, na której dismena nie ma.
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
        axTrusted = AXIsProcessTrusted()
    }

    // MARK: blokada uśpienia

    private func applySleep() {
        sleepBlocked = sleepBlocker.set(config.preventSleep) ? config.preventSleep : false
        if config.preventSleep && !sleepBlocked { message = L("Nie udało się włączyć blokady uśpienia") }
    }

    func setLanguage(_ code: String?) {
        AppLanguage.choose(code)
        message = ""   // gotowe teksty w poprzednim języku
        Updater.shared.languageChanged()
        language = code; languageChanges += 1
        if !details.isEmpty { details = []; loadDetails() }
        WhatsNew.reload()
        modesDirty = true; refresh()   // tytuły grup trybów ekranu
    }

    func setPreventSleep(_ on: Bool) {
        var c = config; c.preventSleep = on
        apply(c)
    }

    // MARK: układanie okien na monitorze

    /// Klucz układu dla biurka widocznego teraz na monitorze; nil = pełny ekran albo nieznane biurko.
    func tileKey(_ uuid: String) -> String? {
        let u = uuid.uppercased()
        return (spaces[u] ?? spaces["MAIN"]).map { "\(u)/\($0)" }
    }

    func tileSetting(_ row: DisplayRow) -> TileSetting? { tileKey(row.uuid).flatMap { config.tiling[$0] } }

    /// Zapamiętuje układ biurka i od razu układa na nim okna.
    func arrange(_ row: DisplayRow, layout: TileLayout) {
        refreshSpaces()
        guard let key = tileKey(row.uuid) else { return }
        var c = config
        c.tiling[key, default: TileSetting()].layout = layout
        guard c == config || apply(c, quiet: true) == nil else { return }
        tile(row.uuid) { [weak self] t, on, frame, area in
            let r = t.arrange(visible: on, display: frame, area: area, layout: layout)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                guard let r else { self.message = L("Okien nie ułożono: dismena nie ma zgody (Prywatność i ochrona > \(str(axPermissionName())))"); return }
                self.message = r.failed > 0 ? L("Okna: ułożono \(str(r.moved)), nie udało się \(str(r.failed))") : L("Okna: ułożono \(str(r.moved))")
            } }
        }
    }

    func setAutoTile(_ row: DisplayRow, _ on: Bool) {
        refreshSpaces()
        guard let key = tileKey(row.uuid) else { return }
        var c = config
        c.tiling[key, default: TileSetting()].auto = on
        guard apply(c, quiet: true) == nil, on, let s = config.tiling[key] else { return }
        arrange(row, layout: s.layout)   // od razu, a nie dopiero przy następnej zmianie okien
    }

    private func refreshSpaces() {
        let s = TileScreen.currentSpaces()
        if s != spaces { spaces = s }
    }

    private func startTiling() {
        applyTiling()
        // Rectangle włączony albo zamknięty: oddajemy mu skróty okien albo bierzemy je z powrotem.
        // Lista programów, a nie powiadomienia o starcie i końcu: te pomijają programy z samego paska menu, jak Rectangle.
        snapperWatch = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.otherSnapperRuns != self.keysYielded else { return }
                self.registerHotKeys()
            } }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSpaces() }
        }
        // Przeciąganie okien z układu: tylko nasłuch myszy, bez przechwytywania.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .flagsChanged]) { [weak self] e in
            // Miejsce z samego zdarzenia: zanim je obsłużymy, mysz bywa już dalej niż pas przy krawędzi.
            let type = e.type, at = e.cgEvent?.location
            MainActor.assumeIsolated {
                if type == .flagsChanged {   // ⌥ wciśnięte przy nieruchomej myszy
                    if let self, self.resizing != nil, let s = self.dragStart { self.resizeStep(s) }
                    return
                }
                type == .leftMouseDragged ? self?.dragged() : self?.mouse(down: type == .leftMouseDown, at: at)
            }
        }
    }

    private func applyTiling() {
        tileTimer?.invalidate(); tileTimer = nil
        guard config.tiling.values.contains(where: \.auto) else { return }
        // Spis okien kosztuje ok. 0,2 ms, więc zmianę widać po najwyżej 0,1 s; programy pytamy dopiero po zmianie i raz na sekundę.
        tileTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tickCount += 1
                let now = Set(TileScreen.windows().map(\.id))
                if now != self.seenWindows { self.seenWindows = now; self.hotTicks = 10 }
                if self.hotTicks > 0 { self.hotTicks -= 1 } else if self.tickCount % 10 != 0 { return }
                self.autoTile()
            }
        }
    }

    private func autoTile() {
        guard !tileBusy, busyOps == 0, resizing == nil else { return }
        refreshSpaces()
        let mouse = NSEvent.pressedMouseButtons != 0
        for d in displayAPI.activeDisplays() {
            guard let s = tileKey(d.uuid).flatMap({ config.tiling[$0] }), s.auto else { continue }
            tile(d.uuid) { t, on, frame, area in
                let same = t.unchanged   // `tile` ustawia ją od nowa przy każdym wywołaniu
                t.unchanged = { same() && !CGEventSource.buttonState(.combinedSessionState, button: .left) }
                t.tick(visible: on, display: frame, area: area, layout: s.layout, mouseDown: mouse)
            }
        }
        tileBusy = true
        tileQueue.async { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.tileBusy = false } } }
    }

    /// Odłączonego monitora nie ma na liście aktywnych, więc wtedy nic się nie dzieje.
    private func tile(_ uuid: String, _ work: @escaping (WindowTiler, [UInt32], CGRect, CGRect) -> Void) {
        guard let key = tileKey(uuid), let d = displayAPI.activeDisplays().first(where: { $0.uuid.uppercased() == uuid.uppercased() }),
              let area = TileScreen.area(displayID: d.id) else { return }
        let frame = CGRect(x: d.x, y: d.y, width: d.width, height: d.height)
        let t = tilers[key] ?? WindowTiler(api: AXWindowAPI())
        tilers[key] = t
        let id = d.id, space = spaces, gap = CGFloat(config.windowGap)
        tileQueue.async {
            t.gap = gap
            t.unchanged = { CGDisplayIsActive(id) != 0 && CGDisplayBounds(id) == frame && TileScreen.currentSpaces() == space }
            // Zanim przyszła kolej, monitor mógł zniknąć albo zmienić tryb, a biurko się przełączyć.
            guard t.unchanged() else { return }
            let all = TileScreen.windows()
            // Pytamy tylko programy z oknami na tym monitorze: reszta tylko wydłużałaby odpowiedź.
            (t.api as? AXWindowAPI)?.only = Set(all.filter { $0.frame.intersects(frame) }.map(\.pid))
            work(t, TileScreen.onCurrentSpace(all.filter { frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map(\.id)), frame, area)
        }
    }

    /// Puszczenie okna przeciągniętego po ułożeniu: zamiana miejsc z oknem na polu pod kursorem.
    private func mouse(down: Bool, at: CGPoint?) {
        let target = zone
        zone = nil
        if target != nil { preview.hide() }
        guard let p = at ?? CGEvent(source: nil)?.location else { dragStart = nil; endResize(); return }
        if down {
            gripCount += 1
            // `cursor` z tej samej chwili co ramki: przenoszone okno idzie za myszą, więc leży pod nim, a nie pod miejscem kliknięcia.
            let cursor = CGEvent(source: nil)?.location ?? p
            dragStart = (p, cursor, TileScreen.windows(), gripCount)
            endResize()   // poprzednie przeciągnięcie czeka jeszcze na koniec: kończymy je, zanim ruszy nowe
            return
        }
        guard let start = dragStart else { return }
        dragStart = nil
        guard busyOps == 0 else { dropResize(start); return }
        let active = resizing?.grip == start.grip
        // Samo kliknięcie to nie ciągnięcie, nawet gdy program po nim zmieni rozmiar okna.
        if active, NSEvent.modifierFlags.contains(.option) { endResize(cancel: true) }
        else if active || hypot(p.x - start.point.x, p.y - start.point.y) > 3 && !edgeWindows(start).isEmpty && !NSEvent.modifierFlags.contains(.option) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in MainActor.assumeIsolated { self?.finishResize(start) } }
        }
        // Z ⌥ okno zostaje tam, gdzie je puszczono: jedyny sposób, żeby wyjąć je z układu bez zamykania programu.
        guard !NSEvent.modifierFlags.contains(.option) else { return }
        // Chwyt przy krawędzi to zmiana rozmiaru, a nie przenoszenie; krótki ruch to kliknięcie.
        guard !active, hypot(p.x - start.point.x, p.y - start.point.y) > 30,
              let w = start.windows.first(where: { $0.frame.contains(start.cursor) }), w.frame.insetBy(dx: 6, dy: 6).contains(start.cursor)
        else { return }
        let screens = snapScreens()
        // Chwila dla programu (i Rectangle) na własne ustawienie okna po puszczeniu.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in MainActor.assumeIsolated {
            guard let self, let now = TileScreen.windows().first(where: { $0.id == w.id }),
                  now.frame.origin != w.frame.origin, EdgeDrag.edges(from: w.frame, to: now.frame) == nil || now.frame.size == w.frame.size else { return }
            if let target, self.canSnapByDrag(target.screen) {
                self.snap(target.action, pid: w.pid, id: w.id, on: target.screen, original: w.frame, screens: screens)
                return
            }
            self.refreshSpaces()
            defer {
                if self.config.snapDrag, now.frame.size == w.frame.size, !self.otherSnapperRuns {
                    let s = self.snapper, api = self.snapAPI
                    self.tileQueue.async {
                        // Okno z układu wróciło na pole siatki, więc nie stoi już tam, gdzie je puszczono: zostaje.
                        guard api.isTrusted, let cur = api.window(pid: w.pid, id: w.id), cur.frame.origin == now.frame.origin else { return }
                        s.release(cur, from: w.frame, at: p, screens: screens)
                    }
                }
            }
            guard let d = self.displayAPI.activeDisplays().first(where: { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).contains(p) }),
                  let key = self.tileKey(d.uuid), self.tilers[key] != nil, let s = self.config.tiling[key] else { return }
            // Środek przeciągniętego okna może leżeć poza monitorem, więc jego widoczność sprawdzamy osobno.
            self.tile(d.uuid) { t, on, frame, area in t.drop(w.id, at: p, visible: on + TileScreen.windows().map(\.id).filter { $0 == w.id }, display: frame, area: area, layout: s.layout) }
        } }
    }

    // MARK: przeciąganie krawędzi

    /// Okna, których krawędź mogła zostać chwycona: pas przy krawędzi sięga trochę na zewnątrz i do środka.
    private func edgeWindows(_ s: DragStart) -> [(id: UInt32, frame: CGRect, pid: pid_t)] {
        s.windows.filter { $0.frame.insetBy(dx: -8, dy: -8).contains(s.point) && !$0.frame.insetBy(dx: 20, dy: 20).contains(s.point) }
    }

    /// Zaczyna, gdy któreś z tych okien naprawdę zmieniło rozmiar. Sąsiedzi: okna z układu i ustawione skrótem albo przyciągnięciem.
    private func beginResize(_ s: DragStart) -> Bool {
        if let r = resizing { return r.grip == s.grip && !r.ending }
        guard s.grip > endedGrip else { return false }
        let near = edgeWindows(s)
        guard busyOps == 0, !near.isEmpty else { return false }
        let now = TileScreen.windows()
        guard let w = near.first(where: { a in
            now.contains { $0.id == a.id && EdgeDrag.edges(from: a.frame, to: $0.frame).map { EdgeDrag.grabbed(a.frame, at: s.point, $0) } == true }
        }),
              let d = displayAPI.activeDisplays().first(where: { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) })
        else { return false }
        refreshSpaces()
        let box = ResizeBox(), snapper = snapper, gap = CGFloat(config.windowGap)
        // Ramki sprzed chwycenia: okno pod myszą już się zmieniło.
        let frames = Dictionary(s.windows.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        resizing = (w.id, d.uuid, box, s.grip, false)
        tile(d.uuid) { t, on, frame, area in
            let api = AXWindowAPI()
            api.only = Set(s.windows.filter { $0.frame.intersects(frame) }.map(\.pid))
            let tiled = t.placed(area: area, actual: frames)
            let placed = snapper.placed(frames, gap: gap).filter { frame.contains(CGPoint(x: $0.value.midX, y: $0.value.midY)) }.merging(tiled) { _, t in t }
            box.tiler = Set(tiled.keys); box.frame = frame; box.area = area
            box.resizer = EdgeResizer(api: api, id: w.id, start: w.frame, placed: placed, visible: on, gap: gap, area: area)
        }
        return true
    }

    /// Sąsiedzi idą za krawędzią na bieżąco; następny krok dopiero, gdy poprzedni się skończył.
    private func resizeStep(_ s: DragStart) {
        if resizeBusy { resizeAgain = true; return }
        guard !NSEvent.modifierFlags.contains(.option) else {
            if resizing?.grip == s.grip { endResize(cancel: true, released: false) }
            return
        }
        guard busyOps == 0, beginResize(s), let r = resizing else { return }
        resizeBusy = true; resizeAgain = false
        tile(r.display) { _, _, frame, area in
            guard let z = r.box.resizer, frame == r.box.frame, area == r.box.area,
                  let now = Self.allow(z, frame, released: false).first(where: { $0.id == r.id }) else { return }
            z.update(now.frame)
        }
        tileQueue.async { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.resizeBusy = false
                // Ruch myszy w czasie kroku: jeszcze raz, inaczej sąsiad stanąłby kilka punktów za krawędzią.
                if self.resizeAgain, self.resizing?.box === r.box { self.resizeStep(s) }
            } }
        }
    }

    private func finishResize(_ s: DragStart) {
        if busyOps > 0 { dropResize(s) } else if beginResize(s) { endResize() }
    }

    /// Monitor właśnie się przełącza: ramki sprzed zmiany są nieważne, więc porzucamy przeciągnięcie bez ruszania okien.
    private func dropResize(_ s: DragStart) {
        if let r = resizing, r.grip == s.grip, !r.ending { endedGrip = s.grip; resizing = nil }
    }

    /// Ruszamy tylko okna, które nadal są na tym monitorze, a po puszczeniu myszy nie to, które użytkownik już znowu chwycił.
    private nonisolated static func allow(_ z: EdgeResizer, _ display: CGRect, released: Bool) -> [(id: UInt32, frame: CGRect, pid: pid_t)] {
        z.allowed = { [unowned z] in
            let held = released && CGEventSource.buttonState(.combinedSessionState, button: .left) ? CGEvent(source: nil)?.location : nil
            return Set(TileScreen.windows().filter { w in
                (display.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) || z.holds(w.id, w.frame))
                    && held.map { !w.frame.insetBy(dx: -8, dy: -8).contains($0) } ?? true
            }.map(\.id))
        }
        return TileScreen.windows()
    }

    /// `released` = mysz już puszczona; false = ⌥ w trakcie ciągnięcia.
    private func endResize(cancel: Bool = false, released: Bool = true) {
        guard let r = resizing, !r.ending else { return }
        resizing?.ending = true
        endedGrip = r.grip
        let snapper = snapper
        tile(r.display) { t, _, frame, area in
            guard let z = r.box.resizer, frame == r.box.frame, area == r.box.area,
                  let now = Self.allow(z, frame, released: released).first(where: { $0.id == r.id }) else { return }
            if cancel { z.cancel(); return }
            guard let f = z.end(now.frame) else { return }
            t.adopt(f.filter { r.box.tiler.contains($0.key) }, stood: z.stood); snapper.adopt(f, stood: z.stood)
        }
        tileQueue.async { [weak self] in
            let stood = r.box.resizer?.stood ?? [:]
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.resizing = nil
                // Nowe chwycenie zaczyna się od ramek po tym, jak poprzednie się skończyło.
                if var d = self.dragStart {
                    d.windows = d.windows.map { ($0.id, stood[$0.id] ?? $0.frame, $0.pid) }
                    self.dragStart = d
                }
            } }
        }
    }

    // MARK: ruchy pojedynczym oknem

    /// Te programy robią to samo, często na tych samych skrótach: gdy działają, dismena nie rusza okna drugi raz.
    /// Kolejno: Rectangle, Rectangle Pro, Magnet, BetterSnapTool, Moom.
    private static let otherSnappers = ["com.knollsoft.Rectangle", "com.knollsoft.Hookshot", "com.crowdcafe.windowmagnet", "com.hegenberg.BetterSnapTool", "com.manytricks.Moom"]
    private var otherSnapperRuns: Bool {
        Self.otherSnappers.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    /// Na biurku z automatem przeciąganie zamienia okna, więc tam nie przyciągamy.
    private func canSnapByDrag(_ uuid: String) -> Bool {
        refreshSpaces()
        return config.snapDrag && !otherSnapperRuns && AXIsProcessTrusted() && tileKey(uuid).flatMap({ config.tiling[$0] })?.auto != true
    }

    private func snapScreens() -> [SnapScreen] {
        displayAPI.activeDisplays().compactMap { d in
            TileScreen.area(displayID: d.id).map {
                SnapScreen(uuid: d.uuid, frame: CGRect(x: d.x, y: d.y, width: d.width, height: d.height), area: $0)
            }
        }.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
    }

    /// Ruch oknem, w którym użytkownik pracuje. Przycisk w panelu nie zmienia celu: panel to nie jest to okno.
    func snap(_ action: SnapAction) {
        let own = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let pid = front != own ? front : TileScreen.windows().first(where: { $0.pid != own })?.pid else { return }
        snap(action, pid: pid)
    }

    private func snap(_ action: SnapAction, pid: pid_t, id: UInt32? = nil, on: String? = nil, original: CGRect? = nil, screens: [SnapScreen]? = nil) {
        axTrusted = AXIsProcessTrusted()
        guard axTrusted else { message = L("Okna nie ustawiono: dismena nie ma zgody (Prywatność i ochrona > \(str(axPermissionName())))"); NSSound.beep(); return }
        // Okno wybieramy teraz, a nie gdy przyjdzie kolej: do tego czasu fokus może być już gdzie indziej.
        guard let id = id ?? AXWindowAPI.focusedID(pid: pid) else { return }
        let s = snapper, api = snapAPI, screens = screens ?? snapScreens(), gap = CGFloat(config.windowGap)
        let at = on.map { u in screens.firstIndex { $0.uuid == u } }
        if case .some(.none) = at { return }   // monitor zniknął w trakcie przeciągania
        tileQueue.async {
            guard let w = api.window(pid: pid, id: id) else { return }
            var result: String?
            do { try s.perform(action, w, screens: screens, on: at ?? nil, original: original, gap: gap) { api.window(pid: pid, id: id) } }
            catch { result = "\(error)" }
            guard let result else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.message = result } }
        }
    }

    /// Okno ciągnięte przy krawędzi ekranu: podgląd miejsca, w którym stanie.
    private func dragged() {
        if let start = dragStart { resizeStep(start) }
        guard resizing == nil, config.snapDrag, busyOps == 0, let start = dragStart, let p = CGEvent(source: nil)?.location else { return }
        let screens = snapScreens()
        var new: (action: SnapAction, screen: String)?
        if let i = screens.firstIndex(where: { $0.frame.contains(p) }), !NSEvent.modifierFlags.contains(.option),
           let a = SnapZone.action(at: p, in: screens[i].frame, previous: zone?.screen == screens[i].uuid ? zone?.action : nil) { new = (a, screens[i].uuid) }
        if new?.action == zone?.action, new?.screen == zone?.screen { return }
        if let n = new, !canSnapByDrag(n.screen) { new = nil }
        if new != nil, zone == nil {
            // Dopiero przy krawędzi sprawdzamy, czy to przenoszenie okna, a nie zaznaczanie tekstu albo zmiana rozmiaru.
            guard let w = start.windows.first(where: { $0.frame.contains(start.cursor) }),
                  let now = TileScreen.windows().first(where: { $0.id == w.id }),
                  now.frame.origin != w.frame.origin, now.frame.size == w.frame.size else { return }
        }
        zone = new
        if let n = new, let s = screens.first(where: { $0.uuid == n.screen }), let f = n.action.frame(in: s.area, gap: CGFloat(config.windowGap)) { preview.show(f) } else { preview.hide() }
    }

    // MARK: zapis ustawień

    /// Waliduje, zapisuje config.json i stosuje zmiany od razu (skróty, blokada uśpienia, okna).
    @discardableResult
    func apply(_ new: DismenaConfig, quiet: Bool = false) -> String? {
        var new = new
        do {
            // Plik zmieniony ręcznie albo przez CLI w trakcie pracy programu: bierzemy z niego pola, których nie zmieniamy.
            let url = DismenaConfig.defaultURL
            if FileManager.default.fileExists(atPath: url.path) {
                if let disk = try? DismenaConfig.load() {
                    new = try DismenaConfig.merge(draft: new, base: config, current: disk)
                } else {   // uszkodzony (np. w połowie ręcznej edycji): kopia, a bez kopii nie zapisujemy
                    try FileManager.default.copyItem(at: url, to: url.appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970 * 1000))"))
                }
            }
            try new.validate()
            try new.save()
        } catch { message = "\(error)"; return "\(error)" }
        config = new
        let api = CGDisplayAPI()
        manager = DisplayManager(api: api, store: store, config: new,
                                 windows: new.restoreWindows ? WindowLayoutService(api: AXWindowAPI()) : nil)
        runner = PresetRunner(manager: manager, ddc: SystemDDCProvider())
        runner.onInputSet = { [control] uuid, code in control.rememberInput(uuid, code: code) }
        layoutGuard = LayoutGuard(api: api, store: store)
        control.syncBrightness = new.syncBrightness
        control.names = new.names
        registerHotKeys()
        applySleep()
        applyTiling()
        refresh()
        if quiet { return nil }
        if !(new.preventSleep && !sleepBlocked) { message = L("Zapisano ustawienia") }
        return nil
    }

    // MARK: ochrona układu po podłączeniu

    private func registerReconfigurationCallback() {
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, user in
            guard !flags.contains(.beginConfigurationFlag), let user else { return }
            let model = Unmanaged<AppModel>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                model.modesDirty = true
                model.scheduleGamma(after: 1.5, readHardware: true)
                if flags.contains(.addFlag) || flags.contains(.enabledFlag) { model.displayWasAdded() }
            } }
        }, ptr)
    }

    /// Po podłączeniu ekranu: chwila na uspokojenie macOS, potem przywrócenie zapamiętanego układu.
    private func displayWasAdded() {
        lastReconfig = Date()
        guard config.protectLayout else { return }
        protectWork?.cancel()
        let g = layoutGuard
        let work = DispatchWorkItem { [weak self] in
            // Na głównym wątku sprawdzamy, czy to nie skutek własnej operacji (trwa albo skończyła się przed chwilą).
            guard let self, self.busyOps == 0, Date().timeIntervalSince(self.lastOwnOp) > 5 else { return }
            DispatchQueue.global().async {
                let moved = (try? g.protect()) ?? 0
                if moved > 0 {
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        self.message = L("Przywrócono układ monitorów (\(str(moved)))"); self.refresh()
                    } }
                }
            }
        }
        protectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // MARK: skróty globalne (Carbon RegisterEventHotKey, bez zgody Dostępność)

    private func installHotKeyHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if let userData {
                let model = Unmanaged<AppModel>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { MainActor.assumeIsolated { model.fire(hotKeyID: hk.id) } }
            }
            return noErr
        }, 1, &spec, selfPtr, nil)
    }

    private func registerHotKeys() {
        for r in hotKeyRefs { if let r { UnregisterEventHotKey(r) } }
        hotKeyRefs = []; hotKeyPresets = [:]
        guard !recordingKeys else { return }
        for (i, h) in config.hotkeys.enumerated() {
            guard let code = KeyCodes.keyCode(h.key), let mods = KeyCodes.carbonModifiers(h.modifiers) else {
                message = L("skrót \(str(h.preset)): zły klawisz albo modyfikator"); continue
            }
            let id = UInt32(i + 1)
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(code, mods, EventHotKeyID(signature: OSType(0x44534D4E), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
            if st == noErr { hotKeyRefs.append(ref); hotKeyPresets[id] = h.preset }
            else { message = L("skrót \(str(h.symbols)): RegisterEventHotKey=\(str(st))") }
        }
        keysYielded = otherSnapperRuns
        // Bez zgody ruch się nie uda, a zajęty skrót nie dotarłby do programu na wierzchu.
        guard config.snapKeysOn, !keysYielded, AXIsProcessTrusted() else { return }
        let taken = config.hotkeys.compactMap { h in KeyCodes.keyCode(h.key).map { ($0, KeyCodes.carbonModifiers(h.modifiers)) } }
        for (i, a) in SnapAction.allCases.enumerated() {
            guard let k = config.snapKey(a), let mods = KeyCodes.carbonModifiers(k.modifiers), !taken.contains(where: { $0 == (k.code, mods) }) else { continue }
            var ref: EventHotKeyRef?
            let st = RegisterEventHotKey(k.code, mods, EventHotKeyID(signature: OSType(0x44534D4E), id: Self.snapKeyBase + UInt32(i)),
                                         GetApplicationEventTarget(), 0, &ref)
            if st == noErr { hotKeyRefs.append(ref) } else { message = L("skrót \(str(k.symbols)): RegisterEventHotKey=\(str(st))") }
        }
    }

    private static let snapKeyBase: UInt32 = 1000

    /// Na czas nagrywania skrótu globalne skróty milkną, inaczej naciśnięty klawisz ruszyłby oknem. false = już trwa.
    func recordKeys(_ on: Bool) -> Bool {
        guard recordingKeys != on else { return false }
        recordingKeys = on
        registerHotKeys()
        return true
    }

    func fire(hotKeyID: UInt32) {
        // Skróty monitorów działają też bez zgody AX: to droga powrotu, gdy monitor jest odłączony albo na drugim komputerze.
        if let p = hotKeyPresets[hotKeyID] { run(preset: p) }
        else if hotKeyID >= Self.snapKeyBase { snap(SnapAction.allCases[Int(hotKeyID - Self.snapKeyBase)]) }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var updater = Updater.shared
    @State private var draft: DismenaConfig = .default
    /// Konfiguracja z chwili otwarcia szkicu: zapis bierze ze szkicu tylko pola zmienione względem niej, reszta
    /// (np. blokada uśpienia przełączona w panelu przy otwartych Ustawieniach) zostaje bieżąca.
    @State private var base: DismenaConfig = .default
    @State private var loaded = false
    @State private var error = ""

    private func save() {
        do {
            let merged = try DismenaConfig.merge(draft: draft, base: base, current: model.config)
            if let e = model.apply(merged) { error = e; return }
            error = ""; draft = model.config; base = model.config
        } catch { self.error = "\(error)" }
    }

    private static let inputChoices: [(Int, String)] = [(15, "DP1 (15)"), (16, "DP2 (16)"), (17, "HDMI1 (17)"), (18, "HDMI2 (18)"), (27, "USB-C (27)"), (3, "DVI (3)"), (1, "VGA (1)")]

    private func aliasBinding(_ uuid: String) -> Binding<String> {
        Binding(get: { draft.aliasName(forUUID: uuid) ?? "" },
                set: { new in
                    do { try draft.setAlias(new, forUUID: uuid); error = "" } catch { self.error = "\(error)" }
                })
    }

    private func nameBinding(_ uuid: String) -> Binding<String> {
        Binding(get: { draft.names[uuid.uppercased()] ?? "" },
                set: { new in
                    if new.trimmingCharacters(in: .whitespaces).isEmpty { draft.names[uuid.uppercased()] = nil }
                    else { draft.names[uuid.uppercased()] = new }
                })
    }

    private func inputBinding(_ uuid: String, _ key: WritableKeyPath<MonitorInputs, Int?>) -> Binding<Int?> {
        Binding(get: { draft.inputs(for: uuid)[keyPath: key] },
                set: { draft.monitorInputs[uuid.uppercased(), default: MonitorInputs()][keyPath: key] = $0 })
    }

    private var externals: [DisplayRow] { model.rows.filter { !$0.isBuiltin } }

    private func inputPicker(_ title: String, _ uuid: String, _ key: WritableKeyPath<MonitorInputs, Int?>) -> some View {
        Picker(title, selection: inputBinding(uuid, key)) {
            Text(L("nie ustawione")).tag(Int?.none)
            ForEach(choices(draft.inputs(for: uuid)[keyPath: key]), id: \.0) { Text($0.1).tag(Int?.some($0.0)) }
        }
    }

    /// Monitory bywają niestandardowe: kod spoza listy też musi być na liście.
    private func choices(_ current: Int?) -> [(Int, String)] {
        var c = Self.inputChoices
        if let cur = current, !c.contains(where: { $0.0 == cur }) { c.append((cur, L("kod \(str(cur))"))) }
        return c
    }

    /// Akcje do wyboru; skrót do monitora, którego teraz nie ma, zostaje na liście.
    private func hotkeyChoices(_ current: String) -> [Preset] {
        var c = draft.availablePresets(rows: model.rows)
        if !c.contains(where: { $0.name == current }), let p = draft.preset(named: current) { c.append(p) }
        return c
    }

    private func modBinding(_ i: Int, _ mod: String) -> Binding<Bool> {
        Binding(get: { draft.hotkeys[i].modifiers.contains(mod) },
                set: { on in
                    var m = draft.hotkeys[i].modifiers.filter { $0 != mod }
                    if on { m.append(mod) }
                    draft.hotkeys[i].modifiers = m
                })
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { model.language }, set: { model.setLanguage($0) })) {
                    Text(L("Jak w systemie")).tag(String?.none)
                    ForEach(AppLanguage.names, id: \.0) { Text(verbatim: $0.1).tag(String?.some($0.0)) }
                } label: { Label(L("Język"), systemImage: "globe") }
            }
            Section(L("Monitory i aliasy")) {
                ForEach(model.rows, id: \.uuid) { row in
                    TextField(row.systemName.isEmpty ? row.name : row.systemName, text: aliasBinding(row.uuid))
                        .help(L("Krótka nazwa używana w skrótach i poleceniu dismena (małe litery, bez spacji), np. biurko."))
                    TextField(L("Nazwa własna (w menu i OSD)"), text: nameBinding(row.uuid))
                        .help(L("Nazwa wyświetlana zamiast systemowej, np. Biurko lewy. Puste = nazwa systemowa."))
                }
            }
            ForEach(externals, id: \.uuid) { row in
                Section(L("Wejścia: \(str(draft.actionLabel(row)))")) {
                    HStack {
                        inputPicker(L("Ten Mac"), row.uuid, \.mac)
                        Button(L("Odczytaj")) {
                            model.readInput(row.uuid) { code, text in
                                if let code { draft.monitorInputs[row.uuid.uppercased(), default: MonitorInputs()].mac = code; error = "" }
                                else { error = L("\(str(row.name)): monitor nie podał wejścia, wybierz je z listy (\(str(text)))") }
                            }
                        }
                        .disabled(!row.active || row.asleep)
                    }
                    .help(L("Wybierz wejście albo kliknij Odczytaj, gdy monitor pokazuje tego Maca. Część monitorów nie odpowiada - wtedy wybierz z listy."))
                    if draft.inputs(for: row.uuid).mac == nil, let found = draft.monitorInputs[row.uuid.uppercased()]?.macDetected {
                        let shown = InputNames.standard(found) ?? L("kod \(str(found))")
                        HStack {
                            Text(L("Po podłączeniu monitor był na wejściu \(str(shown))")).foregroundStyle(.secondary)
                            Spacer()
                            Button(L("To jest ten Mac")) { draft.confirmMacInput(row.uuid); error = "" }
                        }
                        .help(L("Potwierdź tylko, jeśli monitor pokazywał wtedy tego Maca. Bez potwierdzenia dismena nie przełącza monitora na Maca."))
                    }
                    inputPicker(L("Drugi komputer"), row.uuid, \.pc)
                        .help(L("Wejście, do którego jest podłączony drugi komputer. Po wybraniu w panelu pojawią się akcje przełączania."))
                }
            }
            Section(L("Skróty globalne")) {
                ForEach(draft.hotkeys.indices, id: \.self) { i in
                    HStack {
                        Picker("", selection: Binding(get: { draft.hotkeys[i].preset }, set: { draft.hotkeys[i].preset = $0 })) {
                            ForEach(hotkeyChoices(draft.hotkeys[i].preset), id: \.name) { Text(draft.title($0, rows: model.rows)).tag($0.name) }
                        }
                        .labelsHidden()
                        ForEach([("⌃", "control"), ("⌥", "option"), ("⇧", "shift"), ("⌘", "command")], id: \.1) { sym, mod in
                            Toggle(sym, isOn: modBinding(i, mod)).toggleStyle(.button)
                        }
                        TextField(L("klawisz"), text: Binding(get: { draft.hotkeys[i].key }, set: { draft.hotkeys[i].key = String($0.prefix(1)) }), prompt: Text(L("klawisz")))
                            .labelsHidden()
                            .frame(width: 60)
                        Button(L("Usuń")) { draft.hotkeys.remove(at: i) }
                    }
                }
                Button(L("Dodaj skrót")) {
                    if let p = draft.availablePresets(rows: model.rows).first {
                        draft.hotkeys.append(HotkeyConfig(preset: p.name, key: "", modifiers: ["control", "option", "command"]))
                    }
                }
            }
            SnapSettings(model: model, draft: $draft)
            Section(L("Zachowanie")) {
                Toggle(L("Uruchamiaj przy logowaniu"), isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Toggle(L("Po podłączeniu docka lub monitora zastosuj zapamiętany układ"), isOn: $draft.protectLayout)
                    .help(L("Gdy macOS po podłączeniu (albo po wybudzeniu) ułoży ekrany inaczej niż ostatnio, dismena przywraca dawny układ. Układ jest zapamiętywany też przed uśpieniem."))
                Toggle(L("Po wybudzeniu ponów jasność i wejście Maca (DDC)"), isOn: $draft.reapplyOnWake)
                    .help(L("Monitory po uśpieniu bywają zresetowane. dismena ponawia ostatnią jasność i - tylko jeśli to wejście Maca - wejście. Wejścia drugiego komputera nigdy nie wymusza. Domyślnie wyłączone."))
                Toggle(L("Zapamiętuj i przywracaj okna przy odłączaniu monitora"), isOn: $draft.restoreWindows)
                    .help(L("Wymaga zgody w Ustawieniach systemowych: Prywatność i ochrona > \(str(axPermissionName()))."))
                if draft.restoreWindows && !model.axTrusted {
                    Button(L("Daj zgodę na okna i klawisze...")) { model.requestAccessibility() }
                }
                Toggle(L("Nie usypiaj komputera i ekranu"), isOn: $draft.preventSleep)
                    .help(L("Domyślnie wyłączone."))
            }
            Section(L("Aktualizacje")) {
                Toggle(L("Aktualizuj automatycznie"), isOn: $updater.auto)
                HStack {
                    Text(updater.status.isEmpty ? L("Wersja \(str(Updater.version))") : updater.status).foregroundStyle(.secondary)
                    Spacer()
                    if let l = updater.available {
                        Button(L("Zainstaluj \(str(l.version))")) { updater.install() }.disabled(updater.busy)
                    } else {
                        Button(L("Sprawdź teraz")) { updater.check(manual: true) }.disabled(updater.busy)
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button(L("Przywróć zapisane")) { draft = model.config; base = model.config; error = "" }
                Spacer()
                Button(L("Zapisz")) { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 560)
        .onAppear { if !loaded { draft = model.config; base = model.config; loaded = true } }
        .onChange(of: model.language) { error = "" }   // gotowy tekst w poprzednim języku
        .onChange(of: model.config.monitorInputs) { _, new in
            // Wejście odczytane w tle przy otwartym oknie: uzupełnij szkic, żeby "Zapisz" go nie skasował.
            for (u, i) in new where draft.inputs(for: u).mac == nil {
                draft.monitorInputs[u, default: MonitorInputs()].mac = i.mac
                draft.monitorInputs[u, default: MonitorInputs()].macDetected = i.macDetected
            }
        }
    }
}

struct InfoView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.details.isEmpty { Text(model.detailsLoading ? L("Odczytuję monitory...") : L("Brak monitorów")) }
                ForEach(model.details, id: \.uuid) { d in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(d.title).font(.headline)
                        ForEach(Array(d.lines.enumerated()), id: \.offset) { _, l in
                            HStack(alignment: .top) {
                                Text(l.label).foregroundStyle(.secondary).frame(width: 150, alignment: .trailing)
                                Text(l.value).textSelection(.enabled)
                            }
                        }
                    }
                }
                HStack {
                    Button(L("Odśwież")) { model.loadDetails() }.disabled(model.detailsLoading)
                    Text(L("Wejście DDC jest odczytywane z monitora na żywo.")).foregroundStyle(.secondary).font(.footnote)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 520, minHeight: 360)
        .onAppear { model.loadDetails() }
    }
}

@main
struct DismenaApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("dismena", systemImage: "display.2") {
            PanelView(model: model)
        }
        .menuBarExtraStyle(.window)

        Window(L("Ustawienia dismena"), id: "ustawienia") {
            SettingsView(model: model).navigationTitle(L("Ustawienia dismena"))   // tytuł sceny nie zmienia się po zmianie języka
        }
        .windowResizability(.contentSize)

        Window(L("Informacje o monitorach"), id: "informacje") {
            InfoView(model: model).navigationTitle(L("Informacje o monitorach"))
        }

        Window(L("O dismena"), id: "oprogramie") {
            AboutView().id(model.language).navigationTitle(L("O dismena"))
        }
        .windowResizability(.contentSize)
    }
}
