import AppKit
import SwiftUI

// MARK: - Data

struct PageLink: Codable, Equatable { var label: String; var url: String }
struct Metric: Codable, Equatable { var label: String; var value: String; var note: String? }
struct Point: Codable, Equatable { var x: String; var y: Double }
struct ChartSpec: Codable, Equatable { var title: String; var kind: String?; var points: [Point] }
struct Progress: Codable, Equatable { var label: String; var value: Double }
struct Live: Codable, Equatable { var url: String; var height: Double? }

struct Item: Codable, Equatable, Identifiable {
    var id, title, why, group, who: String
    var apps, you, draft, link, updated, updatedAt, thread, source, created, via: String? // thread: the agent chat that owns it. via: the app it came from, such as Slack
    var steps: [String]?
    var links: [PageLink]?
    var progress: Progress?
    var metrics: [Metric]?
    var chart: ChartSpec?
    var live: Live?
    var waiting: Bool { who.hasPrefix("Waiting") }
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
        default: Source(color: palette(name), icon: "bubble.left.fill")
        }
    }
    private static func palette(_ name: String) -> Color {
        let colors: [Color] = [
            Color(red: 0.12, green: 0.42, blue: 0.48),
            Color(red: 0.62, green: 0.38, blue: 0.12),
            Color(red: 0.46, green: 0.24, blue: 0.62),
            Color(red: 0.18, green: 0.46, blue: 0.36),
            Color(red: 0.24, green: 0.36, blue: 0.62),
        ]
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return colors[abs(sum) % colors.count]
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

let folder: URL = {
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".altimeter")
    let url = CommandLine.arguments.dropFirst().first { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) } ?? home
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
