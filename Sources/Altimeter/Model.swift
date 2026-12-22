import AppKit
import SwiftUI

// MARK: - Data

struct PageLink: Codable, Equatable { var label: String; var url: String }
struct Metric: Codable, Equatable { var label: String; var value: String; var note: String? }
struct Point: Codable, Equatable { var x: String; var y: Double }
struct ChartSpec: Codable, Equatable { var title: String; var kind: String?; var points: [Point] }
struct Progress: Codable, Equatable { var label: String; var value: Double }
struct Live: Codable, Equatable { var url: String; var height: Double? }

enum CognitiveLoad: String, Codable, CaseIterable {
    case low, med, high

    init?(raw: String?) {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        switch v {
        case "low", "easy", "1": self = .low
        case "med", "medium", "2": self = .med
        case "high", "hard", "3": self = .high
        default: return nil
        }
    }

    var rank: Int {
        switch self {
        case .low: 1
        case .med: 2
        case .high: 3
        }
    }

    var label: String {
        switch self {
        case .low: "Low"
        case .med: "Med"
        case .high: "High"
        }
    }

    var bars: Int { rank }

    var color: Color {
        switch self {
        case .low: Color(red: 0.29, green: 0.87, blue: 0.50)
        case .med: Color(red: 0.98, green: 0.75, blue: 0.14)
        case .high: Color(red: 0.98, green: 0.44, blue: 0.52)
        }
    }
}

enum AttachmentTTL: String, Codable, CaseIterable {
    case day = "24h"
    case week = "7d"
    case untilDone = "done"

    var label: String {
        switch self {
        case .day: "Auto-clean: 24h"
        case .week: "Auto-clean: 7d"
        case .untilDone: "Keep until done"
        }
    }

    var shortLabel: String { rawValue }

    var next: AttachmentTTL {
        switch self {
        case .day: .week
        case .week: .untilDone
        case .untilDone: .day
        }
    }

    func expiresAt(from date: Date = Date()) -> String? {
        switch self {
        case .day: ISO8601DateFormatter().string(from: date.addingTimeInterval(24 * 3600))
        case .week: ISO8601DateFormatter().string(from: date.addingTimeInterval(7 * 24 * 3600))
        case .untilDone: nil
        }
    }
}

struct Attachment: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var path: String
    var kind: String // "image", "text", "file"
    var sizeBytes: Int?
    var managed: Bool? // true when staged under ~/.altimeter/attachments/ and owned by Altimeter cleanup
    var expiresAt: String?
    var retention: String?

    var isManaged: Bool { managed ?? false }
    var isExpired: Bool {
        guard let exp = day(expiresAt) else { return false }
        return exp < Date()
    }
    var sizeLabel: String {
        guard let b = sizeBytes, b > 0 else { return kind }
        if b < 1024 { return "\(b) B" }
        if b < 1024 * 1024 { return "\(max(1, b / 1024)) KB" }
        return String(format: "%.1f MB", Double(b) / (1024 * 1024))
    }
}

struct Item: Codable, Equatable, Identifiable {
    var id, title, why, group, who: String
    var apps, you, draft, link, updated, updatedAt, thread, source, created, via, load: String?
    var steps: [String]?
    var links: [PageLink]?
    var attachments: [Attachment]?
    var progress: Progress?
    var metrics: [Metric]?
    var chart: ChartSpec?
    var live: Live?
    var waiting: Bool { who.hasPrefix("Waiting") }
    var cognitiveLoad: CognitiveLoad? { CognitiveLoad(raw: load) }
}

struct NoteDelivery: Codable, Equatable {
    var status: String // "sending" | "sent" | "queued" | "no-thread" | "failed"
    var target: String? // "t3-thread" | "t3-catch-up" | "t3-new-thread" | "wait"
    var thread: String?
    var error: String?
    var at: String?
}

