import AppKit
import SwiftUI

struct ShuffleState: Equatable {
    let cardID: String
    let aboveDeck: Bool
    let previewDepths: [String: Int]
}

private struct InboxLine: Decodable {
    var id: String?
}

private struct CatchUpLaunchResult: Decodable {
    var mode: String?
    var harness: String?
    var thread: String?
    var openUrl: String?
    var taskId: String?
    var summary: String?
}

private struct NoteSendResult: Decodable {
    var status: String?
    var target: String?
    var startedNewThread: Bool?
    var threadId: String?
    var thread: String?
    var openUrl: String?
    var error: String?
}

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

    // Spatial deck & Quick Capture UI state
    @Published var deckOrder: [String] = []
    @Published var easyFirst = false
    @Published var collapsed = false
    @Published var quickCaptureOpen = false
    @Published var pullOffset: CGFloat = 0
    @Published var isDraggingCard = false
    @Published var shufflePhase: ShuffleState?
    @Published var draftAttachments: [Attachment] = []
    @Published var draftTTL: AttachmentTTL = .day
    @Published var catchUpFeedback: String?
    @Published var catchUpRunning = false
    @Published var settings: AltimeterSettings = .defaults()

    let commitThreshold: CGFloat = 145
    let autoCommitThreshold: CGFloat = 260
    private var wheelFinishWork: DispatchWorkItem?
    private var gestureLockedUntilLift = false
    private var crossedCommitInGesture = false
    private var catchUpProcess: Process?
    private var handed: [String] = [] // task ids in the order an agent was given them, so "@me 2:" finds its task
    private var hiddenBeforeCall = false
    private var itemsStamp: Date?
    private var stateStamp: Date?
    private var settingsStamp: Date?
    private var showStamp: Date?
    private var bannerStamp: Date?
    private var bannersRead = 0

    init() {
        showStamp = modified("show")
        bannersRead = bannerLines().count // only what arrives from now on
        bannerStamp = modified("banners.jsonl")
        reload()
        sweepExpiredAttachments()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.reload() }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.sweepExpiredAttachments() }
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
            openFromExternalTrigger()
        }
        readState()
        readSettings()
        readInbox()
        // Read before items.json, so a banner about a brand new task leaves the flash to the task itself.
        if let stamp = modified("banners.jsonl"), stamp != bannerStamp {
            bannerStamp = stamp
            let lines = bannerLines()
            var receivedNew = false
            for line in lines.dropFirst(bannersRead) {
                if let b = try? JSONDecoder().decode(Banner.self, from: Data(line.utf8)) {
                    receivedNew = true
                    b.source == Source.agent ? call(b) : show(b)
                }
            }
            bannersRead = lines.count
            if receivedNew { window?.revealForContent() }
        }
        let list = modified("items.json")
        defer { NSApp.dockTile.badgeLabel = waitingOnYou == 0 ? nil : "\(waitingOnYou)" } // seen even when the window is hidden
        guard list != itemsStamp else { return }
        itemsStamp = list
        do {
            let fresh = try JSONDecoder().decode([Item].self, from: Data(contentsOf: folder.appendingPathComponent("items.json")))
            let before = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            let changed = before.isEmpty ? [] : fresh.filter { before[$0.id] != $0 && isOpen($0) }
            let hadActionable = waitingOnYou > 0
            withAnimation(.easeOut(duration: 0.25)) {
                items = fresh
                syncDeckOrder()
            }
            loadError = nil
            for item in changed { news[item.id] = before[item.id] == nil ? "new" : news[item.id] ?? "updated" }
            DispatchQueue.main.async { // after a new row is on screen, so it can flash too
                if let last = changed.last { self.latest = last.id }
                for item in changed { self.flashes[item.id, default: 0] += 1 }
                if !hadActionable && self.waitingOnYou > 0 {
                    self.quickCaptureOpen = false
                    self.window?.revealForContent()
                }
                self.window?.syncFrame()
            }
        }
        catch { loadError = "items.json did not load: \(error)" }
    }

    private func openFromExternalTrigger() {
        if waitingOnYou == 0 && banners.isEmpty {
            openQuickCapture()
        } else {
            window?.revealForContent()
        }
    }

    private func bannerLines() -> [Substring] {
        ((try? String(contentsOf: folder.appendingPathComponent("banners.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
    }

    private func readState() {
        let stamp = modified("state.json")
        guard stamp != stateStamp, let data = try? Data(contentsOf: folder.appendingPathComponent("state.json")),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        saved = s; stateStamp = stamp
        syncDeckOrder()
    }

    private func readSettings() {
        let url = folder.appendingPathComponent("settings.json")
        if !FileManager.default.fileExists(atPath: url.path) {
            saveSettings(.defaults())
            return
        }
        let stamp = modified("settings.json")
        guard stamp != settingsStamp, let data = try? Data(contentsOf: url),
              var s = try? JSONDecoder().decode(AltimeterSettings.self, from: data) else { return }
        if s.migrateIfNeeded() {
            saveSettings(s)
            return
        }
        settings = s
        settingsStamp = stamp
    }

    var lastCatchUpThread: String? {
        saved.catchUpThread ?? items.first(where: { $0.id == "catch-up" })?.thread
    }

    var connection: ConnectionConfig {
        settings.effectiveConnection
    }

    var isT3Configured: Bool {
        guard let hcfg = settings.harnesses["t3-thread"] else { return false }
        return hcfg.enabled && FileManager.default.isExecutableFile(atPath: (hcfg.command as NSString).expandingTildeInPath)
    }

    func setConnectionMode(_ mode: String) {
        var updated = settings
        var conn = updated.effectiveConnection
        let prevMode = conn.mode
        conn.mode = mode
        switch mode {
        case "t3-code":
            if conn.noteSend == "queue-only" { conn.noteSend = "task-or-catchup" }
            if prevMode == "claude-wait" && conn.noThread == "save-only" { conn.noThread = "start-thread" }
            if updated.harnesses["t3-thread"] == nil {
                updated.harnesses["t3-thread"] = AltimeterSettings.defaultT3ThreadHarness()
            } else {
                updated.harnesses["t3-thread"]?.enabled = true
            }
            updated.catchUp.harness = "t3-thread"
            updated.catchUp.fallbackOrder = ["t3-thread"] + updated.catchUp.fallbackOrder.filter { $0 != "t3-thread" }
        case "claude-wait":
            conn.noteSend = "queue-only"
            conn.noThread = "save-only"
        default:
            break
        }
        updated.connection = conn
        updated.version = AltimeterSettings.currentVersion
        saveSettings(updated)
    }

    func updateConnection(_ edit: (inout ConnectionConfig) -> Void) {
        var updated = settings
        var conn = updated.effectiveConnection
        edit(&conn)
        updated.connection = conn
        updated.version = AltimeterSettings.currentVersion
        saveSettings(updated)
    }

    func noteComposerTarget(for item: Item) -> (label: String, isT3: Bool, isWait: Bool) {
        let conn = connection
        if !conn.usesDirectT3Notes {
            return ("→ wait", false, true)
        }
        if let t = item.thread, ExternalLinks.isT3Thread(t) {
            return ("→ T3", true, false)
        }
        if conn.noteSend == "task-or-catchup", let cu = lastCatchUpThread, ExternalLinks.isT3Thread(cu) {
            return ("→ Catch-up", true, false)
        }
        if conn.noThread == "start-thread" {
            return ("→ New T3", true, false)
        }
        return ("→ Save", false, false)
    }

    func resolveCLIPath() -> String? {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment["ALTIMETER_CLI"], !override.isEmpty, fm.isExecutableFile(atPath: override) {
            return override
        }
        let repoSibling = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("altimeter").path
        if fm.isExecutableFile(atPath: repoSibling) {
            return repoSibling
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let installed = "\(home)/.local/bin/altimeter"
        if fm.isExecutableFile(atPath: installed) {
            return installed
        }
        return nil
    }

    private func cliEnvironment() -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = ProcessInfo.processInfo.environment
        let basePath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = basePath + (env["PATH"].map { ":\($0)" } ?? "")
        env["ALTIMETER_DIR"] = folder.path
        return env
    }

    func saveSettings(_ updated: AltimeterSettings) {
        locked {
            if write(updated, to: "settings.json") {
                settings = updated
                settingsStamp = modified("settings.json")
            }
        }
    }

    func openSettingsFile() {
        let url = folder.appendingPathComponent("settings.json")
        if !FileManager.default.fileExists(atPath: url.path) { saveSettings(settings) }
        NSWorkspace.shared.open(url)
    }

    func openCatchUpLog() {
        let url = folder.appendingPathComponent("catch-up.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
    }

    private func readInbox() {
        let lines = ((try? String(contentsOf: folder.appendingPathComponent("notes.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
        let handled = (try? String(contentsOf: folder.appendingPathComponent("handled"), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let ids = Set(lines.dropFirst(handled).compactMap { (try? JSONDecoder().decode(InboxLine.self, from: Data($0.utf8)))?.id })
        if ids != withAgent { withAgent = ids }
    }

    private var window: AppDelegate? { NSApp.delegate as? AppDelegate }

    // MARK: - Deck Ordering & Spatial Shuffling

    /// Open items shown in the physical deck (actionable tasks first, Waiting items tucked at the back).
    var openItems: [Item] {
        let actionable = items.filter { isOpen($0) && !$0.waiting }
        let waiting = items.filter { isOpen($0) && $0.waiting }
        return actionable + waiting
    }

    var deckItems: [Item] {
        let byID = Dictionary(openItems.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let ordered = deckOrder.compactMap { byID[$0] }
        if ordered.count == openItems.count { return ordered }
        let seenIDs = Set(ordered.map(\.id))
        return ordered + openItems.filter { !seenIDs.contains($0.id) }
    }

    func countInGroup(_ group: String) -> Int {
        deckItems.filter { $0.group == group }.count
    }

    func syncDeckOrder() {
        let currentOpen = openItems
        let valid = Set(currentOpen.map(\.id))
        var kept = deckOrder.filter { valid.contains($0) }
        let keptSet = Set(kept)
        let incoming = currentOpen.filter { !keptSet.contains($0.id) }
        if !incoming.isEmpty {
            // If an incoming item is first in items.json (e.g. `--top` or brand new capture), put it in front.
            let firstID = currentOpen.first?.id
            for item in incoming {
                if item.id == firstID && !kept.isEmpty {
                    kept.insert(item.id, at: 0)
                } else if item.waiting {
                    kept.append(item.id)
                } else {
                    let waitIdx = kept.firstIndex { id in currentOpen.first(where: { $0.id == id })?.waiting == true } ?? kept.count
                    kept.insert(item.id, at: waitIdx)
                }
            }
        }
        if easyFirst {
            kept = sortByCognitiveLoad(kept, items: currentOpen)
        }
        if kept != deckOrder { deckOrder = kept }
    }

    func toggleEasyFirst() {
        easyFirst.toggle()
        let currentOpen = openItems
        withAnimation(.spring(duration: 0.32, bounce: 0.12)) {
            if easyFirst {
                deckOrder = sortByCognitiveLoad(deckOrder, items: currentOpen)
            } else {
                deckOrder = currentOpen.map(\.id)
            }
        }
    }

    private func sortByCognitiveLoad(_ ids: [String], items: [Item]) -> [String] {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let actionable = ids.filter { byID[$0]?.waiting == false }
        let waiting = ids.filter { byID[$0]?.waiting == true }
        let sorted = actionable.enumerated().sorted { lhs, rhs in
            let lr = byID[lhs.element]?.cognitiveLoad?.rank ?? 2
            let rr = byID[rhs.element]?.cognitiveLoad?.rank ?? 2
            return lr != rr ? lr < rr : lhs.offset < rhs.offset
        }.map(\.element)
        return sorted + waiting
    }

    func handleHorizontalScroll(deltaX: CGFloat, hasTouchPhase: Bool, isEnding: Bool) {
        if isEnding {
            wheelFinishWork?.cancel()
            crossedCommitInGesture = false
            if gestureLockedUntilLift {
                gestureLockedUntilLift = false
                isDraggingCard = false
                return
            }
            finishElasticScroll()
            return
        }
        guard !gestureLockedUntilLift, !quickCaptureOpen, !collapsed, shufflePhase == nil, deckItems.count > 1 else { return }
        isDraggingCard = true
        let nextPull = max(-280, min(280, pullOffset + deltaX))
        let nowArmed = abs(nextPull) >= commitThreshold
        if nowArmed != crossedCommitInGesture {
            crossedCommitInGesture = nowArmed
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        pullOffset = nextPull

        // Continuing a decisive swipe well past green commits immediately and waits for finger lift.
        if abs(pullOffset) >= autoCommitThreshold {
            wheelFinishWork?.cancel()
            let forward = pullOffset < 0
            if hasTouchPhase { gestureLockedUntilLift = true }
            crossedCommitInGesture = false
            isDraggingCard = false
            shuffleStep(forward: forward)
            return
        }

        // Trackpad gestures hold cleanly while fingers stay down; only discrete mouse wheels (no touch phase) use a timeout.
        wheelFinishWork?.cancel()
        if !hasTouchPhase {
            let work = DispatchWorkItem { [weak self] in self?.finishElasticScroll() }
            wheelFinishWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        }
    }

    func finishElasticScroll() {
        wheelFinishWork?.cancel()
        let active = isDraggingCard || pullOffset != 0
        isDraggingCard = false
        crossedCommitInGesture = false
        guard active, shufflePhase == nil else { return }
        if abs(pullOffset) >= commitThreshold && deckItems.count > 1 {
            let forward = pullOffset < 0
            shuffleStep(forward: forward)
        } else {
            withAnimation(.spring(duration: 0.30, bounce: 0.22)) {
                pullOffset = 0
            }
        }
    }

    /// Starts a live T3 Code catch-up thread (default) or falls back to configured catch-up harnesses in settings.json.
    func requestCatchUp() {
        if catchUpRunning {
            catchUpProcess?.terminate()
            catchUpProcess = nil
            catchUpRunning = false
            catchUpFeedback = "Stopped"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                if self?.catchUpFeedback == "Stopped" { self?.catchUpFeedback = nil }
            }
            return
        }

        let conn = connection
        let prefersLiveT3 = conn.mode != "claude-wait" && settings.catchUp.harness == "t3-thread" && (settings.harnesses["t3-thread"]?.enabled ?? false)
        let prompt = settings.catchUp.prompt ?? "Run catch-up across all open Altimeter tasks and reconcile with latest GitHub, Linear, and T3 thread state."
        if conn.mode == "claude-wait" || (!prefersLiveT3 && listening) {
            appendJSON(["at": now(), "id": "catch-up", "action": "catch-up", "note": prompt], to: "notes.jsonl")
            let label = listening ? "Sent" : "Queued"
            catchUpFeedback = label
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                if self?.catchUpFeedback == label { self?.catchUpFeedback = nil }
            }
            return
        }

        guard let cliPath = resolveCLIPath() else {
            catchUpFeedback = "No CLI"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.catchUpFeedback = nil }
            return
        }

        let proc = Process()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = ["catch-up", "--no-open", "--json"]
        proc.standardOutput = outPipe
        proc.environment = cliEnvironment()

        catchUpRunning = true
        catchUpFeedback = nil
        catchUpProcess = proc

        proc.terminationHandler = { [weak self] finished in
            let outputData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let parsed = try? JSONDecoder().decode(CatchUpLaunchResult.self, from: outputData)
            DispatchQueue.main.async {
                guard let self else { return }
                self.catchUpProcess = nil
                let wasRunning = self.catchUpRunning
                self.catchUpRunning = false
                if wasRunning {
                    self.reload()
                    if finished.terminationStatus == 0 {
                        if let thread = parsed?.thread ?? parsed?.openUrl {
                            ExternalLinks.open(thread)
                            if let taskID = parsed?.taskId, self.openItems.contains(where: { $0.id == taskID }) {
                                self.promoteToFront(taskID, flash: true)
                            }
                            self.catchUpFeedback = "Opened"
                        } else {
                            self.catchUpFeedback = "Done"
                        }
                    } else {
                        self.catchUpFeedback = "Failed"
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                        self?.catchUpFeedback = nil
                    }
                }
            }
        }

        do {
            try proc.run()
        } catch {
            catchUpProcess = nil
            catchUpRunning = false
            catchUpFeedback = "Failed"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in self?.catchUpFeedback = nil }
        }
    }

    /// True two-phase physical shuffle: peel card past the left edge while neighbors shift -> swap z-order -> glide into destination slot.
    func shuffleStep(forward: Bool) {
        guard shufflePhase == nil, deckOrder.count > 1 else { return }
        let order = deckOrder
        if forward {
            let frontID = order[0]
            var preview: [String: Int] = [:]
            for (idx, id) in order.enumerated() where idx > 0 { preview[id] = idx - 1 }
            withAnimation(.easeInOut(duration: 0.18)) {
                pullOffset = 0
                shufflePhase = ShuffleState(cardID: frontID, aboveDeck: true, previewDepths: preview)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.185) { [weak self] in
                guard let self, self.deckOrder.first == frontID else {
                    self?.shufflePhase = nil
                    return
                }
                withAnimation(.spring(duration: 0.30, bounce: 0.14)) {
                    self.deckOrder.append(self.deckOrder.removeFirst())
                    self.picked = self.deckOrder.first
                    self.shufflePhase = nil
                }
            }
        } else {
            let backID = order[order.count - 1]
            var preview: [String: Int] = [:]
            for (idx, id) in order.enumerated() where idx < order.count - 1 { preview[id] = idx + 1 }
            withAnimation(.easeInOut(duration: 0.18)) {
                pullOffset = 0
                shufflePhase = ShuffleState(cardID: backID, aboveDeck: false, previewDepths: preview)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.185) { [weak self] in
                guard let self, self.deckOrder.last == backID else {
                    self?.shufflePhase = nil
                    return
                }
                withAnimation(.spring(duration: 0.30, bounce: 0.14)) {
                    self.deckOrder.insert(self.deckOrder.removeLast(), at: 0)
                    self.picked = self.deckOrder.first
                    self.shufflePhase = nil
                }
            }
        }
    }

    func promoteToFront(_ id: String, flash: Bool = false) {
        quickCaptureOpen = false
        collapsed = false
        window?.syncFrame()
        syncDeckOrder()
        guard let idx = deckOrder.firstIndex(of: id) else { return }
        seen(id)
        if idx == 0 {
            picked = id
            if flash { flashes[id, default: 0] += 1 }
            return
        }
        guard shufflePhase == nil else {
            deckOrder.remove(at: idx)
            deckOrder.insert(id, at: 0)
            picked = id
            return
        }
        var preview: [String: Int] = [:]
        for (cidx, cid) in deckOrder.enumerated() where cidx < idx { preview[cid] = cidx + 1 }
        withAnimation(.easeInOut(duration: 0.17)) {
            pullOffset = 0
            shufflePhase = ShuffleState(cardID: id, aboveDeck: true, previewDepths: preview)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.175) { [weak self] in
            guard let self else { return }
            withAnimation(.spring(duration: 0.30, bounce: 0.14)) {
                if let cur = self.deckOrder.firstIndex(of: id) {
                    self.deckOrder.remove(at: cur)
                    self.deckOrder.insert(id, at: 0)
                }
                self.picked = id
                self.shufflePhase = nil
            }
            if flash { self.flashes[id, default: 0] += 1 }
        }
    }

    func toggleCollapsed() {
        withAnimation(.spring(duration: 0.24, bounce: 0.08)) {
            collapsed.toggle()
        }
        window?.syncFrame()
    }

    func openQuickCapture() {
        quickCaptureOpen = true
        collapsed = false
        window?.revealForCapture()
    }

    func closeQuickCapture() {
        quickCaptureOpen = false
        if waitingOnYou == 0 && banners.isEmpty {
            window?.hideWindow()
        } else {
            window?.syncFrame()
        }
    }

    // MARK: - Banners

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
        window?.syncFrame()
    }

    /// Pulls a tucked banner card to the front of the deck AND opens its linked task if present.
    func focus(_ b: Banner) {
        if let idx = banners.firstIndex(where: { $0.id == b.id }), idx > 0 {
            banners.insert(banners.remove(at: idx), at: 0)
        }
        if let id = b.task, openItems.contains(where: { $0.id == id }) {
            promoteToFront(id, flash: true)
        }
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
        for id in calls.compactMap(\.call) { appendJSON(["at": now(), "call": id], to: "answered.jsonl") }
        banners.removeAll { b in calls.contains { $0.id == b.id } }
        let left = banners.contains { $0.source == Source.agent }
        if !left, hiddenBeforeCall || calls.contains(where: { $0.call == nil }) || (waitingOnYou == 0 && banners.isEmpty && !quickCaptureOpen) {
            window?.hideWindow()
        } else {
            window?.syncFrame()
        }
    }

    func dismiss(_ b: Banner, open: Bool) {
        if open {
            if let id = b.task, openItems.contains(where: { $0.id == id }) {
                promoteToFront(id, flash: true)
            }
            if let thread = b.thread {
                ExternalLinks.open(thread)
            }
        }
        if b.source != Source.agent {
            banners.removeAll { $0.id == b.id }
            if waitingOnYou == 0 && banners.isEmpty && !quickCaptureOpen {
                window?.hideWindow()
            } else {
                window?.syncFrame()
            }
        } else if !open {
            release([b])
        }
    }

    /// A task flashes in the color of the banner about it.
    func tint(_ id: String) -> Color { banners.first { $0.task == id }.map { Source.named($0.source).color } ?? .blue }

    // MARK: - Stats & State

    /// The last seven days, worked out from the list and the archive, so nothing has to be logged separately.
    func week() -> [DayStats] {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        let text = (try? String(contentsOf: folder.appendingPathComponent("archive.jsonl"), encoding: .utf8)) ?? ""
        let old = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Archived.self, from: Data($0.utf8)) }.filter { !($0.who?.hasPrefix("Waiting") ?? false) }
        let live = items.filter { !$0.waiting }.map { Archived(id: $0.id, status: state($0.id).status, created: $0.created, closedAt: state($0.id).closedAt, via: $0.via, who: $0.who) }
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
    // Closed tasks stay countable for today's dial.
    var shown: [Item] { items.filter { isOpen($0) || day(state($0.id).closedAt).map(Calendar.current.isDateInToday) ?? false } }
    var tasks: [Item] { shown.filter { !$0.waiting } }
    var waitingOnYou: Int { tasks.filter { isOpen($0) }.count }
    var closed: Int { tasks.filter { !isOpen($0) }.count }
    var current: Item? { deckItems.first }

    func mark(_ id: String, _ status: String) {
        change { $0.items[id, default: ItemState()].status = status; $0.items[id]!.closedAt = status == "open" ? nil : now() }
        picked = nil
        release(banners.filter { $0.source == Source.agent && $0.task == id }) // Done also lets an agent go on
        banners.removeAll { $0.task == id }
        if status != "open" {
            cleanupAttachments(for: id)
        }
        withAnimation(.spring(duration: 0.28, bounce: 0.1)) {
            syncDeckOrder()
        }
        NSApp.dockTile.badgeLabel = waitingOnYou == 0 ? nil : "\(waitingOnYou)"
        if waitingOnYou == 0 && banners.isEmpty && !quickCaptureOpen {
            window?.hideWindow()
        } else {
            window?.syncFrame()
        }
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
        let directT3 = connection.usesDirectT3Notes
        let initialDelivery = directT3
            ? NoteDelivery(status: "sending", target: "t3-thread", thread: nil, error: nil, at: now())
            : NoteDelivery(status: "queued", target: "wait", thread: nil, error: nil, at: now())
        var noteIndex = 0
        change {
            $0.items[id, default: ItemState()].feedback = ""
            let next = ($0.items[id]!.notes ?? []) + [text]
            noteIndex = next.count - 1
            $0.items[id]!.notes = next
            var deliveries = $0.items[id]!.noteDeliveries ?? [:]
            deliveries["\(noteIndex)"] = initialDelivery
            $0.items[id]!.noteDeliveries = deliveries
        }
        appendJSON(["at": now(), "id": id, "note": text], to: "notes.jsonl")
        if directT3 {
            dispatchNoteToT3(taskID: id, noteIndex: noteIndex, text: text, startThread: false)
        }
    }

    func retryNoteSend(_ id: String, index: Int, startThread: Bool = false) {
        guard let notes = state(id).notes, notes.indices.contains(index) else { return }
        let text = notes[index]
        setNoteDelivery(id, index: index, delivery: NoteDelivery(status: "sending", target: startThread ? "t3-new-thread" : "t3-thread", thread: nil, error: nil, at: now()))
        dispatchNoteToT3(taskID: id, noteIndex: index, text: text, startThread: startThread)
    }

    func noteDelivery(_ id: String, index: Int) -> NoteDelivery? {
        state(id).noteDeliveries?["\(index)"]
    }

    private func setNoteDelivery(_ id: String, index: Int, delivery: NoteDelivery) {
        change {
            var deliveries = $0.items[id, default: ItemState()].noteDeliveries ?? [:]
            deliveries["\(index)"] = delivery
            $0.items[id]!.noteDeliveries = deliveries
        }
    }

    private func dispatchNoteToT3(taskID: String, noteIndex: Int, text: String, startThread: Bool) {
        guard let cliPath = resolveCLIPath() else {
            setNoteDelivery(taskID, index: noteIndex, delivery: NoteDelivery(status: "failed", target: "t3-thread", thread: nil, error: "CLI not found", at: now()))
            return
        }

        let proc = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        var args = ["note-send", taskID, "--stdin", "--no-open", "--json"]
        if startThread { args.append("--start-thread") }
        proc.arguments = args
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.environment = cliEnvironment()

        proc.terminationHandler = { [weak self] finished in
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let parsed = try? JSONDecoder().decode(NoteSendResult.self, from: outData)
            let fallbackErr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self else { return }
                let status = parsed?.status ?? (finished.terminationStatus == 0 ? "sent" : "failed")
                let delivery = NoteDelivery(
                    status: status,
                    target: parsed?.target,
                    thread: parsed?.thread,
                    error: status == "failed" ? (parsed?.error ?? (fallbackErr?.isEmpty == false ? fallbackErr : "exit \(finished.terminationStatus)")) : nil,
                    at: now()
                )
                self.setNoteDelivery(taskID, index: noteIndex, delivery: delivery)
                if parsed?.startedNewThread == true {
                    self.reload()
                }
            }
        }

        do {
            try proc.run()
            if let data = text.data(using: .utf8) {
                inPipe.fileHandleForWriting.write(data)
            }
            try? inPipe.fileHandleForWriting.close()
        } catch {
            setNoteDelivery(taskID, index: noteIndex, delivery: NoteDelivery(status: "failed", target: "t3-thread", thread: nil, error: error.localizedDescription, at: now()))
        }
    }

    func setDraft(_ text: String) { change { $0.draft = text } }

    // MARK: - Pasteboard & Attachment Staging (24h default TTL + delete on done)

    private var draftFolder: URL {
        let dir = attachmentsRoot.appendingPathComponent("draft")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    func stagePasteboard(stageLongText: Bool = true) -> Bool {
        let pb = NSPasteboard.general

        // 1. Finder file URLs -> reference original path (never copy or delete user files)
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            stageFileURLs(urls)
            return true
        }

        // 2. Clipboard images / screenshots -> save compressed PNG into ~/.altimeter/attachments/draft/
        if let image = NSImage(pasteboard: pb), let png = pngData(from: image) {
            let id = UUID().uuidString.prefix(8)
            let name = "screenshot-\(draftAttachments.count + 1).png"
            let dest = draftFolder.appendingPathComponent("\(id)-\(name)")
            if (try? png.write(to: dest, options: .atomic)) != nil {
                draftAttachments.append(Attachment(
                    id: String(id),
                    name: name,
                    path: dest.path,
                    kind: "image",
                    sizeBytes: png.count,
                    managed: true,
                    expiresAt: draftTTL.expiresAt(),
                    retention: draftTTL.rawValue
                ))
                window?.syncFrame()
                return true
            }
        }

        // 3. Long pasted text / logs -> save as .txt snippet so task JSON stays lean
        if stageLongText, let str = pb.string(forType: .string) {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            let lineCount = trimmed.components(separatedBy: .newlines).count
            if trimmed.count > 180 || lineCount >= 5 {
                let id = UUID().uuidString.prefix(8)
                let name = "pasted-\(draftAttachments.count + 1).txt"
                let dest = draftFolder.appendingPathComponent("\(id)-\(name)")
                if let data = trimmed.data(using: .utf8), (try? data.write(to: dest, options: .atomic)) != nil {
                    draftAttachments.append(Attachment(
                        id: String(id),
                        name: name,
                        path: dest.path,
                        kind: "text",
                        sizeBytes: data.count,
                        managed: true,
                        expiresAt: draftTTL.expiresAt(),
                        retention: draftTTL.rawValue
                    ))
                    if (saved.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Review pasted text"
                        setDraft(String(firstLine.prefix(72)))
                    }
                    window?.syncFrame()
                    return true
                }
            }
        }
        return false
    }

    func stageFileURLs(_ urls: [URL]) {
        for url in urls where url.isFileURL {
            let ext = url.pathExtension.lowercased()
            let isImg = ["png", "jpg", "jpeg", "webp", "gif", "heic", "tiff"].contains(ext)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let bytes = attrs?[.size] as? Int
            draftAttachments.append(Attachment(
                id: String(UUID().uuidString.prefix(8)),
                name: url.lastPathComponent,
                path: url.path,
                kind: isImg ? "image" : "file",
                sizeBytes: bytes,
                managed: false,
                expiresAt: nil,
                retention: "ref"
            ))
        }
        window?.syncFrame()
    }

    func removeDraftAttachment(_ att: Attachment) {
        draftAttachments.removeAll { $0.id == att.id }
        if att.isManaged { try? FileManager.default.removeItem(atPath: att.path) }
        window?.syncFrame()
    }

    func cycleDraftTTL() {
        draftTTL = draftTTL.next
        let exp = draftTTL.expiresAt()
        draftAttachments = draftAttachments.map { att in
            guard att.isManaged else { return att }
            var copy = att
            copy.expiresAt = exp
            copy.retention = draftTTL.rawValue
            return copy
        }
    }

    /// A new task works by itself. An agent that is listening can fill in the rest with `altimeter put`.
    func add() {
        let rawText = (saved.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawText.isEmpty ? (draftAttachments.first.map { "Review \($0.name)" } ?? "") : rawText
        guard !title.isEmpty else { return }

        let taskID = "new-\(Int(Date().timeIntervalSince1970 * 1000))"
        let finalizedAttachments = finalizeDraftAttachments(for: taskID)
        let whyText = finalizedAttachments.isEmpty
            ? ""
            : "Attached \(finalizedAttachments.count) item\(finalizedAttachments.count == 1 ? "" : "s") (\(draftTTL.label))."

        let item = Item(
            id: taskID,
            title: title,
            why: whyText,
            group: "Inbox",
            who: "You",
            created: now(),
            load: "low",
            attachments: finalizedAttachments.isEmpty ? nil : finalizedAttachments
        )

        var added = false
        locked {
            let url = folder.appendingPathComponent("items.json")
            var all: [Item] = []
            if let data = try? Data(contentsOf: url) {
                guard let list = try? JSONDecoder().decode([Item].self, from: data) else { return }
                all = list
            }
            all.insert(item, at: 0)
            added = write(all, to: "items.json")
            if added {
                itemsStamp = modified("items.json")
                withAnimation(.spring(duration: 0.28, bounce: 0.12)) {
                    items = all
                    syncDeckOrder()
                }
            }
        }
        guard added else { return }

        setDraft("")
        draftAttachments = []
        quickCaptureOpen = false
        collapsed = false

        var payload: [String: Any] = ["at": now(), "id": item.id, "note": title]
        if !finalizedAttachments.isEmpty {
            payload["attachments"] = finalizedAttachments.map { att -> [String: Any] in
                var d: [String: Any] = ["name": att.name, "path": att.path, "kind": att.kind, "managed": att.isManaged]
                if let exp = att.expiresAt { d["expiresAt"] = exp }
                if let ret = att.retention { d["retention"] = ret }
                return d
            }
        }
        appendJSON(payload, to: "notes.jsonl")
        NSApp.dockTile.badgeLabel = waitingOnYou == 0 ? nil : "\(waitingOnYou)"
        window?.syncFrame()
    }

    private func finalizeDraftAttachments(for taskID: String) -> [Attachment] {
        guard !draftAttachments.isEmpty else { return [] }
        let taskDir = attachmentsRoot.appendingPathComponent(taskID)
        let exp = draftTTL.expiresAt()
        return draftAttachments.map { att in
            guard att.isManaged else { return att }
            try? FileManager.default.createDirectory(at: taskDir, withIntermediateDirectories: true)
            let src = URL(fileURLWithPath: att.path)
            let dst = taskDir.appendingPathComponent(src.lastPathComponent)
            if (try? FileManager.default.moveItem(at: src, to: dst)) != nil {
                var copy = att
                copy.path = dst.path
                copy.expiresAt = exp
                copy.retention = draftTTL.rawValue
                return copy
            }
            return att
        }
    }

    private func cleanupAttachments(for taskID: String) {
        let dir = attachmentsRoot.appendingPathComponent(taskID)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Daily TTL sweep: deletes expired managed attachments and orphaned task folders so disk never bloats.
    func sweepExpiredAttachments() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 3600)

        // 1. Clean stale files in draft/ older than 24h (when not actively attached)
        let activeDraftPaths = Set(draftAttachments.map(\.path))
        if let draftFiles = try? fm.contentsOfDirectory(at: draftFolder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for f in draftFiles where !activeDraftPaths.contains(f.path) {
                let mtime = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if mtime < cutoff { try? fm.removeItem(at: f) }
            }
        }

        // 2. Sweep expired managed attachments from live items & delete orphaned folders
        var dirty = false
        locked {
            let url = folder.appendingPathComponent("items.json")
            guard let data = try? Data(contentsOf: url), var all = try? JSONDecoder().decode([Item].self, from: data) else { return }
            let openIDs = Set(all.filter { isOpen($0) }.map(\.id))

            for idx in all.indices {
                guard let atts = all[idx].attachments, !atts.isEmpty else { continue }
                let remaining = atts.filter { att in
                    guard att.isManaged else { return true }
                    if att.isExpired || !fm.fileExists(atPath: att.path) {
                        try? fm.removeItem(atPath: att.path)
                        return false
                    }
                    return true
                }
                if remaining != atts {
                    all[idx].attachments = remaining.isEmpty ? nil : remaining
                    dirty = true
                }
            }

            if let dirs = try? fm.contentsOfDirectory(at: attachmentsRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
                for dir in dirs {
                    let name = dir.lastPathComponent
                    if name == "draft" { continue }
                    if !openIDs.contains(name) {
                        try? fm.removeItem(at: dir)
                    } else if let sub = try? fm.contentsOfDirectory(atPath: dir.path), sub.isEmpty {
                        try? fm.removeItem(at: dir)
                    }
                }
            }

            if dirty, write(all, to: "items.json") {
                itemsStamp = modified("items.json")
                DispatchQueue.main.async { self.items = all }
            }
        }
    }

    private func pngData(from image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let maxDim: CGFloat = 2048
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = min(1, maxDim / max(w, h))
        let rep: NSBitmapImageRep
        if scale < 1 {
            let nw = Int((w * scale).rounded()), nh = Int((h * scale).rounded())
            guard let ctx = CGContext(
                data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
            guard let scaled = ctx.makeImage() else { return nil }
            rep = NSBitmapImageRep(cgImage: scaled)
        } else {
            rep = NSBitmapImageRep(cgImage: cg)
        }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Persistence Helpers

    private func change(_ edit: (inout SavedState) -> Void) {
        locked { readState(); edit(&saved); _ = write(saved, to: "state.json"); stateStamp = modified("state.json") }
    }

    private func write(_ value: some Encodable, to name: String) -> Bool {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)) != nil
    }

    private func appendJSON(_ entry: [String: Any], to name: String) {
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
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
            lines += (t.attachments ?? []).map { "Attachment: \($0.name) = \($0.path)" }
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
        window?.hideWindow()
    }
}
