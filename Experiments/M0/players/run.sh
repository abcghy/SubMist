#!/bin/sh
# Tests the app's own code with Safari, QuickTime and a second display. It takes over the screen and controls these apps,
# so it only runs on CI: start the workflow "Real players" on GitHub. Screenshots end up in the folder "shots".
set -e
[ "${CI:-}" = true ] || { echo "only for CI machines, see the comment in this file" >&2; exit 2; }
cd "$(dirname "$0")/../../.."
out=macOS/build/players
mkdir -p "$out/shots"
here=Experiments/M0/players
target="$(uname -m)-apple-macosx14.0"
swiftc -target "$target" -swift-version 6 -emit-module -emit-library -static -module-name SubMistCore -emit-module-path "$out/SubMistCore.swiftmodule" -o "$out/libSubMistCore.a" Core/Sources/SubMistCore/*.swift
swiftc -target "$target" -swift-version 5 macOS/Checks/player.swift -o "$out/player"
# shellcheck disable=SC2046 # the file names hold no spaces
swiftc -target "$target" -swift-version 5 -I "$out" -L "$out" -lSubMistCore -import-objc-header "$here/VirtualDisplay.h" \
  $(find macOS/SubMist -name '*.swift' ! -name SubMistApp.swift) "$here/main.swift" -o "$out/players"
cp "$here/page.html" "$out/"
screencapture -x -V 8 "$out/clip.mov"
python3 -m http.server 4466 --bind 127.0.0.1 --directory "$out" > /dev/null 2>&1 & server=$!
trap 'kill $server' EXIT
"$out/players" "$out/shots"
