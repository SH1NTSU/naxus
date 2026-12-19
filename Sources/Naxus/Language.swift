import Foundation

/// Language mode: on a video whose captions are in a language you are learning, the panel follows
/// the current caption line, explains it (translation, words, grammar, pronunciation) and keeps the
/// words you save in a vocabulary list that also feeds the flashcards and, optionally, the vault.
final class LanguageFeature: LearnFeature {
    unowned let app: Naxus
    /// Saved words, newest first (`vocab.json`).
    private var vocab: [[String: Any]]
    /// Explanations and word lookups already paid for, by page + line (+ word). Memory only.
    private var cache: [String: [String: Any]] = [:]
    /// File writes (vocab.json, the vault note) happen here, in order, off the main thread.
    private let io = DispatchQueue(label: "naxus.lang.io")

    private static let file = "vocab.json"
    private static let maxLines = 6000
    private static let maxCache = 400

    init(app: Naxus) {
        self.app = app
        vocab = (LearnFile.read(LanguageFeature.file) as? [[String: Any]]) ?? []
    }

    // MARK: hooks

    func pageChanged(_ p: PageState?) {
        guard let p else { app.cancelAI(id: "lang"); app.cancelAI(id: "lang.word"); return }
        sendState(p)
    }

    func transcriptReady(_ p: PageState) { if app.cur === p { sendState(p) } }

    /// The panel may have been rebuilt while it was closed, so it gets the state again.
    func panelOpened() { if let p = app.cur { sendState(p) } }

    /// `langMode` or the user's language may have changed; only bother the panel when the answer did.
    func prefsChanged() {
        guard let p = app.cur else { return }
        if decide(p).on != (p.extra["lang.sent"] as? Bool ?? false) { sendState(p) }
    }

    func historyCleared() { cache = [:] }

    func handle(_ type: String, _ d: [String: Any]) -> Bool {
        guard type.hasPrefix("lang.") else { return false }
        switch type {
        case "lang.toggle": toggle()
        case "lang.explain": explain(d)
        case "lang.word": word(d)
        case "lang.save": save(d)
        case "lang.vocab": sendVocab(d["lang"] as? String)
        case "lang.forget": forget(lang: d["lang"] as? String ?? "", lemma: d["lemma"] as? String ?? "")
        default: break
        }
        return true
    }

    // MARK: activation

    /// Whether language mode is on for this page, and whether the user may switch it for this video.
    /// A per-video choice (⌘K "Language mode") wins over the setting, except when the setting is "off".
    private func decide(_ p: PageState) -> (on: Bool, canToggle: Bool) {
        guard p.isVideo, !p.segs.isEmpty else { return (false, false) }
        let mode = app.prefs.str("langMode")
        if mode == "off" { return (false, false) }
        if let choice = p.extra["lang.on"] as? Bool { return (choice, true) }
        if mode == "on" { return (true, true) }
        let cap = LanguageFeature.base(p.lang), mine = LanguageFeature.code(forName: app.userLanguage)
        return (!cap.isEmpty && !mine.isEmpty && cap != mine, true)
    }

    private func sendState(_ p: PageState, note: String = "") {
        let s = decide(p), lang = LanguageFeature.base(p.lang)
        p.extra["lang.sent"] = s.on
        var out: [String: Any] = ["on": s.on, "lang": lang, "langName": LanguageFeature.name(lang),
                                  "canToggle": s.canToggle, "key": p.key]
        if !note.isEmpty { out["note"] = note }
        if s.on {
            out["lines"] = p.segs.prefix(LanguageFeature.maxLines).map { [$0.0, $0.1] as [Any] }
            let mine = vocab.filter { $0["lang"] as? String == lang }
            out["count"] = mine.count
            // Lower-cased forms of the saved words, so the panel can mark them in the caption line.
            out["known"] = Array(Set(mine.prefix(3000).flatMap { e in
                [e["w"] as? String ?? "", e["lemma"] as? String ?? ""].map { $0.lowercased() }.filter { !$0.isEmpty }
            }))
        }
        app.send("lang.state", out)
    }

