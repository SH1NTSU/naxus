import AppKit
import Carbon
import WebKit
import ServiceManagement

/// What Naxus knows about one page (kept per URL, so switching tabs keeps each chat).
final class PageState {
    let key: String
    var info: [String: Any]
    var segs: [(Double, String)] = []
    var txStatus = "none"          // load | ok | none
    var overview: [String: Any]?
    var ovStatus = "idle"          // load | ok | err
    var ovText = ""                // the overview as far as it has been written, shown while it streams
    let brain = Brain()            // one per page, so opening another page doesn't cut this overview off
    var history: [(q: String, a: String)] = []
    var t: Double? = nil
    var sel = ""
    var lang = ""                  // caption language code of a video ("" when unknown)
    var extra: [String: Any] = [:] // per-page scratch space for the learning tools
    init(key: String, info: [String: Any]) { self.key = key; self.info = info }
    var isVideo: Bool { info["yt"] as? Bool ?? false }
    var title: String { info["title"] as? String ?? "Untitled" }
}

func fmt(_ t: Double) -> String { let s = Int(max(0, t)); return "\(s / 60):" + String(format: "%02d", s % 60) }

func pageKey(_ browser: String, _ url: String) -> String {
    guard var c = URLComponents(string: url) else { return browser + url }
    c.fragment = nil
    if c.host?.hasSuffix("youtube.com") == true, c.path == "/watch" { c.queryItems = c.queryItems?.filter { $0.name == "v" } }
    return browser + "|" + (c.string ?? url)
}

var hotKeyAction: (() -> Void)?

