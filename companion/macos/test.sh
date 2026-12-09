#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
  Sources/Spectrum.swift Sources/Wire.swift Sources/Capture.swift Sources/Server.swift Tests/Check.swift -o "$scratch/check"
"$scratch/check" "$@"