    private func toggle() {
        guard let p = app.cur else { return }
        let s = decide(p)
        guard s.canToggle else {
            let why = !p.isVideo ? "Language mode works on videos with captions."
                : p.segs.isEmpty ? (p.txStatus == "load" ? "Still reading the captions." : "This video has no captions to follow.")
                : "Language mode is switched off in Settings."
            sendState(p, note: why); return
        }
        p.extra["lang.on"] = !s.on
        sendState(p, note: s.on ? "Language mode off for this video" : "Language mode on")
    }

    // MARK: explaining

    private func cacheKey(_ p: PageState, _ t: Double, _ w: String = "") -> String {
        p.key + "|" + String(Int((t * 10).rounded())) + "|" + w.lowercased()
    }

    private func remember(_ key: String, _ value: [String: Any]) {
        if cache.count >= LanguageFeature.maxCache { cache = [:] }
        cache[key] = value
    }

    /// How the model should describe the language of the captions.
    private func subject(_ p: PageState) -> String {
        let n = LanguageFeature.name(LanguageFeature.base(p.lang))
        return n.isEmpty ? "a foreign language (work out which from the line)" : n
    }

    private static let entryShape = "{\"w\": the word or expression exactly as it appears in the line, \"lemma\": its dictionary form, " +
        "\"pos\": short part of speech, \"meaning\": what it means in this context, " +
        "\"say\": pronunciation help: a romanisation (pinyin, romaji, ...) when the script is not Latin, otherwise IPA or a short stress or sound hint, or \"\"}"

    private func explain(_ d: [String: Any]) {
        guard let p = app.cur, let t = (d["t"] as? NSNumber)?.doubleValue else { return }
        let text = clip(d["text"] as? String ?? "", 500)
        guard !text.isEmpty else { return }
        let key = cacheKey(p, t)
        if d["force"] as? Bool != true, let hit = cache[key] {
            app.send("lang.explained", ["t": t, "ok": true, "data": hit]); return
        }
        let me = app.userLanguage
        let system = "You are a patient language teacher. A learner whose language is \(me) is watching a video with captions in \(subject(p)). " +
            "Explain one caption line so they understand it and learn from it. Write every explanation in \(me); quote words from the line unchanged."
        let prompt = """
        Video: \(clip(p.title, 160))
        Line before: \(clip(d["prev"] as? String ?? "", 300))
        LINE TO EXPLAIN: \(text)
        Line after: \(clip(d["next"] as? String ?? "", 300))

        Answer with this JSON object:
        {"translation": a natural translation of the line into \(me),
         "literal": a word-for-word gloss when it helps to see the structure, otherwise "",
         "words": [\(LanguageFeature.entryShape)],
         "grammar": [{"point": name of the pattern, "note": one sentence on how it works in this line}],
         "level": CEFR level of the line (A1 to C2) or ""}
        "words": the 3 to 7 words or expressions a learner most needs here; skip trivial ones (articles, names, words that are the same in \(me)).
        "grammar": 0 to 2 points, only what is really worth noticing. Captions are often cut mid-sentence: explain what is there.
        """
        app.aiJSON(id: "lang", system: system, prompt: prompt, fast: true) { [weak self, weak p] o, err in
            // The answer may arrive after the user moved to another tab: keep it, but don't show it there.
            guard let self, let p else { return }
            let here = self.app.cur === p
            guard let o else { if here { self.app.send("lang.explained", ["t": t, "ok": false, "err": err ?? "No answer."]) }; return }
            let data = self.cleanExplanation(o)
            guard !(data["translation"] as? String ?? "").isEmpty else {
                if here { self.app.send("lang.explained", ["t": t, "ok": false, "err": "The model didn't answer in the expected format. Try again."]) }; return
            }
            self.remember(key, data)
            if here { self.app.send("lang.explained", ["t": t, "ok": true, "data": data]) }
        }
    }

