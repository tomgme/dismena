import Foundation
import DismenaKit

func usage() -> Never {
    print(L("""
    dismena - DISplay MENAger
      dismena list
      dismena off|on|toggle <alias|uuid>
      dismena input <alias|uuid> <mac|pc|kod>   (DDC VCP 0x60)
      dismena input-get <alias|uuid>
      dismena preset <nazwa>
      dismena ddc-debug   (usługi IOAVService, EDID, dopasowanie do ekranów)
      dismena info [alias|uuid]    (EDID, połączenie, tryb, Hz, wejście DDC; tylko odczyt)
      dismena modes <alias|uuid>   (lista trybów; * = bieżący; tylko odczyt)
      dismena mode <alias|uuid> <id>   (ustaw tryb tylko do restartu; id z `modes`)
    """))
    exit(2)
}

func fail(_ e: Error) -> Never {
    FileHandle.standardError.write(Data("dismena: \(e)\n".utf8))
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { usage() }

do {
    let config = try DismenaConfig.load()
    let api = CGDisplayAPI()
    let manager = DisplayManager(api: api, store: StateStore(), config: config,
                                 windows: config.restoreWindows ? WindowLayoutService(api: AXWindowAPI()) : nil)
    let runner = PresetRunner(manager: manager, ddc: SystemDDCProvider())

    switch cmd {
    case "list":
        for r in manager.list() {
            let size = r.width > 0 ? "\(r.width)x\(r.height)@(\(r.x),\(r.y))" : "-"
            print("\(r.active ? (r.asleep ? "asleep  " : "active  ") : "disabled") \(r.alias ?? "-")\t\(r.uuid)\tid=\(r.id)\t\(size)\t\(r.name)")
        }
    case "off", "on", "toggle":
        guard args.count == 2 else { usage() }
        switch cmd {
        case "off": try manager.off(args[1])
        case "on": try manager.on(args[1])
        default: try manager.toggle(args[1])
        }
        print("ok: \(cmd) \(args[1])")
    case "input":
        guard args.count == 3 else { usage() }
        guard try config.inputCode(args[2], display: args[1]) != nil else {
            print(L("pominięto: wejście '\(str(args[2]))' nie jest ustawione dla tego monitora")); exit(0)
        }
        try runner.setInput(display: args[1], input: args[2])
        print("ok: input \(args[1]) -> \(args[2])")
    case "input-get":
        guard args.count == 2 else { usage() }
        let uuid = try config.resolveUUID(args[1])
        print(try SystemDDCProvider().controller(forUUID: uuid).getInput())
    case "ddc-debug":
        DDCResolver.debugReport().forEach { print($0) }
    case "info":
        let svc = MonitorInfoService(api: api, modes: CGModeAPI(), probe: SystemDisplayProbe(), ddc: SystemDDCProvider(), config: config)
        let want = args.count > 1 ? try config.resolveUUID(args[1]) : nil
        let all = svc.all().filter { want == nil || $0.uuid == want }
        if all.isEmpty { print(L("brak ekranu")); exit(1) }
        for d in all {
            print("== \(d.title)")
            for l in d.lines { print("  \(l.label): \(l.value)") }
        }
    case "modes", "mode":
        guard args.count >= 2 else { usage() }
        let sw = ModeSwitcher(api: api, modes: CGModeAPI())
        let uuid = try config.resolveUUID(args[1])
        switch cmd {
        case "modes":
            let cur = try sw.current(uuid)?.modeID
            for g in try sw.groups(uuid) {
                print("# \(g.title)")
                for m in g.modes { print("\(m.modeID == cur ? "*" : " ") id=\(m.modeID)\t\(m.detail)") }
            }
        case "mode":
            guard args.count == 3, let id = Int32(args[2]) else { usage() }
            let c = try sw.set(uuid, modeID: id)
            print(c.changed ? "ok: \(c.requested.detail)" + (c.confirmed ? "" : L(" (odczyt nie potwierdza)")) : L("ten tryb już jest ustawiony"))
        default: usage()
        }
    case "preset":
        guard args.count == 2 else { usage() }
        try runner.run(preset: args[1])
        print("ok: preset \(args[1])")
    default:
        usage()
    }
} catch {
    fail(error)
}
