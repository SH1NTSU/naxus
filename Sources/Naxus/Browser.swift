import AppKit
import ApplicationServices

/// The browsers Naxus can attach to, and how to run JavaScript in their active tab.
struct BrowserApp {
    let bundleID: String
    let name: String          // AppleScript application name
    let pid: pid_t

    static let known: [String: String] = [
        "com.google.Chrome": "Google Chrome",
        "com.brave.Browser": "Brave Browser",
        "com.apple.Safari": "Safari",
    ]

    static func front() -> BrowserApp? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, let name = known[id] else { return nil }
        return BrowserApp(bundleID: id, name: name, pid: app.processIdentifier)
    }

    var isSafari: Bool { bundleID == "com.apple.Safari" }

    /// Frame of the browser's focused window in Cocoa screen coordinates (origin bottom-left).
    func windowFrame() -> NSRect? {
        let app = AXUIElementCreateApplication(pid)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let w = win else { return nil }
        let window = w as! AXUIElement
        var posV: CFTypeRef?, sizeV: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posV) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeV) == .success
        else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posV as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeV as! AXValue, .cgSize, &size)
        // AX uses top-left origin of the primary screen; flip to Cocoa.
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: pos.x, y: primaryH - pos.y - size.height, width: size.width, height: size.height)
    }

    /// Chrome and Brave expose a window's mode; Safari has no such property, so its private windows can't be told apart.
    func isPrivateWindow() -> Bool {
        guard !isSafari else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "tell application \"\(name)\" to return mode of front window"]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return false }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "incognito"
    }

    enum JSError: Error { case jsDisabled, failed(String) }

    /// Runs `js` in the active tab and returns its string result. Blocking: call off the main thread.
    func run(_ js: String) -> Result<String, JSError> {
        let tell = isSafari
            ? "tell application \"Safari\" to do JavaScript (item 1 of argv) in current tab of front window"
            : "tell application \"\(name)\" to tell active tab of front window to execute javascript (item 1 of argv)"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv", "-e", tell, "-e", "end run", js]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        do { try p.run() } catch { return .failure(.failed(error.localizedDescription)) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? ""
            if msg.contains("JavaScript") || msg.contains("turned off") { return .failure(.jsDisabled) }
            return .failure(.failed(msg.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return .success((String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// JavaScript snippets run inside the tab. Each returns a string (JSON where structured).
enum PageJS {
    static let read = """
    (()=>{const L=location,yt=/(^|\\.)youtube\\.com$/.test(L.hostname)&&L.pathname==='/watch';\
    const v=document.querySelector('video');const sel=String(getSelection()).trim().slice(0,2000);\
    let root=document.querySelector('article')||document.querySelector('main')||document.body;\
    let text=(root.innerText||'').replace(/\\n{3,}/g,'\\n\\n').trim();if(text.length<500)text=document.body.innerText.trim();\
    const heads=[...root.querySelectorAll('h1,h2,h3')].map(h=>h.innerText.trim()).filter(Boolean).slice(0,30);\
    let title=document.title.replace(/^\\(\\d+\\) /,'').replace(/ - YouTube$/,'');\
    if(yt){const d=document.querySelector('#description-inline-expander')||document.querySelector('#description');text='DESCRIPTION: '+(d?d.innerText.slice(0,3000):'');}\
    return JSON.stringify({url:L.href,host:L.hostname.replace(/^www\\./,''),title,text:text.slice(0,60000),sel,heads,\
    video:v&&v.duration?{t:v.currentTime,dur:v.duration,paused:v.paused}:null,yt})})()
    """

    static let startTranscript = """
    (()=>{window.__nxTx=null;(async()=>{try{const p=document.querySelector('#movie_player');\
    const pr=p&&p.getPlayerResponse?p.getPlayerResponse():window.ytInitialPlayerResponse;\
    const tr=(pr&&pr.captions&&pr.captions.playerCaptionsTracklistRenderer&&pr.captions.playerCaptionsTracklistRenderer.captionTracks)||[];\
    const tk=tr.find(t=>t.kind!=='asr')||tr[0];let segs=[];\
    if(tk){try{const s=await (await fetch(tk.baseUrl+'&fmt=json3')).text();if(s){const j=JSON.parse(s);\
    segs=(j.events||[]).filter(e=>e.segs).map(e=>[e.tStartMs/1000,e.segs.map(x=>x.utf8).join('').replace(/\\n/g,' ').trim()]).filter(x=>x[1]);}}catch(e){}}\
    if(!segs.length){const b=document.querySelector('ytd-video-description-transcript-section-renderer button');\
    if(b){b.click();const q='ytd-transcript-segment-renderer, transcript-segment-view-model';\
    for(let i=0;i<40&&!document.querySelector(q);i++)await new Promise(r=>setTimeout(r,250));\
    segs=[...document.querySelectorAll(q)].map(e=>{const raw=e.innerText.trim().split('\\n').map(s=>s.trim()).filter(Boolean);\
    const ts=raw.find(s=>/^\\d+(:\\d\\d)+$/.test(s))||'0:00';let s=0;for(const n of ts.split(':'))s=s*60+Number(n);\
    return[s,raw.filter(x=>x!==ts&&!/^\\d+ (second|minute)/.test(x)).join(' ')]}).filter(x=>x[1]);\
    const c=document.querySelector('ytd-engagement-panel-section-list-renderer[target-id*="transcript"] #visibility-button button');if(c)c.click();}}\
    window.__nxTx=JSON.stringify({lang:tk?tk.languageCode:'',segs});}catch(e){window.__nxTx=JSON.stringify({err:String(e),segs:[]})}})();return 'ok'})()
    """

    static let pollTranscript = "window.__nxTx||''"

    static let tick = """
    (()=>{const v=document.querySelector('video');return JSON.stringify({url:location.href,title:document.title,host:location.hostname,\
    yt:/youtube\\.com$/.test(location.hostname)&&location.pathname==='/watch',t:v&&v.duration?v.currentTime:null,paused:v?v.paused:true,sel:String(getSelection()).trim().slice(0,2000)})})()
    """

    static func seek(_ t: Double) -> String {
        "(()=>{const v=document.querySelector('video');if(v){v.currentTime=\(t);v.play()}return 'ok'})()"
    }
}