final class Naxus: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    var status: NSStatusItem!
    let button = KeyPanel(size: BookmarkView.size)
    let bookmark = BookmarkView(frame: NSRect(origin: .zero, size: BookmarkView.size))
    var lastNear = Date()                   // when the pointer was last near the bookmark
    var grab: (y: CGFloat, range: ClosedRange<CGFloat>)?  // bookmark position when a drag began
    var panel: KeyPanel!
    var web: PanelWebView!
    var webReady = false
    var isOpen = false
    var closing = false                     // the close animation is playing
    var browser: BrowserApp?
    var lastFrame: NSRect?
    var cur: PageState?
    var pages: [String: PageState] = [:]
    let work = DispatchQueue(label: "naxus.browser")
    var busy = false
    var lastTick = Date.distantPast
    var seenMoments = Set<String>()
    let chatBrain = Brain()
    var readingKey = ""                     // the page the loading screen was last shown for
    let prefs = Prefs(), history = HistoryStore()
    var settings: SettingsWindow!
    var hotKeyRef: EventHotKeyRef?
    var checkingPerms = false
    var dragW: CGFloat?
    var lastMove = Date.distantPast
    // Watch log: the page the user is on and how long they have been on it.
    var wKey = "", wTitle = "", wURL = "", wYT = false, wSecs = 0.0, wAt = Date()
    var watching = false
    let debugOn = ProcessInfo.processInfo.environment["NAXUS_DEBUG"] == "1"
    var lastWatch = Date.distantPast
    // Learning tools (Learn.swift): one object per tool, all AI calls go through aiStream/aiJSON.
    var learnBrains: [String: Brain] = [:]
    lazy var explain = ExplainFeature(app: self)
    lazy var verify = VerifyFeature(app: self)
    lazy var cards = CardsFeature(app: self)
    lazy var recall = RecallFeature(app: self)
    lazy var lang = LanguageFeature(app: self)
    var features: [LearnFeature] { [explain, verify, cards, recall, lang] }

    /// The front app if it is a browser the user left switched on in Settings.
    func frontBrowser() -> BrowserApp? {
        guard let b = BrowserApp.front(), prefs.browserOn(b.bundleID) else { return nil }
        return b
    }

    // MARK: launch
    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.attributedTitle = NSAttributedString(string: "N", attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .heavy)])
        let menu = NSMenu()
        menu.addItem(withTitle: "Open Naxus   ⌥N", action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Accessibility settings…", action: #selector(openAX), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit Naxus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        // Edit menu so ⌘C/⌘V/⌘A work in the Settings window's fields (Naxus has no menu bar of its own).
        let main = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        main.addItem(appItem); main.addItem(editItem)
        for (t, a, k) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                          ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { edit.addItem(withTitle: t, action: Selector(a), keyEquivalent: k) }
        editItem.submenu = edit
        let appMenu = NSMenu(); appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appItem.submenu = appMenu
        NSApp.mainMenu = main

        settings = SettingsWindow(owner: self)

        button.takesKey = false
        button.hasShadow = false
        button.contentView = bookmark
        bookmark.onClick = { [weak self] in self?.toggle() }
        bookmark.onDrag = { [weak self] start, now in self?.dragBookmark(start, now) }
        bookmark.onDrop = { [weak self] in
            guard let self else { return }
            self.grab = nil; self.lastNear = Date()
            self.prefs.save()
        }

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "naxus")
        web = PanelWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 600), configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.autoresizingMask = [.width, .height]
        panel = KeyPanel(size: NSSize(width: 460, height: 600))
        panel.contentView = web
        if let url = Bundle.main.url(forResource: "panel", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }

        hotKeyAction = { [weak self] in self?.toggle() }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { hotKeyAction?() }; return noErr }, 1, &spec, nil, nil)
        registerHotKey()
        applyPrefs()

        if prefs.bool("onboarded") {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        } else { showSettings() }

        followLoop()
    }

    /// Test hook, only with NAXUS_DEBUG=1: write JS to /tmp/naxus-cmd, the result lands in /tmp/naxus-debug.json.
    /// Special commands: "@open", "@close", "@settings", "@dump" (panel text + window frames).
    func debugPoll() {
        guard debugOn, let cmd = try? String(contentsOfFile: "/tmp/naxus-cmd", encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: "/tmp/naxus-cmd")
        let js = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        func out(_ v: Any?) {
            let o: [String: Any] = ["result": v ?? NSNull(), "open": isOpen, "panel": NSStringFromRect(panel.frame),
                                    "button": NSStringFromRect(button.frame), "idle": bookmark.rest == .idle]
            if let d = try? JSONSerialization.data(withJSONObject: o, options: .prettyPrinted) { try? d.write(to: URL(fileURLWithPath: "/tmp/naxus-debug.json")) }
        }
        switch js {
        case "@open": open(); out("opened")
        case "@close": close(); out("closed")
        case "@settings": showSettings(); out("settings")
        case "@dump": web.evaluateJavaScript("JSON.stringify({text:document.body.innerText,cls:document.body.className})") { r, _ in out(r) }
        default: web.evaluateJavaScript(js) { r, e in out(r ?? e?.localizedDescription) }
        }
    }

    /// 60 fps while the browser window is moving, 10 fps otherwise.
    func followLoop() {
        follow(); watchPoll(); debugPoll()
        let moving = Date().timeIntervalSince(lastMove) < 0.4
        DispatchQueue.main.asyncAfter(deadline: .now() + (moving ? 1.0 / 60 : 0.1)) { [weak self] in self?.followLoop() }
    }

    func applicationWillTerminate(_ n: Notification) { flushWatch() }

    /// Moves the bookmark with the pointer. It can change sides only while the panel is closed.
    func dragBookmark(_ start: NSPoint, _ now: NSPoint) {
        guard let bf = lastFrame else { return }
        if grab == nil { grab = (button.frame.minY, buttonRange(bf)) }
        guard let g = grab else { return }
        let y = min(max(g.y + now.y - start.y, g.range.lowerBound), g.range.upperBound)
        let span = g.range.upperBound - g.range.lowerBound
        var patch: [String: Any] = ["buttonPos": span > 0 ? Double((g.range.upperBound - y) / span) : 0.0]
        if !isOpen { patch["buttonSide"] = now.x < bf.midX ? "left" : "right" }
        prefs.set(patch, save: false)
        follow()
    }

    /// Lowest and highest place for the bookmark (its bottom edge) on the browser window.
    func buttonRange(_ bf: NSRect) -> ClosedRange<CGFloat> {
        let screen = NSScreen.screens.first { $0.frame.intersects(bf) }?.frame ?? bf
        let lo = max(bf.minY, screen.minY) + 8, hi = min(bf.maxY, screen.maxY) - BookmarkView.size.height - 8
        return lo...max(lo, hi)
    }

    func webView(_ w: WKWebView, didFinish nav: WKNavigation!) { webReady = true; call("setPrefs", prefs.values) }

    // MARK: settings
    static let keyCodes: [String: Int] = ["N": kVK_ANSI_N, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "Space": kVK_Space]

    func registerHotKey() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        let code = Naxus.keyCodes[prefs.str("hotkey")] ?? kVK_ANSI_N
        RegisterEventHotKey(UInt32(code), UInt32(optionKey), EventHotKeyID(signature: 0x4E58_5553, id: 1),
                            GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    /// Pushes settings to every surface and applies the ones that act on the system.
    func applyPrefs() {
        call("setPrefs", prefs.values)
        settings?.push(prefs.values)
        let key = prefs.str("hotkey")
        (status.menu?.items.first)?.title = "Open Naxus   ⌥" + (key.isEmpty ? "N" : key)
        bookmark.palette = BookmarkView.palette(theme: prefs.str("theme"), accent: prefs.str("accent"))
        features.forEach { $0.prefsChanged() }
        let want = prefs.bool("launchAtLogin"), on = SMAppService.mainApp.status == .enabled
        if want && !on { try? SMAppService.mainApp.register() } else if !want && on { try? SMAppService.mainApp.unregister() }
    }

    @objc func showSettings() { settings.show(prefs: prefs.values, wizard: !prefs.bool("onboarded")); settings.ai(aiState()) }

    func prefsChanged(_ patch: [String: Any]) {
        let oldKey = prefs.str("hotkey")
        prefs.set(patch)
        if prefs.str("hotkey") != oldKey { registerHotKey() }
        applyPrefs()
        if patch["provider"] != nil { settings?.ai(aiState()) }
    }

    /// Live permission checks for the first-run wizard.
    func checkPerms() {
        guard !checkingPerms else { return }
        checkingPerms = true
        let ax = AXIsProcessTrusted()
        let running = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier.map { BrowserApp.known[$0] != nil } ?? false }
        work.async { [weak self] in
            var auto = false, js = false, hint: String? = nil
            if let r = running, let id = r.bundleIdentifier, let name = BrowserApp.known[id] {
                let b = BrowserApp(bundleID: id, name: name, pid: r.processIdentifier)
                switch b.run(PageJS.tick) {
                case .success: auto = true; js = true
                case .failure(.jsDisabled):
                    auto = true
                    hint = b.isSafari ? "Safari: Develop → Allow JavaScript from Apple Events" : "\(name): View → Developer → Allow JavaScript from Apple Events"
                case .failure(.failed(let m)): auto = !m.contains("-1743")
                }
            } else { hint = "Open Chrome, Brave or Safari so this can be checked" }
            DispatchQueue.main.async {
                self?.checkingPerms = false
                var o: [String: Any] = ["ax": ax, "auto": auto, "js": js]
                if let h = hint { o["jsHint"] = h }
                self?.settings.perms(o)
            }
        }
    }

    func showPermission(_ what: String) {
        switch what {
        case "ax":
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts) { openAX() }
        case "auto":
            // Touching the browser triggers macOS's own prompt; the settings pane is the fallback.
            if let r = NSWorkspace.shared.runningApplications.first(where: { BrowserApp.known[$0.bundleIdentifier ?? ""] != nil }),
               let id = r.bundleIdentifier, let name = BrowserApp.known[id] {
                work.async { _ = BrowserApp(bundleID: id, name: name, pid: r.processIdentifier).run("1") }
            }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
        default:
            if let r = NSWorkspace.shared.runningApplications.first(where: { BrowserApp.known[$0.bundleIdentifier ?? ""] != nil }) { r.activate() }
        }
    }

    @objc func openAX() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    // MARK: following the browser window
    func follow() {
        let front = frontBrowser()
        if front == nil {
            // Our own panel being key doesn't change the frontmost app (non-activating), so nil means another app.
            button.orderOut(nil); panel.orderOut(nil); return
        }
        if front?.bundleID != browser?.bundleID { browser = front; if isOpen { refreshPage() } }
        let fallback = NSScreen.main?.visibleFrame ?? .zero
        let bf = browser?.windowFrame() ?? NSRect(x: fallback.minX, y: fallback.minY, width: fallback.width, height: fallback.height + 60)
        let screen = (NSScreen.screens.first { $0.frame.intersects(bf) } ?? NSScreen.main)?.visibleFrame ?? fallback
        if let lf = lastFrame, lf != bf { lastMove = Date() }
        lastFrame = bf
        let top = min(bf.maxY - (browser?.isSafari == true ? 76 : 84), screen.maxY - 4)
        let bottom = max(bf.minY, screen.minY) + 8
        let saved = CGFloat(prefs.values["panelWidth"] as? Double ?? Double(prefs.values["panelWidth"] as? Int ?? 0))
        var w = dragW ?? (saved > 0 ? saved : min(520, max(340, bf.width * 0.32)))
        w = max(300, min(w, bf.width < 760 ? bf.width * 0.55 : 700))
        let left = prefs.str("buttonSide") == "left"
        let minX = max(bf.minX, screen.minX), maxX = min(bf.maxX, screen.maxX)
        let pf = NSRect(x: left ? minX + 8 : maxX - 8 - w, y: bottom, width: w, height: max(300, top - bottom))
        // The bookmark hangs on the window edge, or on the panel's inner edge while the panel is open.
        let range = buttonRange(bf), pos = CGFloat((prefs["buttonPos"] as? NSNumber)?.doubleValue ?? 0.1)
        var by = range.upperBound - pos * (range.upperBound - range.lowerBound)
        if isOpen { by = min(max(by, pf.minY + 14), pf.maxY - BookmarkView.size.height - 14) }
        let edge = isOpen ? (left ? pf.maxX - 1 : pf.minX + 1) : (left ? minX : maxX)
        let nf = NSRect(x: left ? edge : edge - BookmarkView.size.width, y: by, width: BookmarkView.size.width, height: BookmarkView.size.height)
        if panel.frame != pf { panel.setFrame(pf, display: true) }
        if button.frame != nf { button.setFrame(nf, display: true) }
        if bookmark.onLeft != left { bookmark.onLeft = left; call("side", left ? "left" : "right") }
        bookmark.fullScreen = NSScreen.screens.contains { $0.frame == bf }

        // Tuck away into a sliver a moment after the pointer leaves.
        let m = NSEvent.mouseLocation
        let near = abs(m.x - edge) < 90 && abs(m.y - nf.midY) < 110
        if near || isOpen || bookmark.dragging { lastNear = Date() }
        bookmark.rest = isOpen ? .open : Date().timeIntervalSince(lastNear) > 2.2 ? .idle : .near
        bookmark.updateHover()

        if isOpen {
            if !panel.isVisible { panel.orderFront(nil) }
        } else if !closing { panel.orderOut(nil) }
        if isOpen || prefs.bool("pill") { if !button.isVisible { button.orderFront(nil) } } else { button.orderOut(nil) }

        // Once a second: time, selection and URL changes of the active tab.
        let live = isOpen || (cur?.isVideo == true && cur?.ovStatus == "ok")
        if live && !busy && Date().timeIntervalSince(lastTick) > 1 { tick() }
    }

    func tick() {
        guard let b = browser else { return }
        busy = true; lastTick = Date()
        work.async { [weak self] in
            let r = b.run(PageJS.tick)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard case .success(let s) = r, let d = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
                      let url = d["url"] as? String else { return }
                let key = pageKey(b.bundleID, url)
                if key != self.cur?.key { if self.isOpen { self.showReading(key); self.refreshPage() }; return }
                guard let c = self.cur else { return }
                if let t = d["t"] as? Double { c.t = t; self.call("setTime", t); self.checkMoments() }
                let sel = d["sel"] as? String ?? ""
                if sel != c.sel { c.sel = sel; self.call("setSel", sel) }
                self.features.forEach { $0.tick(c) }
            }
        }
    }

    /// Live moments: a dot on the bookmark when the video passes one while the panel is closed.
    func checkMoments() {
        guard let c = cur, let t = c.t, let ms = c.overview?["moments"] as? [[String: Any]] else { return }
        for m in ms {
            guard let mt = m["t"] as? Double, mt <= t, let name = m["name"] as? String else { continue }
            if seenMoments.insert(c.key + name).inserted && !isOpen { bookmark.hasNew = true }
        }
    }

    // MARK: open / close
    @objc func toggle() { isOpen ? close() : open() }

    func open() {
        guard frontBrowser() != nil else { NSSound.beep(); return }
        isOpen = true; closing = false; bookmark.hasNew = false
        follow()
        // The panel grows out of the bookmark (the page animates itself).
        let y = (panel.frame.maxY - button.frame.midY) / max(panel.frame.height, 1) * 100
        call("origin", prefs.str("buttonSide") == "left" ? 0 : 100, Double(min(max(y, 0), 100)))
        panel.alphaValue = 1; panel.makeKeyAndOrderFront(nil)
        call("open", true)
        features.forEach { $0.panelOpened() }
        if cur == nil { showReading("") }
        refreshPage()
    }

    func close() {
        isOpen = false; closing = true
        call("open", false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.closing = false; self.panel.orderOut(nil); self.follow()
        }
    }

    // MARK: reading the page
    /// The loading screen for a page Naxus hasn't read yet. Once per page, so a notice about it isn't wiped every second.
    func showReading(_ key: String) {
        guard pages[key] == nil, key.isEmpty || key != readingKey else { return }
        readingKey = key
        call("reading")
    }

    func refreshPage() {
        guard let b = browser ?? frontBrowser() else { return }
        busy = true
        work.async { [weak self] in
            let isPrivate = b.isPrivateWindow()
            let r = isPrivate ? nil : b.run(PageJS.read)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false; self.lastTick = Date()
                guard let r else { self.cur = nil; self.call("private", 0); self.features.forEach { $0.pageChanged(nil) }; return }
                switch r {
                case .failure(.jsDisabled): self.call("needsJS", b.name)
                case .failure(.failed(let m)): self.call("error", m.isEmpty ? "Couldn't read the tab." : m)
                case .success(let s):
                    guard let info = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
                          let url = info["url"] as? String else { self.call("error", "Couldn't read the tab."); return }
                    let key = pageKey(b.bundleID, url)
                    self.readingKey = key
                    let host = info["host"] as? String ?? ""
                    if self.prefs.isBlocked(host: host) { self.cur = nil; self.call("blocked", host); self.features.forEach { $0.pageChanged(nil) }; return }
                    let pTitle = info["title"] as? String ?? "Untitled"
                    self.history.touch(key: key, title: pTitle, host: host, url: url, video: info["yt"] as? Bool ?? false,
                                       note: self.prefs.bool("vaultSave") ? self.noteFile(pTitle).path : nil)
                    if let known = self.pages[key] {
                        known.sel = info["sel"] as? String ?? ""
                        self.cur = known; self.pushAll(); self.features.forEach { $0.pageChanged(known) }; return
                    }
                    let p = PageState(key: key, info: info)
                    p.sel = info["sel"] as? String ?? ""
                    if let v = info["video"] as? [String: Any] { p.t = v["t"] as? Double }
                    self.pages[key] = p; self.cur = p
                    if self.prefs.bool("vaultSave") { self.ensureNote(p) }
                    self.call("reset", self.pagePayload(p))
                    self.features.forEach { $0.pageChanged(p) }
                    if p.isVideo { self.fetchTranscript(p, b) } else { self.startOverview(p) }
                }
            }
        }
    }

    func fetchTranscript(_ p: PageState, _ b: BrowserApp) {
        p.txStatus = "load"; pushSources(p)
        work.async { [weak self] in
            _ = b.run(PageJS.startTranscript)
            var json = ""
            for _ in 0..<24 {
                Thread.sleep(forTimeInterval: 0.5)
                if case .success(let s) = b.run(PageJS.pollTranscript), !s.isEmpty { json = s; break }
            }
            var segs: [(Double, String)] = []
            var lang = ""
            if let d = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
               let raw = d["segs"] as? [[Any]] {
                lang = d["lang"] as? String ?? ""
                segs = raw.compactMap { r in
                    guard r.count == 2, let t = (r[0] as? NSNumber)?.doubleValue, let s = r[1] as? String else { return nil }
                    return (t, s)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                p.segs = segs; p.txStatus = segs.isEmpty ? "none" : "ok"; p.lang = lang
                if self.cur === p { self.pushSources(p) }
                self.features.forEach { $0.transcriptReady(p) }
                self.startOverview(p)
            }
        }
    }

    func transcriptText(_ p: PageState, from: Double = 0, to: Double = .infinity, limit: Int = 90_000) -> String {
        var out = ""
        for (t, s) in p.segs where t >= from && t <= to {
            out += "[\(fmt(t))] \(s)\n"
            if out.count > limit { out += "[…transcript cut…]\n"; break }
        }
        return out
    }

    func pageContext(_ p: PageState) -> String {
        var s = "PAGE: \(p.title)\nURL: \(p.info["url"] as? String ?? "")\n"
        if p.isVideo {
            if let v = p.info["video"] as? [String: Any], let dur = v["dur"] as? Double { s += "VIDEO LENGTH: \(fmt(dur))\n" }
            s += (p.info["text"] as? String ?? "") + "\n"
            s += p.segs.isEmpty ? "(No captions available for this video.)\n" : "TRANSCRIPT:\n" + transcriptText(p)
        } else {
            if let h = p.info["heads"] as? [String], !h.isEmpty { s += "HEADINGS: " + h.joined(separator: " | ") + "\n" }
            s += "TEXT:\n" + (p.info["text"] as? String ?? "")
        }
        return s
    }

    // MARK: overview (summary, sections, moments) — one call per page
    func startOverview(_ p: PageState) {
        guard p.ovStatus == "idle" || p.ovStatus == "err" else { return }
        p.ovStatus = "load"; p.ovText = ""; if cur === p { pushSources(p) }
        let sys = """
        You are Naxus, an assistant that reads the web page or video the user has open. Reply with ONLY a JSON object, no prose, no code fences:
        {"summary": "2-3 plain sentences", "sections": [{"t": seconds or null, "label": "short title"}], "moments": [{"k": "term|check|take", "name": "short name", "short": "one line", "long": "2-3 sentences", "t": seconds or null}]}
        sections: 4-8, in order (for videos use real timestamps from the transcript; for pages t is null). moments: 5-10 of the hardest terms (k=term), claims worth checking (k=check, say if they hold up) and key takeaways (k=take). In "long", cite video moments as [m:ss].
        """
        p.brain.ask(prompt: pageContext(p), system: sys + languageNote(), config: aiConfig(), onDelta: { [weak self] d in
            p.ovText += d
            if self?.cur === p { self?.call("overviewPart", d) }
        }, onDone: { [weak self] full, err in
            guard let self else { return }
            let s = full ?? p.ovText
            if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"),
               let o = try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any] {
                p.overview = o; p.ovStatus = "ok"
                self.history.touch(key: p.key, title: p.title, host: p.info["host"] as? String ?? "", url: p.info["url"] as? String ?? "",
                                   video: p.isVideo, summary: o["summary"] as? String)
                if self.prefs.bool("vaultSave") { self.saveOverview(p, o) }
                // Moments already behind the playhead when Naxus first opens count as seen.
                for m in (o["moments"] as? [[String: Any]] ?? []) {
                    if let mt = m["t"] as? Double, let n = m["name"] as? String, mt <= (p.t ?? 0) { self.seenMoments.insert(p.key + n) }
                }
            } else { p.ovStatus = "err" }
            if self.cur === p { self.pushSources(p); if let o = p.overview { self.call("setOverview", o) } else { self.call("error", err ?? "Overview failed.") } }
            if p.overview != nil { self.features.forEach { $0.overviewReady(p) } }
        })
    }

    // MARK: chat
    func ask(_ q: String) {
        guard let p = cur else { call("chatError", "Open a page in Chrome, Brave or Safari first."); return }
        var ctx = pageContext(p)
        if p.isVideo, let t = p.t {
            ctx += "\nTHE USER IS AT \(fmt(t)) in the video."
            let near = transcriptText(p, from: t - 30, to: t + 2)
            if !near.isEmpty { ctx += " Transcript around now:\n" + near }
        }
        if !p.sel.isEmpty { ctx += "\nSELECTED TEXT: \"\(p.sel)\"" }
        let recall = notesRecall(q, skip: noteName(p))
        if !recall.isEmpty { ctx += "\n\nFROM THE USER'S EARLIER NOTES (use if relevant, cite as notes: <name>):\n" + recall }
        for h in p.history.suffix(6) { ctx += "\n\nEARLIER Q: \(h.q)\nEARLIER A: \(h.a)" }
        ctx += "\n\nQUESTION: \(q)"
        let sys = """
        You are Naxus, an assistant that lives on top of the user's browser and answers questions about the page or video they have open, using the context given. Be concise: \(lengthNote()) unless asked for more. Use **bold** for key terms and short paragraphs or "- " lists. For videos, cite moments as [m:ss] (only real timestamps from the transcript). If the page doesn't cover it, say so briefly and answer from general knowledge, marked as such. End with one last line exactly like: SOURCES: transcript 1:03–1:33 | description   (name what you used: transcript ranges, page section, selection, description, general knowledge).
        """
        chatBrain.cancel()
        call("chatStart", q)
        chatBrain.ask(prompt: ctx, system: sys + languageNote(), config: aiConfig(), onDelta: { [weak self] d in self?.call("chatDelta", d) },
                      onDone: { [weak self] full, err in
            guard let self else { return }
            guard let full else { self.call("chatError", err ?? "No answer."); return }
            var answer = full, sources: [String] = []
            if let r = full.range(of: "SOURCES:", options: .backwards) {
                sources = full[r.upperBound...].split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                answer = String(full[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            p.history.append((q, answer))
            if self.prefs.bool("vaultSave") {
                let at = p.isVideo && p.t != nil ? " (at \(fmt(p.t!)))" : ""
                var body = p.sel.isEmpty ? "" : "> " + p.sel.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
                body += answer
                if !sources.isEmpty { body += "\n\n*Sources: " + sources.joined(separator: "; ") + "*" }
                self.appendNote(p, heading: "Q: " + q + at, body: body)
                self.logDaily("❓ " + self.link(p) + ": " + q.replacingOccurrences(of: "\n", with: " "))
                self.call("vaultSaved", self.noteName(p) + ".md")
            }
            self.call("chatDone", ["text": answer, "sources": sources])
        })
    }

    /// Grep over the user's Naxus notes for the question's words; the best 3 notes give a short snippet each.
    func notesRecall(_ q: String, skip: String) -> String {
        let words = Set(q.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 5 })
        guard !words.isEmpty, let files = try? FileManager.default.contentsOfDirectory(at: prefs.vaultURL, includingPropertiesForKeys: nil) else { return "" }
        var hits: [(Int, String, String)] = []
        for f in files where f.pathExtension == "md" {
            let name = f.deletingPathExtension().lastPathComponent
            guard name != skip, name != "Naxus", let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            let lines = text.split(separator: "\n").filter { l in let low = l.lowercased(); return words.contains { low.contains($0) } }
            if lines.isEmpty { continue }
            let score = lines.reduce(0) { n, l in let low = l.lowercased(); return n + words.filter { low.contains($0) }.count }
            hits.append((score, name, lines.prefix(4).joined(separator: "\n").prefix(600).description))
        }
        return hits.sorted { $0.0 > $1.0 }.prefix(3).map { "[\($0.1)]\n\($0.2)" }.joined(separator: "\n\n")
    }

    /// What the Notes tab shows for the current page: the note's sections and how many terms and Q&As it holds.
    func noteInfo() -> [String: Any] {
        guard let p = cur, let text = try? String(contentsOf: noteFile(p.title), encoding: .utf8) else { return ["exists": false] }
        let heads = text.split(separator: "\n").filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }
        let terms = text.split(separator: "\n").filter { $0.contains(" :: ") }.count
        return ["exists": true, "name": noteName(p), "parts": Array(Set(heads.filter { !$0.hasPrefix("Q: ") })).sorted(),
                "terms": terms, "qa": heads.filter { $0.hasPrefix("Q: ") }.count]
    }

    /// The provider, server and model chosen in Settings → AI. "Fast" uses the fast model when one is set.
    func aiConfig() -> AIConfig {
        let fast = prefs.str("model") == "fast", quick = prefs.str("aiModelFast")
        return AIConfig(provider: prefs.str("provider"), baseURL: prefs.str("aiBase"),
                        model: fast && !quick.isEmpty ? quick : prefs.str("aiModel"), fast: fast)
    }
    /// What the AI settings page needs besides prefs: the provider list and whether a key is stored (never the key itself).
    func aiState() -> [String: Any] {
        ["presets": AI.presets, "hasKey": Keychain.get(prefs.str("provider")) != nil, "cli": Brain.claudePath != nil]
    }
    func lengthNote() -> String {
        switch prefs.str("length") { case "long": return "up to about 400 words"; case "medium": return "under 250 words"; default: return "under 120 words" }
    }
    func languageNote() -> String {
        let l = prefs.str("language"); return l.isEmpty ? "" : "\nAlways answer in \(l), whatever language the question or page is in."
    }

    func saveOverview(_ p: PageState, _ o: [String: Any]) {
        if let sm = o["summary"] as? String, !sm.isEmpty { appendNote(p, heading: "Summary", body: sm) }
        let secs = (o["sections"] as? [[String: Any]] ?? []).compactMap { x -> String? in
            guard let l = x["label"] as? String else { return nil }
            guard let t = x["t"] as? Double else { return "- " + l }
            if p.isVideo, let u = p.info["url"] as? String, let c = URLComponents(string: u), let v = c.queryItems?.first(where: { $0.name == "v" })?.value {
                return "- [\(fmt(t))](https://www.youtube.com/watch?v=\(v)&t=\(Int(t))s) \(l)"
            }
            return "- \(fmt(t)) \(l)"
        }
        if !secs.isEmpty { appendNote(p, heading: "Chapters", body: secs.joined(separator: "\n")) }
        let ms = (o["moments"] as? [[String: Any]] ?? []).compactMap { m -> String? in
            guard let n = m["name"] as? String, let sh = m["short"] as? String else { return nil }
            let at = (m["t"] as? Double).map { " (\(fmt($0)))" } ?? ""
            return "- **\(n)**\(at): \(sh)"
        }
        if !ms.isEmpty { appendNote(p, heading: "Moments", body: ms.joined(separator: "\n")) }
        // Flashcard lines for Obsidian Spaced Repetition (term :: definition).
        let terms = (o["moments"] as? [[String: Any]] ?? []).compactMap { m -> String? in
            guard m["k"] as? String == "term", let n = m["name"] as? String, let sh = m["short"] as? String else { return nil }
            return "\(n) :: \(sh)"
        }
        if !terms.isEmpty { appendNote(p, heading: "Terms", body: "#flashcards\n\n" + terms.joined(separator: "\n")) }
        call("vaultSaved", noteName(p) + ".md")
    }

    func saveNote(q: String, a: String) {
        guard let p = cur else { return }
        if prefs.bool("vaultSave"), p.history.contains(where: { $0.a == a }) { call("saved", noteName(p) + ".md"); return }
        let at = p.isVideo && p.t != nil ? " (at \(fmt(p.t!)))" : ""
        appendNote(p, heading: q + at, body: a)
        call("saved", noteName(p) + ".md")
    }

    // MARK: vault
    static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    static let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    func noteFile(_ title: String) -> URL { prefs.vaultURL.appendingPathComponent(cleanName(title) + ".md") }

    /// Hub note every page and daily note links to.
    func ensureHub() {
        let f = prefs.vaultURL.appendingPathComponent("Naxus.md")
        guard !FileManager.default.fileExists(atPath: f.path) else { return }
        let day = Naxus.dayFmt.string(from: Date())
        let t = """
        ---
        created: \(day)
        tags:
          - naxus
        ---
        # Naxus

        Notes Naxus writes while you browse: one note per page or video, plus a daily log of what you watched.

        """
        try? t.write(to: f, atomically: true, encoding: .utf8)
    }

    func ensureNote(_ p: PageState) {
        let dir = prefs.vaultURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ensureHub()
        let file = noteFile(p.title)
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        let day = Naxus.dayFmt.string(from: Date())
        let url = p.info["url"] as? String ?? ""
        let head = """
        ---
        categories:
          - "[[References]]"
        project: "[[Global]]"
        created: \(day)
        tags:
          - naxus
          - \(p.isVideo ? "video" : "reading")
        source: \(url)
        ---
        # \(p.title)

        Notes from [[Naxus]] while \(p.isVideo ? "watching" : "reading") \(url). Logged in [[Naxus \(day)]].


        """
        try? head.write(to: file, atomically: true, encoding: .utf8)
    }

    func appendNote(_ p: PageState, heading: String, body: String) {
        ensureNote(p)
        if let h = try? FileHandle(forWritingTo: noteFile(p.title)) {
            h.seekToEndOfFile(); h.write("## \(heading)\n\n\(body)\n\n".data(using: .utf8)!); try? h.close()
        }
    }

    func link(_ p: PageState) -> String { "[[\(noteName(p))]]" }

    /// One line in today's daily note, creating the note on first use.
    func logDaily(_ line: String) {
        guard prefs.bool("watchLog") || prefs.bool("vaultSave") else { return }
        let dir = prefs.vaultURL.appendingPathComponent("Daily")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ensureHub()
        let day = Naxus.dayFmt.string(from: Date())
        let file = dir.appendingPathComponent("Naxus \(day).md")
        if !FileManager.default.fileExists(atPath: file.path) {
            let head = """
            ---
            categories:
              - "[[References]]"
            project: "[[Global]]"
            created: \(day)
            tags:
              - naxus
              - daily
            ---
            # Naxus \(day)

            What I watched and asked with [[Naxus]].


            """
            try? head.write(to: file, atomically: true, encoding: .utf8)
        }
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile(); h.write("- \(Naxus.timeFmt.string(from: Date())) \(line)\n".data(using: .utf8)!); try? h.close()
        }
    }

    // MARK: watch log (a cheap poll, works with the panel closed)
    func watchPoll() {
        guard prefs.bool("watchLog") else { if !wKey.isEmpty { flushWatch() }; return }
        guard let b = frontBrowser() else { if !wKey.isEmpty { flushWatch() }; return }
        guard !watching, Date().timeIntervalSince(lastWatch) >= 5 else { return }
        watching = true; lastWatch = Date()
        let knownKey = wKey
        work.async { [weak self] in
            let priv = b.isPrivateWindow()
            let r = priv ? nil : b.run(PageJS.tick)
            DispatchQueue.main.async {
                guard let self else { return }
                self.watching = false
                guard case .success(let s)? = r, let d = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
                      let url = d["url"] as? String, !self.prefs.isBlocked(host: d["host"] as? String ?? "") else {
                    if !knownKey.isEmpty { self.flushWatch() }; return
                }
                let key = pageKey(b.bundleID, url)
                let now = Date()
                if key != self.wKey {
                    self.flushWatch()
                    self.wKey = key; self.wURL = url; self.wTitle = d["title"] as? String ?? url
                    self.wYT = d["yt"] as? Bool ?? false; self.wSecs = 0
                } else {
                    if let t = d["title"] as? String, !t.isEmpty { self.wTitle = t }
                    let playing = !(d["paused"] as? Bool ?? true)
                    if !self.wYT || playing { self.wSecs += min(now.timeIntervalSince(self.wAt), 8) }
                }
                self.wAt = now
            }
        }
    }

    func flushWatch() {
        defer { wKey = ""; wSecs = 0 }
        guard !wKey.isEmpty, wSecs >= (wYT ? 30 : 60) else { return }
        let f = noteFile(wTitle)
        let name = FileManager.default.fileExists(atPath: f.path) ? "[[\(cleanName(wTitle))]]" : "[\(wTitle.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")"))](\(wURL))"
        logDaily("\(wYT ? "▶" : "📖") \(name), \(wYT ? "watched" : "read") \(fmt(wSecs))")
    }

    func cleanName(_ t: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")
        return String(t.components(separatedBy: bad).joined(separator: " ").prefix(80)).trimmingCharacters(in: .whitespaces)
    }

    func noteName(_ p: PageState) -> String { cleanName(p.title) }

    // MARK: Swift → panel
    func pagePayload(_ p: PageState) -> [String: Any] {
        let text = p.info["text"] as? String ?? ""
        var d: [String: Any] = [
            "title": p.title, "host": p.info["host"] as? String ?? "", "url": p.info["url"] as? String ?? "",
            "kind": p.isVideo ? "video" : "page", "browser": browser?.name ?? "",
            "words": text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count,
            "heads": (p.info["heads"] as? [String] ?? []).count, "sel": p.sel,
            "note": prefs.vaultURL.lastPathComponent + "/" + noteName(p) + ".md",
        ]
        if let v = p.info["video"] as? [String: Any] { d["dur"] = v["dur"] ?? 0; d["t"] = p.t ?? 0 }
        d["key"] = p.key; d["lang"] = p.lang
        return d
    }

    func pushSources(_ p: PageState) {
        call("setStatus", ["tx": p.txStatus, "lines": p.segs.count, "ov": p.ovStatus])
    }

    func pushAll() {
        guard let p = cur else { return }
        call("reset", pagePayload(p)); pushSources(p)
        if let o = p.overview { call("setOverview", o) } else if !p.ovText.isEmpty { call("overviewPart", p.ovText) }
        call("restoreChat", p.history.map { ["q": $0.q, "a": $0.a] })
    }

    /// Opens a web address in the browser Naxus is attached to (http and https only).
    func openInBrowser(_ url: String) {
        guard url.hasPrefix("https://") || url.hasPrefix("http://"), let b = browser else { return }
        let pr = Process(); pr.executableURL = URL(fileURLWithPath: "/usr/bin/open"); pr.arguments = ["-b", b.bundleID, url]; try? pr.run()
    }

    /// A dot on the bookmark: something is waiting (a new moment, cards due).
    func setAttention(_ on: Bool) { bookmark.hasNew = on }

    func copyText(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    func call(_ fn: String, _ args: Any...) {
        call(fn, list: args)
    }

    private func call(_ fn: String, list args: [Any]) {
        guard webReady else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.call(fn, list: args) }; return
        }
        // Sent as an array so strings, numbers and bools serialize too; spread back in JS.
        guard let d = try? JSONSerialization.data(withJSONObject: args), let json = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("naxus.\(fn)(...\(json))", completionHandler: nil)
    }

    // MARK: panel → Swift
    func userContentController(_ u: WKUserContentController, didReceive msg: WKScriptMessage) {
        guard let d = msg.body as? [String: Any], let type = d["type"] as? String else { return }
        switch type {
        case "ask": if let q = d["q"] as? String { ask(q) }
        case "close": close()
        case "resize":
            if let w = (d["w"] as? NSNumber)?.doubleValue {
                dragW = CGFloat(w); follow()
                if d["done"] as? Bool == true { prefs.set(["panelWidth": Int(dragW ?? 0)]); dragW = nil }
            }
        case "opennote":
            if let k = d["key"] as? String, let p = history.items.first(where: { $0["key"] as? String == k })?["note"] as? String,
               let enc = p.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let u = URL(string: "obsidian://open?path=" + enc) {
                NSWorkspace.shared.open(u)
            }
        case "seek":
            if let t = (d["t"] as? NSNumber)?.doubleValue, let b = browser { work.async { _ = b.run(PageJS.seek(t)) } }
        case "save": saveNote(q: d["q"] as? String ?? "", a: d["a"] as? String ?? "")
        case "copy":
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d["text"] as? String ?? "", forType: .string)
        case "newchat": cur?.history = []
        case "settings": showSettings()
        case "history": call("setHistory", history.items); call("setNote", noteInfo())
        case "opencurnote":
            if let p = cur, let enc = noteFile(p.title).path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let u = URL(string: "obsidian://open?path=" + enc) { NSWorkspace.shared.open(u) }
        case "clearhistory": clearHistory()
        case "opennotefile":
            // A note found by search, by file name; only files that exist inside the notes folder open.
            if let n = d["name"] as? String, !n.contains("..") {
                let base = n.hasSuffix(".md") ? String(n.dropLast(3)) : n
                let found = [base + ".md", "Daily/" + base + ".md"].map { prefs.vaultURL.appendingPathComponent($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
                if let f = found, let enc = f.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let u = URL(string: "obsidian://open?path=" + enc) {
                    if !NSWorkspace.shared.open(u) { NSWorkspace.shared.open(f) }
                }
            }
        case "savesel": if let t = d["text"] as? String { saveNote(q: "Selection", a: "> " + t.replacingOccurrences(of: "\n", with: "\n> ")) }
        case "openurl": if let u = d["url"] as? String { openInBrowser(u); close() }
        case "block":
            if let h = cur?.info["host"] as? String, !h.isEmpty {
                prefsChanged(["blocked": prefs.blocked + [h]]); pages[cur!.key] = nil; cur = nil; call("blocked", h)
            }
        case "unblock":
            if let h = d["host"] as? String { prefsChanged(["blocked": prefs.blocked.filter { $0 != h }]); refreshPage() }
        case "retry":
            if let p = cur { p.brain.cancel(); pages[p.key] = nil; cur = nil }
            showReading("")
            refreshPage()
        default:
            // Everything else belongs to a learning tool ("explain.*", "verify.*", "cards.*", "recall.*", "lang.*").
            for f in features where f.handle(type, d) { break }
        }
    }
}

let app = NSApplication.shared
let delegate = Naxus()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
