import AppKit
import Foundation

/// Installed semantic version read from `Info.plist`, falling back to `"0.1.0"` outside an app bundle.
enum AltimeterVersion {
    static var current: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? "0.1.0"
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// A dotted numeric version such as `0.1.10`; compared component by component, never as text.
struct SemanticVersion: Comparable, Sendable, CustomStringConvertible {
    let components: [Int]

    init(_ components: [Int]) { self.components = components }

    /// Accepts `"1.2.3"` or `"v1.2.3"`; anything with a non-numeric part returns `nil`.
    static func parse(_ text: String) -> SemanticVersion? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("v") || body.hasPrefix("V") { body.removeFirst() }
        guard !body.isEmpty else { return nil }
        var parts: [Int] = []
        for piece in body.split(separator: ".", omittingEmptySubsequences: false) {
            guard let number = Int(piece), number >= 0 else { return nil }
            parts.append(number)
        }
        return SemanticVersion(parts)
    }

    var description: String { components.map(String.init).joined(separator: ".") }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let width = max(lhs.components.count, rhs.components.count)
        for index in 0..<width {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// The parts of a GitHub release the updater needs; decoded from the releases endpoint.
struct ReleaseInfo: Equatable, Sendable {
    let version: SemanticVersion
    let tag: String
    let pageURL: URL
    let notes: String
    let downloadURL: URL
    let assetSize: Int64

    var firstNoteLine: String {
        notes.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    enum ParseError: Error, Equatable, LocalizedError {
        case badTag(String), noAsset(String), badJSON, noRelease

        var errorDescription: String? {
            switch self {
            case .badTag(let tag): return "Release tag \(tag) is not a version."
            case .noAsset(let name): return "Release has no asset named \(name)."
            case .badJSON: return "Release response could not be read."
            case .noRelease: return "No published release carries an Altimeter download yet."
            }
        }
    }

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
            let size: Int64
        }
        let tag_name: String
        let html_url: URL
        let body: String?
        let assets: [Asset]
        let draft: Bool?
    }

    private static func make(_ payload: Payload, assetNamed: (SemanticVersion) -> String) throws -> ReleaseInfo {
        guard let version = SemanticVersion.parse(payload.tag_name) else { throw ParseError.badTag(payload.tag_name) }
        let wanted = assetNamed(version)
        guard let asset = payload.assets.first(where: { $0.name == wanted }) else { throw ParseError.noAsset(wanted) }
        return ReleaseInfo(
            version: version,
            tag: payload.tag_name,
            pageURL: payload.html_url,
            notes: payload.body ?? "",
            downloadURL: asset.browser_download_url,
            assetSize: asset.size
        )
    }

    /// Highest version among published releases, pre-releases included (GitHub's `/releases/latest` hides pre-releases).
    static func newest(from data: Data, assetNamed: (SemanticVersion) -> String) throws -> ReleaseInfo {
        guard let payloads = try? JSONDecoder().decode([Payload].self, from: data) else { throw ParseError.badJSON }
        let releases = payloads.filter { $0.draft != true }.compactMap { try? make($0, assetNamed: assetNamed) }
        guard let newest = releases.max(by: { $0.version < $1.version }) else { throw ParseError.noRelease }
        return newest
    }
}

/// When the daily update check may ask GitHub again. Every answered check counts, so Altimeter asks at most once a day.
enum UpdateCheckSchedule {
    static let interval: TimeInterval = 24 * 60 * 60
    static let lastCheckKey = "lastUpdateCheck"
    static let autoCheckKey = "autoCheckUpdates"

    static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        // A timestamp in the future means the clock went back; check now instead of waiting out the difference.
        return lastCheck > now || now.timeIntervalSince(lastCheck) >= interval
    }

