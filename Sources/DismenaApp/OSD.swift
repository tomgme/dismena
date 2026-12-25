import AppKit
import DismenaKit

/// Własne OSD w stylu macOS (ikona + 16 segmentów). Publiczne API: NSPanel bez aktywacji, bez OSDUIHelper.
final class SegmentBar: NSView {
    var segments = 0 { didSet { needsDisplay = true } }
    var total = OSDContent.totalSegments

    override func draw(_ dirtyRect: NSRect) {
        let gap: CGFloat = 2
        let w = (bounds.width - gap * CGFloat(total - 1)) / CGFloat(total)
        for i in 0..<total {
            let r = NSRect(x: CGFloat(i) * (w + gap), y: 0, width: w, height: bounds.height)
            (i < segments ? NSColor.white.withAlphaComponent(0.95) : NSColor.white.withAlphaComponent(0.25)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

@MainActor
final class OSDPanel {
    private let panel: NSPanel
    private let icon = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private let bar = SegmentBar()
    private var hideWork: DispatchWorkItem?
    private var generation = 0
    private static let size = NSSize(width: 200, height: 200)

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.appearance = NSAppearance(named: .vibrantDark)
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 20
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        icon.frame = NSRect(x: 50, y: 78, width: 100, height: 90)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = NSColor.white.withAlphaComponent(0.92)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        caption.frame = NSRect(x: 10, y: 52, width: 180, height: 16)
        caption.alignment = .center
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = NSColor.white.withAlphaComponent(0.7)
        caption.lineBreakMode = .byTruncatingTail
        bar.frame = NSRect(x: 20, y: 28, width: 160, height: 8)
        [icon, caption, bar].forEach { fx.addSubview($0) }
    }

    /// `screenID` = CGDirectDisplayID ekranu, na którym ma się pojawić OSD (brak = ekran z kursorem/główny).
    func show(_ c: OSDContent, screenID: UInt32?) {
        icon.image = NSImage(systemSymbolName: c.symbol, accessibilityDescription: nil)
        caption.stringValue = c.caption
        bar.segments = c.segments
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screenID
        } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let f = screen.frame
        panel.setFrameOrigin(NSPoint(x: f.midX - Self.size.width / 2, y: f.minY + 140))
        hideWork?.cancel()
        generation += 1
        let gen = generation
        NSAnimationContext.runAnimationGroup { $0.duration = 0; self.panel.animator().alphaValue = 1 }   // przerywa trwające wygaszanie
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self.panel.animator().alphaValue = 0 },
                                                 completionHandler: { MainActor.assumeIsolated {
                                                     if gen == self.generation { self.panel.orderOut(nil) }   // nowe show() w trakcie = zostaje
                                                 } })
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: w)
    }
}
