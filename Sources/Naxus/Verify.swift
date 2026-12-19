import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Verify: a verdict on one claim (supported / disputed / false / unclear) with the sources it rests on.
/// The sources are Wikipedia intros fetched here, so every link shown is a page that exists and was read;
/// the model only says which of them it used. Without them the verdict is labelled as the model's own knowledge.
final class VerifyFeature: LearnFeature {
    unowned let app: Naxus
    init(app: Naxus) { self.app = app }

    private struct Extract { let title: String; let text: String; let url: String }

    /// One claim being checked. Lives in `runs` until it is answered or cancelled.
    private final class Run {
        let id: String, key: String, claim: String, context: String
        let t: Double?
        let page: PageState
        var lang = "en"
        var extracts: [Extract] = []
        /// What the Wikipedia lookup came to: off | failed | none | found. Shown to the user.
        var lookup = "off"
        var netFailed = false
        var task: URLSessionDataTask?
        init(id: String, key: String, claim: String, context: String, t: Double?, page: PageState) {
            self.id = id; self.key = key; self.claim = claim; self.context = context; self.t = t; self.page = page
        }
    }
    private var runs: [String: Run] = [:]

    private static let agent = "Naxus/0.3 (open-source study tool)"
    private static let verdicts: Set<String> = ["supported", "disputed", "false", "unclear"]

    func handle(_ type: String, _ d: [String: Any]) -> Bool {
        switch type {
        case "verify.run": start(d)
        case "verify.cancel":
            if let id = d["id"] as? String { cancel(id) } else { Array(runs.keys).forEach(cancel) }
        default: return false
        }
        return true
    }

    /// Checks never outlive their page: a verdict arriving for a tab the user left would have nowhere to go.
    func pageChanged(_ p: PageState?) {
        for (id, r) in runs where r.page !== p { cancel(id); app.send("verify.error", ["id": id, "message": "Stopped because the page changed."]) }
        guard let p else { return }
        let done = cached(p)
        if !done.isEmpty { app.send("verify.cache", ["page": p.key, "results": Array(done.values)]) }
    }

    func historyCleared() { for p in app.pages.values { p.extra["verify"] = nil } }

    // MARK: one check

    private func start(_ d: [String: Any]) {
        guard let id = d["id"] as? String, !id.isEmpty else { return }
        let claim = clip(squash(d["claim"] as? String ?? ""), 600)
        guard !claim.isEmpty else { fail(id, "There is no claim to check."); return }
        guard let p = app.cur else { fail(id, "Open a page in your browser first."); return }
        let key = clip(d["key"] as? String ?? claim, 300)
        if d["force"] as? Bool != true, var hit = cached(p)[key] { hit["id"] = id; app.send("verify.result", hit); return }
        cancel(id)
        let r = Run(id: id, key: key, claim: claim, context: clip(d["context"] as? String ?? "", 1500),
                    t: (d["t"] as? NSNumber)?.doubleValue, page: p)
        runs[id] = r
        if app.prefs.bool("verifyWeb") { plan(r) } else { judge(r) }
    }

    private func cancel(_ id: String) {
        app.cancelAI(id: "verify.q." + id); app.cancelAI(id: "verify.v." + id)
        runs[id]?.task?.cancel()
        runs[id] = nil
    }

    private func fail(_ id: String, _ message: String) {
        runs[id] = nil
        app.send("verify.error", ["id": id, "message": message])
    }

    private func alive(_ r: Run) -> Bool { runs[r.id] === r }

    // MARK: Wikipedia lookup (only the search query leaves the Mac, never the page text)

