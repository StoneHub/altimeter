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

struct ItemState: Codable { var status = "open"; var feedback = ""; var notes: [String]?; var closedAt: String? }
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
    var task, call: String?
    var more: Int?
    var id: String { call ?? source }
}

struct SavedState: Codable { var items: [String: ItemState] = [:]; var draft: String? }

struct HarnessConfig: Codable, Equatable {
    var enabled: Bool
    var mode: String?
    var command: String
    var model: String
    var effort: String?
    var maxWorkers: Int?
    var models: [String]?
    var args: [String]?
}

struct CatchUpConfig: Codable, Equatable {
    var harness: String
    var fallbackOrder: [String]
    var timeoutSeconds: Int?
    var prompt: String?
}

struct AltimeterSettings: Codable, Equatable {
    var catchUp: CatchUpConfig
    var harnesses: [String: HarnessConfig]

    static func defaults() -> AltimeterSettings {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return AltimeterSettings(
            catchUp: CatchUpConfig(
                harness: "antigravity",
                fallbackOrder: ["antigravity", "antigravity-claude", "apple-fm", "codex"],
                timeoutSeconds: 180,
                prompt: nil
            ),
            harnesses: [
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
}

let folder: URL = {
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".altimeter")
    let url = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) } ?? home
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()

let attachmentsRoot: URL = {
    let url = folder.appendingPathComponent("attachments")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}()

/// The window and the `altimeter` command share these files, so each change is read, edited and written under one lock.
func locked(_ body: () -> Void) {
    let lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    flock(lock, LOCK_EX); defer { flock(lock, LOCK_UN); close(lock) }
    body()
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
