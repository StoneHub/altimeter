import Foundation

// Deterministic verification of ExternalLinks T3 deep-link resolution and AltimeterSettings migration.
// Run: swiftc Sources/Altimeter/Model.swift Tests/test_links.swift -o /tmp/altimeter-links-test && /tmp/altimeter-links-test && rm -f /tmp/altimeter-links-test

@main
enum LinksTest {
    static func assertEq<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
        if actual != expected {
            fputs("FAIL [\(label)]: expected \(expected), got \(actual)\n", stderr)
            exit(1)
        }
        print("OK [\(label)] -> \(actual)")
    }

    static func main() {
        let env = "012cda08-1771-4fa1-bb51-faadd7446aa2"

        // 1. Standard t3-thread://v2 with mcp:launch: colons
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3-thread://v2/\(env)/mcp:launch:27429024ad28a0445fdf5874f7f0e4803ba07b3971cf962c60ca119dd2ddaaca"
            )?.absoluteString,
            "t3code://threads/\(env)/mcp%3Alaunch%3A27429024ad28a0445fdf5874f7f0e4803ba07b3971cf962c60ca119dd2ddaaca",
            "t3-thread v2 mcp:launch"
        )

        // 2. Delegated task thread ID containing literal %3A must NOT be double-decoded
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3-thread://v2/\(env)/thread:delegated-task:command%3Amcp%3Ab40b"
            )?.absoluteString,
            "t3code://threads/\(env)/thread%3Adelegated-task%3Acommand%253Amcp%253Ab40b",
            "t3-thread v2 literal %3A preserved"
        )

        // 3. UUID thread ID with query string preserved
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3-thread://v2/\(env)/d27fc75b-3a84-43e2-a6ee-6d18a69a92ae?prompt=hello"
            )?.absoluteString,
            "t3code://threads/\(env)/d27fc75b-3a84-43e2-a6ee-6d18a69a92ae?prompt=hello",
            "t3-thread v2 uuid with query"
        )

        // 4. Legacy t3-thread://v1 falls back to local environment-id
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3-thread://v1/mcp:launch:abc123",
                defaultEnvironmentID: { env }
            )?.absoluteString,
            "t3code://threads/\(env)/mcp%3Alaunch%3Aabc123",
            "t3-thread v1 uses local env"
        )

        // 5. Existing t3code://threads URL passes through (and encodes unencoded colons)
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3code://threads/\(env)/mcp%3Alaunch%3Aabc"
            )?.absoluteString,
            "t3code://threads/\(env)/mcp%3Alaunch%3Aabc",
            "t3code already encoded"
        )
        assertEq(
            ExternalLinks.resolvedOpenURL(
                for: "t3code://threads/\(env)/mcp:launch:abc"
            )?.absoluteString,
            "t3code://threads/\(env)/mcp%3Alaunch%3Aabc",
            "t3code encodes raw colons"
        )

        // 6. Standard HTTPS / file / claude URLs remain untouched
        assertEq(
            ExternalLinks.resolvedOpenURL(for: "https://github.com/StoneHub/altimeter/pull/2")?.absoluteString,
            "https://github.com/StoneHub/altimeter/pull/2",
            "https passthrough"
        )
        assertEq(
            ExternalLinks.resolvedOpenURL(for: "file:///tmp/demo.txt")?.absoluteString,
            "file:///tmp/demo.txt",
            "file passthrough"
        )
        assertEq(
            ExternalLinks.resolvedOpenURL(for: "claude://chat/123")?.absoluteString,
            "claude://chat/123",
            "claude passthrough"
        )

        // 7. v1 settings migration upgrades default antigravity -> t3-thread + connection v3 without overriding later user choice
        var v1 = AltimeterSettings(
            version: nil,
            catchUp: CatchUpConfig(harness: "antigravity", fallbackOrder: ["antigravity", "codex"], timeoutSeconds: 180, prompt: nil),
            harnesses: [
                "antigravity": HarnessConfig(enabled: true, command: "/usr/local/bin/agy", model: "gemini-helium-high", args: ["{prompt}"])
            ]
        )
        assertEq(v1.migrateIfNeeded(), true, "v1 migrates")
        assertEq(v1.version, 3, "v1 upgraded to v3")
        assertEq(v1.catchUp.harness, "t3-thread", "v1 primary upgraded to t3-thread")
        assertEq(v1.catchUp.fallbackOrder.first, "t3-thread", "t3-thread prepended to fallbackOrder")
        assertEq(v1.harnesses["t3-thread"]?.mode, "t3-thread", "t3-thread harness added")
        assertEq(v1.effectiveConnection, .t3Default, "v1 connection defaults to t3-code + start-thread")

        // User explicitly switches back to antigravity after migration -> must NOT be overridden again
        v1.catchUp.harness = "antigravity"
        assertEq(v1.migrateIfNeeded(), false, "v3 does not re-migrate")
        assertEq(v1.catchUp.harness, "antigravity", "user harness choice preserved")

        // 8. v2 Claude-only install migrates cleanly to claude-wait
        var v2Claude = AltimeterSettings(
            version: 2,
            catchUp: CatchUpConfig(harness: "claude", fallbackOrder: ["claude"], timeoutSeconds: 180, prompt: nil),
            harnesses: [
                "t3-thread": HarnessConfig(enabled: false, mode: "t3-thread", command: "/bin/false", model: "gemini-helium"),
                "claude": HarnessConfig(enabled: true, command: "/opt/homebrew/bin/claude", model: "sonnet"),
            ]
        )
        assertEq(v2Claude.migrateIfNeeded(), true, "v2 claude migrates to v3")
        assertEq(v2Claude.effectiveConnection, .claudeWaitDefault, "v2 claude preserves claude-wait mode")

        // 9. Backward-compatible ItemState decoding (without noteDeliveries) and round-trip with noteDeliveries
        let legacyState = try! JSONDecoder().decode(ItemState.self, from: Data(#"{"status":"open","feedback":"","notes":["first"]}"#.utf8))
        assertEq(legacyState.notes, ["first"], "legacy ItemState notes decoded")
        assertEq(legacyState.noteDeliveries, nil, "legacy ItemState has nil noteDeliveries")
        var withDelivery = legacyState
        withDelivery.noteDeliveries = ["0": NoteDelivery(status: "sent", target: "t3-thread", thread: "t3-thread://v2/\(env)/abc", error: nil, at: "2026-12-20T00:00:00Z")]
        let encoded = try! JSONEncoder().encode(withDelivery)
        let decoded = try! JSONDecoder().decode(ItemState.self, from: encoded)
        assertEq(decoded.noteDeliveries?["0"]?.status, "sent", "noteDelivery round-trips")

        // 10. DeckProfile slug & LaunchConfig parsing (--deck and --single-deck)
        assertEq(DeckProfile.slug(from: "Claude Work!"), "claude-work", "deck slug normalizes")
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("altimeter-deck-test-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let reg = DeckRegistry(version: 1, active: "default", decks: [
            DeckProfile(id: "default", name: "T3 Code", accent: "teal", path: nil),
            DeckProfile(id: "claude", name: "Claude", accent: "terracotta", path: nil),
        ])
        let regData = try! JSONEncoder().encode(reg)
        try! regData.write(to: tmpRoot.appendingPathComponent("decks.json"))

        let normalLaunch = LaunchConfig.parse(arguments: ["Altimeter", tmpRoot.path], env: [:])
        assertEq(normalLaunch.singleDeckMode, false, "default launch is multi-deck capable")
        assertEq(normalLaunch.rootFolder.path, tmpRoot.path, "default launch uses root folder")

        let pinnedLaunch = LaunchConfig.parse(arguments: ["Altimeter", tmpRoot.path, "--deck", "claude"], env: [:])
        assertEq(pinnedLaunch.singleDeckMode, true, "--deck enables single-deck instance mode")
        assertEq(pinnedLaunch.pinnedDeckID, "claude", "--deck resolves id")
        assertEq(pinnedLaunch.pinnedDeckLabel, "Claude", "--deck resolves display name from decks.json")
        assertEq(pinnedLaunch.pinnedDeckAccent, "terracotta", "--deck resolves accent from decks.json")
        assertEq(pinnedLaunch.rootFolder.path, tmpRoot.appendingPathComponent("decks/claude").path, "--deck resolves deck folder")

        // 11. excludedRepos matching (exact + org wildcard, case-insensitive)
        var exCfg = AltimeterSettings.defaults()
        exCfg.excludedRepos = ["Private-Org/Secret-Repo", "blocked-org/*"]
        assertEq(exCfg.isExcludedGitHubURL("https://github.com/private-org/secret-repo/pull/42"), true, "exact excluded repo matches")
        assertEq(exCfg.isExcludedGitHubURL("https://github.com/Blocked-Org/any-service/pull/7"), true, "wildcard org matches")
        assertEq(exCfg.isExcludedGitHubURL("https://github.com/StoneHub/altimeter/pull/12"), false, "non-excluded repo allowed")
        assertEq(exCfg.isExcludedGitHubURL("https://example.com/private-org/secret-repo/pull/1"), false, "non-github url ignored")

        // 12. SavedState catchUpThread 1-hour staleness check & captureDelivery round-trip
        let refNow = ISO8601DateFormatter().date(from: "2026-12-22T18:00:00Z")!
        let freshState = SavedState(items: [:], draft: nil, catchUpThread: "t3-thread://v2/\(env)/cu-1", catchUpAt: "2026-12-22T17:20:00Z")
        let staleState = SavedState(items: [:], draft: nil, catchUpThread: "t3-thread://v2/\(env)/cu-1", catchUpAt: "2026-12-22T16:59:00Z")
        let emptyState = SavedState(items: [:], draft: nil, catchUpThread: nil, catchUpAt: "2026-12-22T17:59:00Z")
        assertEq(freshState.isCatchUpThreadFresh(staleSeconds: 3600, now: refNow), true, "40m catch-up thread is fresh")
        assertEq(staleState.isCatchUpThreadFresh(staleSeconds: 3600, now: refNow), false, "61m catch-up thread is stale")
        assertEq(staleState.isCatchUpThreadFresh(staleSeconds: 0, now: refNow), true, "staleSeconds=0 disables age cutoff")
        assertEq(emptyState.isCatchUpThreadFresh(staleSeconds: 3600, now: refNow), false, "missing catchUpThread is not fresh")
        assertEq(ConnectionConfig.t3Default.effectiveThreadStaleSeconds, 3600, "default stale threshold is 1h")

        var withCapture = ItemState()
        withCapture.captureDelivery = NoteDelivery(status: "sent", target: "t3-new-thread", thread: "t3-thread://v2/\(env)/new-1", error: nil, at: "2026-12-22T18:00:00Z")
        let capDecoded = try! JSONDecoder().decode(ItemState.self, from: try! JSONEncoder().encode(withCapture))
        assertEq(capDecoded.captureDelivery?.target, "t3-new-thread", "captureDelivery round-trips")

        print("ALL EXTERNAL LINKS & SETTINGS MIGRATION CHECKS PASSED")
    }
}
