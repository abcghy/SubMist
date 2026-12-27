#!/bin/sh
# Try the blur on a real app: ./try.sh "Google Chrome" [style] [y=0.12] [h=0.15]    Ctrl-C to stop.
# Styles: glassClear glassRegular gauss12 gauss20 solid.  y = distance from the window bottom, h = height, both as fractions.
set -e
cd "$(dirname "$0")"
app="${1:-Google Chrome}"; style="${2:-glassClear}"
[ $# -ge 2 ] && shift 2 || shift $#
swift build -c release --product follow >/dev/null
echo "Blur is following \"$app\" ($style). Ctrl-C to stop."
exec .build/release/follow "$app" 3600 "$style" try "$@"
