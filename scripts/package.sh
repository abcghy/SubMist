#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version=${1:-}
version=${version#v}
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: $0 [v]MAJOR.MINOR.PATCH" >&2
    exit 1
fi

build="$PWD/macOS/build"
app="$build/Build/Products/Release/SubMist.app"
xcodebuild build -project macOS/SubMist.xcodeproj -scheme SubMist \
    -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$build" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="$version" CODE_SIGN_IDENTITY=- -quiet

test "$(lipo -archs "$app/Contents/MacOS/SubMist" | xargs -n1 | sort | xargs)" = "arm64 x86_64"
codesign --force --deep --sign - --options runtime --entitlements macOS/SubMist/SubMist.entitlements "$app"
codesign --verify --deep --strict "$app"

out="$build/release"
name="SubMist-$version-macOS-universal"
stage=$(mktemp -d "$build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$out"
ditto "$app" "$stage/SubMist.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -volname SubMist -srcfolder "$stage" -format UDZO "$out/$name.dmg"
ditto -c -k --keepParent "$app" "$out/$name.zip"
cd "$out"
shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
