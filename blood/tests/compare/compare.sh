#!/bin/sh
# Builds the Swift app and the Blood app as they ship, for Apple silicon, and measures both on this Mac.
# Run from blood/, on a Mac nobody is using: tests/compare/compare.sh [rounds]
# SwiftTerm's build plugin has to be trusted in Xcode first; CI passes PLUGINS=-skipPackagePluginValidation
# for its own run, after a review of the plugin at the revision in Package.resolved.
set -e
out=target/compare
# Xcode's checkouts hold links, which Blood won't load inside a package.
xcode=${TMPDIR:-/tmp}/drum-compare-xcode
mkdir -p "$out"
if false; then xcodebuild -project ../Drum.xcodeproj -scheme Drum -configuration Release -derivedDataPath "$xcode" \
    -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO $PLUGINS build > "$out/xcodebuild.log" 2>&1 \
    || { tail -40 "$out/xcodebuild.log"; exit 1; }; fi
false && grep -c 'warning:' "$out/xcodebuild.log" || true
blood run
xcrun swiftc -O -parse-as-library -swift-version 5 tests/compare/compare.swift -o "$out/compare"
"$out/compare" stalls target/Drum.app 200; cat /tmp/drum-probe.txt; exit
"$out/compare" measure "$out/results" "Swift=$xcode/Build/Products/Release/Drum.app" "Blood=target/Drum.app" "${1:-5}"
{
    printf '{\n  "date": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "commit": "%s",\n' "$(git rev-parse HEAD)"
    printf '  "xcode": "%s",\n' "$(xcodebuild -version | tr '\n' ' ')"
    printf '  "blood": "%s",\n' "$(blood --version)"
    printf '  "samples_sha256": "%s"\n}\n' "$(shasum -a 256 "$out/results/samples.json" | cut -d ' ' -f 1)"
} | tee "$out/results/manifest.json"
