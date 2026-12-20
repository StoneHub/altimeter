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

        // 7. v1 settings migration upgrades default antigravity -> t3-thread once without overriding later user choice
        var v1 = AltimeterSettings(
            version: nil,
            catchUp: CatchUpConfig(harness: "antigravity", fallbackOrder: ["antigravity", "codex"], timeoutSeconds: 180, prompt: nil),
            harnesses: [
                "antigravity": HarnessConfig(enabled: true, command: "/usr/local/bin/agy", model: "gemini-helium-high", args: ["{prompt}"])
            ]
        )
        assertEq(v1.migrateIfNeeded(), true, "v1 migrates")
        assertEq(v1.catchUp.harness, "t3-thread", "v1 primary upgraded to t3-thread")
        assertEq(v1.catchUp.fallbackOrder.first, "t3-thread", "t3-thread prepended to fallbackOrder")
        assertEq(v1.harnesses["t3-thread"]?.mode, "t3-thread", "t3-thread harness added")

        // User explicitly switches back to antigravity after migration -> must NOT be overridden again
        v1.catchUp.harness = "antigravity"
        assertEq(v1.migrateIfNeeded(), false, "v2 does not re-migrate")
        assertEq(v1.catchUp.harness, "antigravity", "user harness choice preserved")

        print("ALL EXTERNAL LINKS & SETTINGS MIGRATION CHECKS PASSED")
    }
}