    /// Asks the quick model what to search for. A claim's own wording is a poor query ("growth fixes everything"),
    /// the articles about its subject are a good one. Falls back to the claim's keywords if the model fails.
    private func plan(_ r: Run) {
        app.send("verify.stage", ["id": r.id, "stage": "search"])
        let sys = """
        You choose Wikipedia searches for fact-checking one claim. Give 1 or 2 short search queries (1-5 words each): \
        the article titles most likely to hold the evidence, such as the people, things, events, concepts or statistics the claim is about. \
        Do not repeat the claim's wording. Also give the language code of the Wikipedia edition to search: the language the claim is written in. \
        Write the queries in that language, whatever language you were asked to answer in.
        JSON: {"queries": ["..."], "lang": "en"}
        """
        app.aiJSON(id: "verify.q." + r.id, system: sys, prompt: "CLAIM: \(r.claim)\nSAID IN: \(clip(r.page.title, 200))", fast: true) { [weak self] o, _ in
            guard let self, self.alive(r) else { return }
            var queries: [String] = []
            for q in (o?["queries"] as? [Any] ?? []).compactMap({ $0 as? String }) {
                let c = self.clip(self.squash(q), 120)
                if !c.isEmpty && !queries.contains(c) && queries.count < 2 { queries.append(c) }
            }
            if queries.isEmpty { queries = [self.keywords(r.claim)].filter { !$0.isEmpty } }
            r.lang = self.wikiLang(o?["lang"] as? String) ?? self.wikiLang(r.page.lang) ?? "en"
            self.search(r, queries, [])
        }
    }