struct ItemState: Codable {
    var status = "open"
    var feedback = ""
    var notes: [String]?
    var noteDeliveries: [String: NoteDelivery]?
    var captureDelivery: NoteDelivery?
    var closedAt: String?
}
/// One finished task from archive.jsonl.
struct Archived: Codable { var id: String; var status: String; var created, closedAt, via: String?; var who: String? }
struct DayStats: Identifiable {
    var id: Date
    var added = 0, done = 0, carried = 0, sent = 0
    var hours: [Double] = []
    var typical: String {
        guard !hours.isEmpty else { return "–" }
        let h = hours.sorted()[hours.count / 2]
        return h < 1 ? "\(Int((h * 60).rounded()))m" : h < 24 ? String(format: "%.1fh", h) : String(format: "%.1fd", h / 24)
    }
}

/// Deterministic spine color for each project/group so adjacent cards stay visually distinct.
enum GroupStyle {
    static func color(for group: String) -> Color {
        switch group.lowercased() {
        case "threadspace", "github": return Color(red: 0.14, green: 0.45, blue: 0.25)
        case "splats", "linear": return Color(red: 0.36, green: 0.36, blue: 0.90)
        case "freefall": return Color(red: 0.75, green: 0.36, blue: 0.22)
        case "fleet", "t3 code": return Color(red: 0.12, green: 0.42, blue: 0.48)
        case "claude", "slack": return Color(red: 0.44, green: 0.16, blue: 0.50)
        case "inbox": return Color(red: 0.85, green: 0.47, blue: 0.04)
        case "waiting": return Color(red: 0.34, green: 0.38, blue: 0.45)
        case "gmail", "mail", "safari otp": return Color(red: 0.10, green: 0.42, blue: 0.80)
        case "altimeter": return Color(red: 0.80, green: 0.42, blue: 0.10)
        default:
            let palette: [Color] = [
                Color(red: 0.14, green: 0.45, blue: 0.25),
                Color(red: 0.36, green: 0.36, blue: 0.90),
                Color(red: 0.12, green: 0.42, blue: 0.48),
                Color(red: 0.44, green: 0.16, blue: 0.50),
                Color(red: 0.75, green: 0.36, blue: 0.22),
                Color(red: 0.16, green: 0.46, blue: 0.64),
                Color(red: 0.64, green: 0.30, blue: 0.40),
            ]
            let sum = group.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
            return palette[abs(sum) % palette.count]
        }
    }
}

/// Who a banner is from. Any name works; these have their own color and icon.
struct Source {
    static let agent = "Agent" // an agent that is stuck until you click Continue
    var color: Color
    var icon: String
    static func named(_ name: String) -> Source {
        switch name {
        case agent: Source(color: Color(red: 0.84, green: 0.18, blue: 0.18), icon: "bell.fill")
        case "Claude": Source(color: Color(red: 0.75, green: 0.36, blue: 0.22), icon: "sparkles")
        case "Slack": Source(color: Color(red: 0.44, green: 0.16, blue: 0.50), icon: "number")
        case "Gmail": Source(color: Color(red: 0.10, green: 0.42, blue: 0.80), icon: "envelope.fill")
        case "GitHub": Source(color: Color(red: 0.14, green: 0.45, blue: 0.25), icon: "arrow.triangle.pull")
        case "Linear": Source(color: Color(red: 0.35, green: 0.36, blue: 0.88), icon: "square.stack.3d.up.fill")
        case "T3 Code": Source(color: Color(red: 0.12, green: 0.42, blue: 0.48), icon: "terminal.fill")
        case "Apple FM": Source(color: Color(red: 0.25, green: 0.40, blue: 0.86), icon: "apple.intelligence")
        default: Source(color: GroupStyle.color(for: name), icon: "bubble.left.fill")
        }
    }
}

/// One line of banners.jsonl, written by `altimeter banner`, `altimeter call` and `altimeter put`. `call` is set while a script waits on it.
struct Banner: Codable, Equatable, Identifiable {
    var source, text: String
    var task, call, thread: String?
    var more: Int?
    var id: String { call ?? source }
}

struct SavedState: Codable {
    var items: [String: ItemState] = [:]
    var draft: String?
    var catchUpThread: String?
    var catchUpAt: String?

