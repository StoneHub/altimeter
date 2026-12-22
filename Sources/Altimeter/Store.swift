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
    var recoveredFrom: String?
    var threadId: String?
    var thread: String?
    var openUrl: String?
    var error: String?
}

private struct PRSyncResult: Decodable {
    struct ClosedItem: Decodable { var id: String? }
    var checked: Int?
    var closed: [ClosedItem]?
    var error: String?
}

private struct AutoArchiveResult: Decodable {
    struct Totals: Decodable {
        var archived: Int?
        var prunedState: Int?
        var prunedProbeCache: Int?
        var trimmedBanners: Int?
        var trimmedAnswered: Int?
        var trimmedNotes: Int?
    }
    var totals: Totals?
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

    // Multi-deck state (auto-hidden when only 1 deck is configured or when launched in --single-deck mode)
    let singleDeckMode: Bool = launchConfig.singleDeckMode
    let pinnedDeckLabel: String? = launchConfig.pinnedDeckLabel
    let pinnedDeckAccent: String? = launchConfig.pinnedDeckAccent
    @Published var decks: [DeckProfile] = []
    @Published var activeDeckID: String = "default"
    @Published var deckCounts: [String: Int] = [:]
    @Published var captureDeckID: String = "default"

    let commitThreshold: CGFloat = 145
    let autoCommitThreshold: CGFloat = 260
    private var wheelFinishWork: DispatchWorkItem?
    private var gestureLockedUntilLift = false
    private var crossedCommitInGesture = false
    private var catchUpProcess: Process?
    private var prSyncProcess: Process?
    private var maintenanceProcess: Process?
    private var activeProcesses: [ObjectIdentifier: Process] = [:]
    private var reloadTimer: Timer?
    private var prSyncTimer: Timer?
    private var maintenanceTimer: Timer?
    private var dirWatchers: [String: (fd: Int32, source: DispatchSourceFileSystemObject)] = [:]
    private var watcherDebounce: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var panelVisible = false
    private var systemAsleep = false
    private var isShuttingDown = false
    private var lastAutoArchiveDay: String?
    private var lastPRSyncAt: Date = .distantPast
    private var anyDeckHasOpenPRTasks = false
    private var handed: [String] = [] // task ids in the order an agent was given them, so "@me 2:" finds its task
    private var hiddenBeforeCall = false
    private var itemsStamp: Date?
    private var stateStamp: Date?
    private var settingsStamp: Date?
    private var decksStamp: Date?
    private var showStamp: Date?
    private var bannerStamp: Date?
    private var bannersRead = 0
    private var lastBannerLine: String?
    private var deckCountCache: [String: (itemsStamp: Date?, stateStamp: Date?, settingsStamp: Date?, count: Int, hasOpenPR: Bool)] = [:]
    private var inboxStamps: [String: (notes: Date?, handled: Date?)] = [:]
    private var taskMap: [String: (deckID: String, folder: URL, rawID: String)] = [:]
    private var allDeckStates: [String: SavedState] = [:]
    private var allDeckSettings: [String: AltimeterSettings] = [:]
    private var allDeckListening: [String: Bool] = [:]
    private var allDeckSignature: String = ""

    var showDeckBar: Bool { !singleDeckMode && decks.count > 1 }
    var isAllDecksView: Bool { !singleDeckMode && activeDeckID == "all" && decks.count > 1 }
    var totalOpenAcrossDecks: Int { decks.reduce(0) { $0 + (deckCounts[$1.id] ?? 0) } }
    var activeDeck: DeckProfile? { decks.first(where: { $0.id == activeDeckID }) ?? decks.first }
    var activeFolder: URL {
        if singleDeckMode || decks.isEmpty { return folder }
        if activeDeckID == "all" { return decks.first?.folderURL(relativeTo: folder) ?? folder }
        return activeDeck?.folderURL(relativeTo: folder) ?? folder
    }

    func folderForDeck(_ id: String) -> URL {
        if singleDeckMode { return folder }
        if let match = decks.first(where: { $0.id == id }) {
            return match.folderURL(relativeTo: folder)
        }
        return folder
    }

    func deckBadge(for itemID: String) -> DeckProfile? {
        guard isAllDecksView, let mapped = taskMap[itemID] else { return nil }
        return decks.first(where: { $0.id == mapped.deckID })
    }

    func resolveTask(_ displayID: String) -> (deckID: String, folder: URL, rawID: String) {
        if let mapped = taskMap[displayID] { return mapped }
        return (activeDeck?.id ?? "default", activeFolder, displayID)
    }

