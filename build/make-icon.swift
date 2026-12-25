// Ikona z assets/icon/<wariant>.png (Higgsfield): siatka macOS (kafel 824 w polu 1024, zaokrąglone rogi) -> assets/dismena.icns
// Użycie w korzeniu repo: swift build/make-icon.swift [A|B|C|D|E]   (domyślnie C)
import AppKit
let wariant = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "C"
guard let src = NSImage(contentsOfFile: "assets/icon/\(wariant).png") else { print("STOP: brak assets/icon/\(wariant).png"); exit(1) }
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dismena-\(getpid()).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let k = Double(px) / 1024, r = NSRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    NSBezierPath(roundedRect: r, xRadius: 185 * k, yRadius: 185 * k).addClip()
    src.draw(in: r)
    return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
    try! png(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try! png(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "assets/dismena.icns"]
try! p.run(); p.waitUntilExit(); exit(p.terminationStatus)
