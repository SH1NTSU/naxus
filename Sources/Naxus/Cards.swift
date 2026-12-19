import Foundation

/// Where a card stands in spaced repetition. Days are local calendar days counted from 1970-01-01
/// (see `CardsFeature.day`), so "due" flips at midnight where the user is, not 24 hours after a review.
struct CardSched {
    var due = 0         // day the card comes back
    var ivl = 0         // days between the last review and `due`; 0 = new, or being relearned today
    var ease = 2.5      // SM-2 ease factor: how fast the interval grows
    var reps = 0        // reviews that were remembered
    var lapses = 0      // times a learned card was forgotten
    var last = 0        // day of the last review; 0 = never seen (a new card)
}

/// SM-2 with four grades (1 Again, 2 Hard, 3 Good, 4 Easy), in whole days, the way Anki applies it.
/// A pure function of the card's state, the grade and today, so it can be traced by hand:
///
///   new card, Good x4 on time, ease 2.5:    2 d → 5 d → 13 d → 33 d       (round(2·2.5), round(5·2.5), round(13·2.5))
///   new card, Again:                        stays at 0 d, due today again; a later Good gives 2 d
///   new card, Hard / Easy:                  1 d / 4 d
///   10 d card on time, ease 2.5:            Again → 0 d, ease 2.3, lapses +1
///                                           Hard  → 12 d, ease 2.35       (round(10·1.2))
///                                           Good  → 25 d                  (round(10·2.5))
///                                           Easy  → 34 d, ease 2.65       (round(10·2.65·1.3))
///   10 d card, 8 days late, Good:           35 d                          (round((10 + 8/2)·2.5): late but known earns part of the wait)
///   1 d card, Hard:                         2 d                           (never shorter than before, and Hard < Good < Easy always)
///   ease never drops below 1.3; no interval is longer than a year.
enum Scheduler {
    static let maxInterval = 365
    static let firstIntervals = [0, 1, 2, 4]

    static func next(_ s: CardSched, grade: Int, today: Int) -> CardSched {
        let g = min(4, max(1, grade))
        var n = s
        if s.ivl < 1 {
            n.ivl = firstIntervals[g - 1]
        } else {
            let i = Double(s.ivl), late = Double(max(0, today - s.due))
            let hard = max(s.ivl + 1, Int(((i + late / 4) * 1.2).rounded()))
            let good = max(hard + 1, Int(((i + late / 2) * s.ease).rounded()))
            switch g {
            case 1: n.ivl = 0; n.lapses += 1; n.ease = max(1.3, s.ease - 0.2)
            case 2: n.ivl = hard; n.ease = max(1.3, s.ease - 0.15)
            case 3: n.ivl = good
            default:
                n.ease = min(3.2, s.ease + 0.15)
                n.ivl = max(good + 1, Int(((i + late) * n.ease * 1.3).rounded()))
            }
        }
        n.ivl = min(n.ivl, maxInterval)
        if g > 1 { n.reps += 1 }
        n.due = today + n.ivl
        n.last = today
        return n
    }

    /// The interval each of the four grades would give, for the labels on the grade buttons.
    static func preview(_ s: CardSched, today: Int) -> [Int] { (1...4).map { next(s, grade: $0, today: today).ivl } }
}

struct Card {
    var id: String
    var front: String
    var back: String
    var kind: String
    var title = ""      // source page
    var url = ""        // link back, at the moment for videos
    var key = ""        // PageState.key of the source
    var t: Double?
    var created = 0.0
    var s = CardSched()

    var isNew: Bool { s.last == 0 }
    /// The source page without the browser part of its key, so a page is one source in any browser.
    var sid: String { Card.sid(key) }
    static func sid(_ key: String) -> String {
        guard let i = key.firstIndex(of: "|") else { return key }
        return String(key[key.index(after: i)...])
    }

    init(id: String, front: String, back: String, kind: String) { self.id = id; self.front = front; self.back = back; self.kind = kind }