    init() {
        readDecksRegistry(initial: true)
        showStamp = modified("show", in: folder)
        let initialBanners = bannerLines(in: activeFolder)
        bannersRead = initialBanners.count // only what arrives from now on
        lastBannerLine = initialBanners.last.map(String.init)
        bannerStamp = modified("banners.jsonl", in: activeFolder)
        reload()
        sweepExpiredAttachments()
        syncDirectoryWatchers()
        installSleepWakeObservers()
        scheduleTimers()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.syncMergedPRsIfNeeded() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.runAutoMaintenanceIfNeeded(force: true) }
    }

    func setPanelVisible(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        scheduleReloadTimer()
        if visible && !systemAsleep && !isShuttingDown {
            reload()
        }
    }

    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        reloadTimer?.invalidate(); reloadTimer = nil
        prSyncTimer?.invalidate(); prSyncTimer = nil
        maintenanceTimer?.invalidate(); maintenanceTimer = nil
        watcherDebounce?.cancel(); watcherDebounce = nil
        wheelFinishWork?.cancel(); wheelFinishWork = nil

        for (_, watcher) in dirWatchers {
            watcher.source.cancel()
        }
        dirWatchers.removeAll()

        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { nc.removeObserver(obs) }
        workspaceObservers.removeAll()

        let running = Array(activeProcesses.values)
        activeProcesses.removeAll()
        for proc in running where proc.isRunning {
            proc.terminate()
        }
        if let p = catchUpProcess, p.isRunning { p.terminate() }
        if let p = prSyncProcess, p.isRunning { p.terminate() }
        if let p = maintenanceProcess, p.isRunning { p.terminate() }
        catchUpProcess = nil
        prSyncProcess = nil
        maintenanceProcess = nil
    }

    private func installSleepWakeObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.systemAsleep = true
            self.reloadTimer?.invalidate(); self.reloadTimer = nil
            self.prSyncTimer?.invalidate(); self.prSyncTimer = nil
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isShuttingDown else { return }
            self.systemAsleep = false
            self.scheduleTimers()
            self.reload()
            self.syncMergedPRsIfNeeded()
            self.runAutoMaintenanceIfNeeded()
        }
        workspaceObservers = [sleepObs, wakeObs]
    }

    private func scheduleTimers() {
        guard !isShuttingDown else { return }
        scheduleReloadTimer()
        prSyncTimer?.invalidate()
        prSyncTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            self?.syncMergedPRsIfNeeded()
        }
        prSyncTimer?.tolerance = 5
        if maintenanceTimer == nil {
            maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
                self?.sweepExpiredAttachments()
                self?.runAutoMaintenanceIfNeeded()
            }
            maintenanceTimer?.tolerance = 120
        }
    }

    private func scheduleReloadTimer() {
        reloadTimer?.invalidate()
        reloadTimer = nil
        guard !systemAsleep && !isShuttingDown else { return }
        let interval: TimeInterval = panelVisible ? 1.0 : 3.0
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.reload()
        }
        timer.tolerance = panelVisible ? 0.2 : 0.6
        reloadTimer = timer
    }

    /// Watches deck directories via kqueue so atomic updates from the CLI wake the UI immediately without busy polling.
    private func syncDirectoryWatchers() {
        guard !isShuttingDown else { return }
        var wanted: Set<String> = [folder.path]
        for d in decks {
            wanted.insert(d.folderURL(relativeTo: folder).path)
        }
        for path in Array(dirWatchers.keys) where !wanted.contains(path) {
            dirWatchers.removeValue(forKey: path)?.source.cancel()
        }
        for path in wanted where dirWatchers[path] == nil {
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .attrib], queue: .main)
            src.setEventHandler { [weak self] in
                guard let self, !self.isShuttingDown else { return }
                self.watcherDebounce?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.reload() }
                self.watcherDebounce = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
            }
            src.setCancelHandler { close(fd) }
            src.resume()
            dirWatchers[path] = (fd, src)
        }
    }

    private func localDayStamp() -> String {
        let df = DateFormatter()
        df.calendar = Calendar.current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date())
    }

    /// Runs `altimeter archive` automatically on launch and once per calendar day so closed tasks, stale state, and logs self-clean.
    func runAutoMaintenanceIfNeeded(force: Bool = false) {
        guard !isShuttingDown else { return }
        guard ProcessInfo.processInfo.environment["ALTIMETER_DISABLE_AUTO_ARCHIVE"] != "1" else { return }
        guard maintenanceProcess == nil else { return }
        let today = localDayStamp()
        guard force || lastAutoArchiveDay != today else { return }
        guard let cliPath = resolveCLIPath() else { return }

        lastAutoArchiveDay = today
        var args = ["archive", "--json"]
        if !singleDeckMode && decks.count > 1 {
            args.insert("--all-decks", at: 1)
        }
        let targetDir = (!singleDeckMode && decks.count > 1) ? folder : activeFolder
        maintenanceProcess = runCLIProcess(
            cliPath: cliPath,
            arguments: args,
            environment: cliEnvironment(for: targetDir),
            stdinData: nil
        ) { [weak self] exitCode, outData, errData in
            guard let self else { return }
            self.maintenanceProcess = nil
            if exitCode != 0 {
                let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(exitCode)"
                appendAppLog("auto-archive failed: \(msg)", level: "warn", in: targetDir)
                return
            }
            if let parsed = try? JSONDecoder().decode(AutoArchiveResult.self, from: outData),
               let totals = parsed.totals,
               (totals.archived ?? 0) > 0 || (totals.prunedState ?? 0) > 0 || (totals.trimmedBanners ?? 0) > 0 || (totals.trimmedNotes ?? 0) > 0 {
                self.allDeckSignature = ""
                self.itemsStamp = nil
                self.stateStamp = nil
                self.deckCountCache.removeAll()
                self.inboxStamps.removeAll()
                self.reload()
            }
        }
    }

    /// Spawns a CLI subprocess while draining stdout/stderr asynchronously (preventing 64 KB pipe deadlocks) and tracking it for clean shutdown.
    @discardableResult
    private func runCLIProcess(
        cliPath: String,
        arguments: [String],
        environment: [String: String],
        stdinData: Data?,
        onComplete: @escaping (_ exitCode: Int32, _ stdout: Data, _ stderr: Data) -> Void
    ) -> Process? {
        guard !isShuttingDown else { return nil }
        let proc = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        let outBuf = LockedDataBuffer()
        let errBuf = LockedDataBuffer()
        let inPipe = stdinData != nil ? Pipe() : nil

        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = arguments
        proc.environment = environment
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let inPipe { proc.standardInput = inPipe }

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { outBuf.append(chunk) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { errBuf.append(chunk) }
        }

        let procKey = ObjectIdentifier(proc)
        activeProcesses[procKey] = proc

        proc.terminationHandler = { [weak self] finished in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            if let remOut = try? outPipe.fileHandleForReading.readToEnd(), !remOut.isEmpty {
                outBuf.append(remOut)
            }
            if let remErr = try? errPipe.fileHandleForReading.readToEnd(), !remErr.isEmpty {
                errBuf.append(remErr)
            }
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
            let stdoutData = outBuf.snapshot()
            let stderrData = errBuf.snapshot()
            DispatchQueue.main.async {
                self?.activeProcesses.removeValue(forKey: procKey)
                onComplete(finished.terminationStatus, stdoutData, stderrData)
            }
        }

        do {
            try proc.run()
            if let inPipe, let stdinData {
                try? inPipe.fileHandleForWriting.write(contentsOf: stdinData)
                try? inPipe.fileHandleForWriting.close()
            }
            return proc
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            activeProcesses.removeValue(forKey: procKey)
            let errBytes = Data(error.localizedDescription.utf8)
            DispatchQueue.main.async { onComplete(-1, Data(), errBytes) }
            return nil
        }
    }

    private func modified(_ name: String, in dir: URL? = nil) -> Date? {
        let base = dir ?? activeFolder
        return (try? FileManager.default.attributesOfItem(atPath: base.appendingPathComponent(name).path))?[.modificationDate] as? Date
    }

    private func readDecksRegistry(initial: Bool = false) {
        if singleDeckMode {
            if decks.isEmpty {
                let isClaude = settings.effectiveConnection.mode == "claude-wait"
                decks = [DeckProfile(id: launchConfig.pinnedDeckID ?? "default", name: pinnedDeckLabel ?? (isClaude ? "Claude" : "T3 Code"), accent: pinnedDeckAccent ?? (isClaude ? "terracotta" : "teal"), path: nil)]
                activeDeckID = decks[0].id
                captureDeckID = decks[0].id
            }
            return
        }
        let url = folder.appendingPathComponent("decks.json")
        let stamp = modified("decks.json", in: folder)
        if !initial && stamp == decksStamp && !decks.isEmpty { return }
        decksStamp = stamp

        if let data = try? Data(contentsOf: url),
           let reg = try? JSONDecoder().decode(DeckRegistry.self, from: data),
           !reg.decks.isEmpty {
            decks = reg.decks
            if initial {
                let wanted = reg.active ?? reg.decks[0].id
                if wanted == "all" || reg.decks.contains(where: { $0.id == wanted }) {
                    activeDeckID = wanted
                } else {
                    activeDeckID = reg.decks[0].id
                }
            } else if activeDeckID != "all" && !reg.decks.contains(where: { $0.id == activeDeckID }) {
                activeDeckID = reg.decks[0].id
            }
            if !reg.decks.contains(where: { $0.id == captureDeckID }) {
                captureDeckID = activeDeckID == "all" ? reg.decks[0].id : activeDeckID
            }
            return
        }

        // Single implicit default deck when no decks.json exists
        let rootSettings: AltimeterSettings = (try? JSONDecoder().decode(AltimeterSettings.self, from: Data(contentsOf: folder.appendingPathComponent("settings.json")))) ?? settings
        let reg = DeckRegistry.singleDefault(connectionMode: rootSettings.effectiveConnection.mode)
        decks = reg.decks
        activeDeckID = "default"
        captureDeckID = "default"
    }

    private func itemHasGitHubPR(_ item: Item, settings deckSettings: AltimeterSettings) -> Bool {
        var urls: [String] = []
        if let link = item.link { urls.append(link) }
        if let links = item.links { urls.append(contentsOf: links.map(\.url)) }
        for u in urls {
            let lower = u.lowercased()
            if lower.contains("github.com/") && lower.contains("/pull/") && !deckSettings.isExcludedGitHubURL(u) {
                return true
            }
        }
        return false
    }

    private func refreshDeckCounts() {
        var counts: [String: Int] = [:]
        var foundPR = false
        let validIDs = Set(decks.map(\.id))
        for k in Array(deckCountCache.keys) where !validIDs.contains(k) {
            deckCountCache.removeValue(forKey: k)
        }
        for d in decks {
            let dir = d.folderURL(relativeTo: folder)
            let heard = modified("listening", in: dir).map { Date().timeIntervalSince($0) < 10 } ?? false
            allDeckListening[d.id] = heard
            let iStamp = modified("items.json", in: dir)
            let sStamp = modified("state.json", in: dir)
            let cStamp = modified("settings.json", in: dir)
            if let cached = deckCountCache[d.id], cached.itemsStamp == iStamp, cached.stateStamp == sStamp, cached.settingsStamp == cStamp {
                counts[d.id] = cached.count
                if cached.hasOpenPR { foundPR = true }
                continue
            }
            let list = (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: dir.appendingPathComponent("items.json")))) ?? []
            let st = (try? JSONDecoder().decode(SavedState.self, from: Data(contentsOf: dir.appendingPathComponent("state.json")))) ?? SavedState()
            let deckSettings = (try? JSONDecoder().decode(AltimeterSettings.self, from: Data(contentsOf: dir.appendingPathComponent("settings.json")))) ?? settings
            let openActionable = list.filter { (st.items[$0.id]?.status ?? "open") == "open" && !$0.waiting }
            let hasPR = openActionable.contains(where: { itemHasGitHubPR($0, settings: deckSettings) })
            deckCountCache[d.id] = (iStamp, sStamp, cStamp, openActionable.count, hasPR)
            counts[d.id] = openActionable.count
            if hasPR { foundPR = true }
        }
        anyDeckHasOpenPRTasks = foundPR
        if counts != deckCounts { deckCounts = counts }
    }

    /// Lightweight zero-LLM GitHub PR status poll (single batched GraphQL call) while open PR tasks exist.
    func syncMergedPRsIfNeeded(force: Bool = false) {
        guard !isShuttingDown, !systemAsleep else { return }
        guard ProcessInfo.processInfo.environment["ALTIMETER_DISABLE_PR_SYNC"] != "1" else { return }
        guard prSyncProcess == nil, anyDeckHasOpenPRTasks else { return }
        guard force || Date().timeIntervalSince(lastPRSyncAt) >= 15 else { return }
        guard let cliPath = resolveCLIPath() else { return }

        lastPRSyncAt = Date()
        var args = ["sync-prs", "--json"]
        if !singleDeckMode && decks.count > 1 {
            args.insert("--all-decks", at: 1)
        }
        let targetDir = (!singleDeckMode && decks.count > 1) ? folder : activeFolder
        prSyncProcess = runCLIProcess(
            cliPath: cliPath,
            arguments: args,
            environment: cliEnvironment(for: targetDir),
            stdinData: nil
        ) { [weak self] exitCode, data, errData in
            guard let self else { return }
            self.prSyncProcess = nil
            let parsed = try? JSONDecoder().decode(PRSyncResult.self, from: data)
            if exitCode != 0 {
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(exitCode)"
                appendAppLog("sync-prs failed: \(errMsg)", level: "warn", in: targetDir)
            }
            if let closed = parsed?.closed, !closed.isEmpty {
                self.allDeckSignature = ""
                self.itemsStamp = nil
                self.stateStamp = nil
                self.deckCountCache.removeAll()
                self.reload()
            }
        }
    }

    func selectDeck(_ id: String) {
        guard id == "all" || decks.contains(where: { $0.id == id }) else { return }
        guard activeDeckID != id else { return }
        activeDeckID = id
        if id != "all" { captureDeckID = id }
        itemsStamp = nil
        stateStamp = nil
        settingsStamp = nil
        allDeckSignature = ""
        deckOrder = []
        picked = nil
        news = [:]
        banners = []
        bannerStamp = modified("banners.jsonl", in: activeFolder)
        let currentBanners = bannerLines(in: activeFolder)
        bannersRead = currentBanners.count
        lastBannerLine = currentBanners.last.map(String.init)

        if !singleDeckMode && decks.count > 1 {
            let reg = DeckRegistry(version: 1, active: id, decks: decks)
            locked(in: folder) {
                if write(reg, to: "decks.json", in: folder) {
                    decksStamp = modified("decks.json", in: folder)
                }
            }
        }
        reload()
        window?.syncFrame()
    }

    func addDeck(name: String, mode: String, accent: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var baseSlug = DeckProfile.slug(from: trimmed)
        if baseSlug == "default" || baseSlug == "all" { baseSlug = "\(baseSlug)-deck" }
        var slug = baseSlug
        var suffix = 2
        let existing = Set(decks.map(\.id))
        while existing.contains(slug) {
            slug = "\(baseSlug)-\(suffix)"
            suffix += 1
        }

        let newDeck = DeckProfile(id: slug, name: trimmed, accent: accent, path: nil)
        let targetDir = newDeck.folderURL(relativeTo: folder)
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var deckSettings = AltimeterSettings.defaults()
        switch mode {
        case "claude-wait":
            deckSettings.connection = .claudeWaitDefault
            deckSettings.catchUp.harness = "claude"
            deckSettings.harnesses["t3-thread"]?.enabled = false
            deckSettings.harnesses["claude"]?.enabled = true
        case "custom":
            deckSettings.connection = ConnectionConfig(mode: "custom", noteSend: "task-or-catchup", noThread: "save-only")
        default:
            deckSettings.connection = .t3Default
        }
        locked(in: targetDir) {
            _ = write(deckSettings, to: "settings.json", in: targetDir)
        }

        var nextDecks = decks
        if nextDecks.isEmpty {
            nextDecks = DeckRegistry.singleDefault(connectionMode: settings.effectiveConnection.mode).decks
        }
        nextDecks.append(newDeck)
        let reg = DeckRegistry(version: 1, active: slug, decks: nextDecks)
        locked(in: folder) {
            if write(reg, to: "decks.json", in: folder) {
                decksStamp = modified("decks.json", in: folder)
            }
        }
        decks = nextDecks
        syncDirectoryWatchers()
        selectDeck(slug)
    }

    func removeDeck(_ id: String) {
        guard id != "default", decks.count > 1 else { return }
        let remaining = decks.filter { $0.id != id }
        guard !remaining.isEmpty else { return }
        let nextActive = activeDeckID == id ? remaining[0].id : (remaining.count == 1 ? remaining[0].id : activeDeckID)
        let reg = DeckRegistry(version: 1, active: nextActive, decks: remaining)
        locked(in: folder) {
            if write(reg, to: "decks.json", in: folder) {
                decksStamp = modified("decks.json", in: folder)
            }
        }
        decks = remaining
        syncDirectoryWatchers()
        if activeDeckID != nextActive {
            selectDeck(nextActive)
        } else {
            reload()
            window?.syncFrame()
        }
    }

    func openDeckInSeparateWindow(_ id: String) {
        let appPath = Bundle.main.bundlePath
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-n", "-a", appPath, "--args", folder.path, "--deck", id]
        try? proc.run()
    }

    // Both files can be changed by the `altimeter` script while the window is open.
    func reload() {
        let prevDeckCount = decks.count
        readDecksRegistry()
        if decks.count != prevDeckCount { syncDirectoryWatchers() }
        refreshDeckCounts()

        if let show = modified("show", in: folder), show != showStamp { // `altimeter start` while the window is hidden
            showStamp = show
            openFromExternalTrigger()
        }

        let badgeCount = showDeckBar ? totalOpenAcrossDecks : waitingOnYou
        defer {
            let finalBadge = showDeckBar ? totalOpenAcrossDecks : waitingOnYou
            NSApp.dockTile.badgeLabel = finalBadge == 0 ? nil : "\(finalBadge)"
        }
        _ = badgeCount

        if isAllDecksView {
            let anyHeard = decks.contains { allDeckListening[$0.id] == true }
            if anyHeard != listening { listening = anyHeard }
            readSettings(in: activeFolder)
            reloadAllDecks()
            return
        }

        let dir = activeFolder
        let heard = modified("listening", in: dir).map { Date().timeIntervalSince($0) < 10 } ?? false
        if heard != listening { listening = heard }
        readState(in: dir)
        readSettings(in: dir)
        readInbox(in: dir)
        // Read before items.json, so a banner about a brand new task leaves the flash to the task itself.
        if let stamp = modified("banners.jsonl", in: dir), stamp != bannerStamp {
            bannerStamp = stamp
            let lines = bannerLines(in: dir)
            let freshLines: ArraySlice<Substring>
            if bannersRead == 0 {
                freshLines = lines[...]
            } else if lines.count >= bannersRead, lastBannerLine == nil || String(lines[bannersRead - 1]) == lastBannerLine {
                freshLines = lines.dropFirst(bannersRead)
            } else if let prev = lastBannerLine, let idx = lines.lastIndex(where: { String($0) == prev }) {
                freshLines = lines.dropFirst(idx + 1)
            } else {
                freshLines = []
            }
            var receivedNew = false
            for line in freshLines {
                if let b = try? JSONDecoder().decode(Banner.self, from: Data(line.utf8)) {
                    receivedNew = true
                    b.source == Source.agent ? call(b) : show(b)
                }
            }
            bannersRead = lines.count
            lastBannerLine = lines.last.map(String.init)
            if receivedNew { window?.revealForContent() }
        }
        let list = modified("items.json", in: dir)
        guard list != itemsStamp else { return }
        itemsStamp = list
        let itemsURL = dir.appendingPathComponent("items.json")
        guard FileManager.default.fileExists(atPath: itemsURL.path) else {
            if !items.isEmpty {
                items = []
                taskMap = [:]
                syncDeckOrder()
            }
            loadError = nil
            return
        }
        do {
            let fresh = try JSONDecoder().decode([Item].self, from: Data(contentsOf: itemsURL))
            let deckID = activeDeck?.id ?? "default"
            var nextMap: [String: (deckID: String, folder: URL, rawID: String)] = [:]
            for item in fresh { nextMap[item.id] = (deckID, dir, item.id) }
            taskMap = nextMap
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

    private func reloadAllDecks() {
        var sigParts: [String] = []
        for d in decks {
            let dir = d.folderURL(relativeTo: folder)
            let im = modified("items.json", in: dir)?.timeIntervalSince1970 ?? 0
            let sm = modified("state.json", in: dir)?.timeIntervalSince1970 ?? 0
            let cm = modified("settings.json", in: dir)?.timeIntervalSince1970 ?? 0
            sigParts.append("\(d.id):\(im):\(sm):\(cm)")
        }
        let sig = sigParts.joined(separator: "|")
        guard sig != allDeckSignature else { return }
        allDeckSignature = sig

        var merged: [Item] = []
        var seenRaw: Set<String> = []
        var nextMap: [String: (deckID: String, folder: URL, rawID: String)] = [:]
        var nextStates: [String: SavedState] = [:]
        var nextSettings: [String: AltimeterSettings] = [:]

        for d in decks {
            let dir = d.folderURL(relativeTo: folder)
            let st = (try? JSONDecoder().decode(SavedState.self, from: Data(contentsOf: dir.appendingPathComponent("state.json")))) ?? SavedState()
            nextStates[d.id] = st
            if let cfgData = try? Data(contentsOf: dir.appendingPathComponent("settings.json")),
               var cfg = try? JSONDecoder().decode(AltimeterSettings.self, from: cfgData) {
                _ = cfg.migrateIfNeeded()
                nextSettings[d.id] = cfg
            }
            let list = (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: dir.appendingPathComponent("items.json")))) ?? []
            for var item in list {
                let rawID = item.id
                let displayID = seenRaw.contains(rawID) ? "\(d.id)::\(rawID)" : rawID
                seenRaw.insert(rawID)
                item.id = displayID
                nextMap[displayID] = (d.id, dir, rawID)
                merged.append(item)
            }
        }
        allDeckStates = nextStates
        allDeckSettings = nextSettings
        taskMap = nextMap
        withAnimation(.easeOut(duration: 0.22)) {
            items = merged
            syncDeckOrder()
        }
        loadError = nil
    }

    private func openFromExternalTrigger() {
        let openTotal = showDeckBar ? totalOpenAcrossDecks : waitingOnYou
        if openTotal == 0 && banners.isEmpty {
            openQuickCapture()
        } else {
            window?.revealForContent()
        }
    }

    private func bannerLines(in dir: URL? = nil) -> [Substring] {
        let base = dir ?? activeFolder
        return ((try? String(contentsOf: base.appendingPathComponent("banners.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
    }

    private func readState(in dir: URL? = nil) {
        let base = dir ?? activeFolder
        let stamp = modified("state.json", in: base)
        guard stamp != stateStamp else { return }
        stateStamp = stamp
        guard let data = try? Data(contentsOf: base.appendingPathComponent("state.json")),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else {
            saved = SavedState()
            syncDeckOrder()
            return
        }
        saved = s
        syncDeckOrder()
    }

    private func readSettings(in dir: URL? = nil) {
        let base = dir ?? activeFolder
        let url = base.appendingPathComponent("settings.json")
        if !FileManager.default.fileExists(atPath: url.path) {
            saveSettings(.defaults())
            return
        }
        let stamp = modified("settings.json", in: base)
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
        let resolved = resolveTask(item.id)
        let deckSettings = isAllDecksView ? (allDeckSettings[resolved.deckID] ?? settings) : settings
        let conn = deckSettings.effectiveConnection
        if !conn.usesDirectT3Notes {
            return ("→ wait", false, true)
        }
        if let t = item.thread, ExternalLinks.isT3Thread(t) {
            return ("→ T3", true, false)
        }
        let deckState = isAllDecksView ? allDeckStates[resolved.deckID] : saved
        let catchUp = isAllDecksView ? deckState?.catchUpThread : lastCatchUpThread
        let catchUpFresh = deckState?.isCatchUpThreadFresh(staleSeconds: conn.effectiveThreadStaleSeconds) ?? false
        if conn.noteSend == "task-or-catchup", catchUpFresh, let cu = catchUp, ExternalLinks.isT3Thread(cu) {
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
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("altimeter").path,
           fm.isExecutableFile(atPath: bundled) {
            return bundled
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let installed = "\(home)/.local/bin/altimeter"
        if fm.isExecutableFile(atPath: installed) {
            return installed
        }
        return nil
    }

    private func cliEnvironment(for dir: URL? = nil) -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = ProcessInfo.processInfo.environment
        let basePath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = basePath + (env["PATH"].map { ":\($0)" } ?? "")
        env["ALTIMETER_DIR"] = (dir ?? activeFolder).path
        env.removeValue(forKey: "ALTIMETER_DECK")
        return env
    }

    func saveSettings(_ updated: AltimeterSettings) {
        let dir = activeFolder
        locked(in: dir) {
            if write(updated, to: "settings.json", in: dir) {
                settings = updated
                settingsStamp = modified("settings.json", in: dir)
            }
        }
    }

    func openSettingsFile() {
        let url = activeFolder.appendingPathComponent("settings.json")
        if !FileManager.default.fileExists(atPath: url.path) { saveSettings(settings) }
        NSWorkspace.shared.open(url)
    }

    func openCatchUpLog() {
        let url = activeFolder.appendingPathComponent("catch-up.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
    }

    private func readInbox(in dir: URL? = nil) {
        let base = dir ?? activeFolder
        let nStamp = modified("notes.jsonl", in: base)
        let hStamp = modified("handled", in: base)
        if let prev = inboxStamps[base.path], prev.notes == nStamp, prev.handled == hStamp {
            return
        }
        inboxStamps[base.path] = (nStamp, hStamp)
        let lines = ((try? String(contentsOf: base.appendingPathComponent("notes.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n")
        let handled = (try? String(contentsOf: base.appendingPathComponent("handled"), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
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

        catchUpRunning = true
        catchUpFeedback = nil
        let runDir = activeFolder
        catchUpProcess = runCLIProcess(
            cliPath: cliPath,
            arguments: ["catch-up", "--no-open", "--json"],
            environment: cliEnvironment(),
            stdinData: nil
        ) { [weak self] exitCode, outputData, errData in
            guard let self else { return }
            let parsed = try? JSONDecoder().decode(CatchUpLaunchResult.self, from: outputData)
            self.catchUpProcess = nil
            let wasRunning = self.catchUpRunning
            self.catchUpRunning = false
            if wasRunning {
                self.reload()
                if exitCode == 0 {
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
                    let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(exitCode)"
                    appendAppLog("catch-up failed: \(errMsg)", level: "error", in: runDir)
                    self.catchUpFeedback = "Failed"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                    self?.catchUpFeedback = nil
                }
            }
        }
        if catchUpProcess == nil {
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
        let dirs = isAllDecksView ? decks.map { $0.folderURL(relativeTo: folder) } : [activeFolder]
        let old: [Archived] = dirs.flatMap { dir in
            let text = (try? String(contentsOf: dir.appendingPathComponent("archive.jsonl"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Archived.self, from: Data($0.utf8)) }.filter { !($0.who?.hasPrefix("Waiting") ?? false) }
        }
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

    func state(_ id: String) -> ItemState {
        if isAllDecksView {
            let resolved = resolveTask(id)
            return allDeckStates[resolved.deckID]?.items[resolved.rawID] ?? ItemState()
        }
        return saved.items[id] ?? ItemState()
    }
    func isOpen(_ item: Item) -> Bool { state(item.id).status == "open" }
    // Closed tasks stay countable for today's dial.
    var shown: [Item] { items.filter { isOpen($0) || day(state($0.id).closedAt).map(Calendar.current.isDateInToday) ?? false } }
    var tasks: [Item] { shown.filter { !$0.waiting } }
    var waitingOnYou: Int { tasks.filter { isOpen($0) }.count }
    var closed: Int { tasks.filter { !isOpen($0) }.count }
    var current: Item? { deckItems.first }

    func mark(_ id: String, _ status: String) {
        let resolved = resolveTask(id)
        changeTask(id) { $0.status = status; $0.closedAt = status == "open" ? nil : now() }
        picked = nil
        release(banners.filter { $0.source == Source.agent && ($0.task == id || $0.task == resolved.rawID) }) // Done also lets an agent go on
        banners.removeAll { $0.task == id || $0.task == resolved.rawID }
        if status != "open" {
            cleanupAttachments(for: resolved.rawID, in: resolved.folder)
        }
        refreshDeckCounts()
        withAnimation(.spring(duration: 0.28, bounce: 0.1)) {
            syncDeckOrder()
        }
        let openTotal = showDeckBar ? totalOpenAcrossDecks : waitingOnYou
        NSApp.dockTile.badgeLabel = openTotal == 0 ? nil : "\(openTotal)"
        if openTotal == 0 && banners.isEmpty && !quickCaptureOpen {
            window?.hideWindow()
        } else {
            window?.syncFrame()
        }
    }

    func seen(_ id: String) { if news[id] != nil { news[id] = nil } }
    func setFeedback(_ id: String, _ text: String) { changeTask(id) { $0.feedback = text } }

    func submit(_ id: String) {
        let text = state(id).feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let typed = text.firstMatch(of: #/(?i)^@me\s*#?(\d*)\s*:\s*(.*)$/#) { // an agent on screen calling you, not a note for it
            setFeedback(id, "")
            let n = (Int(typed.1) ?? 0) - 1, words = typed.2.isEmpty ? "Come take a look." : typed.2.prefix(1).uppercased() + typed.2.dropFirst()
            return call(Banner(source: Source.agent, text: words, task: handed.indices.contains(n) ? handed[n] : nil))
        }
        let resolved = resolveTask(id)
        let deckSettings = isAllDecksView ? (allDeckSettings[resolved.deckID] ?? settings) : settings
        let directT3 = deckSettings.effectiveConnection.usesDirectT3Notes
        let initialDelivery = directT3
            ? NoteDelivery(status: "sending", target: "t3-thread", thread: nil, error: nil, at: now())
            : NoteDelivery(status: "queued", target: "wait", thread: nil, error: nil, at: now())
        var noteIndex = 0
        changeTask(id) { itemState in
            itemState.feedback = ""
            let next = (itemState.notes ?? []) + [text]
            noteIndex = next.count - 1
            itemState.notes = next
            var deliveries = itemState.noteDeliveries ?? [:]
            deliveries["\(noteIndex)"] = initialDelivery
            itemState.noteDeliveries = deliveries
        }
        appendJSON(["at": now(), "id": resolved.rawID, "note": text], to: "notes.jsonl", in: resolved.folder)
        if directT3 {
            dispatchNoteToT3(displayID: id, noteIndex: noteIndex, text: text, startThread: false)
        }
    }

    func retryNoteSend(_ id: String, index: Int, startThread: Bool = false) {
        guard let notes = state(id).notes, notes.indices.contains(index) else { return }
        let text = notes[index]
        setNoteDelivery(id, index: index, delivery: NoteDelivery(status: "sending", target: startThread ? "t3-new-thread" : "t3-thread", thread: nil, error: nil, at: now()))
        dispatchNoteToT3(displayID: id, noteIndex: index, text: text, startThread: startThread)
    }

    func noteDelivery(_ id: String, index: Int) -> NoteDelivery? {
        state(id).noteDeliveries?["\(index)"]
    }

    func captureDelivery(_ id: String) -> NoteDelivery? {
        state(id).captureDelivery
    }

    func retryCaptureSend(_ id: String, startThread: Bool = false) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        setCaptureDelivery(id, delivery: NoteDelivery(status: "sending", target: startThread ? "t3-new-thread" : "t3-thread", thread: nil, error: nil, at: now()))
        dispatchCaptureToT3(displayID: id, text: item.title, startThread: startThread)
    }

    private func setCaptureDelivery(_ id: String, delivery: NoteDelivery) {
        changeTask(id) { itemState in
            itemState.captureDelivery = delivery
        }
    }

    private func setNoteDelivery(_ id: String, index: Int, delivery: NoteDelivery) {
        changeTask(id) { itemState in
            var deliveries = itemState.noteDeliveries ?? [:]
            deliveries["\(index)"] = delivery
            itemState.noteDeliveries = deliveries
        }
    }

    private func dispatchNoteToT3(displayID: String, noteIndex: Int, text: String, startThread: Bool) {
        guard let cliPath = resolveCLIPath() else {
            setNoteDelivery(displayID, index: noteIndex, delivery: NoteDelivery(status: "failed", target: "t3-thread", thread: nil, error: "CLI not found", at: now()))
            return
        }
        let resolved = resolveTask(displayID)
        var args = ["note-send", resolved.rawID, "--stdin", "--no-open", "--json"]
        if startThread { args.append("--start-thread") }

        runCLIProcess(
            cliPath: cliPath,
            arguments: args,
            environment: cliEnvironment(for: resolved.folder),
            stdinData: text.data(using: .utf8) ?? Data()
        ) { [weak self] exitCode, outData, errData in
            guard let self else { return }
            let parsed = try? JSONDecoder().decode(NoteSendResult.self, from: outData)
            let fallbackErr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let status = parsed?.status ?? (exitCode == 0 ? "sent" : "failed")
            let errText = status == "failed" ? (parsed?.error ?? (fallbackErr?.isEmpty == false ? fallbackErr : "exit \(exitCode)")) : nil
            let delivery = NoteDelivery(
                status: status,
                target: parsed?.target,
                thread: parsed?.thread,
                error: errText,
                at: now()
            )
            self.setNoteDelivery(displayID, index: noteIndex, delivery: delivery)
            if parsed?.startedNewThread == true || parsed?.recoveredFrom != nil || parsed?.target == "t3-catch-up" {
                self.allDeckSignature = ""
                self.itemsStamp = nil
                self.stateStamp = nil
                self.reload()
            }
        }
    }

    private func dispatchCaptureToT3(displayID: String, text: String, startThread: Bool) {
        guard let cliPath = resolveCLIPath() else {
            setCaptureDelivery(displayID, delivery: NoteDelivery(status: "failed", target: "t3-thread", thread: nil, error: "CLI not found", at: now()))
            return
        }
        let resolved = resolveTask(displayID)
        var args = ["note-send", resolved.rawID, "--stdin", "--no-open", "--json"]
        if startThread { args.append("--start-thread") }

        runCLIProcess(
            cliPath: cliPath,
            arguments: args,
            environment: cliEnvironment(for: resolved.folder),
            stdinData: text.data(using: .utf8) ?? Data()
        ) { [weak self] exitCode, outData, errData in
            guard let self else { return }
            let parsed = try? JSONDecoder().decode(NoteSendResult.self, from: outData)
            let fallbackErr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let status = parsed?.status ?? (exitCode == 0 ? "sent" : "failed")
            let errText = status == "failed" ? (parsed?.error ?? (fallbackErr?.isEmpty == false ? fallbackErr : "exit \(exitCode)")) : nil
            let delivery = NoteDelivery(
                status: status,
                target: parsed?.target,
                thread: parsed?.thread,
                error: errText,
                at: now()
            )
            self.setCaptureDelivery(displayID, delivery: delivery)
            if parsed?.startedNewThread == true || parsed?.recoveredFrom != nil || parsed?.target == "t3-catch-up" {
                self.allDeckSignature = ""
                self.itemsStamp = nil
                self.stateStamp = nil
                self.reload()
            }
        }
    }

    func setDraft(_ text: String) { change { $0.draft = text } }

    func cycleCaptureDeck() {
        guard decks.count > 1 else { return }
        if let idx = decks.firstIndex(where: { $0.id == captureDeckID }) {
            captureDeckID = decks[(idx + 1) % decks.count].id
        } else {
            captureDeckID = decks[0].id
        }
    }

    var captureDeck: DeckProfile? {
        decks.first(where: { $0.id == captureDeckID }) ?? activeDeck
    }

    // MARK: - Pasteboard & Attachment Staging (24h default TTL + delete on done)

    private var draftFolder: URL {
        let dir = attachmentsRoot(for: activeFolder).appendingPathComponent("draft")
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

        let targetDir = isAllDecksView ? folderForDeck(captureDeckID) : activeFolder
        let taskID = "new-\(Int(Date().timeIntervalSince1970 * 1000))"
        let finalizedAttachments = finalizeDraftAttachments(for: taskID, in: targetDir)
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
        locked(in: targetDir) {
            let url = targetDir.appendingPathComponent("items.json")
            var all: [Item] = []
            if let data = try? Data(contentsOf: url) {
                guard let list = try? JSONDecoder().decode([Item].self, from: data) else { return }
                all = list
            }
            all.insert(item, at: 0)
            added = write(all, to: "items.json", in: targetDir)
            if added && !isAllDecksView {
                itemsStamp = modified("items.json", in: targetDir)
                let deckID = activeDeck?.id ?? "default"
                taskMap[item.id] = (deckID, targetDir, item.id)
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
        appendJSON(payload, to: "notes.jsonl", in: targetDir)
        let targetDeckID = isAllDecksView ? captureDeckID : (activeDeck?.id ?? "default")
        let targetSettings: AltimeterSettings = {
            if isAllDecksView, let ds = allDeckSettings[targetDeckID] { return ds }
            if let data = try? Data(contentsOf: targetDir.appendingPathComponent("settings.json")),
               let decoded = try? JSONDecoder().decode(AltimeterSettings.self, from: data) {
                return decoded
            }
            return settings
        }()
        if isAllDecksView {
            allDeckSignature = ""
            reload()
        } else {
            refreshDeckCounts()
        }
        if targetSettings.effectiveConnection.usesDirectT3Notes {
            let displayID = taskMap.first(where: { $0.value.deckID == targetDeckID && $0.value.rawID == item.id })?.key ?? item.id
            setCaptureDelivery(displayID, delivery: NoteDelivery(status: "sending", target: "t3-thread", thread: nil, error: nil, at: now()))
            dispatchCaptureToT3(displayID: displayID, text: title, startThread: false)
        }
        let openTotal = showDeckBar ? totalOpenAcrossDecks : waitingOnYou
        NSApp.dockTile.badgeLabel = openTotal == 0 ? nil : "\(openTotal)"
        window?.syncFrame()
    }

    private func finalizeDraftAttachments(for taskID: String, in dir: URL? = nil) -> [Attachment] {
        guard !draftAttachments.isEmpty else { return [] }
        let taskDir = attachmentsRoot(for: dir ?? activeFolder).appendingPathComponent(taskID)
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

    private func cleanupAttachments(for taskID: String, in dir: URL? = nil) {
        let dir = attachmentsRoot(for: dir ?? activeFolder).appendingPathComponent(taskID)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Daily TTL sweep: deletes expired managed attachments and orphaned task folders so disk never bloats.
    func sweepExpiredAttachments() {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let targetDirs = decks.isEmpty ? [folder] : decks.map { $0.folderURL(relativeTo: folder) }

        // 1. Clean stale files in draft/ older than 24h (when not actively attached)
        let activeDraftPaths = Set(draftAttachments.map(\.path))
        for dir in targetDirs {
            let attRoot = attachmentsRoot(for: dir)
            let draftDir = attRoot.appendingPathComponent("draft")
            if let draftFiles = try? fm.contentsOfDirectory(at: draftDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for f in draftFiles where !activeDraftPaths.contains(f.path) {
                    let mtime = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    if mtime < cutoff { try? fm.removeItem(at: f) }
                }
            }

            // 2. Sweep expired managed attachments from live items & delete orphaned folders
            var dirty = false
            locked(in: dir) {
                let url = dir.appendingPathComponent("items.json")
                guard let data = try? Data(contentsOf: url), var all = try? JSONDecoder().decode([Item].self, from: data) else { return }
                let st = (try? JSONDecoder().decode(SavedState.self, from: Data(contentsOf: dir.appendingPathComponent("state.json")))) ?? SavedState()
                let openIDs = Set(all.filter { (st.items[$0.id]?.status ?? "open") == "open" }.map(\.id))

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

                if let dirs = try? fm.contentsOfDirectory(at: attRoot, includingPropertiesForKeys: [.isDirectoryKey]) {
                    for subDir in dirs {
                        let name = subDir.lastPathComponent
                        if name == "draft" { continue }
                        if !openIDs.contains(name) {
                            try? fm.removeItem(at: subDir)
                        } else if let sub = try? fm.contentsOfDirectory(atPath: subDir.path), sub.isEmpty {
                            try? fm.removeItem(at: subDir)
                        }
                    }
                }

                if dirty, write(all, to: "items.json", in: dir) {
                    if !isAllDecksView && dir == activeFolder {
                        itemsStamp = modified("items.json", in: dir)
                        DispatchQueue.main.async { self.items = all }
                    }
                }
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
        let dir = activeFolder
        locked(in: dir) {
            readState(in: dir)
            edit(&saved)
            _ = write(saved, to: "state.json", in: dir)
            stateStamp = modified("state.json", in: dir)
        }
    }

    private func changeTask(_ displayID: String, _ edit: (inout ItemState) -> Void) {
        let resolved = resolveTask(displayID)
        locked(in: resolved.folder) {
            var currentState: SavedState
            if let data = try? Data(contentsOf: resolved.folder.appendingPathComponent("state.json")),
               let decoded = try? JSONDecoder().decode(SavedState.self, from: data) {
                currentState = decoded
            } else {
                currentState = SavedState()
            }
            var entry = currentState.items[resolved.rawID] ?? ItemState()
            edit(&entry)
            currentState.items[resolved.rawID] = entry
            _ = write(currentState, to: "state.json", in: resolved.folder)
            if isAllDecksView {
                objectWillChange.send()
                allDeckStates[resolved.deckID] = currentState
            } else if resolved.folder == activeFolder {
                saved = currentState
                stateStamp = modified("state.json", in: resolved.folder)
            }
        }
    }

    private func write(_ value: some Encodable, to name: String, in dir: URL? = nil) -> Bool {
        let base = dir ?? activeFolder
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(value).write(to: base.appendingPathComponent(name), options: .atomic)) != nil
    }

    private func appendJSON(_ entry: [String: Any], to name: String, in dir: URL? = nil) {
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        let base = dir ?? activeFolder
        let url = base.appendingPathComponent(name)
        locked(in: base) {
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
