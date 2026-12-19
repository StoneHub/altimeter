import AppKit
import SwiftUI

final class Store: ObservableObject {
    @Published var items: [Item] = []
    @Published var saved = SavedState()
    @Published var picked: String?
    @Published var banners: [Banner] = [] // newest first, one per source plus one per waiting agent
    @Published var listening = false
    @Published var loadError: String?
    @Published var news: [String: String] = [:] // task id to "new" or "updated", until you look at it
    @Published var flashes: [String: Int] = [:] // goes up once per change, which starts the flash
    @Published var latest: String?
    @Published var withAgent: Set<String> = [] // tasks with something an agent has not handled yet
    private var handed: [String] = [] // task ids in the order an agent was given them, so "@me 2:" finds its task
    private var hiddenBeforeCall = false
    private var itemsStamp: Date?
    private var stateStamp: Date?
    private var showStamp: Date?
    private var bannerStamp: Date?
    private var bannersRead = 0

    init() {
        showStamp = modified("show")
        bannersRead = bannerLines().count // only what arrives from now on
        bannerStamp = modified("banners.jsonl")
        reload()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.reload() }
    }

    private func modified(_ name: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.modificationDate] as? Date
    }

    // Both files can be changed by the `altimeter` script while the window is open.
    func reload() {
        let heard = modified("listening").map { Date().timeIntervalSince($0) < 10 } ?? false
        if heard != listening { listening = heard }
        if let show = modified("show"), show != showStamp { // `altimeter start` while the window is hidden
            showStamp = show
            (NSApp.delegate as? AppDelegate)?.panel.orderFrontRegardless()
        }
        readState()
        readInbox()
        // Read before items.json, so a banner about a brand new task leaves the flash to the task itself.
        if let stamp = modified("banners.jsonl"), stamp != bannerStamp {
            bannerStamp = stamp
            let lines = bannerLines()
            for line in lines.dropFirst(bannersRead) { if let b = try? JSONDecoder().decode(Banner.self, from: Data(line.utf8)) { b.source == Source.agent ? call(b) : show(b) } }
            bannersRead = lines.count
        }
        let list = modified("items.json")
        defer { NSApp.dockTile.badgeLabel = waitingOnYou == 0 ? nil : "\(waitingOnYou)" } // seen even when the window is hidden
        guard list != itemsStamp else { return }
        itemsStamp = list
        do {
            let fresh = try JSONDecoder().decode([Item].self, from: Data(contentsOf: folder.appendingPathComponent("items.json")))
            let before = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let changed = before.isEmpty ? [] : fresh.filter { before[$0.id] != $0 && isOpen($0) }
            withAnimation(.easeOut(duration: 0.3)) { items = fresh }
            loadError = nil
            for item in changed { news[item.id] = before[item.id] == nil ? "new" : news[item.id] ?? "updated" }
            DispatchQueue.main.async { // after a new row is on screen, so it can flash too
                if let last = changed.last { self.latest = last.id }
                for item in changed { self.flashes[item.id, default: 0] += 1 }
            }
        }
        catch { loadError = "items.json did not load: \(error)" }
    }

    private func bannerLines() -> [Substring] {
        ((try? String(contentsOf: folder.appendingPathComponent("banners.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
    }
    private func readState() {
        let stamp = modified("state.json")
        guard stamp != stateStamp, let data = try? Data(contentsOf: folder.appendingPathComponent("state.json")),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        saved = s; stateStamp = stamp
    }
    private func readInbox() {
        let lines = ((try? String(contentsOf: folder.appendingPathComponent("notes.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
        let handled = (try? String(contentsOf: folder.appendingPathComponent("handled"), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let ids = Set(lines.dropFirst(handled).compactMap { (try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)))?["id"] })
        if ids != withAgent { withAgent = ids }
    }

    private var window: AppDelegate? { NSApp.delegate as? AppDelegate }

    /// Puts a banner up and flashes the task it is about. A newer one from the same source takes its place.
    func show(_ new: Banner) {
        var b = new
        if b.call == nil, let old = banners.first(where: { $0.id == b.id }) { b.more = (old.more ?? 0) + (old.task == b.task ? 0 : 1) }
        let rest = banners.filter { $0.id != b.id }
        if b.source == Source.agent {
            banners = [b] + rest
        } else {
            let pinned = rest.prefix { $0.source == Source.agent }
            banners = Array(pinned) + [b] + rest.dropFirst(pinned.count)
        }
        if let id = b.task, items.contains(where: { $0.id == id }) { latest = id; flashes[id, default: 0] += 1 }
    }
    /// Pulls a tucked banner card to the front of the deck.
    func focus(_ b: Banner) {
        guard let idx = banners.firstIndex(where: { $0.id == b.id }), idx > 0 else { return }
        banners.insert(banners.remove(at: idx), at: 0)
    }
    /// An agent needs you. It chimes, brings the window up and stays until you click Continue or finish the task.
    func call(_ b: Banner) {
        if !banners.contains(where: { $0.source == Source.agent }) { hiddenBeforeCall = window?.panel.isVisible == false }
        show(b)
        window?.ring()
    }
    /// Lets the waiting agents go on. One that works on screen typed its call in this window, so the window gets out of its way.
    func release(_ calls: [Banner]) {
        guard !calls.isEmpty else { return }
        for id in calls.compactMap(\.call) { append(["at": now(), "call": id], to: "answered.jsonl") }
        banners.removeAll { b in calls.contains { $0.id == b.id } }
        let left = banners.contains { $0.source == Source.agent }
        if !left, hiddenBeforeCall || calls.contains(where: { $0.call == nil }) { window?.panel.orderOut(nil) }
    }
    func dismiss(_ b: Banner, open: Bool) {
        if open, let id = b.task, shown.contains(where: { $0.id == id }) { picked = id; seen(id) }
        if b.source != Source.agent { banners.removeAll { $0.id == b.id } } else if !open { release([b]) }
    }
    /// A task flashes in the color of the banner about it.
    func tint(_ id: String) -> Color { banners.first { $0.task == id }.map { Source.named($0.source).color } ?? .blue }

    /// The last seven days, worked out from the list and the archive, so nothing has to be logged separately.
    func week() -> [DayStats] {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        let text = (try? String(contentsOf: folder.appendingPathComponent("archive.jsonl"), encoding: .utf8)) ?? ""
        let old = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Archived.self, from: Data($0.utf8)) }
        let live = items.filter { !$0.waiting }.map { Archived(id: $0.id, status: state($0.id).status, created: $0.created, closedAt: state($0.id).closedAt, via: $0.via) }
        return (0..<7).reversed().map { back in
            let start = cal.date(byAdding: .day, value: -back, to: today)!, end = cal.date(byAdding: .day, value: 1, to: start)!
            var d = DayStats(id: start)
            for t in old + live {
                guard let made = day(t.created), made < end else { continue }
                let closed = t.status == "open" ? nil : day(t.closedAt)
                if made >= start { d.added += 1; if t.via != nil { d.sent += 1 } }
                if made < start, closed.map({ $0 >= start }) ?? true { d.carried += 1 }
                if t.status == "done", let closed, closed >= start, closed < end { d.done += 1; d.hours.append(closed.timeIntervalSince(made) / 3600) }
            }
            return d
        }
    }

    func state(_ id: String) -> ItemState { saved.items[id] ?? ItemState() }
    func isOpen(_ item: Item) -> Bool { state(item.id).status == "open" }
    // Closed tasks stay on screen until the end of the day they were closed.
    var shown: [Item] { items.filter { isOpen($0) || day(state($0.id).closedAt).map(Calendar.current.isDateInToday) ?? false } }
    var tasks: [Item] { shown.filter { !$0.waiting } }
    var waitingOnYou: Int { tasks.filter { isOpen($0) }.count }
    var closed: Int { tasks.filter { !isOpen($0) }.count }
    var current: Item? { shown.first { $0.id == picked } ?? shown.first { isOpen($0) && !$0.waiting } }

    func mark(_ id: String, _ status: String) {
        change { $0.items[id, default: ItemState()].status = status; $0.items[id]!.closedAt = status == "open" ? nil : now() }
        picked = nil
        release(banners.filter { $0.source == Source.agent && $0.task == id }) // Done also lets an agent go on
        banners.removeAll { $0.task == id }
    }
    func seen(_ id: String) { if news[id] != nil { news[id] = nil } }
    func setFeedback(_ id: String, _ text: String) { change { $0.items[id, default: ItemState()].feedback = text } }
    func submit(_ id: String) {
        let text = state(id).feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let typed = text.firstMatch(of: #/(?i)^@me\s*#?(\d*)\s*:\s*(.*)$/#) { // an agent on screen calling you, not a note for it
            setFeedback(id, "")
            let n = (Int(typed.1) ?? 0) - 1, words = typed.2.isEmpty ? "Come take a look." : typed.2.prefix(1).uppercased() + typed.2.dropFirst()
            return call(Banner(source: Source.agent, text: words, task: handed.indices.contains(n) ? handed[n] : nil))
        }
        change { $0.items[id, default: ItemState()].feedback = ""; $0.items[id]!.notes = ($0.items[id]!.notes ?? []) + [text] }
        append(["at": now(), "id": id, "note": text], to: "notes.jsonl")
    }
    func setDraft(_ text: String) { change { $0.draft = text } }
    /// A new task works by itself. An agent that is listening can fill in the rest with `altimeter put`.
    @discardableResult func add() -> Bool {
        let text = (saved.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let item = Item(id: "new-\(Int(Date().timeIntervalSince1970 * 1000))", title: text, why: "", group: "Inbox", who: "You", created: now())
        var added = false
        locked {
            let url = folder.appendingPathComponent("items.json")
            var all: [Item] = []
            if let data = try? Data(contentsOf: url) {
                guard let list = try? JSONDecoder().decode([Item].self, from: data) else { return } // never write over a list that did not load
                all = list
            }
            let spot = all.firstIndex { $0.group == item.group } ?? all.firstIndex(where: \.waiting) ?? all.count
            all.insert(item, at: spot)
            added = write(all, to: "items.json")
            if added { itemsStamp = modified("items.json"); withAnimation(.easeOut(duration: 0.3)) { items = all } }
        }
        guard added else { return false }
        setDraft("")
        append(["at": now(), "id": item.id, "note": text], to: "notes.jsonl")
        return true
    }
    private func change(_ edit: (inout SavedState) -> Void) {
        locked { readState(); edit(&saved); _ = write(saved, to: "state.json"); stateStamp = modified("state.json") }
    }
    private func write(_ value: some Encodable, to name: String) -> Bool {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)) != nil
    }
    private func append(_ entry: [String: String], to name: String) {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        guard var line = try? enc.encode(entry) else { return }
        line.append(0x0A)
        let url = folder.appendingPathComponent(name)
        locked {
            if let file = try? FileHandle(forWritingTo: url) { file.seekToEndOfFile(); file.write(line); try? file.close() }
            else { try? line.write(to: url) }
        }
    }
    /// Every open task with steps, in one message an agent can work from without seeing this window.
    func handoff() -> String {
        let own = folder.appendingPathComponent("skydive-rules.txt") // yours wins over the one that ships with the app
        let rules = [own, Bundle.main.url(forResource: "skydive-rules", withExtension: "txt")].compactMap { $0 }
            .lazy.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first ?? ""
        let dive = tasks.filter { isOpen($0) && !($0.steps ?? []).isEmpty }
        handed = dive.map(\.id)
        let parts = dive.enumerated().map { n, t in
            var lines = ["TASK \(n + 1): \(t.title)", "Why: \(t.why)"]
            if let apps = t.apps { lines.append("Apps: \(apps)") }
            lines += (t.links ?? []).map { "Link: \($0.label) = \($0.url)" }
            lines += (state(t.id).notes ?? []).map { "Note from me: \($0)" }
            if let draft = t.draft { lines += ["Draft, exact text:", "<<<", draft, ">>>"] }
            lines.append("Steps:")
            lines += (t.steps ?? []).enumerated().map { "\($0 + 1). \($1)" }
            return lines.joined(separator: "\n")
        }
        return ([rules.trimmingCharacters(in: .whitespacesAndNewlines)] + parts).joined(separator: "\n\n")
    }
    func skydive() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(handoff(), forType: .string)
        window?.panel.orderOut(nil)
    }
}