    private func word(_ d: [String: Any]) {
        guard let p = app.cur, let t = (d["t"] as? NSNumber)?.doubleValue else { return }
        let w = clip(d["w"] as? String ?? "", 60), line = clip(d["line"] as? String ?? "", 500)
        guard !w.isEmpty else { return }
        let key = cacheKey(p, t, w)
        if d["force"] as? Bool != true, let hit = cache[key] {
            app.send("lang.worded", ["t": t, "w": w, "ok": true, "entry": hit]); return
        }
        let me = app.userLanguage
        let system = "You are a concise bilingual dictionary for a learner whose language is \(me). The word comes from a video caption in \(subject(p)). " +
            "Write the meaning and part of speech in \(me)."
        let prompt = """
        Word: \(w)
        In the line: \(line)

        Answer with this JSON object, for the word as it is used in this line (if it is part of a fixed expression there, give the expression):
        \(LanguageFeature.entryShape)
        """
        app.aiJSON(id: "lang.word", system: system, prompt: prompt, fast: true) { [weak self, weak p] o, err in
            guard let self, let p, self.app.cur === p else { return }
            guard let o else { self.app.send("lang.worded", ["t": t, "w": w, "ok": false, "err": err ?? "No answer."]); return }
            guard var e = self.cleanEntry(o["entry"] as? [String: Any] ?? o, fallbackWord: w), !(e["meaning"] as? String ?? "").isEmpty else {
                self.app.send("lang.worded", ["t": t, "w": w, "ok": false, "err": "The model didn't answer in the expected format. Try again."]); return
            }
            if (e["w"] as? String ?? "").isEmpty { e["w"] = w }
            self.remember(key, e)
            self.app.send("lang.worded", ["t": t, "w": w, "ok": true, "entry": e])
        }
    }

    // MARK: model output is untrusted: keep only the fields we know, as short strings