    func isCatchUpThreadFresh(
        staleSeconds: Int = ConnectionConfig.defaultThreadStaleSeconds,
        now: Date = Date()
    ) -> Bool {
        guard let thread = catchUpThread, !thread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard staleSeconds > 0 else { return true }
        guard let stamp = day(catchUpAt) else { return true }
        return now.timeIntervalSince(stamp) < TimeInterval(staleSeconds)
    }
}

struct HarnessConfig: Codable, Equatable {
    var enabled: Bool
    var mode: String?
    var command: String
    var entrypoint: String?
    var project: String?
    var provider: String?
    var optionKey: String?
    var model: String
    var effort: String?
    var maxWorkers: Int?
    var models: [String]?
    var args: [String]?
}

struct ConnectionConfig: Codable, Equatable {
    static let defaultThreadStaleSeconds = 3600

    var mode: String // "t3-code" | "claude-wait" | "custom"
    var noteSend: String // "task-or-catchup" | "task-only" | "queue-only"
    var noThread: String // "start-thread" | "save-only"
    var threadStaleSeconds: Int?

    static let t3Default = ConnectionConfig(mode: "t3-code", noteSend: "task-or-catchup", noThread: "start-thread", threadStaleSeconds: defaultThreadStaleSeconds)
    static let claudeWaitDefault = ConnectionConfig(mode: "claude-wait", noteSend: "queue-only", noThread: "save-only", threadStaleSeconds: defaultThreadStaleSeconds)

    var usesDirectT3Notes: Bool {
        mode != "claude-wait" && noteSend != "queue-only"
    }

    var effectiveThreadStaleSeconds: Int {
        max(0, threadStaleSeconds ?? Self.defaultThreadStaleSeconds)
    }
}

struct CatchUpConfig: Codable, Equatable {
    var harness: String
    var fallbackOrder: [String]
    var timeoutSeconds: Int?
    var prompt: String?
}

struct AltimeterSettings: Codable, Equatable {
    var version: Int?
    var excludedRepos: [String]?
    var connection: ConnectionConfig?
    var catchUp: CatchUpConfig
    var harnesses: [String: HarnessConfig]

    static let currentVersion = 3

    var normalizedExcludedRepos: [String] {
        (excludedRepos ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty }
    }

    static func githubRepoFullName(from rawURL: String) -> String? {
        guard let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.host?.lowercased() == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        return "\(parts[0])/\(parts[1])".lowercased()
    }

    func isExcludedGitHubRepo(_ fullRepo: String) -> Bool {
        let target = fullRepo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !target.isEmpty else { return false }
        for rule in normalizedExcludedRepos {
            if rule.hasSuffix("/*") {
                if target.hasPrefix(String(rule.dropLast())) { return true }
            } else if target == rule {
                return true
            }
        }
        return false
    }

    func isExcludedGitHubURL(_ rawURL: String) -> Bool {
        guard let repo = Self.githubRepoFullName(from: rawURL) else { return false }
        return isExcludedGitHubRepo(repo)
    }

    var effectiveConnection: ConnectionConfig {
        if let connection { return connection }
        if catchUp.harness == "t3-thread" && (harnesses["t3-thread"]?.enabled ?? false) {
            return .t3Default
        }
        return .claudeWaitDefault
    }

