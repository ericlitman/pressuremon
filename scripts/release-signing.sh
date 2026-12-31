#!/bin/bash
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)

emit() {
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        cat >> "$GITHUB_OUTPUT"
    else
        cat
    fi
}

case "${1:-}" in
version)
    values=$(python3 - <<'PY'
import os
import re

tag = os.environ.get("INPUT_VERSION") or os.environ.get("RELEASE_TAG")
if not tag and os.environ.get("GITHUB_REF_TYPE") == "tag":
    tag = os.environ.get("GITHUB_REF_NAME")
version = re.fullmatch(r"v?([0-9]+\.[0-9]+\.[0-9]+)", tag or "")
if not version:
    raise SystemExit(f"Expected vMAJOR.MINOR.PATCH or MAJOR.MINOR.PATCH, got {tag!r}")
build = os.environ.get("CURRENT_PROJECT_VERSION") or os.environ.get("GITHUB_RUN_NUMBER") or ""
if not re.fullmatch(r"[1-9][0-9]*", build):
    raise SystemExit(f"Expected a positive integer build number, got {build!r}")
prerelease = os.environ.get("INPUT_PRERELEASE") or "false"
if prerelease not in ("true", "false"):
    raise SystemExit(f"Expected INPUT_PRERELEASE to be true or false, got {prerelease!r}")
print(f"MARKETING_VERSION={version[1]}")
print(f"CURRENT_PROJECT_VERSION={build}")
print(f"RELEASE_TAG=v{version[1]}")
print(f"PRERELEASE={prerelease}")
PY
    )
    printf '%s\n' "$values" | emit
    ;;
write-plist)
    python3 - "$root/Core/pressuremon-core/package.blood" "${2:?missing Info.plist path}" <<'PY'
import base64
import binascii
import os
import plistlib
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

package, output = map(Path, sys.argv[1:])
release_build = os.environ.get("RELEASE_BUILD") or "0"
if release_build not in ("0", "1"):
    raise SystemExit(f"RELEASE_BUILD must be 0 or 1, got {release_build!r}")
release = release_build == "1"
version = os.environ.get("MARKETING_VERSION") or ""
build = os.environ.get("CURRENT_PROJECT_VERSION") or ""
feed = os.environ.get("SPARKLE_FEED_URL") or ""
key = os.environ.get("SPARKLE_PUBLIC_ED_KEY") or ""

if release:
    if os.environ.get("SIGN_IDENTITY", "") in ("", "-"):
        raise SystemExit("A release build requires a SIGN_IDENTITY other than ad-hoc")
else:
    version = version or re.search(r'version: "([^"]+)"', package.read_text())[1]
    build = build or "1"
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    raise SystemExit(f"MARKETING_VERSION must be MAJOR.MINOR.PATCH, got {version!r}")
if not re.fullmatch(r"[1-9][0-9]*", build):
    raise SystemExit(f"CURRENT_PROJECT_VERSION must be a positive integer, got {build!r}")

info = {
    "CFBundleExecutable": "Pressuremon",
    "CFBundleIconFile": "AppIcon",
    "CFBundleIdentifier": "com.mobilyze.pressuremon",
    "CFBundleName": "Pressuremon",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": version,
    "CFBundleVersion": build,
    "LSUIElement": True,
    "LSMinimumSystemVersion": "15.0",
    "NSAppTransportSecurity": {
        "NSAllowsLocalNetworking": True,
        "NSExceptionDomains": {
            "ts.net": {
                "NSIncludesSubdomains": True,
                "NSExceptionAllowsInsecureHTTPLoads": True,
            },
        },
    },
}

if release or feed or key:
    url = urlsplit(feed)
    loopback = url.hostname in ("localhost", "127.0.0.1", "::1")
    secure = url.scheme == "https" or (not release and url.scheme == "http" and loopback)
    if not url.hostname or not secure or re.search(r"\s", feed):
        raise SystemExit(f"SPARKLE_FEED_URL is missing or not an allowed URL: {feed!r}")
    try:
        key_length = len(base64.b64decode(key, validate=True))
    except binascii.Error:
        key_length = 0
    if key_length != 32:
        raise SystemExit("SPARKLE_PUBLIC_ED_KEY must be a Base64 32-byte Ed25519 public key")
    info["SUFeedURL"] = feed
    info["SUPublicEDKey"] = key
    info["SUEnableAutomaticChecks"] = True

with output.open("wb") as file:
    plistlib.dump(info, file)
output.chmod(0o644)
PY
    ;;
