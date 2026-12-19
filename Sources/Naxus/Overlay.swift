import AppKit
import WebKit

/// A floating panel that can take keyboard focus without activating Naxus,
/// so the browser stays the frontmost app while you type into Naxus.
final class KeyPanel: NSPanel {
    var takesKey = true
    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }
}

/// The N pill from the demo (#corner): black, white N, ⌥N key hint, white dot for unseen moments.
final class CornerView: NSView {
    var onClick: (() -> Void)?
    var hasNew = false { didSet { needsDisplay = true } }
    private var hover = false
    var palette = CornerView.palette(for: "") { didSet { needsDisplay = true } }

    /// (pill fill, border, key text, accent) per theme, matching theme.js.
    static func palette(for theme: String) -> (NSColor, NSColor, NSColor) {
        func c(_ h: Int) -> NSColor { NSColor(red: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        switch theme {
        case "Light": return (c(0x18181b), c(0xd4d4d8), c(0xa1a1aa))
        case "Midnight Blue": return (c(0x0f1a3d), c(0x2b3a63), c(0x8d9bc4))
        case "Terminal": return (c(0x000000), c(0x274027), c(0x6fae6f))
        case "High Contrast": return (c(0x000000), c(0xffffff), c(0xe0e0e0))
        default: return (c(0x000000), c(0x2e2e2e), c(0x8f8f8f))
        }
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    static let size = NSSize(width: 72, height: 36)

    override func draw(_ dirty: NSRect) {
        let pill = NSRect(x: 0.5, y: 2.5, width: bounds.width - 1, height: 33)
        let path = NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9)
        palette.0.setFill(); path.fill()
        (hover ? palette.1.blended(withFraction: 0.35, of: .white) ?? palette.1 : palette.1).setStroke(); path.lineWidth = 1; path.stroke()

        let n = NSAttributedString(string: "N", attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .heavy), .foregroundColor: NSColor.white, .kern: -0.5])
        let ns = n.size()
        n.draw(at: NSPoint(x: 4 + (26 - ns.width) / 2, y: 6.5 + (26 - ns.height) / 2))

        let kbdFont = NSFont(name: "JetBrainsMono-Medium", size: 10.5) ?? .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        let k = NSAttributedString(string: "⌥N", attributes: [.font: kbdFont, .foregroundColor: palette.2])
        let ks = k.size()
        let kr = NSRect(x: 38, y: 19 - (ks.height + 2) / 2, width: ks.width + 10, height: ks.height + 2)
        let kp = NSBezierPath(roundedRect: kr, xRadius: 4, yRadius: 4)
        NSColor(white: 0.11, alpha: 1).setFill(); kp.fill()
        NSColor(white: 0.18, alpha: 1).setStroke(); kp.lineWidth = 1; kp.stroke()
        k.draw(at: NSPoint(x: kr.minX + 5, y: kr.minY + 1))

        if hasNew {
            let d = NSBezierPath(ovalIn: NSRect(x: 22, y: 0, width: 9, height: 9))
            palette.0.setStroke(); d.lineWidth = 2; d.stroke()
            NSColor.white.setFill(); d.fill()
        }
    }
}

