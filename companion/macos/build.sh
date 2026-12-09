#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out=${1:-build}
mkdir -p "$out"
out="$(cd "$out" && pwd)"
app="$out/PixelViz Companion.app"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
for arch in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -O -target "$arch-apple-macosx13.0" \
    -module-cache-path "$scratch/modules" Sources/*.swift -o "$scratch/$arch"
done
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
xcrun lipo -create "$scratch/arm64" "$scratch/x86_64" -output "$app/Contents/MacOS/PixelVizCompanion"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