    static func defaultT3ThreadHarness(home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> HarnessConfig {
        let appCandidates = [
            ("/Applications/T3 Code (Beta).app", "T3 Code (Beta)"),
            ("/Applications/T3 Code.app", "T3 Code"),
            ("\(home)/Applications/T3 Code (Beta).app", "T3 Code (Beta)"),
            ("\(home)/Applications/T3 Code.app", "T3 Code"),
        ]
        var command = "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)"
        var entrypoint: String? = "/Applications/T3 Code (Beta).app/Contents/Resources/app.asar/apps/server/dist/bin.mjs"
        for (appPath, name) in appCandidates {
            let bin = "\(appPath)/Contents/MacOS/\(name)"
            let entry = "\(appPath)/Contents/Resources/app.asar/apps/server/dist/bin.mjs"
            if FileManager.default.isExecutableFile(atPath: bin) {
                command = bin
                entrypoint = entry
                break
            }
        }
        let fleetDir = "\(home)/Developer/Projects/Fleet"
        let project = FileManager.default.fileExists(atPath: fleetDir) ? fleetDir : home
        return HarnessConfig(
            enabled: true,
            mode: "t3-thread",
            command: command,
            entrypoint: entrypoint,
            project: project,
            provider: "antigravity",
            optionKey: "thought_level",
            model: "gemini-helium",
            effort: "high",
            maxWorkers: nil,
            models: [
                "gemini-helium",
                "gemini-4-neon",
                "gemini-pro-orchestrator-neon",
                "claude-sonnet-5-5",
                "claude-opus-5-5",
            ],
            args: []
        )
    }

    static func defaults() -> AltimeterSettings {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return AltimeterSettings(
            version: currentVersion,
            excludedRepos: [],
            connection: .t3Default,
            catchUp: CatchUpConfig(
                harness: "t3-thread",
                fallbackOrder: ["t3-thread", "antigravity", "antigravity-claude", "apple-fm", "codex"],
                timeoutSeconds: 180,
                prompt: nil
            ),
            harnesses: [
                "t3-thread": defaultT3ThreadHarness(home: home),
                "apple-fm": HarnessConfig(
                    enabled: true,
                    mode: "apple-fm-swarm",
                    command: "\(home)/.local/bin/altimeter-fm",
                    model: "on-device-swarm",
                    effort: "fast",
                    maxWorkers: 4,
                    models: ["on-device-swarm"],
                    args: []
                ),
                "antigravity": HarnessConfig(
                    enabled: true,
                    command: "\(home)/.local/bin/agy",
                    model: "gemini-helium-high",
                    effort: "high",
                    models: ["gemini-helium-high", "gemini-4-neon-high", "gemini-pro-orchestrator-neon"],
                    args: ["--model", "{model}", "--mode", "auto", "--print-timeout", "{timeout}s", "--print={prompt}"]
                ),
                "antigravity-claude": HarnessConfig(
                    enabled: true,
                    command: "\(home)/.local/bin/agy",
                    model: "claude-sonnet-5-5-medium",
                    effort: "medium",
                    models: ["claude-sonnet-5-5-low", "claude-sonnet-5-5-medium", "claude-sonnet-5-5-high", "claude-opus-5-5-medium"],
                    args: ["--model", "{model}", "--mode", "auto", "--print-timeout", "{timeout}s", "--print={prompt}"]
                ),
                "codex": HarnessConfig(
                    enabled: true,
                    command: "/opt/homebrew/bin/codex",
                    model: "gpt-6.3-astra",
                    effort: "medium",
                    models: ["gpt-6.3-astra"],
                    args: ["exec", "--skip-git-repo-check", "--model", "{model}", "{prompt}"]
                ),
                "claude": HarnessConfig(
                    enabled: false,
                    command: "/opt/homebrew/bin/claude",
                    model: "sonnet",
                    effort: "medium",
                    models: ["sonnet", "opus", "haiku"],
                    args: ["--print", "--model", "{model}", "--effort", "{effort}", "{prompt}"]
                ),
            ]
        )
    }

    /// Migrates v1/v2 default settings without disturbing explicit user choices.
    mutating func migrateIfNeeded() -> Bool {
        let current = version ?? 1
        guard current < Self.currentVersion else { return false }
        if current < 2, harnesses["t3-thread"] == nil && harnesses["antigravity"] != nil {
            harnesses["t3-thread"] = Self.defaultT3ThreadHarness()
            if !catchUp.fallbackOrder.contains("t3-thread") {
                catchUp.fallbackOrder.insert("t3-thread", at: 0)
            }
            if catchUp.harness == "antigravity" {
                catchUp.harness = "t3-thread"
            }
        }
        if connection == nil {
            if catchUp.harness == "t3-thread" && (harnesses["t3-thread"]?.enabled ?? false) {
                connection = .t3Default
            } else if harnesses["claude"]?.enabled == true && !(harnesses["t3-thread"]?.enabled ?? false) {
                connection = .claudeWaitDefault
            } else {
                connection = ConnectionConfig(mode: "custom", noteSend: "queue-only", noThread: "save-only")
            }
        }
        version = Self.currentVersion
        return true
    }
}

/// Resolves stored Altimeter links (including `t3-thread://v2/...`, `t3-thread://v1/...`, and `https://app.t3.codes/threads/...`)
/// into macOS-openable URLs (`t3code://threads/<encEnv>/<encThread>`) while keeping stored JSON backwards-compatible.
enum ExternalLinks {
    private static let t3SegmentAllowed: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return set
    }()