/// The web view that hosts web/panel.html, the demo's panel UI.
final class PanelWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The Settings window (and first-run wizard): web/settings.html in a normal window.
final class SettingsWindow: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    unowned let owner: Naxus
    let window: NSWindow
    let web: WKWebView
    var ready = false
    var pending: (() -> Void)?
    var timer: Timer?

    init(owner: Naxus) {
        self.owner = owner
        let cfg = WKWebViewConfiguration()
        web = WKWebView(frame: .zero, configuration: cfg)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        cfg.userContentController.add(self, name: "naxus")
        web.navigationDelegate = self
        window.title = "Naxus Settings"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.center()
        if let url = Bundle.main.url(forResource: "settings", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    func webView(_ w: WKWebView, didFinish nav: WKNavigation!) { ready = true; pending?(); pending = nil }

    func js(_ code: String) {
        if ready { web.evaluateJavaScript(code, completionHandler: nil) } else { let p = pending; pending = { p?(); self.web.evaluateJavaScript(code, completionHandler: nil) } }
    }
    func json(_ o: Any) -> String { (try? JSONSerialization.data(withJSONObject: [o])).flatMap { String(data: $0, encoding: .utf8) } ?? "[null]" }

    func show(prefs: [String: Any], wizard: Bool) {
        js("nxs.init(...\(json(prefs)),\(wizard))")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, self.window.isVisible else { self?.timer?.invalidate(); return }
            self.owner.checkPerms()
        }
        owner.checkPerms()
    }
    func push(_ prefs: [String: Any]) { js("nxs.prefs(...\(json(prefs)))") }
    func perms(_ o: [String: Any]) { js("nxs.perms(...\(json(o)))") }
    func ai(_ o: [String: Any]) { js("nxs.ai(...\(json(o)))") }
    let testBrain = Brain()

    func userContentController(_ u: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let d = msg.body as? [String: Any], let type = d["type"] as? String else { return }
        switch type {
        case "prefs": if let patch = d["patch"] as? [String: Any] { owner.prefsChanged(patch) }
        case "resetblocked": owner.prefsChanged(["blocked": Prefs.defaults["blocked"] ?? []])
        case "clearhistory": owner.clearHistory()
        case "clearlibrary": owner.recall.historyCleared()
        case "show": owner.showPermission(d["what"] as? String ?? "")
        case "wizdone": window.orderOut(nil)
        case "openurl":
            if let s = d["url"] as? String, s.hasPrefix("https://"), let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case "aikey":
            Keychain.set(owner.prefs.str("provider"), d["key"] as? String ?? "")
            ai(owner.aiState())
        case "aimodels":
            AI.listModels(owner.aiConfig()) { [weak self] ids, err in
                guard let self else { return }
                self.js("nxs.models(...\(self.json(["ids": ids, "error": err ?? ""])))")
            }
        case "aitest":
            testBrain.cancel()
            testBrain.ask(prompt: "Reply with the single word: ready", system: "You are a connection test. Answer in one word.",
                          config: owner.aiConfig(), onDelta: { _ in }, onDone: { [weak self] full, err in
                guard let self else { return }
                self.js("nxs.tested(...\(self.json(["ok": full != nil, "msg": err ?? ""])))")
            })
        default: break
        }
    }
}


/// The N tab that sticks out of the panel's left edge: click to collapse or expand the panel.
final class TabView: NSView {
    var onClick: (() -> Void)?
    var palette = CornerView.palette(for: "") { didSet { needsDisplay = true } }
    var collapsed = false { didSet { needsDisplay = true } }
    var dot: NSColor? { didSet { needsDisplay = true } }
    static let size = NSSize(width: 28, height: 44)
    private var hover = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(); let rad: CGFloat = 9
        path.move(to: NSPoint(x: r.maxX, y: r.minY)); path.line(to: NSPoint(x: r.minX + rad, y: r.minY))
        path.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.minY + rad), radius: rad, startAngle: 270, endAngle: 180, clockwise: true)
        path.line(to: NSPoint(x: r.minX, y: r.maxY - rad))
        path.appendArc(withCenter: NSPoint(x: r.minX + rad, y: r.maxY - rad), radius: rad, startAngle: 180, endAngle: 90, clockwise: true)
        path.line(to: NSPoint(x: r.maxX, y: r.maxY)); path.close()
        palette.0.setFill(); path.fill()
        (hover ? palette.1.blended(withFraction: 0.35, of: .white) ?? palette.1 : palette.1).setStroke(); path.lineWidth = 1; path.stroke()
        let n = NSAttributedString(string: "N", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .heavy), .foregroundColor: NSColor.white, .kern: -0.5])
        let ns = n.size(); n.draw(at: NSPoint(x: (bounds.width - ns.width) / 2 + 1, y: 10))
        let chev = NSAttributedString(string: collapsed ? "‹" : "›", attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: palette.2])
        let cs = chev.size(); chev.draw(at: NSPoint(x: (bounds.width - cs.width) / 2 + 1, y: 26))
        if let d = dot { d.setFill(); NSBezierPath(ovalIn: NSRect(x: bounds.width - 9, y: 5, width: 5, height: 5)).fill() }
    }
}