    /// Runs the queries one after another and collects up to four distinct pages, best hits first.
    private func search(_ r: Run, _ queries: [String], _ found: [Int]) {
        guard let q = queries.first, found.count < 4 else { read(r, found); return }
        let items = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "list", value: "search"),
                     URLQueryItem(name: "srsearch", value: q), URLQueryItem(name: "srlimit", value: "3"),
                     URLQueryItem(name: "format", value: "json")]
        wiki(r, items) { [weak self] o in
            guard let self else { return }
            var ids = found
            let hits = (o?["query"] as? [String: Any])?["search"] as? [[String: Any]] ?? []
            for h in hits {
                if let id = (h["pageid"] as? NSNumber)?.intValue, id > 0, !ids.contains(id), ids.count < 4 { ids.append(id) }
            }
            self.search(r, Array(queries.dropFirst()), ids)
        }
    }

    /// Fetches the plain-text intro of each page found: enough to check a claim, small enough for a prompt.
    private func read(_ r: Run, _ ids: [Int]) {
        guard !ids.isEmpty else { r.lookup = r.netFailed ? "failed" : "none"; judge(r); return }
        app.send("verify.stage", ["id": r.id, "stage": "read", "n": ids.count])
        let items = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "prop", value: "extracts"),
                     URLQueryItem(name: "exintro", value: "1"), URLQueryItem(name: "explaintext", value: "1"),
                     URLQueryItem(name: "exchars", value: "1200"), URLQueryItem(name: "exlimit", value: "max"),
                     URLQueryItem(name: "pageids", value: ids.map(String.init).joined(separator: "|")),
                     URLQueryItem(name: "format", value: "json")]
        wiki(r, items) { [weak self] o in
            guard let self else { return }
            let pages = (o?["query"] as? [String: Any])?["pages"] as? [String: Any] ?? [:]
            for id in ids {
                guard let pg = pages[String(id)] as? [String: Any], let title = pg["title"] as? String, !title.isEmpty,
                      let text = pg["extract"] as? String else { continue }
                let body = self.clip(text.trimmingCharacters(in: .whitespacesAndNewlines), 1500)
                if body.count > 40 { r.extracts.append(Extract(title: self.clip(title, 200), text: body, url: self.wikiURL(r.lang, title, id))) }
            }
            r.lookup = !r.extracts.isEmpty ? "found" : r.netFailed ? "failed" : "none"
            self.judge(r)
        }
    }

    /// One GET to the MediaWiki API of the run's language edition. `done` runs on the main thread with the
    /// decoded object, or nil on any failure (offline, timeout, bad status): the check then goes on without sources.
    private func wiki(_ r: Run, _ items: [URLQueryItem], _ done: @escaping ([String: Any]?) -> Void) {
        var c = URLComponents()
        c.scheme = "https"; c.host = r.lang + ".wikipedia.org"; c.path = "/w/api.php"; c.queryItems = items
        // URLComponents leaves "+" alone, which the server would read as a space ("C++" → "C  ").
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = c.url else { r.netFailed = true; done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(VerifyFeature.agent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let task = URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            let o = ok ? data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive(r) else { return }
                r.task = nil
                if o == nil { r.netFailed = true }
                done(o)
            }
        }
        r.task = task
        task.resume()
    }

    /// The link shown for a source. Built from the title the API returned, never from model output.
    private func wikiURL(_ lang: String, _ title: String, _ id: Int) -> String {
        let base = "https://\(lang).wikipedia.org/"
        var ok = CharacterSet.alphanumerics
        ok.insert(charactersIn: "-._~()!*,:")
        guard let path = title.replacingOccurrences(of: " ", with: "_").addingPercentEncoding(withAllowedCharacters: ok) else { return base + "?curid=\(id)" }
        return base + "wiki/" + path
    }

    /// A Wikipedia edition code ("de" from "de-DE"), or nil if the text is not shaped like one. It becomes part
    /// of a host name, so anything but 2-3 plain letters is refused.
    private func wikiLang(_ s: String?) -> String? {
        guard let s else { return nil }
        let code = s.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        let letters = code.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 122 }
        return (2...3).contains(code.count) && letters ? code : nil
    }

    /// The claim's longer words, as a search query for when the model gave none.
    private func keywords(_ claim: String) -> String {
        let words = claim.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 3 }
        return words.prefix(7).joined(separator: " ")
    }

    // MARK: verdict

    private func judge(_ r: Run) {
        app.send("verify.stage", ["id": r.id, "stage": "judge"])
        let sys = """
        You are Naxus, fact-checking one claim from a page or video the user is studying. Be accurate and honest about what you can know.
        - You have no live web access. The only outside evidence is the numbered Wikipedia extracts in the prompt (there may be none).
        - If the extracts bear on the claim, judge from them and list their numbers in "used". Only list an extract you actually relied on.
        - If they do not cover the claim, or there are none, leave "used" empty, judge from your general knowledge, begin "why" by saying so, and lower your confidence. Your knowledge has a cutoff date: for recent events or current figures say you cannot confirm them.
        - verdict "supported": the evidence backs the claim as stated. "false": the evidence clearly contradicts it. "disputed": experts or good sources disagree, or it is only partly right, exaggerated or missing an important condition. "unclear": it cannot be settled with what you have.
        - Opinions, value judgements, predictions and anecdotes about the speaker's own experience are "unclear": explain that this is not something that can be checked as true or false, do not rule on it.
        - Judge the claim as the speaker meant it, using the context given. Do not judge a different, easier claim.
        - Never invent sources, studies, quotes, numbers or URLs. Do not put URLs in any field.
        JSON: {"verdict": "supported|disputed|false|unclear", "confidence": "high|medium|low", "why": "1-3 plain sentences", "settle": "what evidence would settle it, one sentence, or empty when the verdict is already settled", "used": [numbers of the extracts you relied on]}
        """
        app.aiJSON(id: "verify.v." + r.id, system: sys, prompt: prompt(r)) { [weak self] o, err in
            guard let self, self.alive(r) else { return }
            guard let o else { self.fail(r.id, err ?? "The check failed. Try again."); return }
            self.finish(r, o)
        }
    }

    private func prompt(_ r: Run) -> String {
        let p = r.page
        var s = "CLAIM: \(r.claim)\n\nWHERE IT WAS SAID: \(clip(p.title, 200)) (\(p.info["host"] as? String ?? "")), a \(p.isVideo ? "video" : "web page")\n"
        if !r.context.isEmpty { s += "NOTE ON THE CLAIM: \(r.context)\n" }
        if let t = r.t, !p.segs.isEmpty {
            let lines = app.transcriptText(p, from: max(0, t - 45), to: t + 45, limit: 3000)
            if !lines.isEmpty { s += "TRANSCRIPT AROUND \(fmt(t)):\n\(lines)" }
        } else {
            let near = nearby(p, r.claim)
            if !near.isEmpty { s += "TEXT AROUND IT:\n…\(near)…\n" }
        }
        if r.extracts.isEmpty {
            s += "\nWIKIPEDIA EXTRACTS: none. " + (r.lookup == "off" ? "The lookup is switched off." : "The lookup found nothing usable.") + "\n"
        } else {
            s += "\nWIKIPEDIA EXTRACTS (\(r.lang).wikipedia.org, article intros only):\n"
            for (i, e) in r.extracts.enumerated() { s += "[\(i)] \(e.title)\n\(e.text)\n\n" }
        }
        return s
    }

    /// The page text around the claim, when the claim is a literal quote from an article (a selection usually is).
    private func nearby(_ p: PageState, _ claim: String) -> String {
        guard !p.isVideo, let text = p.info["text"] as? String,
              let hit = text.range(of: String(claim.prefix(60)), options: .caseInsensitive) else { return "" }
        let a = text.index(hit.lowerBound, offsetBy: -500, limitedBy: text.startIndex) ?? text.startIndex
        let b = text.index(hit.upperBound, offsetBy: 700, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[a..<b])
    }

    /// Turns the model's answer into the result the panel shows. Everything in it is checked: unknown verdicts
    /// become "unclear", and sources are only the fetched pages whose numbers the model named.
    private func finish(_ r: Run, _ o: [String: Any]) {
        var verdict = (o["verdict"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if verdict == "true" { verdict = "supported" }
        if !VerifyFeature.verdicts.contains(verdict) { verdict = "unclear" }
        let why = clip((o["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), 700)
        guard !why.isEmpty else { fail(r.id, "The model gave a verdict without a reason. Try again."); return }
        var used: [Int] = []
        for x in o["used"] as? [Any] ?? [] {
            let i = (x as? NSNumber)?.intValue ?? (x as? String).flatMap { Int($0) } ?? -1
            if r.extracts.indices.contains(i) && !used.contains(i) { used.append(i) }
        }
        let basis = used.isEmpty ? "model" : "sources"
        var confidence = (o["confidence"] as? String ?? "").lowercased()
        if !["high", "medium", "low"].contains(confidence) { confidence = "low" }
        // Without a source to point at, "high" would promise more than a model's memory can.
        if basis == "model" && confidence == "high" { confidence = "medium" }
        let host = r.lang + ".wikipedia.org"
        let sources: [[String: Any]] = used.map { ["title": r.extracts[$0].title, "url": r.extracts[$0].url, "host": host] }
        var res: [String: Any] = ["id": r.id, "key": r.key, "claim": r.claim, "verdict": verdict, "confidence": confidence, "why": why,
                                  "settle": clip((o["settle"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), 400),
                                  "sources": sources, "basis": basis, "lookup": r.lookup]
        if let t = r.t { res["t"] = t }
        var all = cached(r.page)
        all[r.key] = res
        r.page.extra["verify"] = all
        runs[r.id] = nil
        if app.prefs.bool("vaultSave") { note(r, res, sources) }
        app.send("verify.result", res)
    }

    private func cached(_ p: PageState) -> [String: [String: Any]] { p.extra["verify"] as? [String: [String: Any]] ?? [:] }

    private func note(_ r: Run, _ res: [String: Any], _ sources: [[String: Any]]) {
        let verdict = res["verdict"] as? String ?? "unclear"
        var body = "**\(verdict.prefix(1).uppercased() + verdict.dropFirst())** (\(res["confidence"] as? String ?? "low") confidence)"
        if let t = r.t, r.page.isVideo { body += " at [\(fmt(t))](\(app.pageLink(r.page, t: t)))" }
        body += "\n\n" + (res["why"] as? String ?? "")
        if let s = res["settle"] as? String, !s.isEmpty { body += "\n\nWould settle it: " + s }
        if sources.isEmpty {
            body += "\n\n" + VerifyFeature.noSources(r.lookup)
        } else {
            let links = sources.map { "[\(($0["title"] as? String ?? "").replacingOccurrences(of: "]", with: ""))](\($0["url"] as? String ?? ""))" }
            body += "\n\nSources (Wikipedia): " + links.joined(separator: ", ")
        }
        app.appendNote(r.page, heading: "Check: " + clip(r.claim, 90), body: body)
    }

    /// Why a verdict has no sources, in the words the panel also uses.
    static func noSources(_ lookup: String) -> String {
        switch lookup {
        case "off": return "Wikipedia lookup is off. From the model's general knowledge."
        case "failed": return "Couldn't reach Wikipedia. From the model's general knowledge."
        case "found": return "Wikipedia didn't cover this. From the model's general knowledge."
        default: return "No sources found. From the model's general knowledge."
        }
    }

    // MARK: text helpers

    private func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
    /// One line: model and page text can carry newlines that would break a prompt line or a note heading.
    private func squash(_ s: String) -> String { s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ") }
}