    static func encodeSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: t3SegmentAllowed) ?? raw
    }

    static func localT3EnvironmentID() -> String? {
        let base = ProcessInfo.processInfo.environment["T3CODE_HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".t3")
        let envFile = base.appendingPathComponent("userdata/environment-id")
        guard let raw = try? String(contentsOf: envFile, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isT3Thread(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("t3-thread://")
            || lower.hasPrefix("t3code://threads/")
            || lower.hasPrefix("t3code-dev://threads/")
            || lower.hasPrefix("https://app.t3.codes/threads/")
    }

    private static func splitSuffix(_ value: String) -> (path: String, suffix: String) {
        if let q = value.firstIndex(of: "?") {
            return (String(value[..<q]), String(value[q...]))
        }
        if let h = value.firstIndex(of: "#") {
            return (String(value[..<h]), String(value[h...]))
        }
        return (value, "")
    }

    private static func trimTrailingSlash(_ value: String) -> String {
        value.hasSuffix("/") ? String(value.dropLast()) : value
    }

    static func resolvedOpenURL(
        for raw: String,
        scheme: String = "t3code",
        defaultEnvironmentID: () -> String? = localT3EnvironmentID,
        preferDesktopApp: Bool = true
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // t3-thread://v2/<environmentId>/<threadId> (literal segments; do not double-decode threadId)
        if trimmed.hasPrefix("t3-thread://v2/") {
            let rest = String(trimmed.dropFirst("t3-thread://v2/".count))
            let (body, suffix) = splitSuffix(rest)
            guard let slash = body.firstIndex(of: "/") else { return nil }
            let envID = String(body[..<slash])
            let threadID = trimTrailingSlash(String(body[body.index(after: slash)...]))
            guard !envID.isEmpty, !threadID.isEmpty else { return nil }
            return URL(string: "\(scheme)://threads/\(encodeSegment(envID))/\(encodeSegment(threadID))\(suffix)")
        }

        // t3-thread://v1/<threadId> (uses local ~/.t3/userdata/environment-id)
        if trimmed.hasPrefix("t3-thread://v1/") {
            let rest = String(trimmed.dropFirst("t3-thread://v1/".count))
            let (body, suffix) = splitSuffix(rest)
            let threadID = trimTrailingSlash(body)
            guard !threadID.isEmpty, let envID = defaultEnvironmentID(), !envID.isEmpty else { return nil }
            return URL(string: "\(scheme)://threads/\(encodeSegment(envID))/\(encodeSegment(threadID))\(suffix)")
        }

        // Already a t3code:// or t3code-dev:// thread link: normalize unencoded colons in thread segment if needed
        for prefix in ["t3code://threads/", "t3code-dev://threads/"] {
            if trimmed.hasPrefix(prefix) {
                let activeScheme = String(prefix.prefix(while: { $0 != ":" }))
                let rest = String(trimmed.dropFirst(prefix.count))
                let (body, suffix) = splitSuffix(rest)
                if let slash = body.firstIndex(of: "/") {
                    let envPart = String(body[..<slash])
                    let threadPart = trimTrailingSlash(String(body[body.index(after: slash)...]))
                    if !envPart.isEmpty, !threadPart.isEmpty {
                        let safeThread = threadPart.contains(":") ? encodeSegment(threadPart) : threadPart
                        return URL(string: "\(activeScheme)://threads/\(envPart)/\(safeThread)\(suffix)")
                    }
                }
                return URL(string: trimmed)
            }
        }

        // Hosted T3 thread link (e.g. returned by `t3 thread list`): open natively in T3 Code desktop app when installed
        if preferDesktopApp, trimmed.hasPrefix("https://app.t3.codes/threads/") {
            let rest = String(trimmed.dropFirst("https://app.t3.codes/threads/".count))
            let (body, suffix) = splitSuffix(rest)
            if let slash = body.firstIndex(of: "/") {
                let envPart = String(body[..<slash])
                let threadPart = trimTrailingSlash(String(body[body.index(after: slash)...]))
                if !envPart.isEmpty, !threadPart.isEmpty,
                   let candidate = URL(string: "\(scheme)://threads/\(envPart)/\(threadPart)\(suffix)"),
                   NSWorkspace.shared.urlForApplication(toOpen: candidate) != nil {
                    return candidate
                }
            }
        }

        return URL(string: trimmed)
    }

    @discardableResult
    static func open(_ raw: String) -> Bool {
        guard let url = resolvedOpenURL(for: raw) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

struct DeckProfile: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var accent: String // "teal" | "terracotta" | "indigo" | "green" | "blue" | "plum" | "amber"
    var path: String?

    func folderURL(relativeTo root: URL) -> URL {
        if let path, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        if id == "default" { return root }
        return root.appendingPathComponent("decks").appendingPathComponent(id)
    }

    var accentColor: Color {
        DeckAccent.color(for: accent)
    }

    static func slug(from name: String) -> String {
        let lower = name.lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "deck" : String(out.prefix(24))
    }
}

enum DeckAccent {
    static let all: [(id: String, color: Color)] = [
        ("teal", Color(red: 0.16, green: 0.62, blue: 0.68)),
        ("terracotta", Color(red: 0.80, green: 0.40, blue: 0.24)),
        ("indigo", Color(red: 0.42, green: 0.44, blue: 0.94)),
        ("green", Color(red: 0.22, green: 0.72, blue: 0.42)),
        ("blue", Color(red: 0.16, green: 0.52, blue: 0.92)),
        ("plum", Color(red: 0.64, green: 0.30, blue: 0.74)),
        ("amber", Color(red: 0.90, green: 0.62, blue: 0.16)),
    ]

    static func color(for name: String) -> Color {
        all.first(where: { $0.id == name.lowercased() })?.color ?? all[0].color
    }
}

struct DeckRegistry: Codable, Equatable {
    var version: Int?
    var active: String?
    var decks: [DeckProfile]

    static func singleDefault(connectionMode: String) -> DeckRegistry {
        let isClaude = connectionMode == "claude-wait"
        return DeckRegistry(
            version: 1,
            active: "default",
            decks: [
                DeckProfile(
                    id: "default",
                    name: isClaude ? "Claude" : "T3 Code",
                    accent: isClaude ? "terracotta" : "teal",
                    path: nil
                )
            ]
        )
    }
}

struct LaunchConfig {
    let rootFolder: URL
    let singleDeckMode: Bool
    let pinnedDeckID: String?
    let pinnedDeckLabel: String?
    let pinnedDeckAccent: String?

    static func parse(arguments: [String] = CommandLine.arguments, env: [String: String] = ProcessInfo.processInfo.environment) -> LaunchConfig {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".altimeter")
        let args = Array(arguments.dropFirst())
        var dirArg: String?
        var deckArg: String? = env["ALTIMETER_DECK"].flatMap { $0.isEmpty ? nil : $0 }
        var singleDeck = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--single-deck" {
                singleDeck = true
                i += 1
            } else if a == "--deck", i + 1 < args.count {
                deckArg = args[i + 1]
                singleDeck = true
                i += 2
            } else if a.hasPrefix("--deck=") {
                deckArg = String(a.dropFirst("--deck=".count))
                singleDeck = true
                i += 1
            } else if a.hasPrefix("/") && dirArg == nil {
                dirArg = a
                i += 1
            } else {
                i += 1
            }
        }
        let base: URL
        if let dirArg {
            base = URL(fileURLWithPath: dirArg)
        } else if let envDir = env["ALTIMETER_DIR"], !envDir.isEmpty {
            base = URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath)
        } else {
            base = home
        }

        if let deckID = deckArg, !deckID.isEmpty {
            // Look up profile metadata in base/decks.json if present so the separate window gets the right name & accent.
            let regURL = base.appendingPathComponent("decks.json")
            if let data = try? Data(contentsOf: regURL),
               let reg = try? JSONDecoder().decode(DeckRegistry.self, from: data),
               let match = reg.decks.first(where: { $0.id == deckID }) {
                let resolved = match.folderURL(relativeTo: base)
                try? FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
                return LaunchConfig(rootFolder: resolved, singleDeckMode: true, pinnedDeckID: match.id, pinnedDeckLabel: match.name, pinnedDeckAccent: match.accent)
            }
            let resolved = deckID == "default" ? base : base.appendingPathComponent("decks").appendingPathComponent(deckID)
            try? FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
            return LaunchConfig(rootFolder: resolved, singleDeckMode: true, pinnedDeckID: deckID, pinnedDeckLabel: deckID.capitalized, pinnedDeckAccent: deckID == "claude" ? "terracotta" : "teal")
        }

        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return LaunchConfig(rootFolder: base, singleDeckMode: singleDeck, pinnedDeckID: nil, pinnedDeckLabel: nil, pinnedDeckAccent: nil)
    }
}

