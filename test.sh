#!/bin/bash
# Runs the unit tests. The Command Line Tools keep the test macros in a folder SwiftPM doesn't always pass on.
set -euo pipefail
cd "$(dirname "$0")"
P="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
EXTRA=(); [[ -d "$P" ]] && EXTRA=(-Xswiftc -plugin-path -Xswiftc "$P")
exec swift test --scratch-path .build/test "${EXTRA[@]}" "$@"
