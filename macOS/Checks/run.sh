#!/bin/sh
# Builds the app's own sources together with the checks and runs them. Windows will flash on screen for about 40 seconds.
# Usage: macOS/Checks/run.sh [film-frame.png]
set -e
# Several working copies may share one desktop, and their windows would cover each other. So wait for our turn.
if [ -z "${SUBMIST_CHECKS_LOCKED:-}" ] && [ -x /usr/bin/lockf ]; then
  SUBMIST_CHECKS_LOCKED=1 exec /usr/bin/lockf -k "/tmp/submist-checks-$(id -u).lock" "$0" "$@"
fi
cd "$(dirname "$0")/../.."
out=macOS/build/checks
mkdir -p "$out"
target="$(uname -m)-apple-macosx14.0"
swiftc -target "$target" -swift-version 6 -emit-module -emit-library -static -module-name SubMistCore -emit-module-path "$out/SubMistCore.swiftmodule" -o "$out/libSubMistCore.a" Core/Sources/SubMistCore/*.swift
# Xcode builds the app itself in strict Swift 6 mode; the checks do not need it.
build() { swiftc -target "$target" -swift-version 5 -O -I "$out" -L "$out" -lSubMistCore "$@"; }
app=$(find macOS/SubMist -name '*.swift' ! -name SubMistApp.swift)
# Xcode translates the app's strings when it builds the app. The checks need them next to their own binaries.
xcrun xcstringstool compile macOS/SubMist/Localizable.xcstrings --output-directory "$out"
# swiftc only allows top-level code in a file called main.swift.
mkdir -p "$out/legibility-src" && cp macOS/Checks/legibility.swift "$out/legibility-src/main.swift"
swiftc -target "$target" -swift-version 5 macOS/Checks/player.swift -o "$out/player" & a=$!
build $app "$out/legibility-src/main.swift" -o "$out/legibility" & b=$!
build $app macOS/Checks/main.swift -o "$out/checks" & c=$!
wait $a; wait $b; wait $c
# A standalone executable has no stable bundle ID for profile restoration.
bundle="$out/ProfilePlayer.app/Contents"
mkdir -p "$bundle/MacOS"
cp "$out/player" "$bundle/MacOS/player"
cat > "$bundle/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.submist.checks.player</string>
<key>CFBundleExecutable</key><string>player</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
"$out/legibility" "$out/legibility.png" "$@"
echo "look at $out/legibility.png as well"
"$out/checks"