    init?(json d: [String: Any]) {
        guard let id = d["id"] as? String, let f = d["front"] as? String, let b = d["back"] as? String, !id.isEmpty, !f.isEmpty else { return nil }
        self.init(id: id, front: f, back: b, kind: d["kind"] as? String ?? "qa")
        let src = d["source"] as? [String: Any] ?? [:]
        title = src["title"] as? String ?? ""; url = src["url"] as? String ?? ""; key = src["key"] as? String ?? ""
        t = (src["t"] as? NSNumber)?.doubleValue
        created = (d["created"] as? NSNumber)?.doubleValue ?? 0
        s.due = (d["due"] as? NSNumber)?.intValue ?? 0
        s.ivl = max(0, (d["interval"] as? NSNumber)?.intValue ?? 0)
        s.ease = min(3.2, max(1.3, (d["ease"] as? NSNumber)?.doubleValue ?? 2.5))
        s.reps = (d["reps"] as? NSNumber)?.intValue ?? 0
        s.lapses = (d["lapses"] as? NSNumber)?.intValue ?? 0
        s.last = (d["last"] as? NSNumber)?.intValue ?? 0
    }

    var json: [String: Any] {
        var src: [String: Any] = ["title": title, "url": url, "key": key]
        if let t { src["t"] = t }
        return ["id": id, "front": front, "back": back, "kind": kind, "source": src, "created": created,
                "due": s.due, "interval": s.ivl, "ease": s.ease, "reps": s.reps, "lapses": s.lapses, "last": s.last]
    }
}

/// Flashcards with a short daily review: cards come from the page (AI), from the overview's terms, or from
/// the other tools through `add`. The deck lives in `cards.json`; the panel only ever gets what it shows.
final class CardsFeature: LearnFeature {
    unowned let app: Naxus
    private var cards: [Card] = []
    private var norms = Set<String>()       // normalised fronts, to refuse duplicates
    private var days: [Int] = []            // days with at least one review, ascending (the streak)
    private var attnDay = 0                 // last day the corner dot was lit for due cards
    private var newDay = 0, newCount = 0, newExtra = 0   // new cards started today, and extra ones the user asked for
    private var deckQuery = "", deckKey = ""
    private var proposalPage: PageState?    // the page the proposed cards were written from
    private var noteLines: [(page: PageState, line: String)] = []
    private var noteGen = 0
    private var pushedDay = 0
    private let io = DispatchQueue(label: "naxus.cards")

    static let kinds = ["term", "qa", "fact", "vocab"]
    static let frontMax = 300, backMax = 800, dueSent = 60, deckSent = 100, learnedFrom = 21

    init(app: Naxus) {
        self.app = app
        load()
        // The app is still starting when features are created: look at the deck once it is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.dayCheck() }
        watchDay()
    }

    // MARK: days

