#!/bin/sh
# Runs the unit tests. With only the Command Line Tools installed (no Xcode), SwiftPM does not
# find the Swift Testing macro plugin or framework by itself, so point it at them.
set -e
cd "$(dirname "$0")/.."
CLT="$(xcode-select -p)"
if [ -d "$CLT/usr/lib/swift/host/plugins/testing" ]; then
  FRAMEWORKS="$CLT/Library/Developer/Frameworks"
  exec swift test \
    -Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing" \
    -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
    -Xlinker -F -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT/Library/Developer/usr/lib" "$@"
fi
exec swift test "$@"
