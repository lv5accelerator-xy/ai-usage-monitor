#!/bin/zsh
# Builds a universal (Apple silicon + Intel), ad-hoc signed "AI 用量.app"
# and zips it as build/CodexUsage-mac.zip.
# Run from anywhere: macos/build-app.sh   (set ARCHS="arm64" for a faster local build)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(tr -d '\r\n' < ../VERSION 2>/dev/null || echo 0.0.0)
ARCHS=(${=ARCHS:-arm64 x86_64})
APP="build/AI 用量.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/arch
BINARIES=()
for arch in $ARCHS; do
    swift build -c release --arch "$arch"
    # Newer SwiftPM writes every arch to the same folder: copy each one out right away.
    cp "$(swift build -c release --arch "$arch" --show-bin-path)/CodexUsageMac" "build/arch/CodexUsageMac-$arch"
    BINARIES+=("build/arch/CodexUsageMac-$arch")
done
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/CodexUsage"
sed "s/__VERSION__/$VERSION/g" Info.plist > "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
(cd build && ditto -c -k --keepParent "AI 用量.app" CodexUsage-mac.zip)
lipo -info "$APP/Contents/MacOS/CodexUsage"
rm -rf build/arch
echo "Built v$VERSION: $PWD/$APP"
echo "Zip: $PWD/build/CodexUsage-mac.zip"