    /// The local calendar day of a date, counted from 1970-01-01.
    static func day(_ d: Date = Date()) -> Int {
        Int(((d.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: d))) / 86400).rounded(.down))
    }

    private var daily: Int { min(50, max(1, (app.prefs["dailyCards"] as? NSNumber)?.intValue ?? 5)) }

    /// Cards become due at midnight, with the panel open or closed: look every few minutes.
    private func watchDay() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self else { return }
            self.dayCheck(); self.watchDay()
        }
    }

    private func dayCheck() {
        let today = CardsFeature.day()
        if today != pushedDay { pushState() }
        // One dot a day at most, and only for a closed panel: the tab badge says the rest.
        guard !app.isOpen, attnDay != today, !queue(today).isEmpty else { return }
        attnDay = today; save()
        app.setAttention(true)
    }

    // MARK: store

    private func load() {
        guard let o = LearnFile.read("cards.json") as? [String: Any] else { return }
        cards = (o["cards"] as? [[String: Any]] ?? []).compactMap { Card(json: $0) }
        norms = Set(cards.map { CardsFeature.norm($0.front) })
        days = ((o["days"] as? [NSNumber]) ?? []).map { $0.intValue }.sorted()
        attnDay = (o["attn"] as? NSNumber)?.intValue ?? 0
        newDay = (o["newDay"] as? NSNumber)?.intValue ?? 0
        newCount = (o["newCount"] as? NSNumber)?.intValue ?? 0
        newExtra = (o["newExtra"] as? NSNumber)?.intValue ?? 0
    }

    private func save() {
        let o: [String: Any] = ["v": 1, "cards": cards.map { $0.json }, "days": days, "attn": attnDay,
                                "newDay": newDay, "newCount": newCount, "newExtra": newExtra]
        io.async { LearnFile.write("cards.json", o) }
    }

    private func changed() { save(); pushState() }

    static func norm(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ?.!:;,¿¡"))
    }

    private static func clean(_ s: String, _ cap: Int) -> String {
        String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(cap)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum Added { case ok, dup, empty }

    /// Adds one card to the deck without saving or telling the panel (callers batch that).
    private func insert(front: String, back: String, kind: String, page: PageState?, t: Double?) -> Added {
        let f = CardsFeature.clean(front, CardsFeature.frontMax), b = CardsFeature.clean(back, CardsFeature.backMax)
        let n = CardsFeature.norm(f)
        guard !n.isEmpty, !b.isEmpty else { return .empty }
        guard !norms.contains(n) else { return .dup }
        var c = Card(id: UUID().uuidString.lowercased(), front: f, back: b, kind: CardsFeature.kinds.contains(kind) ? kind : "qa")
        c.created = Date().timeIntervalSince1970
        if let p = page {
            c.title = String(p.title.prefix(200)); c.key = p.key
            if p.isVideo, let t, t.isFinite, t >= 0 { c.t = t.rounded(.down) }
            c.url = app.pageLink(p, t: c.t)
        }
        cards.append(c); norms.insert(n)
        if let p = page { noteLines.append((p, CardsFeature.noteLine(f, b))) }
        return .ok
    }

    /// One card from another tool (a term, a vocab word, an answer worth keeping). False when it is empty or already in the deck.
    @discardableResult
    func add(front: String, back: String, kind: String, page: PageState?, t: Double?) -> Bool {
        guard insert(front: front, back: back, kind: kind, page: page, t: t) == .ok else { return false }
        changed(); flushNotesSoon()
        return true
    }

    // MARK: vault

    /// `front :: back` on one line, the format Obsidian Spaced Repetition reads.
    private static func noteLine(_ f: String, _ b: String) -> String {
        func flat(_ s: String) -> String {
            s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).joined(separator: " ").replacingOccurrences(of: "::", with: ":")
        }
        return flat(f) + " :: " + flat(b)
    }

    /// Cards added one by one in a burst share one "Cards" heading in the note.
    private func flushNotesSoon() {
        noteGen += 1
        let gen = noteGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.noteGen == gen else { return }
            self.flushNotes()
        }
    }

    private func flushNotes() {
        let pending = noteLines
        noteLines = []
        guard app.prefs.bool("vaultSave"), !pending.isEmpty else { return }
        var order: [PageState] = []
        for x in pending where !order.contains(where: { $0 === x.page }) { order.append(x.page) }
        for p in order {
            let lines = pending.filter { $0.page === p }.map { $0.line }
            app.appendNote(p, heading: "Cards", body: "#flashcards\n\n" + lines.joined(separator: "\n"))
        }
    }

    // MARK: today

    /// Today's cards, as indices into `cards`: reviews that are due (longest overdue first, relearning last)
    /// with new cards mixed in, two reviews to one new card, up to the day's allowance of new cards.
    private func queue(_ today: Int) -> [Int] {
        var reviews: [Int] = [], fresh: [Int] = []
        for (i, c) in cards.enumerated() {
            if c.isNew { fresh.append(i) } else if c.s.due <= today { reviews.append(i) }
        }
        reviews.sort { a, b in
            let x = cards[a].s, y = cards[b].s
            if (x.ivl == 0) != (y.ivl == 0) { return y.ivl == 0 }
            return x.due != y.due ? x.due < y.due : cards[a].created < cards[b].created
        }
        fresh.sort { cards[$0].created < cards[$1].created }
        let allowance = max(0, daily + (newDay == today ? newExtra - newCount : 0))
        fresh = Array(fresh.prefix(allowance))
        var out: [Int] = [], r = 0, f = 0
        while r < reviews.count || f < fresh.count {
            for _ in 0..<2 where r < reviews.count { out.append(reviews[r]); r += 1 }
            if f < fresh.count { out.append(fresh[f]); f += 1 }
        }
        return out
    }

    private func streak(_ today: Int) -> Int {
        let set = Set(days)
        var d = set.contains(today) ? today : today - 1, n = 0
        while set.contains(d) { n += 1; d -= 1 }
        return n
    }

    private func payload(_ c: Card, _ here: String) -> [String: Any] {
        var d: [String: Any] = ["id": c.id, "front": c.front, "back": c.back, "kind": c.kind, "title": c.title,
                                "url": c.url, "here": !here.isEmpty && c.sid == here]
        if let t = c.t { d["t"] = t }
        return d
    }

    private func matches(_ c: Card, _ q: String, _ key: String) -> Bool {
        if !key.isEmpty && c.sid != key { return false }
        return q.isEmpty || c.front.lowercased().contains(q) || c.back.lowercased().contains(q)
    }

    /// Term moments of the page's overview that are not cards yet.
    private func freeTerms(_ p: PageState) -> [[String: Any]] {
        var seen = Set<String>(), out: [[String: Any]] = []
        for m in (p.overview?["moments"] as? [[String: Any]] ?? []) {
            guard m["k"] as? String == "term", let name = m["name"] as? String, let short = m["short"] as? String else { continue }
            let f = CardsFeature.clean(name, CardsFeature.frontMax), b = CardsFeature.clean(short, CardsFeature.backMax), n = CardsFeature.norm(f)
            guard !n.isEmpty, !b.isEmpty, !norms.contains(n), seen.insert(n).inserted else { continue }
            var c: [String: Any] = ["front": f, "back": b, "kind": "term"]
            if p.isVideo, let t = (m["t"] as? NSNumber)?.doubleValue, t.isFinite, t >= 0 { c["t"] = t }
            out.append(c)
        }
        return out
    }

    /// Everything the Review tab shows: counts, today's cards, and one filtered page of the deck.
    private func state() -> [String: Any] {
        let today = CardsFeature.day(), cur = app.cur, here = cur.map { Card.sid($0.key) } ?? ""
        let q = queue(today)
        let fresh = q.filter { cards[$0].isNew }.count
        let allNew = cards.filter { $0.isNew }.count
        let due: [[String: Any]] = q.prefix(CardsFeature.dueSent).map { i in
            var d = payload(cards[i], here)
            d["isNew"] = cards[i].isNew
            d["next"] = Scheduler.preview(cards[i].s, today: today)
            return d
        }

        // Deck page, newest first.
        let query = deckQuery.lowercased()
        var hit = cards.filter { matches($0, query, deckKey) }
        let matched = hit.count
        hit.sort { $0.created > $1.created }
        let rows: [[String: Any]] = hit.prefix(CardsFeature.deckSent).map { c in
            var d = payload(c, here)
            d["st"] = c.isNew ? "new" : c.s.due <= today ? "due" : "wait"
            d["in"] = max(0, c.s.due - today)
            return d
        }

        // Source pages for the filter: this page first, then the most recently used.
        var src: [String: (title: String, n: Int, at: Double)] = [:]
        for c in cards where !c.key.isEmpty {
            let k = c.sid, e = src[k]
            src[k] = (e?.title ?? c.title, (e?.n ?? 0) + 1, max(e?.at ?? 0, c.created))
        }
        var keys = src.keys.sorted { (src[$0]?.at ?? 0) > (src[$1]?.at ?? 0) }
        if src[here] != nil { keys.removeAll { $0 == here }; keys.insert(here, at: 0) }
        keys = Array(keys.prefix(40))
        if !deckKey.isEmpty, src[deckKey] != nil, !keys.contains(deckKey) { keys.append(deckKey) }
        let sources: [[String: Any]] = keys.map { ["key": $0, "title": src[$0]?.title ?? "", "n": src[$0]?.n ?? 0, "here": $0 == here] }

        // The next day with something to do: a review coming due, or tomorrow's share of new cards.
        let waiting = allNew - fresh
        var nextDay = cards.filter { !$0.isNew && $0.s.due > today }.map { $0.s.due }.min()
        if waiting > 0 { nextDay = today + 1 }
        var out: [String: Any] = [
            "counts": ["total": cards.count, "due": q.count, "reviews": q.count - fresh, "fresh": fresh, "new": allNew, "waiting": waiting,
                       "learned": cards.filter { $0.s.ivl >= CardsFeature.learnedFrom }.count],
            "due": due,
            "deck": ["rows": rows, "matched": matched, "query": deckQuery, "key": deckKey],
            "sources": sources,
            "streak": streak(today), "week": (0..<7).map { days.contains(today - 6 + $0) },
            "daily": daily,
        ]
        if let nd = nextDay {
            let n = cards.filter { !$0.isNew && $0.s.due > today && $0.s.due <= nd }.count + (nd == today + 1 ? min(waiting, daily) : 0)
            out["next"] = ["in": nd - today, "n": n]
        }
        if let p = cur {
            var pg: [String: Any] = ["video": p.isVideo, "n": src[here]?.n ?? 0, "terms": freeTerms(p).count]
            if let t = p.t { pg["t"] = t }
            out["page"] = pg
        }
        return out
    }

    private func pushState() {
        pushedDay = CardsFeature.day()
        app.send("cards.state", state())
    }

    // MARK: hooks

    func pageChanged(_ p: PageState?) { pushState() }
    func overviewReady(_ p: PageState) { if p === app.cur { pushState() } }
    func prefsChanged() { pushState() }
    func tick(_ p: PageState) { if CardsFeature.day() != pushedDay { pushState() } }

    func panelOpened() {
        // Opening the panel shows the badge, which is today's reminder.
        let today = CardsFeature.day()
        if attnDay != today, !queue(today).isEmpty { attnDay = today; save() }
        pushState()
    }

    /// Cards are the user's own study material, so they stay; what they say about visited pages goes.
    func historyCleared() {
        guard cards.contains(where: { !$0.key.isEmpty || !$0.url.isEmpty }) else { return }
        for i in cards.indices { cards[i].title = ""; cards[i].url = ""; cards[i].key = ""; cards[i].t = nil }
        deckKey = ""
        changed()
    }

    // MARK: panel messages

    func handle(_ type: String, _ d: [String: Any]) -> Bool {
        guard type.hasPrefix("cards.") else { return false }
        switch type {
        case "cards.add":
            let r = insert(front: d["front"] as? String ?? "", back: d["back"] as? String ?? "", kind: d["kind"] as? String ?? "qa",
                           page: app.cur, t: (d["t"] as? NSNumber)?.doubleValue)
            if r == .ok { changed(); flushNotesSoon() }
            app.send("cards.added", ["ok": r == .ok, "dup": r == .dup])
        case "cards.list":
            deckQuery = String((d["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
            deckKey = d["key"] as? String ?? ""
            pushState()
        case "cards.grade":
            if let id = d["id"] as? String, let g = (d["grade"] as? NSNumber)?.intValue { grade(id, g) }
        case "cards.edit":
            edit(d)
        case "cards.delete":
            if let id = d["id"] as? String, let i = cards.firstIndex(where: { $0.id == id }) {
                norms.remove(CardsFeature.norm(cards[i].front))
                cards.remove(at: i)
                changed()
            }
        case "cards.more":
            // The user asked for more new cards than today's share.
            let today = CardsFeature.day()
            if newDay != today { newDay = today; newCount = 0; newExtra = 0 }
            newExtra += daily
            changed()
        case "cards.make":
            if d["from"] as? String == "terms" { proposeTerms() } else { make((d["n"] as? NSNumber)?.intValue) }
        case "cards.cancel":
            app.cancelAI(id: "cards.make")
        case "cards.confirm":
            confirm(d["cards"] as? [Any] ?? [])
        case "cards.export":
            let q = deckQuery.lowercased()
            let lines = cards.filter { matches($0, q, deckKey) }.sorted { $0.created < $1.created }.map { CardsFeature.noteLine($0.front, $0.back) }
            if !lines.isEmpty { app.copyText(lines.joined(separator: "\n") + "\n") }
            app.send("cards.exported", ["n": lines.count])
        default:
            break
        }
        return true
    }

    private func grade(_ id: String, _ g: Int) {
        guard (1...4).contains(g), let i = cards.firstIndex(where: { $0.id == id }) else { return }
        let today = CardsFeature.day()
        if cards[i].isNew {
            if newDay != today { newDay = today; newCount = 0; newExtra = 0 }
            newCount += 1
        }
        cards[i].s = Scheduler.next(cards[i].s, grade: g, today: today)
        if days.last != today {
            days.append(today); days.sort()
            if days.count > 800 { days.removeFirst(days.count - 800) }
        }
        changed()
    }

    private func edit(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let i = cards.firstIndex(where: { $0.id == id }) else { return }
        let f = CardsFeature.clean(d["front"] as? String ?? "", CardsFeature.frontMax), b = CardsFeature.clean(d["back"] as? String ?? "", CardsFeature.backMax)
        let n = CardsFeature.norm(f), old = CardsFeature.norm(cards[i].front)
        guard !n.isEmpty, !b.isEmpty else { app.send("cards.edited", ["ok": false, "id": id, "dup": false]); return }
        guard n == old || !norms.contains(n) else { app.send("cards.edited", ["ok": false, "id": id, "dup": true]); return }
        norms.remove(old); norms.insert(n)
        cards[i].front = f; cards[i].back = b
        app.send("cards.edited", ["ok": true, "id": id, "front": f, "back": b])
        changed()
    }

    // MARK: making cards

    private func fail(_ m: String) { app.send("cards.proposed", ["ok": false, "err": m]) }

    private func proposal(_ list: [[String: Any]], _ p: PageState, from: String, upTo: Double?) {
        proposalPage = p
        var o: [String: Any] = ["ok": true, "cards": list, "from": from, "title": p.title, "video": p.isVideo]
        if let upTo { o["upTo"] = upTo }
        app.send("cards.proposed", o)
    }

    /// The overview already explains the page's terms: offering them as cards needs no AI call.
    private func proposeTerms() {
        guard let p = app.cur else { fail("Open a page or video first."); return }
        let list = freeTerms(p)
        if list.isEmpty { fail("This page's terms are already in your cards.") } else { proposal(list, p, from: "terms", upTo: nil) }
    }

    /// Seconds from a model's "t": a number, or a "m:ss" string.
    private static func seconds(_ v: Any?) -> Double? {
        if let n = (v as? NSNumber)?.doubleValue { return n.isFinite && n >= 0 ? n : nil }
        guard let s = v as? String else { return nil }
        let parts = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(where: { $0 == nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    private func make(_ n: Int?) {
        guard let p = app.cur else { fail("Open a page or video first."); return }
        let dur = ((p.info["video"] as? [String: Any])?["dur"] as? NSNumber)?.doubleValue
        var context = "", upTo: Double?
        if p.isVideo {
            if p.segs.isEmpty { fail(p.txStatus == "load" ? "Still reading the captions. Try again in a moment." : "This video has no captions to make cards from."); return }
            // Cards are for what the user has seen: stop at the playhead unless they are near the start or the end.
            if let t = p.t, t >= 60, t < (dur ?? p.segs.last?.0 ?? 0) - 30 {
                upTo = t
                context = "VIDEO: \(p.title)\nTRANSCRIPT (the part watched so far, up to \(fmt(t))):\n" + app.transcriptText(p, from: 0, to: t)
            } else { context = app.pageContext(p) }
        } else {
            guard (p.info["text"] as? String ?? "").count >= 200 else { fail("There isn't enough text on this page to make cards from."); return }
            context = app.pageContext(p)
        }
        let here = Card.sid(p.key)
        let have = cards.filter { $0.sid == here }.suffix(40).map { "- " + $0.front }
        let count = n.map { String(min(12, max(3, $0))) } ?? "5 to 8"
        let sys = """
        You write flashcards for spaced repetition from a web page or a video transcript.
        Answer with: {"cards": [{"front": "question", "back": "answer", "kind": "term|fact|qa", "t": seconds or null}]}
        Write \(count) cards on the ideas most worth remembering a month from now.
        - One fact per card. Split anything with "and" into two cards.
        - front: a question the reader can answer from memory, understandable without the source in front of them. Name the subject in the question. No yes/no questions. Never write "according to the video", "the author says", "in this article" or similar.
        - back: the answer only, as short as it can be while correct (a few words to one sentence).
        - kind: "term" when the card defines a term, "fact" for a number, name or date, "qa" for anything else.
        - t: for a video, the second where the transcript covers it (the transcript has [m:ss] marks); otherwise null.
        - Use only what the source says. Write the cards in the language of the source, unless another language is asked for below.
        """
        let prompt = context + (have.isEmpty ? "" : "\n\nThe reader already has these cards, do not repeat them:\n" + have.joined(separator: "\n"))
        var note: [String: Any] = ["video": p.isVideo]
        if let upTo { note["upTo"] = upTo }
        app.send("cards.making", note)
        app.aiJSON(id: "cards.make", system: sys, prompt: prompt, fast: false) { [weak self] o, err in
            guard let self else { return }
            guard let o else { self.fail(err ?? "Couldn't make cards. Try again."); return }
            var seen = Set<String>(), list: [[String: Any]] = []
            for x in (o["cards"] as? [Any] ?? []).prefix(20) {
                guard let c = x as? [String: Any], let front = c["front"] as? String, let back = c["back"] as? String else { continue }
                let f = CardsFeature.clean(front, CardsFeature.frontMax), b = CardsFeature.clean(back, CardsFeature.backMax), k = CardsFeature.norm(f)
                // A yes/no answer teaches nothing on review, whatever the prompt asked for.
                guard !k.isEmpty, !b.isEmpty, !["yes", "no", "true", "false"].contains(CardsFeature.norm(b)),
                      !self.norms.contains(k), seen.insert(k).inserted else { continue }
                let kind = c["kind"] as? String ?? "qa"
                var card: [String: Any] = ["front": f, "back": b, "kind": ["term", "fact", "qa"].contains(kind) ? kind : "qa"]
                if p.isVideo, let t = CardsFeature.seconds(c["t"]), t <= (dur ?? .infinity) { card["t"] = t }
                list.append(card)
                if list.count == 12 { break }
            }
            if list.isEmpty { self.fail("No new cards came back for this page. Try again.") } else { self.proposal(list, p, from: "ai", upTo: upTo) }
        }
    }

    /// The cards the user kept from a proposal: saved together, with one "Cards" section in the page's note.
    private func confirm(_ list: [Any]) {
        let page = proposalPage ?? app.cur
        var added = 0, dup = 0
        for x in list.prefix(50) {
            guard let c = x as? [String: Any] else { continue }
            switch insert(front: c["front"] as? String ?? "", back: c["back"] as? String ?? "", kind: c["kind"] as? String ?? "qa",
                          page: page, t: (c["t"] as? NSNumber)?.doubleValue) {
            case .ok: added += 1
            case .dup: dup += 1
            case .empty: break
            }
        }
        proposalPage = nil
        if added > 0 { changed(); flushNotes() }
        app.send("cards.confirmed", ["added": added, "dup": dup])
    }
}
