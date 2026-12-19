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

/// The Naxus button: a bookmark on the browser window's edge. A thin highlighter sliver when idle, a little wider when the
/// pointer comes near, and on hover it opens: the N tab springs out and a notched ribbon unrolls behind it.
/// Click opens or closes the panel; drag moves it along or across the window.
/// The window keeps one size; only the drawn shape grows, and macOS passes clicks through the clear part.
final class BookmarkView: NSView {
    struct Palette { let fill, border, text, accent: NSColor }

    var onClick: (() -> Void)?
    var onDrag: ((_ start: NSPoint, _ now: NSPoint) -> Void)?
    var onDrop: (() -> Void)?
    var palette = BookmarkView.palette(theme: "", accent: "") { didSet { needsDisplay = true } }
    /// The edge the bookmark hangs on: true when it sticks out to the right of the window's left edge.
    var onLeft = false { didSet { if onLeft != oldValue { needsDisplay = true } } }
    var hasNew = false { didSet { if hasNew != oldValue { needsDisplay = true; if hasNew && rest == .idle { nudge() } } } }
    /// How far the bookmark sticks out when the pointer isn't on it.
    enum Rest: CGFloat { case idle = 6, near = 16, open = 36 }
    var rest = Rest.near { didSet { if rest != oldValue { retarget() } } }
    private(set) var hover = false { didSet { if hover != oldValue { retarget() } } }
    /// Fainter over full-screen video.
    var fullScreen = false { didSet { if fullScreen != oldValue { needsDisplay = true } } }
    private(set) var dragging = false

    static let size = NSSize(width: 72, height: 46)
    private static let full: CGFloat = 42, ribbonLength: CGFloat = 14

    private struct Spring {
        var x: CGFloat, target: CGFloat, v: CGFloat = 0
        let stiffness: CGFloat, damping: CGFloat
        mutating func step() {
            v += ((target - x) * stiffness - v * damping) / 60
            x += v / 60
            if abs(target - x) < 0.2 && abs(v) < 4 { x = target; v = 0 }
        }
        var moving: Bool { x != target || v != 0 }
    }
    private var tab = Spring(x: 6, target: 16, stiffness: 320, damping: 20)
    private var ribbon = Spring(x: 0, target: 0, stiffness: 190, damping: 15)   // softer, so it trails the tab
    private var timer: Timer?
    private var downAt: NSPoint?

    /// Colours per theme, matching theme.js (bg, line2, fg, acc).
    static func palette(theme: String, accent: String) -> Palette {
        func c(_ h: Int) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        let t: (Int, Int, Int, Int)
        switch theme {
        case "Light": t = (0xf5f5f2, 0xc6c6bf, 0x1a1c20, 0xf2c230)
        case "Midnight Blue": t = (0x0a0f1e, 0x2b3a63, 0xe6ecff, 0x7aa2ff)
        case "Terminal": t = (0x050805, 0x274027, 0xb8f5b8, 0x4ade80)
        case "High Contrast": t = (0x000000, 0xffffff, 0xffffff, 0xffff00)
        default: t = (0x101216, 0x363c47, 0xebe8e1, 0xf4cb4d)
        }
        return Palette(fill: c(t.0), border: c(t.1), text: c(t.2), accent: c(Int(accent.replacingOccurrences(of: "#", with: ""), radix: 16) ?? t.3))
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Open or close Naxus" }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { updateHover() }
    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { updateHover() }

    /// Hover starts a little before the visible edge and ends past the ribbon, so it doesn't flicker in between.
    func updateHover() {
        guard let f = window?.frame, window?.isVisible == true else { hover = false; return }
        let m = NSEvent.mouseLocation, reach: CGFloat = hover ? 62 : 44
        let out = onLeft ? m.x - f.minX : f.maxX - m.x
        hover = dragging || (out >= -2 && out < reach && m.y >= f.minY && m.y <= f.maxY)
    }

    override func mouseDown(with event: NSEvent) { downAt = NSEvent.mouseLocation }
    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt else { return }
        let p = NSEvent.mouseLocation
        if !dragging && abs(p.x - d.x) + abs(p.y - d.y) > 5 { dragging = true }
        if dragging { onDrag?(d, p) }
    }
    override func mouseUp(with event: NSEvent) {
        let moved = dragging
        downAt = nil; dragging = false
        if moved { onDrop?() } else { onClick?() }
    }

    /// A short swell of the sliver: something new arrived.
    private func nudge() {
        tab.target = 18; animate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.retarget() }
    }

    private func retarget() {
        tab.target = hover ? Self.full : rest.rawValue
        ribbon.target = hover ? Self.ribbonLength : 0
        animate()
    }

    private func animate() {
        needsDisplay = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            tab.x = tab.target; tab.v = 0; ribbon.x = ribbon.target; ribbon.v = 0; return
        }
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            self.tab.step(); self.ribbon.step()
            if !self.tab.moving && !self.ribbon.moving { t.invalidate(); self.timer = nil }
            self.needsDisplay = true
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    override func draw(_ dirty: NSRect) {
        // Drawn as if hanging on the right edge; mirrored for the left one.
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
            NSRect(x: onLeft ? bounds.width - x - w : x, y: y, width: w, height: h)
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: onLeft ? bounds.width - x : x, y: y) }
        let edge = bounds.width, h = bounds.height, w = max(tab.x, 4)
        let shown = min(max((w - 6) / 10, 0), 1)     // sliver to peek: gets brighter
        let open = min(max((w - 18) / 16, 0), 1)     // peek to tab: turns from highlighter yellow into the N tab

        if ribbon.x > 0.5 {
            let tip = edge - w - ribbon.x, inset: CGFloat = 8
            let p = NSBezierPath()
            p.move(to: point(edge, inset)); p.line(to: point(tip, inset))
            p.line(to: point(tip + min(ribbon.x, 8), h / 2))          // the notch of a bookmark ribbon
            p.line(to: point(tip, h - inset)); p.line(to: point(edge, h - inset)); p.close()
            palette.accent.setFill(); p.fill()
        }

        // Runs past the window edge, so only the outer corners are rounded and the edge side has no border.
        let rad = min(11, w / 2 + 1)
        let path = NSBezierPath(roundedRect: box(edge - w + 0.5, 0.5, w + 19.5, h - 1), xRadius: rad, yRadius: rad)
        let faint: CGFloat = fullScreen ? 0.35 : 0.6, alpha = faint + (1 - faint) * shown
        (palette.accent.blended(withFraction: open, of: palette.fill) ?? palette.fill).withAlphaComponent(alpha).setFill(); path.fill()
        (palette.accent.blended(withFraction: open, of: palette.border) ?? palette.border).withAlphaComponent(alpha).setStroke()
        path.lineWidth = 1; path.stroke()

        guard open > 0.3 else { return }
        let ink = (open - 0.3) / 0.7
        let base = NSFont.systemFont(ofSize: 19, weight: .bold).fontDescriptor
        let desc = (base.withDesign(.serif) ?? base).withSymbolicTraits([.italic, .bold])
        let n = NSAttributedString(string: "N", attributes: [
            .font: NSFont(descriptor: desc, size: 19) ?? .boldSystemFont(ofSize: 19),
            .foregroundColor: palette.text.withAlphaComponent(ink)])
        let s = n.size(), mid = point(edge - w / 2, h / 2)
        n.draw(at: NSPoint(x: mid.x - s.width / 2, y: mid.y - s.height / 2))
        if hasNew {
            palette.accent.withAlphaComponent(ink).setFill()
            NSBezierPath(ovalIn: box(edge - w + 6, 6, 7, 7)).fill()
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
