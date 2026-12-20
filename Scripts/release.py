#!/usr/bin/env python3
"""Cut an Altimeter release from main: bump Info.plist, test, build & sign, zip, tag, and publish a GitHub release."""
import argparse
import hashlib
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

OWNER_TEAM = "N6GPP46885"
OWNER_DEV_IDENTITY = "Apple Development: monroes.awesome@gmail.com (Y33U865KBQ)"
OFFICIAL_REQUIREMENT = f'anchor apple generic and certificate leaf[subject.OU] = "{OWNER_TEAM}"'

INSTALL_SECTION = """## Install

Requires macOS 15 or later on Apple silicon. Unzip, move **Altimeter.app** to **~/Applications** (or **/Applications**), and open it. Altimeter bundles the `altimeter` CLI and `AltimeterFM` helper inside the app and replaces itself in place on future updates.
"""
LOCAL_INSTALL_NOTE = """
This pre-release is signed with an Apple Development certificate (not notarized). On first open, if macOS blocks it, open **System Settings → Privacy & Security** and choose **Open Anyway** once.
"""


def installed_identities():
    output = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
    return re.findall(r'"([^"]+)"', output)


def certificate_team(identity):
    cert = subprocess.check_output(["security", "find-certificate", "-c", identity, "-p"])
    subject = subprocess.check_output(
        ["openssl", "x509", "-noout", "-subject", "-nameopt", "RFC2253"],
        input=cert,
        text=False,
    ).decode()
    match = re.search(r"(?:^|,)OU=([^,]+)", subject)
    if not match:
        raise SystemExit(f"Cannot read team ID (OU) from signing certificate: {identity}")
    return match.group(1)


def resolve_signing(local_mode):
    identities = installed_identities()
    requested = os.environ.get("ALTIMETER_SIGN_IDENTITY")
    if local_mode:
        identity = requested or (OWNER_DEV_IDENTITY if OWNER_DEV_IDENTITY in identities else None)
        if not identity:
            identity = next(
                (i for i in identities if i.startswith(("Apple Development:", "Developer ID Application:")) and certificate_team(i) == OWNER_TEAM),
                None,
            )
        if not identity or identity not in identities:
            raise SystemExit(f"No signing identity for team {OWNER_TEAM} installed. Set ALTIMETER_SIGN_IDENTITY.")
    else:
        candidates = [
            i for i in identities
            if i.startswith("Developer ID Application:") and certificate_team(i) == OWNER_TEAM
        ]
        identity = requested or (candidates[0] if candidates else None)
        if not identity or identity not in candidates:
            raise SystemExit(
                f"Official releases require a Developer ID Application certificate for team {OWNER_TEAM}. "
                "Pass --local for a development-signed pre-release."
            )
    team = os.environ.get("ALTIMETER_SIGN_TEAM") or certificate_team(identity)
    if team != OWNER_TEAM:
        raise SystemExit(f"Altimeter releases must use team {OWNER_TEAM}, not {team}.")
    return identity, team


def compute_next_version(current, bump):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", current.strip())
    if not match:
        raise ValueError(f"Current version is not X.Y.Z: {current!r}")
    major, minor, patch = (int(x) for x in match.groups())
    if bump == "patch":
        return f"{major}.{minor}.{patch + 1}"
    if bump == "minor":
        return f"{major}.{minor + 1}.0"
    if bump == "major":
        return f"{major + 1}.0.0"
    if re.fullmatch(r"\d+\.\d+\.\d+", bump):
        return bump
    raise ValueError(f"Bump must be patch, minor, major, or X.Y.Z (got {bump!r}).")


def release_body(notes, local_mode):
    text = re.sub(r"\A#[^\n]*\n", "", notes).strip()
    return f'{text}\n\n{INSTALL_SECTION}{LOCAL_INSTALL_NOTE if local_mode else ""}'


def verify_bundle(bundle_path, expected_version):
    bundle = Path(bundle_path)
    if not bundle.is_dir():
        raise SystemExit(f"Missing app bundle: {bundle}")
    subprocess.run(
        ["codesign", "--verify", "--deep", "--strict", f"-R={OFFICIAL_REQUIREMENT}", str(bundle)],
        check=True,
    )
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    got_ver = info.get("CFBundleShortVersionString")
    if got_ver != expected_version:
        raise SystemExit(f"Bundle version {got_ver!r} != expected {expected_version!r}")
    cli = bundle / "Contents/Resources/altimeter"
    if not (cli.is_file() and os.access(cli, os.X_OK)):
        raise SystemExit(f"Bundled CLI missing or not executable: {cli}")
    fm = bundle / "Contents/MacOS/AltimeterFM"
    if not (fm.is_file() and os.access(fm, os.X_OK)):
        raise SystemExit(f"AltimeterFM binary missing or not executable: {fm}")


def run_tests(root):
    subprocess.run([sys.executable, "-m", "unittest", "discover", "Tests"], cwd=root, check=True)
    with tempfile.TemporaryDirectory(prefix="altimeter-swift-tests-") as td:
        for name, sources in (
            ("hover", ["Sources/Altimeter/Model.swift", "Tests/replay_hover.swift"]),
            ("links", ["Sources/Altimeter/Model.swift", "Tests/test_links.swift"]),
            ("updater", ["Sources/Altimeter/Model.swift", "Sources/Altimeter/Updater.swift", "Tests/test_updater.swift"]),
        ):
            out_bin = str(Path(td) / name)
            subprocess.run(["swiftc", *sources, "-o", out_bin], cwd=root, check=True)
            subprocess.run([out_bin], cwd=root, check=True)


