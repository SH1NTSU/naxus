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

/// The Naxus button: a bookmark on the browser window's edge. A thin highlighter sliver when idle, a tab with an N
/// when the pointer is near or the panel is open. Click opens or closes the panel; drag moves it along or across the window.
/// The window keeps one size; only the drawn shape grows, and macOS passes clicks through the clear part.
final class BookmarkView: NSView {
    struct Palette { let fill, border, text, accent: NSColor }

    var onClick: (() -> Void)?
    var onDrag: ((_ start: NSPoint, _ now: NSPoint) -> Void)?
    var onDrop: (() -> Void)?
    var palette = BookmarkView.palette(theme: "", accent: "") { didSet { needsDisplay = true } }
    /// The edge the bookmark hangs on: true when it sticks out to the right of the window's left edge.
    var onLeft = false { didSet { if onLeft != oldValue { needsDisplay = true } } }
    var hasNew = false { didSet { if hasNew != oldValue { needsDisplay = true; if hasNew && idle { nudge() } } } }
    var idle = false { didSet { if idle != oldValue { animate(to: idle ? Self.sliver : Self.full) } } }
    /// Fainter over full-screen video.
    var fullScreen = false { didSet { if fullScreen != oldValue { needsDisplay = true } } }
    private(set) var dragging = false

    static let size = NSSize(width: 48, height: 46)
    private static let sliver: CGFloat = 6, full: CGFloat = 40
    private var shown = BookmarkView.full, target = BookmarkView.full, speed: CGFloat = 0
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

    override func mouseDown(with event: NSEvent) { downAt = NSEvent.mouseLocation; idle = false }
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
        animate(to: 18)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.idle else { return }
            self.animate(to: Self.sliver)
        }
    }

    private func animate(to w: CGFloat) {
        target = w
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { shown = w; speed = 0; needsDisplay = true; return }
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            // A lightly damped spring, so the tab overshoots a little like the preview.
            self.speed += ((self.target - self.shown) * 420 - self.speed * 28) / 60
            self.shown += self.speed / 60
            if abs(self.target - self.shown) < 0.2 && abs(self.speed) < 4 {
                self.shown = self.target; self.speed = 0; t.invalidate(); self.timer = nil
            }
            self.needsDisplay = true
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    override func draw(_ dirty: NSRect) {
        let w = min(max(shown, Self.sliver), bounds.width)
        let open = min(max((w - Self.sliver) / (Self.full - Self.sliver), 0), 1)   // 0 sliver, 1 tab
        // Drawn past the window edge so only the outer corners are rounded and the edge side has no border.
        let r = NSRect(x: onLeft ? -20 : bounds.width - w + 0.5, y: 0.5, width: w + 19.5, height: bounds.height - 1)
        let rad = min(11, w / 2 + 1)
        let path = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
        let alpha = (fullScreen ? 0.35 : 0.6) + (fullScreen ? 0.65 : 0.4) * open
        (palette.accent.blended(withFraction: open, of: palette.fill) ?? palette.fill).withAlphaComponent(alpha).setFill(); path.fill()
        (palette.accent.blended(withFraction: open, of: palette.border) ?? palette.border).withAlphaComponent(alpha).setStroke()
        path.lineWidth = 1; path.stroke()

        let mid = onLeft ? w - Self.full / 2 : bounds.width - w + Self.full / 2
        if open > 0.5 {
            let base = NSFont.systemFont(ofSize: 19, weight: .bold).fontDescriptor
            let desc = (base.withDesign(.serif) ?? base).withSymbolicTraits([.italic, .bold])
            let n = NSAttributedString(string: "N", attributes: [
                .font: NSFont(descriptor: desc, size: 19) ?? .boldSystemFont(ofSize: 19),
                .foregroundColor: palette.text.withAlphaComponent((open - 0.5) * 2)])
            let s = n.size()
            n.draw(at: NSPoint(x: mid - s.width / 2, y: (bounds.height - s.height) / 2))
            if hasNew {
                palette.accent.setFill()
                NSBezierPath(ovalIn: NSRect(x: onLeft ? w - 13 : bounds.width - w + 6, y: 6, width: 7, height: 7)).fill()
            }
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
