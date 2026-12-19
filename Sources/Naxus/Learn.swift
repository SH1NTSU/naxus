import Foundation

/// A learning tool built into the panel (explain-on-select, verify, flashcards, recall search, language mode).
/// Each one is a class in its own file that talks to the panel through `app.send` and to the model
/// through `app.aiJSON` / `app.aiStream`, so no feature knows which AI provider is in use.
protocol LearnFeature: AnyObject {
    /// A message posted by the panel (`NX.send(type, {...})`). Return true if this feature owns the type.
    func handle(_ type: String, _ d: [String: Any]) -> Bool
    /// The panel now shows this page (nil: blocked site, private window, or nothing readable).
    func pageChanged(_ p: PageState?)
    /// Captions for a video finished loading (`p.segs`, `p.lang`); also called when there are none.
    func transcriptReady(_ p: PageState)
    /// The overview (summary, sections, moments) for the page arrived in `p.overview`.
    func overviewReady(_ p: PageState)
    /// About once a second while the panel is open: `p.t` and `p.sel` are fresh.
    func tick(_ p: PageState)
    func prefsChanged()
    func panelOpened()
    /// The user cleared their history: drop anything this feature kept about pages.
    func historyCleared()
}

extension LearnFeature {
    func handle(_ type: String, _ d: [String: Any]) -> Bool { false }
    func pageChanged(_ p: PageState?) {}
    func transcriptReady(_ p: PageState) {}
    func overviewReady(_ p: PageState) {}
    func tick(_ p: PageState) {}
    func prefsChanged() {}
    func panelOpened() {}
    func historyCleared() {}
}

extension Naxus {
    /// Swift → panel for the learning tools: arrives in the panel as `NX.on('msg:<name>', payload => …)`.
    func send(_ name: String, _ payload: Any) { call("learn", ["name": name, "data": payload]) }

    /// The AI settings for a learning call. `fast` asks for the provider's quick model, for small jobs.
    func learnConfig(fast: Bool) -> AIConfig {
        guard fast else { return aiConfig() }
        let quick = prefs.str("aiModelFast")
        return AIConfig(provider: prefs.str("provider"), baseURL: prefs.str("aiBase"),
                        model: quick.isEmpty ? prefs.str("aiModel") : quick, fast: true)
    }

    /// One streamed AI call through the provider chosen in Settings. `id` names the call: starting
    /// another with the same id cancels the first. Callbacks run on the main thread.
    func aiStream(id: String, system: String, prompt: String, fast: Bool = false,
                  onDelta: @escaping (String) -> Void, onDone: @escaping (String?, String?) -> Void) {
        learnBrains[id]?.cancel()
        let brain = Brain()
        learnBrains[id] = brain
        brain.ask(prompt: prompt, system: system + languageNote(), config: learnConfig(fast: fast), onDelta: { [weak self, weak brain] d in
            guard let self, let brain, self.learnBrains[id] === brain else { return }
            onDelta(d)
        }, onDone: { [weak self, weak brain] full, err in
            guard let self, let brain, self.learnBrains[id] === brain else { return }
            self.learnBrains[id] = nil
            onDone(full, err)
        })
    }

    /// One AI call that must answer with a JSON object. `done` gets the object, or nil and a message.
    func aiJSON(id: String, system: String, prompt: String, fast: Bool = false,
                done: @escaping ([String: Any]?, String?) -> Void) {
        let sys = system + "\nReply with ONLY one JSON object. No prose before or after it, no code fences."
        aiStream(id: id, system: sys, prompt: prompt, fast: fast, onDelta: { _ in }, onDone: { full, err in
            guard let full else { done(nil, err ?? "No answer."); return }
            if let o = Naxus.jsonObject(in: full) { done(o, nil) } else { done(nil, "The model didn't answer in the expected format. Try again.") }
        })
    }

    func cancelAI(id: String) { learnBrains[id]?.cancel(); learnBrains[id] = nil }

    /// The first JSON object found in a model answer (models sometimes wrap it in text or fences).
    static func jsonObject(in s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any]
    }

    /// The language the user wants explanations in ("English" when they left the setting empty).
    var userLanguage: String { let l = prefs.str("language"); return l.isEmpty ? "English" : l }

    /// A link back to the page, at second `t` for YouTube videos.
    func pageLink(_ p: PageState, t: Double? = nil) -> String {
        let u = p.info["url"] as? String ?? ""
        guard p.isVideo, let t, let c = URLComponents(string: u),
              let v = c.queryItems?.first(where: { $0.name == "v" })?.value else { return u }
        return "https://www.youtube.com/watch?v=\(v)&t=\(Int(t))s"
    }

    func clearHistory() { history.clear(); features.forEach { $0.historyCleared() } }
}

/// A small JSON file in Application Support/Naxus, read once and written atomically.
enum LearnFile {
    static func url(_ name: String) -> URL { Prefs.dir.appendingPathComponent(name) }
    static func read(_ name: String) -> Any? {
        guard let d = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
    static func write(_ name: String, _ value: Any) {
        guard JSONSerialization.isValidJSONObject(value), let d = try? JSONSerialization.data(withJSONObject: value) else { return }
        try? d.write(to: url(name), options: .atomic)
    }
}