def main():
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    work = root / "build"

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bump", help="patch, minor, major, or explicit X.Y.Z")
    parser.add_argument("--notes", required=True, help="Release notes text (first line shown in Altimeter's updater)")
    parser.add_argument("--local", action="store_true", help="Publish a pre-release signed with the local Apple Development certificate")
    parser.add_argument("--dry-run", action="store_true", help="Bump, test, build, sign, verify, and zip without committing, tagging, or publishing")
    parser.add_argument("--install", action="store_true", help="Install the verified release ZIP into ~/Applications/Altimeter.app afterwards")
    opts = parser.parse_args()

    def out(cmd):
        return subprocess.check_output(cmd, text=True).strip()

    if not opts.dry_run:
        if out(["git", "branch", "--show-current"]) != "main":
            raise SystemExit("Switch to main; releases are cut from main only.")
        if out(["git", "status", "--porcelain"]):
            raise SystemExit("Working tree has uncommitted changes; commit or stash them first.")
        subprocess.run(["git", "fetch", "origin", "main", "--tags"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if out(["git", "rev-parse", "HEAD"]) != out(["git", "rev-parse", "origin/main"]):
            raise SystemExit("HEAD differs from origin/main; pull or push first.")
        if subprocess.run(["gh", "auth", "status"], capture_output=True).returncode != 0:
            raise SystemExit("gh is not authenticated; run `gh auth login`.")

    identity, team = resolve_signing(opts.local)
    plist_path = root / "Resources/Info.plist"
    original_plist = plist_path.read_bytes()
    info = plistlib.loads(original_plist)
    current_version = str(info.get("CFBundleShortVersionString") or "0.1.0")
    next_version = compute_next_version(current_version, opts.bump)
    tag = f"v{next_version}"

    existing_tags = [t for t in out(["git", "tag", "-l", "v*"]).splitlines() if t.strip()]
    if tag in existing_tags and not opts.dry_run:
        raise SystemExit(f"Tag {tag} already exists.")
    next_build = str(max(int(info.get("CFBundleVersion") or 0) + 1, len(existing_tags) + 1))

    print(f"-> Releasing Altimeter {current_version} -> {next_version} (build {next_build}, sign: {identity}, team: {team})")

    try:
        info["CFBundleShortVersionString"] = next_version
        info["CFBundleVersion"] = next_build
        plist_path.write_bytes(plistlib.dumps(info, sort_keys=False))

        print("-> Running test suite")
        run_tests(root)

        print("-> Building and signing build/Altimeter.app")
        build_env = {**os.environ, "ALTIMETER_SIGN_IDENTITY": identity}
        subprocess.run([str(root / "Scripts/build.sh"), "build"], env=build_env, check=True)
        bundle = work / "Altimeter.app"
        verify_bundle(bundle, next_version)

        zip_path = work / f"Altimeter-{next_version}.zip"
        sha_path = work / f"Altimeter-{next_version}.zip.sha256"
        zip_path.unlink(missing_ok=True)
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(bundle), str(zip_path)], check=True)
        digest = hashlib.sha256(zip_path.read_bytes()).hexdigest()
        sha_path.write_text(f"{digest}  {zip_path.name}\n")
        print(f"-> Packaged {zip_path.name} ({zip_path.stat().st_size} bytes, sha256 {digest[:12]}...)")

        # Round-trip verify extracted archive matches signing + version requirements
        with tempfile.TemporaryDirectory(prefix="altimeter-verify-") as td:
            subprocess.run(["ditto", "-x", "-k", str(zip_path), td], check=True)
            verify_bundle(Path(td) / "Altimeter.app", next_version)
        print("-> Verified extracted archive signature, version, and bundled CLI")

        if opts.dry_run:
            print("-> Dry run complete; restoring Resources/Info.plist")
            plist_path.write_bytes(original_plist)
            return

        subprocess.run(["git", "add", str(plist_path)], check=True)
        subprocess.run(["git", "commit", "-m", f"release: {tag}"], check=True)
        subprocess.run(["git", "tag", "-a", tag, "-m", f"Altimeter {next_version}\n\n{opts.notes.strip()}"], check=True)
        subprocess.run(["git", "push", "origin", "main", tag], check=True)

        body = release_body(opts.notes, opts.local)
        gh_cmd = [
            "gh", "release", "create", tag,
            str(zip_path), str(sha_path),
            "--title", f"Altimeter {next_version}",
            "--notes", body,
        ]
        if opts.local:
            gh_cmd.append("--prerelease")
        subprocess.run(gh_cmd, check=True)
        print(f"-> Published GitHub release {tag}")

        if opts.install:
            dest_dir = Path.home() / "Applications"
            dest_dir.mkdir(parents=True, exist_ok=True)
            dest_app = dest_dir / "Altimeter.app"
            subprocess.run(["ditto", str(bundle), str(dest_app)], check=True)
            local_bin = Path.home() / ".local/bin"
            local_bin.mkdir(parents=True, exist_ok=True)
            fm_link = local_bin / "altimeter-fm"
            fm_link.unlink(missing_ok=True)
            fm_link.symlink_to(dest_app / "Contents/MacOS/AltimeterFM")
            print(f"-> Installed {dest_app}")
    except BaseException:
        if opts.dry_run:
            plist_path.write_bytes(original_plist)
        raise


if __name__ == "__main__":
    main()