    private func clip(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) : t
    }

    private func str(_ o: [String: Any], _ k: String, _ n: Int) -> String { clip(o[k] as? String ?? "", n) }

    private func cleanEntry(_ o: [String: Any], fallbackWord: String = "") -> [String: Any]? {
        var w = str(o, "w", 60)
        if w.isEmpty { w = clip(fallbackWord, 60) }
        guard !w.isEmpty else { return nil }
        var say = str(o, "say", 80)
        // Models like to wrap IPA in slashes or brackets; the panel adds its own.
        if say.count > 2, let a = say.first, let b = say.last, (a == "/" && b == "/") || (a == "[" && b == "]") {
            say = String(say.dropFirst().dropLast())
        }
        let lemma = str(o, "lemma", 60)
        return ["w": w, "lemma": lemma.isEmpty ? w : lemma, "pos": str(o, "pos", 24), "meaning": str(o, "meaning", 240), "say": say]
    }

    private func cleanExplanation(_ o: [String: Any]) -> [String: Any] {
        let words = (o["words"] as? [Any] ?? []).prefix(8).compactMap { x -> [String: Any]? in
            guard let d = x as? [String: Any] else { return nil }
            return cleanEntry(d)
        }
        let grammar = (o["grammar"] as? [Any] ?? []).prefix(3).compactMap { x -> [String: Any]? in
            guard let d = x as? [String: Any] else { return nil }
            let point = str(d, "point", 80), note = str(d, "note", 400)
            return point.isEmpty && note.isEmpty ? nil : ["point": point, "note": note]
        }
        return ["translation": str(o, "translation", 600), "literal": str(o, "literal", 600),
                "words": words, "grammar": grammar, "level": str(o, "level", 6)]
    }

    // MARK: vocabulary

    private func same(_ e: [String: Any], _ lang: String, _ lemma: String) -> Bool {
        e["lang"] as? String == lang && (e["lemma"] as? String ?? "").lowercased() == lemma.lowercased()
    }

    private func count(_ lang: String) -> Int { vocab.filter { $0["lang"] as? String == lang }.count }

    private func persist() {
        let snapshot = vocab
        io.async { LearnFile.write(LanguageFeature.file, snapshot) }
    }

    private func save(_ d: [String: Any]) {
        guard let p = app.cur, let raw = d["entry"] as? [String: Any], var e = cleanEntry(raw) else {
            app.send("lang.saved", ["ok": false, "dup": false, "count": 0]); return
        }
        let t = (d["t"] as? NSNumber)?.doubleValue ?? p.t
        let lang = LanguageFeature.base(p.lang)
        let lemma = e["lemma"] as? String ?? "", w = e["w"] as? String ?? ""
        let meaning = e["meaning"] as? String ?? "", say = e["say"] as? String ?? "", pos = e["pos"] as? String ?? ""
        if vocab.contains(where: { same($0, lang, lemma) }) {
            app.send("lang.saved", ["ok": true, "dup": true, "count": count(lang), "w": w, "lemma": lemma, "lang": lang]); return
        }
        let example = clip(raw["example"] as? String ?? "", 300)
        let url = app.pageLink(p, t: t)
        var source: [String: Any] = ["title": clip(p.title, 200), "url": url]
        if let t { source["t"] = t }
        e["lang"] = lang; e["example"] = example; e["source"] = source
        e["added"] = Date().timeIntervalSince1970
        vocab.insert(e, at: 0)
        persist()

        var back = meaning
        if !say.isEmpty { back += "\n/\(say)/" }
        if !example.isEmpty { back += "\n" + clip(example, 160) }
        app.cards.add(front: lemma, back: back, kind: "vocab", page: p, t: t)

        if app.prefs.bool("vaultSave") {
            let name = LanguageFeature.name(lang)
            var line = "- **\(md(lemma))**"
            if !pos.isEmpty { line += " (\(md(pos)))" }
            if !say.isEmpty { line += " /\(md(say))/" }
            line += " : \(md(meaning))"
            if !line.hasSuffix(".") { line += "." }
            if !example.isEmpty { line += " _\(md(example))_" }
            if url.hasPrefix("http") { line += " [\(t.map { fmt($0) } ?? "source")](\(url.replacingOccurrences(of: ")", with: "%29")))" }
            appendToVault(language: name.isEmpty ? "Other" : name, line: line)
        }
        app.send("lang.saved", ["ok": true, "dup": false, "count": count(lang), "w": w, "lemma": lemma, "lang": lang])
    }

    /// Keeps a caption or a model string from breaking the one-line Markdown entry.
    private func md(_ s: String) -> String {
        var out = s
        for ch in ["*", "_", "[", "]", "`"] { out = out.replacingOccurrences(of: ch, with: "") }
        return out
    }

    /// One line per word in `Vocabulary (<Language>).md` at the top of the vault, created on first use.
    private func appendToVault(language: String, line: String) {
        let title = "Vocabulary (\(app.cleanName(language)))"
        let dir = app.prefs.vaultURL
        io.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent(title + ".md")
            var text = (try? String(contentsOf: file, encoding: .utf8))
                ?? "# \(title)\n\nWords saved from videos with Naxus language mode. They are also in your flashcards.\n\n"
            if !text.hasSuffix("\n") { text += "\n" }
            text += line + "\n"
            try? text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    private func sendVocab(_ lang: String?) {
        let code = lang.map { LanguageFeature.base($0) }
        let mine = code == nil ? vocab : vocab.filter { $0["lang"] as? String == code }
        app.send("lang.vocablist", ["lang": code ?? "", "count": mine.count, "items": Array(mine.prefix(200))])
    }

    /// Removes the word from the list. The flashcard and the line in the vault note stay: they are the user's.
    private func forget(lang: String, lemma: String) {
        let code = LanguageFeature.base(lang)
        guard !lemma.isEmpty else { return }
        vocab.removeAll { same($0, code, lemma) }
        persist()
        sendVocab(code)
    }

    // MARK: language names and codes

    /// ISO 639-1 code, English name, then other spellings people type in Settings (lower case).
    private static let table: [(code: String, name: String, also: [String])] = [
        ("en", "English", ["angielski", "inglés", "ingles", "anglais", "englisch"]),
        ("es", "Spanish", ["español", "espanol", "castellano", "castilian", "hiszpański"]),
        ("fr", "French", ["français", "francais", "francuski"]),
        ("de", "German", ["deutsch", "niemiecki"]),
        ("it", "Italian", ["italiano", "włoski"]),
        ("pt", "Portuguese", ["português", "portugues", "brazilian", "portugalski"]),
        ("nl", "Dutch", ["nederlands", "flemish", "vlaams"]),
        ("pl", "Polish", ["polski", "po polsku"]),
        ("ru", "Russian", ["русский", "russkiy", "rosyjski"]),
        ("uk", "Ukrainian", ["українська", "ukraiński"]),
        ("cs", "Czech", ["čeština", "cestina", "česky"]),
        ("sk", "Slovak", ["slovenčina", "slovencina"]),
        ("sv", "Swedish", ["svenska"]),
        ("no", "Norwegian", ["norsk", "bokmål", "bokmal", "nynorsk"]),
        ("da", "Danish", ["dansk"]),
        ("fi", "Finnish", ["suomi"]),
        ("hu", "Hungarian", ["magyar"]),
        ("ro", "Romanian", ["română", "romana"]),
        ("bg", "Bulgarian", ["български"]),
        ("el", "Greek", ["ελληνικά", "ellinika"]),
        ("tr", "Turkish", ["türkçe", "turkce"]),
        ("ar", "Arabic", ["العربية", "عربي"]),
        ("he", "Hebrew", ["עברית", "ivrit"]),
        ("fa", "Persian", ["farsi", "فارسی"]),
        ("hi", "Hindi", ["हिन्दी", "हिंदी"]),
        ("bn", "Bengali", ["bangla", "বাংলা"]),
        ("ur", "Urdu", ["اردو"]),
        ("zh", "Chinese", ["中文", "汉语", "漢語", "普通话", "mandarin", "cantonese", "zhongwen", "chiński"]),
        ("ja", "Japanese", ["日本語", "nihongo", "japoński"]),
        ("ko", "Korean", ["한국어", "hangugeo", "koreański"]),
        ("vi", "Vietnamese", ["tiếng việt", "tieng viet"]),
        ("th", "Thai", ["ไทย", "ภาษาไทย"]),
        ("id", "Indonesian", ["bahasa indonesia", "bahasa"]),
        ("ms", "Malay", ["bahasa melayu", "melayu"]),
        ("tl", "Filipino", ["tagalog"]),
        ("ca", "Catalan", ["català", "catala"]),
        ("hr", "Croatian", ["hrvatski"]),
        ("sr", "Serbian", ["srpski", "српски"]),
        ("lt", "Lithuanian", ["lietuvių", "lietuviu"]),
        ("sw", "Swahili", ["kiswahili"]),
    ]

    /// Older or alternative codes that caption tracks still use.
    private static let aliases = ["iw": "he", "in": "id", "nb": "no", "nn": "no", "fil": "tl", "cmn": "zh", "yue": "zh", "jp": "ja"]

    /// "pt-BR" → "pt", "zh_Hans" → "zh", "IW" → "he". Empty stays empty.
    static func base(_ code: String) -> String {
        let c = code.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let head = c.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0) } ?? ""
        return aliases[head] ?? head
    }

    /// English name for a base code ("es" → "Spanish"); falls back to what the system calls it, then the code.
    static func name(_ code: String) -> String {
        if code.isEmpty { return "" }
        if let row = table.first(where: { $0.code == code }) { return row.name }
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
    }

    /// The code for a language name as typed in Settings ("Polski", "Brazilian Portuguese", "en-GB"), or "" when unknown.
    static func code(forName raw: String) -> String {
        let s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        if let row = table.first(where: { $0.name.lowercased() == s || $0.also.contains(s) }) { return row.code }
        // A bare code such as "en", "pt-br" or "zh_hans".
        let head = base(s)
        if head.count >= 2, head.count <= 3, s.count <= 10, s.unicodeScalars.allSatisfy({ $0.isASCII }),
           !s.contains(" "), aliases[head] != nil || table.contains(where: { $0.code == head }) { return head }
        // A longer description: "English (UK)", "simplified chinese", "español de México".
        let words = Set(s.split(whereSeparator: { !$0.isLetter }).map { String($0) })
        for row in table where words.contains(row.name.lowercased()) || row.also.contains(where: { words.contains($0) }) { return row.code }
        return ""
    }
}