let launchConfig: LaunchConfig = LaunchConfig.parse()
let folder: URL = launchConfig.rootFolder

func attachmentsRoot(for dir: URL) -> URL {
    let url = dir.appendingPathComponent("attachments")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

let attachmentsRoot: URL = attachmentsRoot(for: folder)

/// The window and the `altimeter` command share these files, so each change is read, edited and written under one lock.
func locked(in dir: URL, _ body: () -> Void) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let lock = open(dir.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0 else {
        body()
        return
    }
    flock(lock, LOCK_EX); defer { flock(lock, LOCK_UN); close(lock) }
    body()
}

func locked(_ body: () -> Void) {
    locked(in: folder, body)
}

/// Rolling diagnostic log capped at 256 KB (trims to last 128 KB on a newline boundary).
func appendAppLog(_ message: String, level: String = "info", in dir: URL = folder) {
    let maxBytes = 256 * 1024
    let trimBytes = 128 * 1024
    let logURL = dir.appendingPathComponent("altimeter.log")
    let line = "[\(now())] [\(level)] \(message.trimmingCharacters(in: .whitespacesAndNewlines))\n"
    guard let data = line.data(using: .utf8) else { return }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: logURL)
    }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
       let size = attrs[.size] as? Int, size > maxBytes,
       let all = try? Data(contentsOf: logURL) {
        let tail = all.suffix(trimBytes)
        let trimmed: Data
        if let nl = tail.firstIndex(of: 0x0A) {
            trimmed = tail.suffix(from: tail.index(after: nl))
        } else {
            trimmed = Data(tail)
        }
        try? trimmed.write(to: logURL, options: .atomic)
    }
}