setup-keychain)
    : "${MAC_DEVELOPER_ID_P12_BASE64:?}" "${MAC_DEVELOPER_ID_P12_PASSWORD:?}" "${APPLE_TEAM_ID:?}"
    state="${RUNNER_TEMP:?}/pressuremon-signing"
    keychain="$state/signing.keychain-db"
    password=$(openssl rand -hex 32)
    mkdir -p "$state"
    printf '%s' "$MAC_DEVELOPER_ID_P12_BASE64" | base64 -D > "$state/certificate.p12"
    security list-keychains -d user > "$state/search-list"
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security list-keychains -d user -s "$keychain"
    security import "$state/certificate.p12" -k "$keychain" \
        -P "$MAC_DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
    rm -f "$state/certificate.p12"
    security set-key-partition-list -S apple-tool:,apple:,codesign: \
        -s -k "$password" "$keychain" >/dev/null
    identity=$(security find-identity -v -p codesigning "$keychain" |
        sed -n 's/.*"\(Developer ID Application: .* ('"$APPLE_TEAM_ID"')\)"$/\1/p')
    if [ -z "$identity" ] || [ "$(printf '%s\n' "$identity" | wc -l)" -ne 1 ]; then
        echo "Expected exactly one Developer ID Application identity for $APPLE_TEAM_ID" >&2
        exit 1
    fi
    printf 'SIGN_IDENTITY=%s\nKEYCHAIN_PATH=%s\n' "$identity" "$keychain" | emit
    ;;
verify-appcast)
    shift
    swift - "$@" <<'SWIFT'
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("verify-appcast: \(message)\n".utf8))
    exit(1)
}

let names = ["appcast", "archive", "url", "release-url", "version", "short-version", "public-key"]
let arguments = Array(CommandLine.arguments.dropFirst())
var options: [String: String] = [:]
for index in stride(from: 0, to: arguments.count - 1, by: 2) {
    options[arguments[index]] = arguments[index + 1]
}
guard arguments.count == names.count * 2, Set(options.keys) == Set(names.map { "--\($0)" })
else { fail("expected " + names.map { "--\($0) <value>" }.joined(separator: " ")) }

func option(_ name: String) -> String { options["--\(name)"]! }

func contents(_ name: String) -> Data {
    guard let data = FileManager.default.contents(atPath: option(name))
    else { fail("cannot read \(option(name))") }
    return data
}

final class AppcastParser: NSObject, XMLParserDelegate {
    var items = 0
    var itemText: [String: [String]] = [:]
    var enclosures: [[String: String]] = []
    private var path: [String] = []
    private var text = ""

    func parser(_: XMLParser, didStartElement name: String, namespaceURI _: String?,
                qualifiedName _: String?, attributes: [String: String]) {
        if name == "item" { items += 1 }
        if name == "enclosure", path.contains("item") { enclosures.append(attributes) }
        path.append(name)
        text = ""
    }

    func parser(_: XMLParser, foundCharacters string: String) { text += string }

    func parser(_: XMLParser, didEndElement name: String, namespaceURI _: String?,
                qualifiedName _: String?) {
        path.removeLast()
        if path.last == "item" {
            itemText[name, default: []]
                .append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        text = ""
    }
}

let appcast = AppcastParser()
let xml = XMLParser(data: contents("appcast"))
xml.delegate = appcast
guard xml.parse() else { fail("appcast is not valid XML") }
guard appcast.items == 1 else { fail("expected one item, found \(appcast.items)") }
guard appcast.enclosures.count == 1
else { fail("expected one enclosure, found \(appcast.enclosures.count)") }
let enclosure = appcast.enclosures[0]
let archive = contents("archive")

func expect(_ label: String, _ actual: [String], _ expected: String) {
    guard Set(actual) == [expected] else { fail("\(label) is \(actual), expected \(expected)") }
}

func versions(_ name: String) -> [String] {
    (appcast.itemText[name] ?? []) + [enclosure[name]].compactMap { $0 }
}

expect("item link", appcast.itemText["link"] ?? [], option("release-url"))
expect("sparkle:version", versions("sparkle:version"), option("version"))
expect("sparkle:shortVersionString", versions("sparkle:shortVersionString"),
       option("short-version"))
expect("enclosure url", [enclosure["url"] ?? ""], option("url"))
expect("enclosure length", [enclosure["length"] ?? ""], String(archive.count))

guard let keyData = Data(base64Encoded: option("public-key")),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
else { fail("public key is not a Base64 Ed25519 key") }
guard let signature = Data(base64Encoded: enclosure["sparkle:edSignature"] ?? ""),
      key.isValidSignature(signature, for: archive)
else { fail("sparkle:edSignature does not match the archive") }
SWIFT
    ;;
cleanup)
    state="${RUNNER_TEMP:?}/pressuremon-signing"
    keychain="$state/signing.keychain-db"
    if [ -f "$keychain" ]; then
        xargs security list-keychains -d user -s < "$state/search-list"
        security delete-keychain "$keychain"
    fi
    rm -f "$state/certificate.p12" "$state/search-list" "$state/AuthKey.p8"
    if [ -d "$state" ]; then
        rmdir "$state"
    fi
    ;;
*)
    echo "usage: $0 version|write-plist|setup-keychain|verify-appcast|cleanup" >&2
    exit 2
    ;;
esac
