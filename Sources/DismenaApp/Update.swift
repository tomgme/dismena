import AppKit
import CryptoKit
import OSLog
import Security
import DismenaKit

// Aktualizacje bez zewnętrznych bibliotek (wzór: NetGlass): latest.json -> DMG -> sha256, podpis i notaryzacja ->
// podmiana w miejscu (stara wersja do Kosza) -> ponowne uruchomienie. Nic o użytkowniku nie jest wysyłane.

@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()
    static let feed = URL(string: "https://dismena.gmerek.at/download/latest.json")!
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

    @Published var available: Release.Latest?
    @Published var status = ""
    @Published var busy = false
    @Published var auto = UserDefaults.standard.object(forKey: "autoUpdate") as? Bool ?? true {
        didSet { UserDefaults.standard.set(auto, forKey: "autoUpdate") }
    }
    /// false = trwa odłączanie albo podłączanie monitora; wtedy programu nie restartujemy.
    var canRestart: () -> Bool = { true }
    private var timer: Timer?
    /// Nowa wersja jest już na dysku i czeka na ponowne uruchomienie.
    private var installed = false
    private let log = Logger(subsystem: "at.gmerek.dismena", category: "update")

    struct Fail: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    /// 10 s po starcie, potem co 12 h. Przy wyłączonych automatycznych aktualizacjach bez łączenia z siecią.
    func start() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { Updater.shared.scheduled() } }
        timer = Timer.scheduledTimer(withTimeInterval: 12 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.scheduled() }
        }
    }

    /// Gotowe teksty są w poprzednim języku; informacja o potrzebnym restarcie musi zostać.
    func languageChanged() { status = installed ? Self.restartNeeded : "" }
    private static var restartNeeded: String { L("Zaktualizowano. Uruchom program ponownie po zakończeniu przełączania monitora.") }

    private func scheduled() { if auto { check() } }

    func check(manual: Bool = false) {
        guard !busy else { return }
        busy = true; status = L("Sprawdzam...")
        Task {
            do {
                var rq = URLRequest(url: Self.feed)
                rq.cachePolicy = .reloadIgnoringLocalCacheData; rq.timeoutInterval = 20
                let (data, response) = try await URLSession.shared.data(for: rq)
                if let h = response as? HTTPURLResponse, h.statusCode != 200 { throw Fail("HTTP \(h.statusCode)") }
                let l = try Release.latest(data)
                if Release.newer(l.version, than: Self.version) {
                    available = l; status = L("Dostępna wersja \(str(l.version))")
                } else {
                    available = nil; status = L("Masz najnowszą wersję (\(str(Self.version)))")
                }
                log.info("kanał: \(l.version, privacy: .public), program: \(Self.version, privacy: .public)")
            } catch {
                status = L("Nie udało się sprawdzić aktualizacji: \(str(error.localizedDescription))")
                log.error("sprawdzenie nieudane: \(error.localizedDescription, privacy: .public)")
            }
            busy = false
            if available != nil && auto && !manual { install() }
        }
    }

    func install() {
        guard let l = available, !busy else { return }
        guard canRestart() else { return }   // następna próba przy kolejnym sprawdzeniu
        busy = true; status = L("Pobieram \(str(l.version))...")
        Task {
            do { try await apply(l) } catch {
                status = L("Aktualizacja przerwana: \(str(error.localizedDescription))")
                log.error("aktualizacja przerwana: \(error.localizedDescription, privacy: .public)")
            }
            busy = false
        }
    }

    /// Tylko dismena podpisana Developer ID Gmerek IT i notaryzowana przez Apple.
    nonisolated static func trusted(_ app: URL) -> Bool {
        var code: SecStaticCode?, req: SecRequirement?
        let r = #"identifier "at.gmerek.dismena" and anchor apple generic and certificate leaf[subject.OU] = "T9RG6YVV97" and notarized"#
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(r as CFString, [], &req) == errSecSuccess else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess
    }

    private nonisolated static func run(_ tool: String, _ args: [String]) async -> Int32 {
        await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { c.resume(returning: -1); return }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if p.isRunning { p.terminate() } }
                p.waitUntilExit()
                c.resume(returning: p.terminationStatus)
            }
        }
    }

    private func apply(_ l: Release.Latest) async throws {
        let fm = FileManager.default
        let (file, _) = try await URLSession.shared.download(from: l.url)
        let sum = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        guard sum == l.sha256.lowercased() else { throw Fail(L("suma kontrolna się nie zgadza")) }
        let work = fm.temporaryDirectory.appendingPathComponent("dismena-update-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("dmg"), dmg = work.appendingPathComponent("dismena.dmg")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try fm.moveItem(at: file, to: dmg)
        status = L("Sprawdzam podpis...")
        guard await Self.run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path]) == 0 else {
            throw Fail(L("nie udało się otworzyć obrazu"))
        }
        do { try await replace(with: mount.appendingPathComponent("dismena.app"), version: l.version) } catch {
            _ = await Self.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            throw error
        }
        _ = await Self.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
        // Pobieranie i odmontowanie trwają, więc w tym czasie mógł ruszyć preset (skrót): czekamy do 2 min na jego koniec,
        // a decyzja o zamknięciu zapada synchronicznie, bez await między sprawdzeniem a terminate.
        _ = await RestartGate.waitUntilIdle(timeout: 120, isIdle: { canRestart() })
        guard canRestart() else {
            installed = true; status = Self.restartNeeded
            log.info("aktualizacja zainstalowana, restart odłożony: trwa operacja na monitorze")
            return
        }
        let p = Process()   // nowa instancja startuje po zamknięciu tej
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try p.run()
        NSApp.terminate(nil)
    }

    private func replace(with src: URL, version v: String) async throws {
        let fm = FileManager.default
        guard Self.trusted(src) else { throw Fail(L("podpis albo notaryzacja nie przeszły weryfikacji")) }
        // Wersja z podpisanego pakietu, nie tylko z JSON: podmieniony kanał nie wciśnie starszego wydania.
        let inside = Bundle(url: src)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard inside == v, Release.newer(inside, than: Self.version) else { throw Fail(L("wersja w obrazie nie zgadza się z ogłoszoną")) }
        let dest = Bundle.main.bundleURL
        let tmp = dest.deletingLastPathComponent().appendingPathComponent("dismena.app.update")
        if fm.fileExists(atPath: tmp.path) { try fm.removeItem(at: tmp) }
        _ = await Self.run("/usr/bin/ditto", [src.path, tmp.path])
        guard Self.trusted(tmp) else { try? fm.removeItem(at: tmp); throw Fail(L("kopia nie przeszła weryfikacji")) }
        guard canRestart() else { try? fm.removeItem(at: tmp); throw Fail(L("trwa przełączanie monitora, spróbuję później")) }
        var old: NSURL?
        try fm.trashItem(at: dest, resultingItemURL: &old)
        do { try fm.moveItem(at: tmp, to: dest) } catch {
            if let old { try? fm.moveItem(at: old as URL, to: dest) }   // stara wersja wraca z Kosza
            throw error
        }
    }
}