/// Thread-safe accumulator for draining child process pipes incrementally without deadlocking on full buffers.
final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        let copy = data
        lock.unlock()
        return copy
    }
}

let isoDates = ISO8601DateFormatter() // slow to make, so there is only one
func now() -> String { isoDates.string(from: Date()) }
func day(_ iso: String?) -> Date? { iso.flatMap { isoDates.date(from: $0) } }

/// Pure, replay-testable spatial geometry & hover hit-test resolver for the fanned card deck.
/// Keeps hover strictly on static coordinates so animated card offsets never cause NSTrackingArea oscillation.
struct DeckHoverGeometry {
    let peelRunway: CGFloat
    let stageWidth: CGFloat
    let cardWidth: CGFloat
    let spineStep: CGFloat
    let peekDistance: CGFloat

    static let standard = DeckHoverGeometry(
        peelRunway: 152,
        stageWidth: 468,
        cardWidth: 356,
        spineStep: 28,
        peekDistance: 122
    )

    func maxBack(total: Int) -> Int {
        min(4, max(0, total - 1))
    }

    func slotX(depth: Int, total: Int) -> CGFloat {
        let mb = maxBack(total: total)
        let clamped = min(max(0, depth), mb)
        return peelRunway
            + CGFloat(mb - clamped) * spineStep
            + (stageWidth - cardWidth - CGFloat(mb) * spineStep)
    }

