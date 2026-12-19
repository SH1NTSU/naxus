import Foundation

/// User settings, one JSON file in Application Support. Stored as a plain dictionary so the
/// Settings window (web) and Swift read the same keys.
final class Prefs {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Naxus")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let file = dir.appendingPathComponent("prefs.json")

    static let defaults: [String: Any] = [
        "theme": "Cursor Dark", "accent": "", "radius": -1, "density": "comfortable", "font": "",
        "hotkey": "N", "launchAtLogin": false, "pill": true,
        "browsers": ["chrome": true, "brave": true, "safari": true],
        "model": "smart", "length": "short", "language": "",
        "provider": "claude-cli", "aiBase": "", "aiModel": "", "aiModelFast": "",
        "vault": "~/Documents/Naxus", "vaultSave": true, "watchLog": true, "panelWidth": 0,
        "buttonSide": "right", "buttonPos": 0.1,   // where the bookmark sits: window edge, and 0 (top) to 1 (bottom)
        "blocked": ["mail.google.com", "outlook.live.com", "outlook.office.com", "mail.proton.me",
                    "paypal.com", "revolut.com", "wise.com", "chase.com", "bankofamerica.com",
                    "accounts.google.com", "1password.com", "bitwarden.com"],
        "onboarded": false,
        // Learning tools
        "library": true,        // keep the text of pages and transcripts on this Mac so they can be searched later
        "verifyWeb": true,      // Verify looks the claim up on Wikipedia to cite real sources
        "dailyCards": 5,        // cards in the daily review
        "langMode": "auto",     // language mode on foreign-language videos: auto | on | off
    ]

    private(set) var values: [String: Any]

    init() {
        var v = Prefs.defaults
        if let d = try? Data(contentsOf: Prefs.file), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            for (k, x) in o { v[k] = x }
        }
        values = v
    }

    func set(_ patch: [String: Any], save write: Bool = true) {
        for (k, x) in patch { values[k] = x }
        if write { save() }
    }

    func save() {
        if let d = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: Prefs.file, options: .atomic)
        }
    }

    subscript(_ k: String) -> Any? { values[k] }
    func bool(_ k: String) -> Bool { values[k] as? Bool ?? false }
    func str(_ k: String) -> String { values[k] as? String ?? "" }
    var blocked: [String] { values["blocked"] as? [String] ?? [] }

    func isBlocked(host: String) -> Bool {
        let h = host.lowercased()
        return blocked.contains { let b = $0.lowercased().trimmingCharacters(in: .whitespaces); return !b.isEmpty && (h == b || h.hasSuffix("." + b)) }
    }

    func browserOn(_ bundleID: String) -> Bool {
        let b = values["browsers"] as? [String: Bool] ?? [:]
        switch bundleID {
        case "com.google.Chrome": return b["chrome"] ?? true
        case "com.brave.Browser": return b["brave"] ?? true
        case "com.apple.Safari": return b["safari"] ?? true
        default: return false
        }
    }

    var vaultURL: URL {
        let p = str("vault").isEmpty ? str("vault") : (str("vault") as NSString).expandingTildeInPath
        return URL(fileURLWithPath: p.isEmpty ? NSHomeDirectory() + "/Documents/Naxus" : p)
    }
}

/// Pages you used Naxus on, newest first, kept on disk (summary only, no page text).
final class HistoryStore {
    static let file = Prefs.dir.appendingPathComponent("history.json")
    private(set) var items: [[String: Any]] = []

    init() {
        if let d = try? Data(contentsOf: HistoryStore.file), let o = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { items = o }
    }

    func touch(key: String, title: String, host: String, url: String, video: Bool, summary: String? = nil, note: String? = nil) {
        var e = items.first { $0["key"] as? String == key } ?? [:]
        items.removeAll { $0["key"] as? String == key }
        e["key"] = key; e["title"] = title; e["host"] = host; e["url"] = url; e["video"] = video
        e["at"] = Date().timeIntervalSince1970
        if let s = summary { e["summary"] = s }
        if let n = note { e["note"] = n }
        items.insert(e, at: 0)
        if items.count > 200 { items.removeLast(items.count - 200) }
        save()
    }

    func clear() { items = []; save() }
    func remove(key: String) { items.removeAll { $0["key"] as? String == key }; save() }

    private func save() {
        if let d = try? JSONSerialization.data(withJSONObject: items) { try? d.write(to: HistoryStore.file, options: .atomic) }
    }
}