    static func lastCheck(in defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: lastCheckKey) as? Date
    }

    static func recordCheck(in defaults: UserDefaults = .standard, at date: Date = Date()) {
        defaults.set(date, forKey: lastCheckKey)
    }

    static func autoCheckEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: autoCheckKey) as? Bool ?? true
    }

    static func setAutoCheckEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoCheckKey)
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Checks GitHub Releases on demand or once a day, and replaces the running `Altimeter.app` with a verified download signed by the same Apple team.
@MainActor
final class AppUpdater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case available(ReleaseInfo)
        case downloading(Double)
        case installing
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published var autoCheck: Bool {
        didSet { UpdateCheckSchedule.setAutoCheckEnabled(autoCheck, in: defaults) }
    }

    /// List endpoint rather than `/releases/latest` so development-signed pre-releases are visible too.
    static let releasesURL = URL(string: "https://api.github.com/repos/StoneHub/altimeter/releases?per_page=20")!
    static let officialTeamIdentifier = "N6GPP46885"
    /// Downloaded app must carry an Apple certificate chain whose leaf OU matches Altimeter's team.
    static let officialRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"\(officialTeamIdentifier)\""

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    var hasUpdateAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    @Published var revealRequested = false

    private let defaults: UserDefaults
    private var progressObservation: NSKeyValueObservation?
    private var dailyChecks: Task<Void, Never>?
    /// Ephemeral session: zero cookies, zero URLCache on disk, zero credentials sent to GitHub.
    private let session = URLSession(configuration: .ephemeral)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.autoCheck = UpdateCheckSchedule.autoCheckEnabled(in: defaults)
    }

    deinit {
        dailyChecks?.cancel()
        session.invalidateAndCancel()
    }

    /// Resolves which `Altimeter.app` path to replace: uses the running `.app` when installed in a normal writable folder,
    /// falling back to `~/Applications/Altimeter.app` if running from App Translocation, a DMG, or a build directory.
    nonisolated static func resolveInstallTarget(
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let fallback = homeDirectory.appendingPathComponent("Applications/Altimeter.app").path
        let path = bundleURL.standardizedFileURL.path
        guard path.hasSuffix(".app") else { return fallback }
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") || path.hasPrefix("/private/var/folders/") {
            return fallback
        }
        return path
    }

    func check() {
        guard !isBusy else { return }
        state = .checking
        Task {
            do { state = try await latestState() }
            catch { state = .failed(error.localizedDescription) }
        }
    }

    /// Five minutes after launch, then every six hours, check if auto-check is on and 24h have elapsed.
    func startDailyChecks() {
        dailyChecks?.cancel()
        dailyChecks = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5 * 60)) } catch { return }
            while !Task.isCancelled {
                if let self { await self.checkIfDue() } else { return }
                do { try await Task.sleep(for: .seconds(6 * 60 * 60), tolerance: .seconds(60 * 60)) } catch { return }
            }
        }
    }

    func stopDailyChecks() {
        dailyChecks?.cancel()
        dailyChecks = nil
    }

    private func checkIfDue() async {
        guard autoCheck, !isBusy,
              UpdateCheckSchedule.isDue(lastCheck: UpdateCheckSchedule.lastCheck(in: defaults), now: Date()) else { return }
        guard let latest = try? await latestState(), !isBusy else { return }
        state = latest
    }

    private func latestState() async throws -> State {
        var request = URLRequest(url: Self.releasesURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        UpdateCheckSchedule.recordCheck(in: defaults, at: Date())
        if http.statusCode == 404 { return .upToDate(AltimeterVersion.current) }
        guard http.statusCode == 200 else { throw UpdateError("GitHub answered \(http.statusCode).") }
        let release: ReleaseInfo
        do {
            release = try ReleaseInfo.newest(from: data) { "Altimeter-\($0).zip" }
        } catch ReleaseInfo.ParseError.noRelease {
            return .upToDate(AltimeterVersion.current)
        }
        guard let installed = SemanticVersion.parse(AltimeterVersion.current) else {
            throw UpdateError("Installed version \(AltimeterVersion.current) is not valid semver.")
        }
        guard release.version > installed else { return .upToDate(AltimeterVersion.current) }

        let running = Bundle.main.bundleURL
        let runningTeam = try await Task.detached { try Self.teamIdentifier(of: running) }.value
        guard runningTeam == Self.officialTeamIdentifier else {
            throw UpdateError("This copy is signed by team \(runningTeam). Install an official Altimeter build once to use in-app updates.")
        }
        return .available(release)
    }

    func install() {
        guard case .available(let release) = state else { return }
        state = .downloading(0)
        Task {
            let targetPath = Self.resolveInstallTarget()
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("altimeter-update-\(UUID().uuidString)")
            do {
                try Self.checkReplaceable(targetPath: targetPath)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                appendAppLog("update \(AltimeterVersion.current) -> \(release.version); target \(targetPath)")
                let zip = try await download(release, to: staging)
                appendAppLog("update downloaded \(zip.lastPathComponent) (\(release.assetSize) bytes)")
                state = .installing
                try await run("/usr/bin/ditto", "-x", "-k", zip.path, staging.path)
                let bundle = staging.appendingPathComponent("Altimeter.app")
                try await verify(bundle, expecting: release.version)
                appendAppLog("update verified \(bundle.path)")
                try swap(bundle, targetPath: targetPath, staging: staging)
            } catch {
                appendAppLog("update failed: \(error.localizedDescription)", level: "error")
                try? FileManager.default.removeItem(at: staging)
                state = .failed(error.localizedDescription)
            }
        }
    }

    private func download(_ release: ReleaseInfo, to directory: URL) async throws -> URL {
        let destination = directory.appendingPathComponent(release.downloadURL.lastPathComponent)
        let response: URLResponse = try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: release.downloadURL) { url, response, error in
                if let error { continuation.resume(throwing: error); return }
                guard let url, let response else { continuation.resume(throwing: URLError(.badServerResponse)); return }
                do {
                    try FileManager.default.moveItem(at: url, to: destination)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            progressObservation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(fraction)
                }
            }
            task.resume()
        }
        progressObservation = nil
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw UpdateError("Download failed with status \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? -1
        guard size == release.assetSize else {
            throw UpdateError("Download is \(size) bytes; release lists \(release.assetSize).")
        }
        return destination
    }

    private func verify(_ bundle: URL, expecting version: SemanticVersion) async throws {
        guard FileManager.default.fileExists(atPath: bundle.path) else {
            throw UpdateError("Download did not contain Altimeter.app.")
        }
        do {
            try await run("/usr/bin/codesign", "--verify", "--deep", "--strict", "-R=\(Self.officialRequirement)", bundle.path)
        } catch {
            throw UpdateError("Download is not signed by team \(Self.officialTeamIdentifier). \(error.localizedDescription)")
        }
        // Unnotarized Apple Development signatures fail Gatekeeper while quarantine is set.
        try await run("/usr/bin/xattr", "-dr", "com.apple.quarantine", bundle.path, allowFailure: true)
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        let bundleVersion = (NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String).flatMap(SemanticVersion.parse)
        guard bundleVersion == version else {
            throw UpdateError("Downloaded app reports version \(bundleVersion?.description ?? "unknown"), expected \(version).")
        }
    }

    private static func checkReplaceable(targetPath: String) throws {
        let parent = (targetPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        guard access(parent, W_OK) == 0, access(targetPath, F_OK) != 0 || access(targetPath, W_OK) == 0 else {
            throw UpdateError("Cannot replace \(targetPath) without permission. Download from the release page instead.")
        }
    }

    /// Detached swap script waits for this PID to exit cleanly, swaps the bundle with rollback on failure,
    /// refreshes bundled CLI/FM symlinks if applicable, relaunches Altimeter, and deletes all staging files.
    private func swap(_ bundle: URL, targetPath: String, staging: URL) throws {
        let script = staging.appendingPathComponent("swap.sh")
        let logPath = folder.appendingPathComponent("altimeter.log").path
        let localBin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
        let text = """
        #!/bin/sh
        pid="$1"; new="$2"; previous="$3"; target="$4"; log="$5"; local_bin="$6"
        note() { echo "[$(date -u '+%Y-%m-%dT%H:%M:%SZ')] [info] swap: $1" >> "$log"; }
        while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
        note "app pid $pid exited"
        if [ -e "$target" ]; then
            mv "$target" "$previous" || { note "could not move current app aside; relaunching"; open "$target"; exit 1; }
            note "moved current app aside"
        fi
        if mv "$new" "$target"; then
            if codesign --verify --deep --strict "$target" 2>>"$log"; then
                note "installed new app at $target"
                mkdir -p "$local_bin"
                if [ -x "$target/Contents/MacOS/AltimeterFM" ]; then
                    ln -sf "$target/Contents/MacOS/AltimeterFM" "$local_bin/altimeter-fm"
                fi
                if [ -x "$target/Contents/Resources/altimeter" ]; then
                    cur_cli="$(readlink "$local_bin/altimeter" 2>/dev/null || true)"
                    if [ ! -e "$local_bin/altimeter" ] || printf '%s' "$cur_cli" | grep -q '\\.app/Contents/Resources/altimeter$'; then
                        ln -sf "$target/Contents/Resources/altimeter" "$local_bin/altimeter"
                    fi
                fi
            else
                note "new app failed signature check; restoring previous app"
                mv "$target" "$previous.rejected" && [ -e "$previous" ] && mv "$previous" "$target"
            fi
        else
            note "could not move new app into place; restoring previous app"
            [ -e "$previous" ] && mv "$previous" "$target"
        fi
        open "$target" && note "launched $target"
        [ -e "$previous" ] && rm -rf "$previous" && note "removed previous app"
        [ -e "$target" ] && rm -rf "$(dirname "$new")" && note "removed staging folder"
        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        let previous = staging.appendingPathComponent("Altimeter-previous.app")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            script.path,
            String(ProcessInfo.processInfo.processIdentifier),
            bundle.path,
            previous.path,
            targetPath,
            logPath,
            localBin,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        appendAppLog("swap script started (pid \(process.processIdentifier)); quitting to replace \(targetPath)")
        NSApp.terminate(nil)
    }

    nonisolated private static func teamIdentifier(of bundle: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["-dv", bundle.path]
        let pipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = pipe
        try process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("codesign could not read \(bundle.lastPathComponent).")
        }
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("TeamIdentifier=") {
            return String(line.dropFirst("TeamIdentifier=".count))
        }
        throw UpdateError("\(bundle.lastPathComponent) has no TeamIdentifier.")
    }

    private func run(_ executable: String, _ arguments: String..., allowFailure: Bool = false) async throws {
        let (status, stderr) = try await Task.detached { () throws -> (Int32, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
            try process.run()
            let stderr = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            return (process.terminationStatus, stderr)
        }.value
        let name = URL(fileURLWithPath: executable).lastPathComponent
        appendAppLog("update \(name) -> exit \(status)")
        guard status == 0 || allowFailure else {
            throw UpdateError("\(name) failed: \(stderr.isEmpty ? "exit \(status)" : stderr)")
        }
    }
}