    /// Natural strict deck z-order (front = 30, back cards = 29, 28, 27, 26...) — never drops or ties on hover.
    func zIndex(effectiveDepth: Int, isPeeling: Bool, peelingAbove: Bool) -> Double {
        if isPeeling { return peelingAbove ? 40 : 1 }
        return Double(30 - effectiveDepth)
    }

    enum HoverDecision: Equatable {
        case clear
        case lock(String)      // stay immediately locked on this card (or switch immediately to an uncovered frontward spine)
        case arm(String)       // start short hover-intent delay so rapid right-to-left sweeps don't snag on card 1
    }

    /// Resolves pointer location in the static `spatialCardDeck` coordinate space `(0..peelRunway+stageWidth, 0..height)`.
    /// Uses an accordion/part-the-deck model: when `hovered = d`, cards `d...maxBack` all shift left by `peekDistance`,
    /// keeping EVERY spine visible and making both forward (left->right) and backward (right->left) browsing effortless
    /// with fixed-point stability (zero oscillation at boundaries).
    func resolveHover(
        point: CGPoint,
        deckHeight: CGFloat,
        orderedIDs: [String],
        currentHoveredID: String?
    ) -> HoverDecision {
        let total = orderedIDs.count
        guard total > 1 else { return .clear }
        guard point.y >= 0, point.y <= deckHeight else { return .clear }

        let mb = maxBack(total: total)
        let frontX = slotX(depth: 0, total: total)

        // Pointer is on the front card -> close the parted deck cleanly.
        if point.x >= frontX { return .clear }

        // If the deck is currently parted at `curDepth`:
        // - cards 1 ..< curDepth sit at resting `slotX(k)`
        // - card `curDepth` exposes its full [slotX(curDepth) - peekDistance, slotX(curDepth) + spineStep) span
        // - cards curDepth+1 ... mb sit shifted left at `slotX(k) - peekDistance` (100% uncovered!)
        if let curID = currentHoveredID,
           let curDepth = orderedIDs.firstIndex(of: curID),
           curDepth >= 1, curDepth <= mb {
            // 1. Forward spines (closer to front, resting on the right)
            for d in 1..<curDepth {
                let left = slotX(depth: d, total: total)
                if point.x >= left && point.x < left + spineStep {
                    return .lock(orderedIDs[d])
                }
            }
            // 2. Currently parted card's full exposed span (spine + peeking title/body)
            let curSpineLeft = slotX(depth: curDepth, total: total)
            let curPeekLeft = curSpineLeft - peekDistance
            if point.x >= curPeekLeft && point.x < curSpineLeft + spineStep {
                return .lock(curID)
            }
            // 3. Backward spines (deeper in the stack, shifted left beside the parted card)
            if curDepth < mb {
                for d in (curDepth + 1)...mb {
                    let shiftedLeft = slotX(depth: d, total: total) - peekDistance
                    if point.x >= shiftedLeft && point.x < shiftedLeft + spineStep {
                        return .lock(orderedIDs[d])
                    }
                }
            }
            return .clear
        }

        // Resting deck (no card parted): check resting spines 1...maxBack.
        for d in 1...mb {
            let left = slotX(depth: d, total: total)
            if point.x >= left && point.x < left + spineStep {
                return .lock(orderedIDs[d])
            }
        }
        return .clear
    }
}
