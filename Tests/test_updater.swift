import Foundation

@main
enum UpdaterTests {
    static func check<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
        if actual != expected {
            fputs("FAIL [\(label)]: got \(actual), expected \(expected)\n", stderr)
            exit(1)
        }
        print("OK [\(label)] -> \(actual)")
    }

    static func main() {
        // 1. SemanticVersion parsing & comparison
        check("parse basic", SemanticVersion.parse("0.1.0")?.description, "0.1.0")
        check("parse v-prefix", SemanticVersion.parse("v1.2.10")?.description, "1.2.10")
        check("parse invalid alpha", SemanticVersion.parse("1.2.beta"), nil)
        check("parse empty", SemanticVersion.parse("  "), nil)
        check("numeric compare 0.1.10 > 0.1.2", SemanticVersion.parse("0.1.10")! > SemanticVersion.parse("0.1.2")!, true)
        check("padded equality 1.2 == 1.2.0", SemanticVersion.parse("1.2")! == SemanticVersion.parse("1.2.0")!, true)

        // 2. ReleaseInfo.newest picks highest published release (including pre-releases, skipping drafts & missing assets)
        let sampleJSON = """
        [
          {
            "tag_name": "v0.3.0",
            "html_url": "https://github.com/StoneHub/altimeter/releases/tag/v0.3.0",
            "body": "Draft should be ignored",
            "draft": true,
            "assets": [
              {"name": "Altimeter-0.3.0.zip", "browser_download_url": "https://example.com/Altimeter-0.3.0.zip", "size": 999}
            ]
          },
          {
            "tag_name": "v0.2.1",
            "html_url": "https://github.com/StoneHub/altimeter/releases/tag/v0.2.1",
            "body": "No matching zip asset here",
            "draft": false,
            "assets": [
              {"name": "checksums.txt", "browser_download_url": "https://example.com/checksums.txt", "size": 50}
            ]
          },
          {
            "tag_name": "v0.1.5",
            "html_url": "https://github.com/StoneHub/altimeter/releases/tag/v0.1.5",
            "body": "Older release",
            "draft": false,
            "assets": [
              {"name": "Altimeter-0.1.5.zip", "browser_download_url": "https://example.com/Altimeter-0.1.5.zip", "size": 1000}
            ]
          },
          {
            "tag_name": "v0.2.0",
            "html_url": "https://github.com/StoneHub/altimeter/releases/tag/v0.2.0",
            "body": "\\nSelf-maintaining archive & in-app updater\\n\\n## Install\\nUnzip it.",
            "draft": false,
            "assets": [
              {"name": "Altimeter-0.2.0.zip", "browser_download_url": "https://example.com/Altimeter-0.2.0.zip", "size": 4200000}
            ]
          }
        ]
        """

        do {
            let newest = try ReleaseInfo.newest(from: Data(sampleJSON.utf8)) { "Altimeter-\($0).zip" }
            check("newest tag", newest.tag, "v0.2.0")
            check("newest version", newest.version.description, "0.2.0")
            check("newest size", newest.assetSize, 4200000)
            check("firstNoteLine", newest.firstNoteLine, "Self-maintaining archive & in-app updater")
        } catch {
            fputs("FAIL [ReleaseInfo.newest]: \(error)\n", stderr)
            exit(1)
        }

        do {
            _ = try ReleaseInfo.newest(from: Data("[]".utf8)) { "Altimeter-\($0).zip" }
            fputs("FAIL [empty releases]: expected noRelease error\n", stderr)
            exit(1)
        } catch let err as ReleaseInfo.ParseError {
            check("empty releases throws noRelease", err, .noRelease)
        } catch {
            fputs("FAIL [empty releases wrong error]: \(error)\n", stderr)
            exit(1)
        }

        do {
            _ = try ReleaseInfo.newest(from: Data("not-json".utf8)) { "Altimeter-\($0).zip" }
            fputs("FAIL [bad json]: expected badJSON error\n", stderr)
            exit(1)
        } catch let err as ReleaseInfo.ParseError {
            check("bad json throws badJSON", err, .badJSON)
        } catch {
            fputs("FAIL [bad json wrong error]: \(error)\n", stderr)
            exit(1)
        }

        // 3. UpdateCheckSchedule
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        check("nil lastCheck is due", UpdateCheckSchedule.isDue(lastCheck: nil, now: t0), true)
        check("12h elapsed not due", UpdateCheckSchedule.isDue(lastCheck: t0, now: t0.addingTimeInterval(12 * 3600)), false)
        check("24h elapsed is due", UpdateCheckSchedule.isDue(lastCheck: t0, now: t0.addingTimeInterval(24 * 3600)), true)
        check("future clock skew is due", UpdateCheckSchedule.isDue(lastCheck: t0.addingTimeInterval(600), now: t0), true)

        // 4. AppUpdater.resolveInstallTarget
        let fakeHome = URL(fileURLWithPath: "/Users/testuser")
        check(
            "running from ~/Applications",
            AppUpdater.resolveInstallTarget(bundleURL: URL(fileURLWithPath: "/Users/testuser/Applications/Altimeter.app"), homeDirectory: fakeHome),
            "/Users/testuser/Applications/Altimeter.app"
        )
        check(
            "running from /Applications",
            AppUpdater.resolveInstallTarget(bundleURL: URL(fileURLWithPath: "/Applications/Altimeter.app"), homeDirectory: fakeHome),
            "/Applications/Altimeter.app"
        )
        check(
            "translocated falls back to ~/Applications",
            AppUpdater.resolveInstallTarget(bundleURL: URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/123/d/Altimeter.app"), homeDirectory: fakeHome),
            "/Users/testuser/Applications/Altimeter.app"
        )
        check(
            "DMG volume falls back to ~/Applications",
            AppUpdater.resolveInstallTarget(bundleURL: URL(fileURLWithPath: "/Volumes/Altimeter/Altimeter.app"), homeDirectory: fakeHome),
            "/Users/testuser/Applications/Altimeter.app"
        )

        print("ALL UPDATER TESTS PASSED")
    }
}
